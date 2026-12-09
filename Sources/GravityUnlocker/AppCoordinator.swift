import AppKit
import GravityCore
import Observation
import OSLog
import ServiceManagement

/// Whether the local patch is active, kept separate from the profile machinery
/// so the interface can say it in one line.
enum PatchStatus: Sendable {
    case notApplied
    case applied
    case partiallyApplied
    case foreignModification
    case unavailable
}

struct OperationEntry: Codable, Identifiable {
    var id = UUID()
    var date = Date()
    let operation: String
    let succeeded: Bool
    var message: String?
}

@MainActor
@Observable
final class AppCoordinator {
    private let defaults = UserDefaults.standard
    private let logger = Logger(subsystem: "local.gravityunlocker", category: "operations")
    private let audit = AuditLog(minimumLevel: .debug)
    private var backgroundAgent: BackgroundAgent?
    private var watcher: UpdateWatcher?
    private var logWatcher: UpdateWatcher?
    private var pendingUpdate: Task<Void, Never>?
    private var pendingLogs: Task<Void, Never>?
    private var needsUpdateCheck = false
    private var fingerprint: ClientFingerprint?
    private var fingerprintURL: URL?
    private var updateDetected = false
    private var manualPaths: [String]
    private var networkFingerprint: String?
    private var lastNetworkChange: Date?

    private(set) var apps: [Installation] = []
    private(set) var selection: URL?
    private(set) var status: ClientStatus?
    private(set) var processes: [ClientProcess] = []
    private(set) var backups: [BackupManifest] = []
    private(set) var network: NetworkReport?
    private(set) var externalIP: IPInformation?
    private(set) var errors: [ClientError] = []
    private(set) var journal: [OperationEntry] = []
    private(set) var catalog = ProfileCatalog()
    private(set) var environment: [EnvironmentIssue] = []
    private(set) var profile = ProfileAssessment.empty
    private(set) var regional: RegionalReport?
    private(set) var lastUpdate: UpdateOutcome?
    private(set) var applySteps: [StepRecord] = []
    private(set) var lastOperation: OperationEntry?
    private(set) var busy = false
    private(set) var loginStatus: SMAppService.Status = .notRegistered
    /// Latest readiness report. The passive one is refreshed with the status;
    /// the deep one (which makes macOS show its consent dialog) runs only when
    /// the user asks to patch or presses "Check permissions".
    private(set) var preflight: PreflightReport?
    private(set) var permissions: [PermissionStatus] = []
    private(set) var selfTest: SelfTestReport?

    var notice: String?
    var pendingPlan: ApplyPlan?

    /// Local file state only. Whether Google answers is `serviceState`, and the
    /// interface must never derive one from the other.
    var state: AppState {
        if busy { return .operationInProgress }
        if selected == nil { return .notInstalled }
        if updateDetected { return .updateDetected }
        return status?.state ?? .original
    }

    var patchStatus: PatchStatus {
        guard let status else { return .unavailable }
        switch status.state {
        case .modified: return .applied
        case .partiallyModified: return .partiallyApplied
        case .integrityMismatch, .restoreRequired, .signatureError: return .foreignModification
        case .notInstalled: return .unavailable
        default: return .notApplied
        }
    }

    var patchSummary: String {
        switch patchStatus {
        case .notApplied: return t("Patch not applied", "Патч не применён")
        case .applied: return t("Patch applied", "Патч применён")
        case .partiallyApplied: return t("Patch applied partially", "Патч применён частично")
        case .foreignModification: return t("Client modified outside this profile", "Клиент изменён вне этого профиля")
        case .unavailable: return t("Nothing selected", "Ничего не выбрано")
        }
    }

