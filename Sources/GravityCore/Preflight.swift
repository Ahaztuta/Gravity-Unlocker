import AppKit
import Darwin
import Foundation

/// A macOS privacy permission this application can actually need.
///
/// The list is deliberately short. Gravity Unlocker modifies another application
/// bundle, which is governed by App Management; it does not read Mail, Messages,
/// Safari or the TCC database, so Full Disk Access is reported as not required
/// instead of being requested "just in case".
public enum PermissionKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case appManagement
    case filesAndFolders
    case fullDiskAccess

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .appManagement: "Управление приложениями"
        case .filesAndFolders: "Доступ к файлам и папкам"
        case .fullDiskAccess: "Полный доступ к диску"
        }
    }
}

public enum PermissionState: String, Codable, Sendable {
    case granted
    case denied
    case unknown
    case notRequired
}

public struct PermissionStatus: Codable, Sendable, Identifiable {
    public let kind: PermissionKind
    public let state: PermissionState
    public let detail: String
    public let remedy: String?

    public var id: String { kind.rawValue }
    public var isDenied: Bool { state == .denied }

    public init(kind: PermissionKind, state: PermissionState, detail: String, remedy: String? = nil) {
        self.kind = kind
        self.state = state
        self.detail = detail
        self.remedy = remedy
    }
}

/// The result of one non-destructive write probe.
public enum WriteProbeResult: Sendable, Equatable {
    case writable
    case denied(Int32)
    case missing
    case failed(Int32)
}

/// Wraps the two file-system questions permission detection asks, so the answer
/// can be replaced in tests and in the self test.
public struct PermissionProbe: Sendable {
    public var probe: @Sendable (URL) -> WriteProbeResult
    public var isWritable: @Sendable (URL) -> Bool

    public init(probe: @escaping @Sendable (URL) -> WriteProbeResult,
                isWritable: @escaping @Sendable (URL) -> Bool) {
        self.probe = probe
        self.isWritable = isWritable
    }

    /// Opens a file for writing and closes it again without writing a byte.
    ///
    /// Opening for writing is the operation the App Management privacy check
    /// guards, so this is what makes macOS show its own consent dialog at the
    /// moment the user asks to patch, rather than failing later with a silent
    /// "Operation not permitted".
    public static let system = PermissionProbe(
        probe: { url in
            let descriptor = open(url.path, O_WRONLY | O_CLOEXEC | O_NONBLOCK)
            guard descriptor >= 0 else {
                let code = errno
                switch code {
                case ENOENT: return .missing
                case EPERM, EACCES: return .denied(code)
                default: return .failed(code)
                }
            }
            close(descriptor)
            return .writable
        },
        isWritable: { FileManager.default.isWritableFile(atPath: $0.path) })
}

public enum Permissions {
    /// Answers "may this process modify that installation right now?".
    ///
    /// Only a real write probe can distinguish a privacy denial from ordinary
    /// POSIX permissions, because macOS returns EPERM in both cases.
    public static func assess(app: Installation?, probe: PermissionProbe = .system) -> [PermissionStatus] {
        var statuses: [PermissionStatus] = []
        if let app {
            let info = app.url.appending(path: "Contents/Info.plist")
            switch probe.probe(info) {
            case .writable:
                statuses.append(PermissionStatus(
                    kind: .appManagement, state: .granted,
                    detail: "macOS разрешает изменять \(app.name). Отдельное подтверждение не появится.",
                    remedy: nil))
            case .denied(let code):
                statuses.append(PermissionStatus(
                    kind: .appManagement, state: .denied,
                    detail: "macOS запретила запись в \(app.url.path) (errno \(code)).",
                    remedy: remedy(for: .appManagement)))
            case .missing:
                statuses.append(PermissionStatus(
                    kind: .appManagement, state: .unknown,
                    detail: "В пакете нет Contents/Info.plist — проверить разрешение нельзя.",
                    remedy: "Выберите целый пакет Antigravity или переустановите его."))
            case .failed(let code):
                statuses.append(PermissionStatus(
                    kind: .appManagement, state: .unknown,
                    detail: "Проверка записи завершилась ошибкой errno \(code).",
                    remedy: nil))
            }

            if let folder = protectedFolder(of: app.url), folder != "Applications" {
                statuses.append(PermissionStatus(
                    kind: .filesAndFolders, state: .unknown,
                    detail: "Antigravity лежит в папке «\(folder)». macOS может отдельно запросить доступ к ней.",
                    remedy: "Разрешите доступ к папке «\(folder)» в разделе «Файлы и папки» — или перенесите Antigravity в /Программы."))
            }
        }
        statuses.append(PermissionStatus(
            kind: .fullDiskAccess, state: .notRequired,
            detail: "Не требуется: приложение не читает защищённые папки (Почта, Сообщения, Safari, TCC.db).",
            remedy: nil))
        return statuses
    }

