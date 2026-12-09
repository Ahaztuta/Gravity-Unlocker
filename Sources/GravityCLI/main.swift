import Foundation
import GravityCore

/// Stable exit codes. Automation can rely on these; they never change meaning
/// between 1.0.x releases.
enum ExitCode: Int32 {
    case ok = 0
    case failure = 1
    case usage = 2
    case notFound = 3
    /// No profile matches this version, build or architecture.
    case unsupported = 4
    /// Files match neither the original nor the expected checksums.
    case integrity = 5
    case signature = 6
    /// The service refused the location (only with `diagnose --require-available`).
    case regionBlocked = 7
    /// An apply or restore failed and was rolled back.
    case operationFailed = 8
    /// Another process holds the installation lock.
    case busy = 9
    /// The service could not be confirmed available (only with `--require-available`).
    case notConfirmed = 10
    /// macOS withheld a permission the operation needs; the message names the switch.
    case permissionRequired = 11
}

@main
struct GravityCLI {
    static func main() async {
        do {
            let code = try await run(Array(CommandLine.arguments.dropFirst()))
            Foundation.exit(code.rawValue)
        } catch let exit as CLIExit {
            if !exit.message.isEmpty {
                FileHandle.standardError.write(Data("gravity: \(exit.message)\n".utf8))
            }
            Foundation.exit(exit.code.rawValue)
        } catch let error as CompatibilityError {
            FileHandle.standardError.write(Data("gravity: \(UserFacingError.describe(error))\n".utf8))
            Foundation.exit(code(for: error).rawValue)
        } catch {
            FileHandle.standardError.write(Data("gravity: \(UserFacingError.describe(error))\n".utf8))
            Foundation.exit(exitCode(for: error).rawValue)
        }
    }

    struct CLIExit: Error {
        let code: ExitCode
        let message: String
    }

    private static var usage: String {
        """
        Gravity Unlocker \(GravityVersion.current)

        USAGE
          gravity version     [--json]
          gravity scan        [--app PATH] [--json]
          gravity status      [--app PATH] [--backups DIR] [--profiles DIR] [--json]
          gravity profiles    [--profiles DIR] [--json]
          gravity profile inspect ID [--profiles DIR] [--json]
          gravity preflight   [--app PATH] [--passive] [--json]
          gravity selftest    [--json] [--keep]
          gravity apply       [--app PATH] [--dry-run] [--yes] [--json]
                              [--profiles DIR] [--backups DIR] [--no-relaunch]
          gravity verify      (BACKUP_ID | --app PATH) [--backups DIR] [--profiles DIR] [--json]
          gravity watch       [--app PATH] [--auto-apply] [--json]
          gravity client-report [--app PATH] [--json]
          gravity diagnose    [--json] [--external-ip] [--require-available]
          gravity backup      [--app PATH] [--backups DIR]
          gravity restore ID  [--app PATH] [--backups DIR] --yes
          gravity logs        [--json]

        EXIT CODES
          0 ok   1 failure   2 usage   3 not found   4 unsupported version
          5 integrity mismatch   6 signature failure   7 region blocked
          8 operation failed   9 busy   10 service not confirmed available
          11 permission required
        """
    }

    // MARK: - Argument parsing

    private struct Arguments {
        var command: String = ""
        var values: [String: String] = [:]
        var flags: Set<String> = []
        var positionals: [String] = []
    }

    private static let valueOptions: [String: Set<String>] = [
        "version": [],
        "client-report": ["--app", "--profiles", "--backups"],
        "preflight": ["--app", "--backups", "--profiles"],
        "selftest": [],
        "scan": ["--app"],
        "status": ["--app", "--backups", "--profiles"],
        "profiles": ["--profiles"],
        "profile": ["--profiles", "--app", "--literal", "--replacement", "--occurrences", "--out"],
        "apply": ["--app", "--profiles", "--backups"],
        "verify": ["--app", "--backups", "--profiles"],
        "watch": ["--app", "--profiles", "--backups", "--interval"],
        "diagnose": [],
        "backup": ["--app", "--backups"],
        "restore": ["--app", "--backups"],
        "logs": []
    ]