    var patchDetail: String {
        switch patchStatus {
        case .notApplied:
            if let candidate = profile.profile, profile.state == .available {
                return t("Ready: profile \(candidate.id) matches this build.",
                         "Готово: профиль \(candidate.id) подходит к этой сборке.")
            }
            return t("The client is original. No profile matches this build yet.",
                     "Клиент оригинальный. Профиля под эту сборку пока нет.")
        case .applied:
            let identifier = profile.profile?.id ?? "—"
            return t("Profile \(identifier) is active; the bundle is signed locally.",
                     "Активен профиль \(identifier); пакет подписан локально.")
        case .partiallyApplied:
            return t("Some files match the profile and some do not. Restore the original first.",
                     "Часть файлов совпала с профилем, часть нет. Сначала восстановите оригинал.")
        case .foreignModification:
            return t("The bundle differs from what any loaded profile expects. Restore the original.",
                     "Пакет не совпадает ни с одним загруженным профилем. Восстановите оригинал.")
        case .unavailable:
            return t("Choose an Antigravity application.", "Выберите приложение Antigravity.")
        }
    }

    var serviceState: AvailabilityState { regional?.availability ?? .unknown }
    var serviceConfirmed: Bool { regional?.serviceConfirmed ?? false }
    var connectionNeedsAttention: Bool {
        if regional?.availability == .regionBlocked { return true }
        if let network, !network.internetPath { return true }
        return false
    }

    var selected: Installation? { apps.first { $0.url == selection } }
    var language: String { didSet { defaults.set(language, forKey: "language") } }
    var russian: Bool { language == "ru" || (language == "system" && Locale.preferredLanguages.first?.hasPrefix("ru") == true) }
    var backupPath: String { didSet { defaults.set(backupPath, forKey: "backupPath"); refreshProfile() } }
    var background: Bool {
        didSet {
            guard background != oldValue else { return }
            defaults.set(background, forKey: "background")
            if !background, loginStatus != .notRegistered { setLogin(false) }
            watch()
        }
    }
    var checkUpdates: Bool { didSet { defaults.set(checkUpdates, forKey: "checkUpdates"); watch() } }
    var notifications: Bool { didSet { defaults.set(notifications, forKey: "notifications") } }
    var autoApply: Bool { didSet { defaults.set(autoApply, forKey: "autoApply") } }
    /// Prepare a profile for a new build automatically when its files are still
    /// Google-signed. It is only prepared, never applied without confirmation.
    var autoDerive: Bool { didSet { defaults.set(autoDerive, forKey: "autoDerive") } }

    init() {
        let defaults = UserDefaults.standard
        language = defaults.string(forKey: "language") ?? "system"
        backupPath = defaults.string(forKey: "backupPath") ?? BackupManager.defaultRoot.path
        background = defaults.object(forKey: "background") as? Bool ?? true
        checkUpdates = defaults.object(forKey: "checkUpdates") as? Bool ?? true
        notifications = defaults.bool(forKey: "notifications")
        autoApply = defaults.bool(forKey: "autoApply")
        autoDerive = defaults.bool(forKey: "autoDerive")
        manualPaths = defaults.stringArray(forKey: "manualPaths") ?? []
        loginStatus = BackgroundAgent.loginStatus
        audit.write(.info, "app.start", "Gravity Unlocker started.")
    }

    func t(_ english: String, _ russian: String) -> String { self.russian ? russian : english }

    func label(_ state: AppState) -> String {
        switch state {
        case .notInstalled: t("Not installed", "Не установлен")
        case .original: t("Original client", "Оригинальный клиент")
        case .profileAvailable: t("Compatible profile available", "Доступен совместимый профиль")
        case .modified: t("Profile applied", "Профиль применён")
        case .partiallyModified: t("Partially modified", "Частично изменён")
        case .unsupported: t("Version not supported", "Версия не поддерживается")
        case .integrityMismatch: t("Integrity mismatch", "Несовпадение целостности")
        case .restoreRequired: t("Restore required", "Требуется восстановление")
        case .updateDetected: t("Update detected", "Обнаружено обновление")
        case .operationInProgress: t("Operation in progress", "Операция выполняется")
        case .signatureError: t("Signature error", "Ошибка подписи")
        case .networkError: t("Network error", "Ошибка сети")
        }
    }

