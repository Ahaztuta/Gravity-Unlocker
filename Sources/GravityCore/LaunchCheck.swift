import Foundation

public struct LaunchCheckItem: Codable, Sendable, Identifiable {
    public enum Status: String, Codable, Sendable {
        case passed
        case warning
        case failed
    }

    public let id: String
    public let title: String
    public let status: Status
    public let detail: String
}

public struct LaunchCheckReport: Codable, Sendable {
    public let generatedAt: Date
    public let version: String
    public let build: String
    public let bundlePath: String
    public let architecture: String
    public let passed: Bool
    public let checks: [LaunchCheckItem]

    public var failures: [LaunchCheckItem] { checks.filter { $0.status == .failed } }
}

/// Proves the installed bundle can start and find everything it needs, without
/// opening a window. It exists because the worst failure this project has had was
/// not a logic bug: it was a bundle that launched from a disk image on one Mac
/// and crashed on another because a resource directory was not where the code
/// expected it. `GravityUnlocker --self-check` runs these checks and exits; the
/// QA script and CI run the same thing on every build.
public enum LaunchCheck {
    public static func run(bundle: Bundle = .main, catalog: ProfileCatalog? = nil) -> LaunchCheckReport {
        var checks: [LaunchCheckItem] = []
        let info = bundle.infoDictionary ?? [:]
        let bundleURL = bundle.bundleURL
        let version = info["CFBundleShortVersionString"] as? String ?? "—"
        let build = info["CFBundleVersion"] as? String ?? "—"

        func add(_ id: String, _ title: String, _ status: LaunchCheckItem.Status, _ detail: String) {
            checks.append(LaunchCheckItem(id: id, title: title, status: status, detail: detail))
        }

        if bundleURL.pathExtension == "app", !info.isEmpty {
            add("bundle", "Пакет приложения", .passed, "Info.plist прочитан: \(bundleURL.path)")
        } else {
            add("bundle", "Пакет приложения", .failed,
                "Запуск не из .app или Info.plist недоступен: \(bundleURL.path)")
        }

        let identifier = info["CFBundleIdentifier"] as? String ?? "—"
        add("identifier", "Идентификатор", identifier == "local.gravityunlocker" ? .passed : .warning,
            "CFBundleIdentifier = \(identifier)")

        add("version", "Версия", version == "—" ? .warning : .passed, "\(version) (\(build))")

        if let executable = bundle.executableURL {
            let exists = FileManager.default.isExecutableFile(atPath: executable.path)
            add("executable", "Исполняемый файл", exists ? .passed : .failed, executable.path)
        } else {
            add("executable", "Исполняемый файл", .failed, "CFBundleExecutable не найден в пакете.")
        }

        // The resource directory is the one that broke a real launch. It is
        // checked by looking for the files, not by trusting a build step.
        let profilesURL = (bundle.resourceURL ?? bundleURL.appending(path: "Contents/Resources"))
            .appending(path: "Profiles", directoryHint: .isDirectory)
        let profileFiles = (try? FileManager.default.contentsOfDirectory(at: profilesURL,
                                                                        includingPropertiesForKeys: nil)) ?? []
        let json = profileFiles.filter { $0.pathExtension.lowercased() == "json" }
        add("resources", "Каталог профилей в пакете",
            json.isEmpty ? .failed : .passed,
            json.isEmpty ? "В \(profilesURL.path) нет JSON-профилей." : "Файлов профилей: \(json.count)")

        let loaded = catalog ?? ProfileCatalog.load()
        if loaded.profiles.isEmpty {
            add("catalogue", "Загрузка каталога", .failed,
                "Ни один профиль не загрузился. Поиск: \(loaded.searchedDirectories.map(\.path).joined(separator: ", "))")
        } else {
            add("catalogue", "Загрузка каталога", .passed,
                "Загружено профилей: \(loaded.profiles.count); отклонено: \(loaded.rejected.count)")
        }

        let signature = SignatureManager.verify(bundleURL)
        switch signature.state {
        case .originalGoogle:
            add("signature", "Подпись", .passed, "Подписано Google, целостность в порядке.")
        case .localAdHoc:
            add("signature", "Подпись", .warning,
                "Локальная (ad hoc) подпись — ожидаемо для тестовой сборки без Developer ID.")
        default:
            add("signature", "Подпись", .failed, "\(signature.state.rawValue): \(signature.detail)")
        }

        let support = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/GravityUnlocker", directoryHint: .isDirectory)
        let probe = support.appending(path: ".gravity-write-probe-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try Data("ok".utf8).write(to: probe)
            try FileManager.default.removeItem(at: probe)
            add("support", "Папка поддержки", .passed, "Запись разрешена: \(support.path)")
        } catch {
            add("support", "Папка поддержки", .failed, UserFacingError.describe(error))
        }

        let os = ProcessInfo.processInfo.operatingSystemVersion
        add("os", "Версия macOS", os.majorVersion >= 14 ? .passed : .failed,
            ProcessInfo.processInfo.operatingSystemVersionString)

        return LaunchCheckReport(
            generatedAt: .now, version: version, build: build, bundlePath: bundleURL.path,
            architecture: architectureName(), passed: checks.allSatisfy { $0.status != .failed },
            checks: checks)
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