    private static let booleanOptions: Set<String> = [
        "--json", "--dry-run", "--yes", "--external-ip", "--require-available",
        "--auto-apply", "--no-relaunch", "--smoke", "--help", "--passive", "--keep"
    ]

    private static func parse(_ arguments: [String]) throws -> Arguments {
        guard let command = arguments.first, command != "--help", command != "help" else {
            print(usage)
            throw CLIExit(code: .ok, message: "")
        }
        guard let values = valueOptions[command] else {
            throw CLIExit(code: .usage, message: "Unknown command \(command).\n\n\(usage)")
        }
        var parsed = Arguments(command: command)
        var remaining = ArraySlice(arguments.dropFirst())
        while let argument = remaining.popFirst() {
            if argument.hasPrefix("--") {
                if booleanOptions.contains(argument) {
                    parsed.flags.insert(argument)
                } else if values.contains(argument) {
                    guard parsed.values[argument] == nil else {
                        throw CLIExit(code: .usage, message: "\(argument) was given twice.")
                    }
                    guard let value = remaining.popFirst(), !value.hasPrefix("--") else {
                        throw CLIExit(code: .usage, message: "\(argument) needs a value.")
                    }
                    parsed.values[argument] = value
                } else {
                    throw CLIExit(code: .usage, message: "Unknown option \(argument) for \(command).")
                }
            } else {
                parsed.positionals.append(argument)
            }
        }
        if command == "profile" {
            guard let subcommand = parsed.positionals.first, ["inspect", "derive"].contains(subcommand) else {
                throw CLIExit(code: .usage, message: "gravity profile inspect ID | gravity profile derive --app PATH")
            }
            parsed.positionals.removeFirst()
            parsed.values["_subcommand"] = subcommand
            if subcommand == "inspect" {
                guard parsed.positionals.count == 1 else {
                    throw CLIExit(code: .usage, message: "gravity profile inspect ID")
                }
            } else if !parsed.positionals.isEmpty {
                throw CLIExit(code: .usage, message: "gravity profile derive takes no positional arguments")
            }
        }
        return parsed
    }

    // MARK: - Dispatch