    func serviceLabel(_ state: AvailabilityState) -> String {
        switch state {
        case .unknown: t("Not verified", "Не подтверждена")
        case .confirmedAvailable: t("Service reachable", "Сервис доступен")
        case .regionBlocked: t("Region restricted", "Регион ограничен")
        case .authorizationRequired: t("Sign-in required", "Требуется вход")
        case .verificationRequired: t("Account verification required", "Требуется проверка аккаунта")
        case .modelUnavailable: t("Model unavailable", "Модель недоступна")
        case .quotaExhausted: t("Quota reached", "Квота исчерпана")
        case .accountRestricted: t("Account restricted", "Аккаунт ограничен")
        case .organizationRestricted: t("Organization restricted", "Организация ограничила доступ")
        case .networkUnreachable: t("API unreachable", "API недоступен")
        }
    }

    func select(_ url: URL?) async {
        selection = url
        status = nil
        backups = []
        updateDetected = false
        // A permission answer or a self-test result belongs to one bundle; it
        // must not be shown next to a different installation.
        preflight = nil
        permissions = []
        selfTest = nil
        await refresh()
    }

    func chooseApp() async {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.message = t("Choose an Antigravity application.", "Выберите приложение Antigravity.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let item = try await Task.detached { try AppDiscovery.inspect(url) }.value
            if !manualPaths.contains(item.url.path) {
                manualPaths.append(item.url.path)
                defaults.set(manualPaths, forKey: "manualPaths")
            }
            await select(item.url)
        } catch { notice = error.localizedDescription }
    }

    func chooseBackupFolder() async {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        backupPath = url.path
        await refresh()
    }

    func reloadCatalog() {
        catalog = ProfileCatalog.load()
        refreshProfile()
    }

    private func refreshProfile() {
        guard let app = selected else { profile = .empty; return }
        let catalog = self.catalog
        profile = ProfileResolver.assess(app, catalog: catalog)
    }

    func refresh(checkingUpdate: Bool = false) async {
        if busy {
            if checkingUpdate { needsUpdateCheck = true }
            return
        }
        await perform("status", record: !checkingUpdate) {
            let paths = manualPaths
            let previous = selection
            let store = self.store
            let loadedCatalog = ProfileCatalog.load()
            let result = try await Task.detached {
                var apps = AppDiscovery.scan()
                for path in paths {
                    if let app = try? AppDiscovery.inspect(URL(fileURLWithPath: path)), !apps.contains(where: { $0.url == app.url }) {
                        apps.append(app)
                    }
                }
                let app = apps.first(where: { $0.url == previous }) ?? apps.first
                let status = try app.map { try ClientStatus.read($0, store: store, catalog: loadedCatalog, gatekeeper: true) }
                let backups = try app.map { try store.backups(for: $0) } ?? []
                let fingerprint = app.map(ClientFingerprint.read)
                let logs = app.map(LogMonitor.roots(for:)) ?? LogMonitor.roots
                let errors = LogMonitor.recent(roots: logs)
                let events = LogMonitor.availabilityEvents(roots: logs)
                let preflight = Preflight.run(app: app, catalog: loadedCatalog, store: store, deep: false)
                return (apps, app, status, backups, fingerprint, errors, events, loadedCatalog, preflight)
            }.value
            let identity = result.1?.url
            let changed = fingerprintURL == identity && fingerprint != nil && fingerprint != result.4
            if fingerprintURL != identity { updateDetected = false }
            apps = result.0
            selection = identity
            status = result.2
            processes = result.2?.processes ?? []
            backups = result.3
            fingerprint = result.4
            fingerprintURL = identity
            errors = result.5
            catalog = result.7
            profile = result.2?.profile ?? .empty
            preflight = result.8
            environment = preflight?.checks.filter {
                $0.status == .failure && $0.id != "profile" && $0.id != "processes"
            }.map { check in
                EnvironmentIssue(kind: issueKind(for: check), message: check.detail,
                                 advice: check.remedy ?? "")
            } ?? []
            if let app = result.1 {
                regional = RegionalDiagnostics.report(app: app, assessment: profile, errors: result.5,
                                                      network: network, previousFingerprint: networkFingerprint,
                                                      previousChange: lastNetworkChange, logEvents: result.6)
                networkFingerprint = regional?.connection.fingerprint
                lastNetworkChange = regional?.connection.lastChange
            } else {
                regional = RegionalDiagnostics.report(app: nil, assessment: .empty, errors: result.5,
                                                      network: network, previousFingerprint: networkFingerprint,
                                                      previousChange: lastNetworkChange, logEvents: result.6)
            }
            if changed && checkingUpdate {
                updateDetected = true
                if let app = result.1 {
                    let outcome = UpdateCycle.evaluate(app: app, previous: fingerprint, catalog: result.7, store: store)
                    lastUpdate = outcome
                    await notifyUpdate(outcome)
                    if autoDerive && outcome.state == .unsupported,
                       status?.signature.state == .originalGoogle,
                       profile.state == .noProfile {
                        _ = await deriveProfile(quiet: true)
                    }
                    if autoApply && (lastUpdate?.canApplyAutomatically ?? false) {
                        await applyConfirmed(current: app)
                    }
                }
            } else if !checkingUpdate {
                updateDetected = false
            }
            watch()
        }
    }