    public static func remedy(for kind: PermissionKind) -> String {
        switch kind {
        case .appManagement:
            "Откройте Системные настройки → Конфиденциальность и безопасность → Управление приложениями и включите Gravity Unlocker."
        case .filesAndFolders:
            "Откройте Системные настройки → Конфиденциальность и безопасность → Файлы и папки и разрешите доступ к нужной папке."
        case .fullDiskAccess:
            "Полный доступ к диску этому приложению не нужен."
        }
    }

    /// The privacy-relevant folder a path lives in, or nil.
    public static func protectedFolder(of url: URL) -> String? {
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        for (prefix, name) in [("\(home)/Desktop/", "Рабочий стол"),
                               ("\(home)/Documents/", "Документы"),
                               ("\(home)/Downloads/", "Загрузки"),
                               ("\(home)/Library/Mobile Documents/", "iCloud Drive")] {
            if path.hasPrefix(prefix) { return name }
        }
        if path.hasPrefix("\(home)/Applications/") { return "Applications" }
        return nil
    }
}

/// What a person can do about a failed check.
public enum PreflightAction: String, Codable, Sendable {
    case openAppManagement
    case openFilesAndFolders
    case openFullDiskAccess
    case chooseApplication
    case freeSpace
    case quitClient
    case reinstall
    case retry
}

public struct PreflightCheck: Codable, Sendable, Identifiable {
    public enum Status: String, Codable, Sendable {
        case passed
        case warning
        case failure
    }

    public let id: String
    public let title: String
    public let status: Status
    public let detail: String
    public let remedy: String?
    public let action: PreflightAction?

    public var isBlocking: Bool { status == .failure }

    public init(id: String, title: String, status: Status, detail: String,
                remedy: String? = nil, action: PreflightAction? = nil) {
        self.id = id
        self.title = title
        self.status = status
        self.detail = detail
        self.remedy = remedy
        self.action = action
    }
}

public struct PreflightReport: Codable, Sendable {
    public let generatedAt: Date
    /// True when the write probe ran, which is what makes macOS show its
    /// App Management consent dialog. The passive report skips it so that simply
    /// opening the window never triggers a system prompt.
    public let deep: Bool
    public let checks: [PreflightCheck]
    public let permissions: [PermissionStatus]

    public var blocking: [PreflightCheck] { checks.filter(\.isBlocking) }
    public var warnings: [PreflightCheck] { checks.filter { $0.status == .warning } }
    public var passed: [PreflightCheck] { checks.filter { $0.status == .passed } }
    public var isReady: Bool { blocking.isEmpty }
    public var deniedPermission: PermissionStatus? {
        permissions.first { $0.isDenied }
    }

    public var summary: String {
        if let denied = deniedPermission {
            return "Нужно разрешение: \(denied.kind.title)."
        }
        if !blocking.isEmpty {
            return "Проверка не пройдена: \(blocking.count) \((blocking.count == 1) ? "проблема" : "проблемы")."
        }
        if !warnings.isEmpty {
            return "Можно применять, но есть предупреждения: \(warnings.count)."
        }
        return "Всё готово к применению."
    }
}