    private static func run(_ arguments: [String]) async throws -> ExitCode {
        let parsed = try parse(arguments)
        let store = BackupManager(root: parsed.values["--backups"].map { URL(fileURLWithPath: $0) }
                                  ?? BackupManager.defaultRoot)
        let catalog = ProfileCatalog.load(directories: parsed.values["--profiles"].map {
            [URL(fileURLWithPath: $0, isDirectory: true)]
        })
        let explicit = parsed.values["--app"].map { URL(fileURLWithPath: $0) }

        switch parsed.command {
        case "version":
            if parsed.flags.contains("--json") {
                try output(["version": GravityVersion.current, "build": GravityVersion.build])
            } else {
                print("Gravity Unlocker \(GravityVersion.current) (\(GravityVersion.build))")
            }
            return .ok
        case "selftest":
            let keep = parsed.flags.contains("--keep")
            let report = await SelfTest.run(
                failAfterCommit: ProcessInfo.processInfo.environment["GRAVITY_SELFTEST_FAIL_AFTER_COMMIT"] == "1",
                keepWorkspace: keep)
            if parsed.flags.contains("--json") {
                try output(report)
            } else {
                for step in report.steps {
                    let mark = step.status == .passed ? "ok  " : "FAIL"
                    print("[\(mark)] \(step.title) — \(step.detail) (\(step.milliseconds) ms)")
                }
                print(report.message)
                if keep { print("Рабочая папка: \(report.workspace)") }
            }
            return report.passed ? .ok : .operationFailed
        case "preflight":
            return try preflight(parsed, store: store, catalog: catalog, explicit: explicit)
        case "scan":
            let apps = try explicit.map { [try AppDiscovery.inspect($0)] } ?? AppDiscovery.scan()
            try output(ScanReport(installations: apps))
            return apps.isEmpty ? .notFound : .ok
        case "status":
            let app = try installation(explicit)
            let status = try ClientStatus.read(app, store: store, catalog: catalog, gatekeeper: true)
            try output(status)
            return .ok
        case "profiles":
            try output(CatalogReport(catalog))
            return .ok
        case "profile":
            if parsed.values["_subcommand"] == "derive" {
                return try derive(parsed, explicit: explicit)
            }
            guard let identifier = parsed.positionals.first else {
                throw CLIExit(code: .usage, message: "gravity profile inspect ID")
            }
            guard let profile = catalog.profile(id: identifier) else {
                throw CLIExit(code: .notFound, message: "No profile with identifier \(identifier).")
            }
            try output(ProfileDetail(profile: profile,
                                     issues: catalog.issues.filter { $0.profileID == profile.id }))
            return .ok
        case "apply":
            return try await apply(parsed, store: store, catalog: catalog, explicit: explicit)
        case "verify":
            if let identifier = parsed.positionals.first {
                let manifest = try store.verify(identifier)
                try output(BackupSummary(manifest))
                return .ok
            }
            let app = try installation(explicit)
            let status = try ClientStatus.read(app, store: store, catalog: catalog, gatekeeper: false)
            try output(VerificationReport(status: status))
            switch status.state {
            case .integrityMismatch, .partiallyModified: return .integrity
            case .signatureError: return .signature
            case .unsupported: return .unsupported
            case .restoreRequired: return .failure
            default: return .ok
            }
        case "watch":
            return try await watch(parsed, store: store, catalog: catalog, explicit: explicit)
        case "diagnose":
            return try await diagnose(parsed)
        case "backup":
            let manifest = try store.create(try installation(explicit))
            try output(BackupSummary(manifest))
            return .ok
        case "restore":
            guard let identifier = parsed.positionals.first else {
                throw CLIExit(code: .usage, message: "gravity restore BACKUP_ID --yes")
            }
            guard parsed.flags.contains("--yes") else {
                throw CLIExit(code: .usage,
                              message: "Save your work, quit Antigravity, then pass --yes to confirm restoration.")
            }
            let app = try installation(explicit)
            if !ProcessManager.processes(for: app).isEmpty {
                try await ProcessManager.terminate(app)
            }
            let result = try store.restore(identifier, to: app, confirmed: true)
            try output(result)
            return .ok
        case "client-report":
            let app = try? installation(explicit)
            let report = ClientReportBuilder.make(app: app, catalog: catalog, store: store,
                                                  appVersion: GravityVersion.current)
            if parsed.flags.contains("--json") {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                encoder.dateEncodingStrategy = .iso8601
                print(String(decoding: try encoder.encode(report), as: UTF8.self))
            } else {
                print(report.text())
            }
            return app == nil ? .notFound : .ok
        case "logs":
            let records = AuditLog().records()
            if parsed.flags.contains("--json") {
                try output(records)
            } else if records.isEmpty {
                print("The operation log is empty.")
            } else {
                for record in records {
                    print("\(record.timestamp.formatted(.iso8601)) \(record.level.uppercased()) \(record.event): \(record.message)")
                }
            }
            return .ok
        default:
            throw CLIExit(code: .usage, message: usage)
        }
    }

    // MARK: - Commands