    func diagnose(includeIP: Bool = false) async {
        await perform(includeIP ? "external-ip" : "diagnose") {
            if includeIP { externalIP = try await NetworkDiagnostics.externalIP() }
            else {
                network = await NetworkDiagnostics.run()
                if let app = selected {
                    let assessment = ProfileResolver.assess(app, catalog: catalog)
                    regional = RegionalDiagnostics.report(app: app, assessment: assessment, errors: errors,
                                                          network: network, previousFingerprint: networkFingerprint,
                                                          previousChange: lastNetworkChange,
                                                          logEvents: LogMonitor.availabilityEvents(roots: LogMonitor.roots(for: app)))
                    networkFingerprint = regional?.connection.fingerprint
                    lastNetworkChange = regional?.connection.lastChange
                }
            }
        }
    }

    /// Builds a profile for the current installation from the shipped rule and
    /// stores it in the user catalogue. Read-only with respect to Antigravity.
    @discardableResult
    func deriveProfile(quiet: Bool = false) async -> CompatibilityProfile? {
        guard let app = selected else { return nil }
        var result: CompatibilityProfile?
        await perform("derive-profile") {
            let rule = DerivationRule(literal: "ineligible", replacement: "inexigible")
            let derived = try ProfileDeriver.derive(from: app, rule: rule)
            _ = try ProfileDeriver.save(derived, to: ProfileDeriver.userDirectory)
            result = derived.profile
            catalog = ProfileCatalog.load()
            profile = ProfileResolver.assess(app, catalog: catalog)
            if !quiet {
                notice = t("Profile \(derived.profile.id) prepared for \(app.version). Review the plan before applying.",
                           "Профиль \(derived.profile.id) подготовлен для \(app.version). Проверьте план перед применением.")
            }
        }
        return result
    }

