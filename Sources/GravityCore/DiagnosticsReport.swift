import Foundation

/// A condition on this Mac that would make patching fail, discovered before the
/// user tries and explained in plain language.
public struct EnvironmentIssue: Codable, Sendable, Identifiable, Hashable {
    public enum Kind: String, Codable, Sendable {
        case operatingSystem
        case resources
        case catalogue
        case permissions
        case disk
        case client
        case tools
    }

    public let kind: Kind
    public let message: String
    public let advice: String
    public var id: String { "\(kind.rawValue)|\(message)" }

    public init(kind: Kind, message: String, advice: String) {
        self.kind = kind
        self.message = message
        self.advice = advice
    }
}

/// Turns a technical failure into something a person can act on.
public enum UserFacingError {
    public static func describe(_ error: Error) -> String {
        if let compatibility = error as? CompatibilityError {
            return compatibility.localizedDescription
        }
        if let derivation = error as? DerivationError {
            return derivation.localizedDescription
        }
        let text = error.localizedDescription
        let lower = text.lowercased()

        if lower.contains("operation not permitted") || lower.contains("eperm") {
            return "macOS не разрешила изменить приложение. Откройте Системные настройки → Конфиденциальность и безопасность → Управление приложениями и включите Gravity Unlocker, затем повторите."
        }
        if lower.contains("no space left") || lower.contains("enospc") {
            return "Недостаточно свободного места. Освободите около 1,5 ГБ и повторите."
        }
        if lower.contains("another operation") {
            return "С этим Antigravity уже работает другая операция. Дождитесь её завершения."
        }
        if lower.contains("started again while") {
            return "Antigravity запустился заново во время подготовки копии. Закройте его и повторите восстановление."
        }
        if lower.contains("still running") {
            return "Antigravity не закрылся. Сохраните работу, закройте его вручную и повторите."
        }
        if lower.contains("declined the quit") {
            return "Antigravity отказался закрываться. Закройте его вручную (Cmd+Q) и повторите."
        }
        if lower.contains("codesign") {
            return "Не удалось подписать изменённый файл локально. \(text)"
        }
        if lower.contains("ditto") {
            return "Не удалось скопировать пакет. Проверьте свободное место и права на папку «Программы»."
        }
        if lower.contains("no compatible profile") || lower.contains("not supported") {
            return "Для этой версии Antigravity нет подходящего патча. Нажмите «Подготовить патч для этой версии»."
        }
        if lower.contains("does not match the profile") {
            return "Файлы Antigravity не совпадают с патчем. Скорее всего, клиент обновился или уже был изменён. Верните оригинал и повторите."
        }
        return text
    }
}

/// True when the failure is macOS refusing the change rather than a problem with
/// the files: the user must grant the application permission.
public extension UserFacingError {
    static func isPermissionFailure(_ error: Error) -> Bool {
        if let posix = error as? POSIXError, posix.code == .EPERM || posix.code == .EACCES {
            return true
        }
        let text = error.localizedDescription.lowercased()
        return text.contains("operation not permitted") || text.contains("eperm") ||
            text.contains("permission denied") || text.contains("not authorized")
    }
}