    private static func derive(_ parsed: Arguments, explicit: URL?) throws -> ExitCode {
        let app = try installation(explicit)
        let rule = DerivationRule(
            literal: parsed.values["--literal"] ?? "ineligible",
            replacement: parsed.values["--replacement"] ?? "inexigible",
            expectedOccurrences: parsed.values["--occurrences"].flatMap(Int.init))
        let derived: DerivedProfile
        do {
            derived = try ProfileDeriver.derive(from: app, rule: rule)
        } catch let error as DerivationError {
            throw CLIExit(code: .unsupported, message: UserFacingError.describe(error))
        }
        let directory = parsed.values["--out"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? ProfileDeriver.userDirectory
        let saved = try ProfileDeriver.save(derived, to: directory)
        try output(DerivationReport(profile: derived.profile, savedAt: saved.path,
                                    occurrences: derived.occurrenceCount, warnings: derived.warnings))
        return .ok
    }

    private static func apply(_ parsed: Arguments, store: BackupManager, catalog loadedCatalog: ProfileCatalog,
                              explicit: URL?) async throws -> ExitCode {
        let app = try installation(explicit)
        var catalog = loadedCatalog
        let dryRun = parsed.flags.contains("--dry-run")

        // A Google-signed client whose profile describes a different binary of
        // the same version is not "modified by something else": Google rebuilds
        // builds without changing the number. Rebuild the profile from the file
        // in front of us instead of sending the user to reinstall.
        if let status = try? ClientStatus.read(app, store: store, catalog: catalog, gatekeeper: false),
           status.state == .integrityMismatch, status.signature.state == .originalGoogle {
            let rule = DerivationRule(literal: parsed.values["--literal"] ?? "ineligible",
                                      replacement: parsed.values["--replacement"] ?? "inexigible")
            let derived = try ProfileDeriver.derive(from: app, rule: rule)
            let saved = try ProfileDeriver.save(derived, to: ProfileDeriver.userDirectory)
            catalog = ProfileCatalog.load()
            if !parsed.flags.contains("--json") {
                print("Клиент оригинальный, профиль описывал другую сборку. Пересобран: \(saved.path)")
            }
        }
        let confirmed = parsed.flags.contains("--yes")
        var configuration = TransactionConfiguration.production
        if parsed.flags.contains("--no-relaunch") { configuration.relaunch = false }
        // A non-interactive session usually cannot start a GUI app, so the smoke
        // test is opt-in from the command line and on by default in the app.
        configuration.smokeTest = parsed.flags.contains("--smoke") ? .bestEffort : .off
        if !dryRun {
            let report = Preflight.run(app: app, catalog: catalog, store: store, deep: true)
            if let blocked = blockedExit(report, app: app, catalog: catalog) { throw blocked }
        }
        let transaction = PatchTransaction(catalog: catalog, store: store, configuration: configuration,
                                           log: AuditLog())
        if dryRun {
            let plan = try transaction.plan(app)
            try output(plan)
            return .ok
        }
        guard confirmed else {
            throw CLIExit(code: .usage,
                          message: "Applying a profile requires --yes. Run with --dry-run to inspect the plan first.")
        }
        let report = try await transaction.apply(app, confirmed: true) { _ in }
        if parsed.flags.contains("--json") {
            try output(report)
        } else {
            for step in report.steps {
                print("[\(step.status.rawValue)] \(step.step.rawValue): \(step.detail)")
            }
            print(report.message)
        }
        return report.applied || report.alreadyApplied ? .ok : .operationFailed
    }

    private static func watch(_ parsed: Arguments, store: BackupManager, catalog: ProfileCatalog,
                              explicit: URL?) async throws -> ExitCode {
        let app = try installation(explicit)
        let interval = parsed.values["--interval"].flatMap(Double.init) ?? 1.0
        let roots = [app.url.deletingLastPathComponent()]
        guard let sequence = WatcherSequence(roots: roots, matching: [app.url],
                                             debounce: .milliseconds(Int(interval * 1000))) else {
            throw CLIExit(code: .failure, message: "Could not start the file system watcher.")
        }
        var previous = ClientFingerprint.read(app)
        var configuration = TransactionConfiguration.production
        if parsed.flags.contains("--no-relaunch") { configuration.relaunch = false }
        let transaction = PatchTransaction(catalog: catalog, store: store,
                                           configuration: configuration, log: AuditLog())
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        FileHandle.standardError.write(Data("Watching \(app.url.lastPathComponent) for updates.\n".utf8))
        for await _ in sequence.events {
            guard let stable = await UpdateCycle.waitForStability(app) else { continue }
            guard let current = try? AppDiscovery.inspect(app.url) else { continue }
            let outcome = UpdateCycle.evaluate(app: current, previous: previous, catalog: catalog, store: store)
            let line = try encoder.encode(outcome)
            print(String(decoding: line, as: UTF8.self))
            fflush(stdout)
            if parsed.flags.contains("--auto-apply"), outcome.canApplyAutomatically {
                do {
                    let report = try await transaction.apply(current, confirmed: true) { _ in }
                    let applied = try encoder.encode(report)
                    print(String(decoding: applied, as: UTF8.self))
                    fflush(stdout)
                } catch {
                    FileHandle.standardError.write(Data("gravity: auto-apply failed: \(error.localizedDescription)\n".utf8))
                }
            }
            if ClientFingerprint.read(current) == stable {
                previous = ClientFingerprint.read(current)
            }
        }
        return .ok
    }

    private static func diagnose(_ parsed: Arguments) async throws -> ExitCode {
        let network = await NetworkDiagnostics.run()
        let ip = parsed.flags.contains("--external-ip") ? try await NetworkDiagnostics.externalIP() : nil
        let apps = AppDiscovery.scan()
        let catalog = ProfileCatalog.load()
        let app = apps.first
        let assessment = app.map { ProfileResolver.assess($0, catalog: catalog) } ?? .empty
        let errors = app.map { LogMonitor.recent(roots: LogMonitor.roots(for: $0)) } ?? LogMonitor.recent()
        let report = RegionalDiagnostics.report(app: app, assessment: assessment, errors: errors,
                                                network: network)
        let store = BackupManager()
        let environment = EnvironmentCheck.run(app: app, catalog: catalog, store: store)
        let preflight = Preflight.run(app: app, catalog: catalog, store: store, deep: false)
        let payload = DiagnosisPayload(network: network, regional: report, externalIP: ip,
                                       installations: apps.map { "\($0.name) \($0.version) (\($0.build))" },
                                       environment: environment, preflight: preflight)
        if parsed.flags.contains("--json") {
            try output(payload)
        } else {
            try output(payload)
        }
        if parsed.flags.contains("--require-available") {
            if report.availability == .regionBlocked { return .regionBlocked }
            if !report.serviceConfirmed { return .notConfirmed }
        }
        return .ok
    }

    // MARK: - Preflight

    private static func preflight(_ parsed: Arguments, store: BackupManager,
                                  catalog: ProfileCatalog, explicit: URL?) throws -> ExitCode {
        let app = try? installation(explicit)
        let report = Preflight.run(app: app, catalog: catalog, store: store,
                                   deep: !parsed.flags.contains("--passive"))
        if parsed.flags.contains("--json") {
            try output(report)
        } else {
            for check in report.checks {
                let mark = switch check.status {
                case .passed: "ok  "
                case .warning: "warn"
                case .failure: "FAIL"
                }
                print("[\(mark)] \(check.title): \(check.detail)")
                if let remedy = check.remedy, check.status != .passed { print("       → \(remedy)") }
            }
            print(report.summary)
        }
        guard let app else { return .notFound }
        if let blocked = blockedExit(report, app: app, catalog: catalog) { throw blocked }
        return report.isReady ? .ok : .operationFailed
    }

    /// Maps a failed preflight onto the stable exit codes automation already
    /// relies on. A missing profile stays `4`, a broken signature stays `6`.
    private static func blockedExit(_ report: PreflightReport, app: Installation,
                                    catalog: ProfileCatalog) -> CLIExit? {
        guard !report.isReady else { return nil }
        if let denied = report.deniedPermission {
            let remedy = denied.remedy ?? Permissions.remedy(for: denied.kind)
            return CLIExit(code: .permissionRequired,
                           message: "\(denied.detail)\n\(remedy)")
        }
        if let profile = report.blocking.first(where: { $0.id == "profile" }) {
            let state = ProfileResolver.assess(app, catalog: catalog).state
            switch state {
            case .partial, .integrityMismatch:
                return CLIExit(code: .integrity, message: "\(profile.detail)\n\(profile.remedy ?? "")")
            case .noProfile:
                return CLIExit(code: .unsupported, message: "\(profile.detail)\n\(profile.remedy ?? "")")
            case .available, .applied:
                break
            }
        }
        if report.blocking.contains(where: { $0.id == "signature" }) {
            let signature = SignatureManager.verify(app.url)
            return CLIExit(code: .signature, message: "Подпись недействительна: \(signature.detail)")
        }
        let first = report.blocking[0]
        return CLIExit(code: .operationFailed,
                       message: [first.detail, first.remedy].compactMap { $0 }.joined(separator: "\n"))
    }

    // MARK: - Helpers

    private static func installation(_ path: URL?) throws -> Installation {
        if let path {
            guard FileManager.default.fileExists(atPath: path.path) else {
                throw CLIExit(code: .notFound, message: "No application at \(path.path).")
            }
            return try AppDiscovery.inspect(path)
        }
        let apps = AppDiscovery.scan()
        guard let app = apps.first else {
            throw CLIExit(code: .notFound, message: "Antigravity was not found. Use --app PATH.")
        }
        guard apps.count == 1 else {
            let list = apps.map { "  \($0.url.path) — \($0.version) (\($0.build))" }.joined(separator: "\n")
            throw CLIExit(code: .usage,
                          message: "Several installations were found. Select one with --app PATH:\n\(list)")
        }
        return app
    }

    private static func output<T: Encodable>(_ value: T) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let bytes = try encoder.encode(value)
        print(String(decoding: bytes, as: UTF8.self))
    }