    /// Runs the deep readiness check, then builds the dry-run plan and asks for
    /// confirmation. Nothing is written to Antigravity here.
    ///
    /// The deep check opens the target bundle for writing without writing a
    /// byte. That is exactly the operation macOS guards, so its App Management
    /// prompt appears now — in context — instead of surfacing later as a silent
    /// "Operation not permitted" after the user already confirmed.
    func prepareApply() async {
        guard let app = selected else { return }
        let catalog = self.catalog
        let store = self.store
        let report = await Task.detached {
            Preflight.run(app: app, catalog: catalog, store: store, deep: true)
        }.value
        preflight = report
        permissions = report.permissions
        if let denied = report.deniedPermission {
            notice = [denied.detail, denied.remedy].compactMap { $0 }.joined(separator: "\n\n")
            _ = openSettings(for: Preflight.action(for: denied.kind))
            return
        }
        if let blocked = report.blocking.first {
            notice = [blocked.detail, blocked.remedy].compactMap { $0 }.joined(separator: "\n\n")
            return
        }
        let transaction = PatchTransaction(catalog: catalog, store: store, log: audit)
        await perform("apply-plan") {
            pendingPlan = try transaction.plan(app)
        }
    }

    /// Runs the probe on request, so a user who denied the system dialog once has
    /// a way to see the result and be taken back to the switch.
    func checkPermissions() async {
        guard let app = selected else { return }
        let catalog = self.catalog
        let store = self.store
        let report = await Task.detached {
            Preflight.run(app: app, catalog: catalog, store: store, deep: true)
        }.value
        preflight = report
        permissions = report.permissions
        if let denied = report.deniedPermission {
            notice = [denied.detail, denied.remedy].compactMap { $0 }.joined(separator: "\n\n")
        } else {
            notice = t("macOS allows Gravity Unlocker to modify the selected bundle.",
                       "macOS разрешает Gravity Unlocker изменять выбранный пакет.")
        }
    }

    /// Runs the engine end to end against throwaway files. Nothing real is touched.
    func runSelfTest() async {
        let report = await SelfTest.run()
        selfTest = report
        notice = report.message
    }

    private func issueKind(for check: PreflightCheck) -> EnvironmentIssue.Kind {
        if check.id.hasPrefix("environment.") {
            return EnvironmentIssue.Kind(rawValue: String(check.id.dropFirst("environment.".count))) ?? .permissions
        }
        switch check.id {
        case "profile", "signature": return .client
        case "processes": return .client
        default: return .permissions
        }
    }

    @discardableResult
    func openSettings(for action: PreflightAction) -> Bool {
        switch action {
        case .openAppManagement: return SettingsOpener.openAppManagement()
        case .openFilesAndFolders: return SettingsOpener.openFilesAndFolders()
        case .openFullDiskAccess: return SettingsOpener.openFullDiskAccess()
        default: return false
        }
    }

    func confirmApply() async {
        guard let app = selected else { return }
        pendingPlan = nil
        await applyConfirmed(current: app)
    }

    private func applyConfirmed(current app: Installation) async {
        let transaction = PatchTransaction(catalog: catalog, store: store, log: audit)
        applySteps = []
        await perform("apply") {
            let report = try await transaction.apply(app, confirmed: true) { [weak self] step in
                Task { @MainActor in self?.applySteps.append(step) }
            }
            lastOperation = OperationEntry(operation: "apply", succeeded: report.applied || report.alreadyApplied,
                                           message: report.message)
            notice = report.message
        }
        await refresh()
    }

    func refreshRegional() async {
        guard let app = selected else { return }
        network = await NetworkDiagnostics.run()
        regional = RegionalDiagnostics.report(app: app, assessment: profile, errors: errors, network: network,
                                              previousFingerprint: networkFingerprint,
                                              previousChange: lastNetworkChange,
                                              logEvents: LogMonitor.availabilityEvents(roots: LogMonitor.roots(for: app)))
        networkFingerprint = regional?.connection.fingerprint
        lastNetworkChange = regional?.connection.lastChange
    }

    func createBackup() async {
        guard let app = selected else { return }
        let store = self.store
        await perform("backup") {
            _ = try await Task.detached { try store.create(app) }.value
            backups = try await Task.detached { try store.backups(for: app) }.value
            notice = t("The signed copy has been verified.", "Подписанная копия проверена.")
        }
    }

    func verifyBackup(_ id: String) async {
        let store = self.store
        await perform("verify") {
            _ = try await Task.detached { try store.verify(id) }.value
            notice = t("The signed copy has been verified.", "Подписанная копия проверена.")
        }
    }