/// Everything that must be true before a bundle is allowed to change.
///
/// The same report drives the window, the CLI (`gravity preflight`), the CLI's
/// own apply path and the problem report, so a user never sees one explanation
/// in the app and a different one in the terminal.
public enum Preflight {
    public static func run(app: Installation?, catalog: ProfileCatalog, store: BackupManager,
                           deep: Bool = false, probe: PermissionProbe = .system,
                           fileManager: FileManager = .default) -> PreflightReport {
        var checks: [PreflightCheck] = []

        for issue in EnvironmentCheck.run(app: app, catalog: catalog, store: store, fileManager: fileManager) {
            checks.append(convert(issue, app: app))
        }

        if let app {
            checks.append(profileCheck(app: app, catalog: catalog))
            checks.append(signatureCheck(app: app))
            let running = ProcessManager.processes(for: app)
            if running.isEmpty {
                checks.append(PreflightCheck(
                    id: "processes", title: "Antigravity закрыт", status: .passed,
                    detail: "Ни один процесс выбранного приложения не запущен."))
            } else {
                checks.append(PreflightCheck(
                    id: "processes", title: "Antigravity запущен", status: .warning,
                    detail: "Запущено процессов: \(running.count). Перед изменением приложение будет закрыто.",
                    remedy: "Сохраните работу в Antigravity.", action: .quitClient))
            }
        }

        let ancestor = nearestExistingAncestor(store.root, fileManager: fileManager)
        if !fileManager.isWritableFile(atPath: ancestor.path) {
            checks.append(PreflightCheck(
                id: "backups", title: "Папка резервных копий недоступна", status: .failure,
                detail: "Нет прав на запись в \(ancestor.path).",
                remedy: "Выберите другую папку для копий в настройках.", action: .retry))
        } else {
            checks.append(PreflightCheck(
                id: "backups", title: "Папка резервных копий доступна", status: .passed,
                detail: "Копия оригинала будет сохранена в \(store.root.path)."))
        }

        let permissions = deep ? Permissions.assess(app: app, probe: probe) : []
        if let denied = permissions.first(where: { $0.isDenied }) {
            checks.append(PreflightCheck(
                id: "permission", title: "Нужно разрешение macOS", status: .failure,
                detail: denied.detail, remedy: denied.remedy, action: action(for: denied.kind)))
        }

        return PreflightReport(generatedAt: .now, deep: deep, checks: checks, permissions: permissions)
    }

    public static func action(for kind: PermissionKind) -> PreflightAction {
        switch kind {
        case .appManagement: .openAppManagement
        case .filesAndFolders: .openFilesAndFolders
        case .fullDiskAccess: .openFullDiskAccess
        }
    }

    private static func convert(_ issue: EnvironmentIssue, app: Installation?) -> PreflightCheck {
        let action: PreflightAction
        switch issue.kind {
        case .permissions: action = .openAppManagement
        case .disk: action = .freeSpace
        case .client: action = .chooseApplication
        case .resources, .tools, .operatingSystem: action = .reinstall
        case .catalogue: action = .retry
        }
        // One unreadable file in a profiles folder must not stop a valid profile
        // from being applied; it is surfaced, but as a warning.
        return PreflightCheck(id: "environment.\(issue.kind.rawValue)", title: title(for: issue.kind),
                              status: issue.kind == .catalogue ? .warning : .failure,
                              detail: issue.message, remedy: issue.advice, action: action)
    }

    private static func title(for kind: EnvironmentIssue.Kind) -> String {
        switch kind {
        case .operatingSystem: "Версия macOS"
        case .resources: "Комплект поставки"
        case .catalogue: "Каталог патчей"
        case .permissions: "Права на изменение"
        case .disk: "Свободное место"
        case .client: "Antigravity не найден"
        case .tools: "Системные утилиты"
        }
    }