    private static func code(for error: CompatibilityError) -> ExitCode {
        switch error {
        case .unsupportedVersion: .unsupported
        case .integrityMismatch: .integrity
        case .signatureFailed: .signature
        case .partialInstallation: .integrity
        }
    }

    private static func exitCode(for error: Error) -> ExitCode {
        let text = error.localizedDescription
        if text.contains("Another operation is using this installation") { return .busy }
        return .failure
    }

    // MARK: - Payloads

    private struct ScanReport: Encodable {
        let installations: [Installation]
    }

    private struct CatalogReport: Encodable {
        let searchedDirectories: [String]
        let profiles: [ProfileSummary]
        let rejected: [RejectedProfile]
        let issues: [ProfileIssue]

        init(_ catalog: ProfileCatalog) {
            searchedDirectories = catalog.searchedDirectories.map(\.path)
            profiles = catalog.profiles.map(ProfileSummary.init)
            rejected = catalog.rejected
            issues = catalog.issues
        }
    }

    private struct ProfileSummary: Encodable {
        let id: String
        let displayName: String
        let schemaVersion: Int
        let appType: String
        let clientVersion: String
        let clientBuild: String
        let architectures: [String]
        let testStatus: String
        let verifiedForRealClient: Bool
        let targetCount: Int

        init(_ profile: CompatibilityProfile) {
            id = profile.id
            displayName = profile.displayName
            schemaVersion = profile.schemaVersion
            appType = profile.appType.rawValue
            clientVersion = profile.clientVersion
            clientBuild = profile.clientBuild
            architectures = profile.architectures
            testStatus = profile.testStatus.state
            verifiedForRealClient = profile.isVerifiedForRealClient
            targetCount = profile.targets.count
        }
    }