    func restore(_ id: String) async {
        guard let app = selected else { return }
        let store = self.store
        await perform("restore") {
            // A client that starts again while the copy is being prepared makes
            // the installation look "changed during staging". Close it here and
            // wait, rather than telling the user to do what we can do ourselves.
            if !ProcessManager.processes(for: app).isEmpty {
                try await ProcessManager.terminate(app)
            }
            let result = try await Task.detached { try store.restore(id, to: app, confirmed: true) }.value
            notice = result.previousBundle.map {
                t("Previous bundle:", "Предыдущий пакет:") + " " + $0.path
            } ?? t("The selected copy already matches the installation.", "Установка уже соответствует выбранной копии.")
        }
        await refresh()
    }

    func restart() async {
        guard let app = selected else { return }
        await perform("restart") { try await ProcessManager.restart(app) }
        await refresh()
    }

    /// Opens the System Settings pane where the user grants this app permission
    /// to modify other applications. The user only has to flip the switch.
    @discardableResult
    func openAppManagementSettings() -> Bool {
        SettingsOpener.openAppManagement()
    }

    func setLogin(_ enabled: Bool) {
        do {
            try BackgroundAgent.setLogin(enabled)
            if enabled, !background { background = true }
        } catch { notice = error.localizedDescription }
        loginStatus = BackgroundAgent.loginStatus
    }

    func setNotifications(_ enabled: Bool) async {
        if !enabled { notifications = false; return }
        do {
            notifications = try await BackgroundAgent.requestNotifications()
            if !notifications { notice = t("Allow notifications in System Settings.", "Разрешите уведомления в Системных настройках.") }
        } catch { notice = error.localizedDescription }
    }