    static func profileCheck(app: Installation, catalog: ProfileCatalog) -> PreflightCheck {
        let assessment = ProfileResolver.assess(app, catalog: catalog)
        switch assessment.state {
        case .available:
            return PreflightCheck(
                id: "profile", title: "Профиль совместимости", status: .passed,
                detail: "Профиль \(assessment.profile?.id ?? "—") подходит к \(app.version) (\(app.build)).")
        case .applied:
            return PreflightCheck(
                id: "profile", title: "Профиль совместимости", status: .passed,
                detail: "Профиль уже применён; повторное применение ничего не запишет.")
        case .partial:
            return PreflightCheck(
                id: "profile", title: "Профиль совместимости", status: .failure,
                detail: "Часть файлов изменена, часть нет — состояние неоднозначное.",
                remedy: "Сначала верните оригинал на вкладке «Копии», затем повторите.",
                action: .retry)
        case .integrityMismatch:
            // Two very different situations look identical from the hashes: the
            // client was modified by something else, or the client is Google's
            // but this profile was built from a different binary of the same
            // version. Only the signature tells them apart.
            if SignatureManager.verify(app.url).state == .originalGoogle {
                return PreflightCheck(
                    id: "profile", title: "Профиль совместимости", status: .failure,
                    detail: "Клиент оригинальный, но профиль описывает другую сборку этой версии.",
                    remedy: "Нажмите «Пересобрать патч под мой клиент»: профиль будет построен по вашим файлам.",
                    action: .retry)
            }
            return PreflightCheck(
                id: "profile", title: "Профиль совместимости", status: .failure,
                detail: "Файлы не совпадают ни с оригиналом, ни с профилем: клиент изменён другой программой.",
                remedy: "Верните оригинал из проверенной копии или переустановите Antigravity.",
                action: .retry)
        case .noProfile:
            return PreflightCheck(
                id: "profile", title: "Профиль совместимости", status: .failure,
                detail: "Для \(app.version) (\(app.build)) нет профиля.",
                remedy: "Нажмите «Подготовить патч для этой версии», чтобы построить профиль по файлам Google.",
                action: .retry)
        }
    }

    static func signatureCheck(app: Installation) -> PreflightCheck {
        let signature = SignatureManager.verify(app.url)
        switch signature.state {
        case .originalGoogle:
            return PreflightCheck(
                id: "signature", title: "Подпись клиента", status: .passed,
                detail: "Пакет подписан Google, целостность в порядке.")
        case .localAdHoc:
            return PreflightCheck(
                id: "signature", title: "Подпись клиента", status: .warning,
                detail: "Пакет уже изменён локально: подпись не Google, но структура читается.",
                remedy: "Перед применением будет снята проверенная копия, если оригинал доступен.",
                action: .retry)
        default:
            return PreflightCheck(
                id: "signature", title: "Подпись клиента", status: .failure,
                detail: "Подпись недействительна: \(signature.detail).",
                remedy: "Переустановите Antigravity с сайта Google и повторите.",
                action: .reinstall)
        }
    }

    static func nearestExistingAncestor(_ url: URL, fileManager: FileManager = .default) -> URL {
        var candidate = url
        while !fileManager.fileExists(atPath: candidate.path), candidate.path != "/" {
            candidate = candidate.deletingLastPathComponent()
        }
        return candidate
    }
}

public extension UserFacingError {
    /// Permission failures differ by location: /Applications is App Management,
    /// a protected home folder is Files and Folders. Naming the wrong pane sends
    /// the user looking for a switch that is not there.
    static func describe(_ error: Error, path: URL?) -> String {
        guard isPermissionFailure(error), let path else { return describe(error) }
        if let folder = Permissions.protectedFolder(of: path), folder != "Applications" {
            return "macOS не разрешила доступ к папке «\(folder)». Откройте Системные настройки → Конфиденциальность и безопасность → Файлы и папки и разрешите Gravity Unlocker доступ к ней — или перенесите Antigravity в /Программы."
        }
        return describe(error)
    }
}