    private struct DerivationReport: Encodable {
        let profile: CompatibilityProfile
        let savedAt: String
        let occurrences: Int
        let warnings: [String]
    }

    private struct ProfileDetail: Encodable {
        let profile: CompatibilityProfile
        let issues: [ProfileIssue]
    }

    private struct VerificationReport: Encodable {
        let application: String
        let version: String
        let build: String
        let state: AppState
        let profileState: ProfileState
        let profileID: String?
        let profileTestStatus: String?
        let signatureState: SignatureState
        let targets: [TargetInspection]
        let reasons: [String]
        let lastModified: Date?

        init(status: ClientStatus) {
            application = status.app.url.path
            version = status.app.version
            build = status.app.build
            state = status.state
            profileState = status.profile.state
            profileID = status.profile.profile?.id
            profileTestStatus = status.profile.profile?.testStatus.state
            signatureState = status.signature.state
            targets = status.profile.targets
            reasons = status.profile.reasons
            lastModified = status.lastModified
        }
    }

    private struct DiagnosisPayload: Encodable {
        let network: NetworkReport
        let regional: RegionalReport
        let externalIP: IPInformation?
        let installations: [String]
        let environment: [EnvironmentIssue]
        let preflight: PreflightReport
        let routeScope = "Probes use Gravity Unlocker's own route. Reachability does not verify account access or app-specific VPN rules."
    }

    private struct BackupSummary: Encodable {
        let id: String
        let version: String
        let build: String
        let createdAt: Date
        let itemCount: Int

        init(_ manifest: BackupManifest) {
            id = manifest.id
            version = manifest.version
            build = manifest.build
            createdAt = manifest.createdAt
            itemCount = manifest.entries.count
        }
    }
}