    var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
    }

    var appBuild: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
    }

    /// One file that explains what happened on this Mac.
    func saveProblemReport() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "gravity-report.json"
        panel.allowedContentTypes = [.json]
        panel.message = t("Save a report to send to the developer.", "Сохраните отчёт, чтобы отправить разработчику.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let report = ProblemReport.make(app: selected, appVersion: appVersion, appBuild: appBuild,
                                            signature: status?.signature,
                                            gatekeeper: status?.gatekeeperAccepted,
                                            assessment: profile, patchStatus: patchStatusName,
                                            environment: environment, catalog: catalog,
                                            audit: audit.records(limit: 200))
            try ProblemReport.json(report).write(to: url, options: .atomic)
            notice = t("Report saved to \(url.path)", "Отчёт сохранён: \(url.path)")
        } catch {
            notice = UserFacingError.describe(error)
        }
    }

    var patchStatusName: String {
        switch patchStatus {
        case .notApplied: "notApplied"
        case .applied: "applied"
        case .partiallyApplied: "partiallyApplied"
        case .foreignModification: "foreignModification"
        case .unavailable: "unavailable"
        }
    }

    func exportReport() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "gravity-diagnostics.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
            encoder.dateEncodingStrategy = .iso8601
            let report = DiagnosticExport(version: selected?.version, build: selected?.build,
                                          architectures: selected?.architectures ?? [], state: state,
                                          serviceState: serviceState,
                                          serviceConfirmed: serviceConfirmed,
                                          signatureState: status?.signature.state.rawValue,
                                          signatureCode: status?.signature.code,
                                          profileState: profile.state.rawValue,
                                          profileID: profile.profile?.id,
                                          profileTestStatus: profile.profile?.testStatus.state,
                                          lastModified: status?.lastModified,
                                          regional: regional,
                                          endpoints: network?.endpoints.map {
                EndpointExport(host: $0.host, dns: $0.dns.success, tcp: $0.tcp.success, tls: $0.tls.success,
                               dnsMilliseconds: $0.dns.milliseconds, tcpMilliseconds: $0.tcp.milliseconds,
                               tlsMilliseconds: $0.tls.milliseconds)
            } ?? [], errors: errors, operations: journal)
            try encoder.encode(report).write(to: url, options: .atomic)
        } catch { notice = error.localizedDescription }
    }

    func clearJournal() {
        journal = []
        audit.clear()
    }

    private var store: BackupManager { BackupManager(root: URL(fileURLWithPath: backupPath)) }

    private func perform(_ operation: String, record: Bool = true, _ action: () async throws -> Void) async {
        // Silently ignoring a click looks like a broken button. Say what is
        // happening instead, the same way the Windows panel does.
        guard !busy else {
            notice = t("Another operation is still running. Wait for it to finish.",
                       "Другая операция ещё выполняется. Дождитесь её завершения.")
            return
        }
        busy = true
        var succeeded = false
        do {
            try await action()
            succeeded = true
        } catch {
            if record { notice = UserFacingError.describe(error, path: selected?.url) }
            audit.write(.error, "operation.\(operation)", error.localizedDescription)
            if UserFacingError.isPermissionFailure(error) {
                // Take the user straight to the switch they have to flip.
                let opened = SettingsOpener.openAppManagement()
                if opened, record {
                    notice = (notice ?? "") + "\n\n" + t("System Settings was opened: enable Gravity Unlocker under App Management, then try again.",
                                                          "Открыты Системные настройки: включите Gravity Unlocker в разделе «Управление приложениями» и повторите.")
                }
            }
        }
        if record {
            let entry = OperationEntry(operation: operation, succeeded: succeeded, message: notice)
            lastOperation = entry
            journal.insert(entry, at: 0)
            if journal.count > 100 { journal.removeLast() }
            logger.info("Operation \(operation, privacy: .public), success \(succeeded, privacy: .public)")
        }
        busy = false
        if needsUpdateCheck {
            needsUpdateCheck = false
            if background && checkUpdates { scheduleUpdate() }
        }
    }

    private func watch() {
        watcher = nil
        logWatcher = nil
        pendingUpdate?.cancel()
        pendingLogs?.cancel()
        guard background else {
            backgroundAgent = nil
            return
        }
        if backgroundAgent == nil {
            backgroundAgent = BackgroundAgent { [weak self] url in
                Task { @MainActor in
                    guard let self, let app = self.selected else { return }
                    let path = url.resolvingSymlinksInPath().path
                    guard path == app.url.path || path.hasPrefix(app.url.path + "/") else { return }
                    let processes = await Task.detached { ProcessManager.processes(for: app) }.value
                    if self.selected?.url == app.url { self.processes = processes }
                }
            }
        }
        let logRoots = LogMonitor.roots
        logWatcher = UpdateWatcher(roots: streamRoots(logRoots), matching: logRoots) { [weak self] in
            Task { @MainActor in self?.scheduleLogs() }
        }
        guard checkUpdates else { return }
        let appPaths = apps.map(\.url)
        let roots = appPaths.map { $0.deletingLastPathComponent() } + [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            FileManager.default.homeDirectoryForCurrentUser.appending(path: "Applications")
        ]
        let knownNames = roots.flatMap { root in
            ["Antigravity.app", "Antigravity IDE.app"].map { root.appending(path: $0) }
        }
        watcher = UpdateWatcher(roots: streamRoots(roots), matching: appPaths + knownNames) { [weak self] in
            Task { @MainActor in self?.scheduleUpdate() }
        }
    }

    private func streamRoots(_ paths: [URL]) -> [URL] {
        let fm = FileManager.default
        let existing = Set(paths.map { input -> URL in
            var candidate = input
            while !fm.fileExists(atPath: candidate.path), candidate.path != "/" {
                candidate.deleteLastPathComponent()
            }
            return candidate
        })
        return existing.sorted { $0.path < $1.path }
    }

    private func scheduleUpdate() {
        pendingUpdate?.cancel()
        pendingUpdate = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            await self?.refresh(checkingUpdate: true)
        }
    }

    private func scheduleLogs() {
        pendingLogs?.cancel()
        pendingLogs = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard let self else { return }
            let app = self.selected
            let roots = app.map(LogMonitor.roots(for:)) ?? LogMonitor.roots
            let errors = await Task.detached { LogMonitor.recent(roots: roots) }.value
            let events = await Task.detached { LogMonitor.availabilityEvents(roots: roots) }.value
            guard !Task.isCancelled, self.selected?.url == app?.url else { return }
            let previousCrashes = Set(self.errors.filter { $0.category == .crash })
            let previousRegion = self.regional?.availability
            self.errors = errors
            if let app {
                let assessment = ProfileResolver.assess(app, catalog: self.catalog)
                let report = RegionalDiagnostics.report(app: app, assessment: assessment, errors: errors,
                                                        network: self.network,
                                                        previousFingerprint: self.networkFingerprint,
                                                        previousChange: self.lastNetworkChange, logEvents: events)
                self.regional = report
                self.networkFingerprint = report.connection.fingerprint
                self.lastNetworkChange = report.connection.lastChange
                if report.connection.changedSinceLastCheck {
                    await self.refreshNetworkAfterChange()
                }
                if previousRegion != .regionBlocked, report.availability == .regionBlocked {
                    await BackgroundAgent.notify(id: "antigravity-region",
                        title: self.t("Antigravity reported a regional restriction",
                                      "Antigravity сообщил об ограничении региона"),
                        body: self.t("Open Diagnostics to review the evidence. A VPN does not guarantee access.",
                                     "Откройте «Диагностику», чтобы увидеть данные. VPN не гарантирует доступ."))
                }
            }
            if self.notifications, errors.contains(where: {
                $0.category == .crash && !previousCrashes.contains($0) && $0.date.timeIntervalSinceNow > -120
            }) {
                await BackgroundAgent.notify(id: "antigravity-crash",
                    title: self.t("Antigravity Language Server crashed", "Сбой Language Server в Antigravity"),
                    body: self.t("Open Diagnostics to review the event.", "Откройте раздел «Диагностика» для просмотра события."))
            }
        }
    }

    /// Re-runs the network probes when the interface/route fingerprint changes.
    private func refreshNetworkAfterChange() async {
        network = await NetworkDiagnostics.run()
        if let app = selected {
            regional = RegionalDiagnostics.report(app: app, assessment: profile, errors: errors, network: network,
                                                  previousFingerprint: networkFingerprint,
                                                  previousChange: lastNetworkChange,
                                                  logEvents: LogMonitor.availabilityEvents(roots: LogMonitor.roots(for: app)))
            networkFingerprint = regional?.connection.fingerprint
            lastNetworkChange = regional?.connection.lastChange
        }
    }

    private func notifyUpdate(_ outcome: UpdateOutcome) async {
        guard notifications else { return }
        await BackgroundAgent.notify(id: "antigravity-update",
            title: t("Antigravity changed", "Antigravity изменился"),
            body: t("\(outcome.message) Open Gravity Unlocker to review.",
                    "\(outcome.message) Откройте Gravity Unlocker для просмотра."))
    }

    private struct DiagnosticExport: Encodable {
        let version: String?
        let build: String?
        let architectures: [String]
        let state: AppState
        let serviceState: AvailabilityState
        let serviceConfirmed: Bool
        let signatureState: String?
        let signatureCode: Int32?
        let profileState: String
        let profileID: String?
        let profileTestStatus: String?
        let lastModified: Date?
        let regional: RegionalReport?
        let endpoints: [EndpointExport]
        let errors: [ClientError]
        let operations: [OperationEntry]
    }

    private struct EndpointExport: Encodable {
        let host: String
        let dns: Bool
        let tcp: Bool
        let tls: Bool
        let dnsMilliseconds: Int
        let tcpMilliseconds: Int
        let tlsMilliseconds: Int
    }
}