/// Checks that decide whether an operation can even be attempted.
public enum EnvironmentCheck {
    public static func run(app: Installation?, catalog: ProfileCatalog, store: BackupManager,
                           fileManager: FileManager = .default) -> [EnvironmentIssue] {
        var issues: [EnvironmentIssue] = []

        // What matters is the catalogue this process actually loaded, not one
        // hard-coded location: the standalone CLI ships `Profiles/` next to the
        // executable and has no SwiftPM resource bundle at all.
        if catalog.profiles.isEmpty && catalog.rejected.isEmpty {
            issues.append(EnvironmentIssue(
                kind: .resources,
                message: "Ни один профиль совместимости не загружен.",
                advice: "Переустановите приложение из свежего архива или укажите папку с профилями в настройках."))
        }

        let rejected = catalog.rejected.count
        if rejected > 0 {
            issues.append(EnvironmentIssue(
                kind: .catalogue,
                message: "Файлов патчей с ошибками: \(rejected).",
                advice: "Откройте вкладку «Диагностика», чтобы увидеть причину по каждому файлу."))
        }

        let tools = ["/usr/bin/codesign", "/usr/bin/ditto", "/usr/bin/xattr", "/usr/sbin/spctl"]
        let missing = tools.filter { !fileManager.isExecutableFile(atPath: $0) }
        if !missing.isEmpty {
            issues.append(EnvironmentIssue(
                kind: .tools,
                message: "Системные утилиты недоступны: " + missing.joined(separator: ", "),
                advice: "Это необычное состояние системы. Перезагрузите Mac; если не помогает — обратитесь в поддержку Apple."))
        }

        if let app {
            let parent = app.url.deletingLastPathComponent()
            if !fileManager.isWritableFile(atPath: parent.path) {
                issues.append(EnvironmentIssue(
                    kind: .permissions,
                    message: "Нет прав на запись в папку \(parent.lastPathComponent).",
                    advice: "Перенесите Antigravity в /Applications либо разрешите Gravity Unlocker управление приложениями в Системных настройках → Конфиденциальность и безопасность → Управление приложениями."))
            }
        } else {
            issues.append(EnvironmentIssue(
                kind: .client,
                message: "Antigravity не найден.",
                advice: "Установите Antigravity с сайта Google или укажите путь к приложению кнопкой «Выбрать Antigravity…»."))
        }

        let free = freeSpace(at: app?.url.deletingLastPathComponent() ?? URL(fileURLWithPath: "/Applications"),
                             fileManager: fileManager)
        if let free, free < 1_500_000_000 {
            issues.append(EnvironmentIssue(
                kind: .disk,
                message: "Свободно \(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)).",
                advice: "Для копии и подготовки пакета нужно около 1,5 ГБ. Освободите место и повторите."))
        }

        let version = ProcessInfo.processInfo.operatingSystemVersion
        if version.majorVersion < 14 {
            issues.append(EnvironmentIssue(
                kind: .operatingSystem,
                message: "macOS \(version.majorVersion) не поддерживается.",
                advice: "Нужна macOS 14 или новее."))
        }

        return issues
    }

    private static func freeSpace(at url: URL, fileManager: FileManager) -> Int64? {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }
}

/// Everything needed to understand a failure on someone else's Mac, in one file.
public struct ProblemReport: Codable, Sendable {
    public let generatedAt: Date
    public let appVersion: String
    public let appBuild: String
    public let macosVersion: String
    public let architecture: String
    public let installation: Installation?
    public let signatureState: String?
    public let gatekeeper: Bool?
    public let profileState: String
    public let profileID: String?
    public let patchStatus: String
    public let targets: [TargetInspection]
    public let environment: [EnvironmentIssue]
    public let catalogueIssues: [ProfileIssue]
    public let rejectedProfiles: [RejectedProfile]
    public let audit: [AuditRecord]

    public static func make(app: Installation?, appVersion: String, appBuild: String,
                            signature: SignatureStatus?, gatekeeper: Bool?,
                            assessment: ProfileAssessment, patchStatus: String,
                            environment: [EnvironmentIssue], catalog: ProfileCatalog,
                            audit: [AuditRecord]) -> ProblemReport {
        ProblemReport(generatedAt: .now, appVersion: appVersion, appBuild: appBuild,
                      macosVersion: ProcessInfo.processInfo.operatingSystemVersionString,
                      architecture: architectureName(),
                      installation: app, signatureState: signature?.state.rawValue,
                      gatekeeper: gatekeeper, profileState: assessment.state.rawValue,
                      profileID: assessment.profile?.id, patchStatus: patchStatus,
                      targets: assessment.targets, environment: environment,
                      catalogueIssues: catalog.issues, rejectedProfiles: catalog.rejected,
                      audit: Array(audit.suffix(200)))
    }

    public static func json(_ report: ProblemReport) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(report)
    }

    private static func architectureName() -> String {
        #if arch(arm64)
        "arm64"
        #elseif arch(x86_64)
        "x86_64"
        #else
        "unknown"
        #endif
    }
}
