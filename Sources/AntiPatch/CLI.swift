import Foundation
import GravityCore

/// `antipatch` — the terminal patcher for Antigravity CLI (`agy`).
///
/// The CLI is a single signed file outside any bundle, so the job is narrower
/// than for the desktop app: check the build, build a profile from the bytes on
/// this Mac, keep a verified copy of the original, patch in place atomically,
/// re-sign locally, prove the result starts, and be able to put the original
/// back. Every state it reports is read from the file, never assumed.
enum Exit: Int32 {
    case ok = 0
    case failure = 1
    case usage = 2
    case notFound = 3
    case unsupported = 4
    case integrity = 5
    case signature = 6
    case operationFailed = 8
    case busy = 9
    case permissionRequired = 11
}

struct Failure: Error {
    let code: Exit
    let message: String
}

@main
struct AntiPatch {
    static func main() async {
        do {
            let code = try await run(Array(CommandLine.arguments.dropFirst()))
            Foundation.exit(code.rawValue)
        } catch let failure as Failure {
            if !failure.message.isEmpty {
                FileHandle.standardError.write(Data("antipatch: \(failure.message)\n".utf8))
            }
            Foundation.exit(failure.code.rawValue)
        } catch {
            FileHandle.standardError.write(Data("antipatch: \(error.localizedDescription)\n".utf8))
            Foundation.exit(Exit.failure.rawValue)
        }
    }

    // MARK: - Arguments

    struct Arguments {
        var command = "summary"
        var values: [String: String] = [:]
        var flags: Set<String> = []
        var positionals: [String] = []
    }

    private static let valueOptions: [String: Set<String>] = [
        "summary": [],
        "status": ["--path"],
        "patch": ["--path", "--literal", "--replacement"],
        "derive": ["--path", "--literal", "--replacement"],
        "restore": ["--path"],
        "verify": ["--path"],
        "doctor": ["--path"],
        "backups": ["--path"],
        "version": []
    ]

    private static let booleanOptions: Set<String> = [
        "--json", "--yes", "--dry-run", "--no-sign", "--no-smoke", "--help", "--force"
    ]

    private static var usage: String {
        """
        antipatch \(Version.current) — патчер Antigravity CLI (agy)

        ИСПОЛЬЗОВАНИЕ
          antipatch                       что с установкой и что делать дальше
          antipatch status  [--path FILE] [--json]
          antipatch derive  [--path FILE] [--literal S --replacement S]
          antipatch patch   [--path FILE] [--dry-run] [--yes] [--json]
          antipatch verify  [--path FILE] [--json]
          antipatch restore [ID] [--path FILE] [--yes]
          antipatch backups [--path FILE] [--json]
          antipatch doctor  [--path FILE] [--json]
          antipatch version

        ПО УМОЛЧАНИЮ
          --path   ~/.local/bin/agy
          патч     ineligible → inexigible (равнодлинная замена)

        КОДЫ ВЫХОДА
          0 готово   1 сбой   2 использование   3 не найдено
          4 патч не подходит   5 файл изменён другой программой
          6 подпись   8 операция не удалась   11 нет прав на запись
        """
    }

    private static func parse(_ arguments: [String]) throws -> Arguments {
        guard let first = arguments.first else { return Arguments() }
        if first == "--help" || first == "help" || first == "-h" {
            print(usage)
            throw Failure(code: .ok, message: "")
        }
        guard valueOptions[first] != nil else {
            throw Failure(code: .usage, message: "Неизвестная команда «\(first)».\n\n\(usage)")
        }
        var parsed = Arguments(command: first)
        var rest = ArraySlice(arguments.dropFirst())
        while let argument = rest.popFirst() {
            if argument.hasPrefix("--") {
                if booleanOptions.contains(argument) {
                    parsed.flags.insert(argument)
                } else if valueOptions[first]?.contains(argument) == true {
                    guard let value = rest.popFirst(), !value.hasPrefix("--") else {
                        throw Failure(code: .usage, message: "Для \(argument) нужно значение.")
                    }
                    parsed.values[argument] = value
                } else {
                    throw Failure(code: .usage, message: "Неизвестный параметр \(argument) для \(first).")
                }
            } else {
                parsed.positionals.append(argument)
            }
        }
        return parsed
    }

    // MARK: - Dispatch

    private static func run(_ arguments: [String]) async throws -> Exit {
        let parsed = try parse(arguments)
        switch parsed.command {
        case "summary": return try await runAll(apply: true, parsed: parsed)
        case "version":
            print("antipatch \(Version.current)")
            return .ok
        case "status": return try status(parsed)
        case "derive": return try derive(parsed)
        case "patch": return try patch(parsed)
        case "verify": return try verify(parsed)
        case "restore": return try restore(parsed)
        case "backups": return try backups(parsed)
        case "doctor": return try doctor(parsed)
        default: throw Failure(code: .usage, message: usage)
        }
    }

    // MARK: - Helpers

    private static func target(_ parsed: Arguments) throws -> CLITarget {
        if let path = parsed.values["--path"] {
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw Failure(code: .notFound, message: "По пути \(url.path) ничего нет.")
            }
            do { return try Discovery.inspect(url) } catch {
                throw Failure(code: .notFound, message: error.localizedDescription)
            }
        }
        let found = Discovery.find()
        guard let first = found.first else {
            throw Failure(code: .notFound,
                          message: "Antigravity CLI (agy) не найден. Обычно он лежит в ~/.local/bin/agy — укажите путь через --path.")
        }
        // The user's own install comes first in `candidates()`; the copy inside
        // Gemini.app is a bundled helper and only used when nothing else exists.
        if found.count > 1 {
            let others = found.dropFirst().map { "  \($0.url.path) — \($0.version)" }.joined(separator: "\n")
            FileHandle.standardError.write(Data("antipatch: использую \(first.url.path); ещё найдено:\n\(others)\n".utf8))
        }
        return first
    }

    private static func printJSON<T: Encodable>(_ value: T) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        print(String(decoding: try encoder.encode(value), as: UTF8.self))
    }

    private static func confirm(_ question: String) -> Bool {
        guard isatty(STDIN_FILENO) == 1 else { return false }
        print(question + " [y/N] ", terminator: "")
        guard let answer = readLine()?.trimmingCharacters(in: .whitespaces).lowercased() else { return false }
        return ["y", "yes", "д", "да"].contains(answer)
    }

    private static func stateName(_ state: State) -> String {
        switch state {
        case .original: "оригинал"
        case .patched: "пропатчен"
        case .foreign: "изменён другой программой"
        case .unknown: "неизвестно"
        }
    }

    // MARK: - Commands

    /// The whole point of the tool: one command, no flags, everything patched.
    private static func runAll(apply: Bool, parsed: Arguments) async throws -> Exit {
        print("antipatch \(Version.current)")
        var catalog = ProfileCatalog.load()
        let apps = AppEngine.find()
        var cliTarget: CLITarget?
        if let found = Discovery.find().first { cliTarget = found }

        guard !apps.isEmpty || cliTarget != nil else {
            print("Ни Antigravity, ни Antigravity CLI не найдены.")
            return .notFound
        }

        var plan: [(name: String, detail: String, action: () async throws -> String)] = []

        for app in apps {
            guard let found = try? AppEngine.inspect(app, catalog: catalog) else { continue }
            let state = AppEngine.describe(found.status.state)
            print("  \(app.name) \(app.version) — \(state)")
            if AppEngine.needsPatch(found.status.state) {
                plan.append((app.name, "\(app.version)", {
                    try AppEngine.ensureProfile(found, catalog: &catalog, literal: "ineligible",
                                                replacement: "inexigible")
                    let report = try await AppEngine.apply(found, catalog: catalog,
                                                           relaunch: !parsed.flags.contains("--no-relaunch"))
                    return report.message
                }))
            }
        }

        if let cli = cliTarget {
            let inspection = Engine.inspect(cli)
            print("  Antigravity CLI \(cli.version) — \(stateName(inspection.state))")
            if inspection.state == .original {
                plan.append(("Antigravity CLI", cli.version, {
                    let profile: CLIProfile
                    if let known = inspection.profile {
                        profile = known
                    } else {
                        profile = try Engine.derive(cli, from: "ineligible", to: "inexigible")
                        _ = try Engine.save(profile)
                    }
                    let result = try Engine.apply(cli, profile: profile, confirmed: true,
                                                  sign: true, smokeTest: true)
                    return result.message
                }))
            }
        }

        print("")
        guard !plan.isEmpty else {
            print("Всё уже пропатчено. Вернуть оригинал: antipatch restore")
            return .ok
        }
        guard apply else { return .ok }

        let names = plan.map(\.name).joined(separator: " и ")
        if !parsed.flags.contains("--yes") {
            guard confirm("Пропатчить \(names)? Оригиналы сохранятся в копии.") else {
                throw Failure(code: .usage, message: "Без подтверждения не меняю. Добавьте --yes.")
            }
        }

        var failures = 0
        for step in plan {
            do {
                let message = try await step.action()
                print("  ✓ \(step.name): \(message)")
            } catch {
                failures += 1
                print("  ✗ \(step.name): \(error.localizedDescription)")
            }
        }
        return failures == 0 ? .ok : .operationFailed
    }

    private static func summary(_ parsed: Arguments) -> Exit {
        print("antipatch \(Version.current) — Antigravity CLI")
        let found = Discovery.find()
        guard !found.isEmpty else {
            print("Установка не найдена. Обычно: ~/.local/bin/agy")
            return .notFound
        }
        let profiles = Engine.profiles()
        for target in found {
            let inspection = Engine.inspect(target, profiles: profiles)
            print("  \(target.url.path)")
            print("    версия \(target.version), \(target.architecture) — \(stateName(inspection.state))")
        }
        let inspection = Engine.inspect(found[0], profiles: profiles)
        print("")
        switch inspection.state {
        case .patched:
            print("Уже пропатчен. Вернуть оригинал: antipatch restore")
        case .original:
            if inspection.profile != nil {
                print("Готово к патчу: antipatch patch")
            } else {
                print("Профиля для этой сборки нет. Собрать и применить: antipatch patch")
            }
        case .foreign, .unknown:
            print("Файл не похож на оригинал. Проверьте: antipatch verify")
        }
        return .ok
    }

    private static func status(_ parsed: Arguments) throws -> Exit {
        if parsed.values["--path"] == nil {
            print("antipatch \(Version.current)")
            let catalog = ProfileCatalog.load()
            for app in AppEngine.find() {
                if let found = try? AppEngine.inspect(app, catalog: catalog) {
                    print("  \(app.name) \(app.version) — \(AppEngine.describe(found.status.state))")
                }
            }
            if let cli = Discovery.find().first {
                let inspection = Engine.inspect(cli)
                print("  Antigravity CLI \(cli.version) — \(stateName(inspection.state))")
            }
            return .ok
        }
        let target = try self.target(parsed)
        let inspection = Engine.inspect(target)
        if parsed.flags.contains("--json") {
            struct StatusPayload: Encodable {
                let path: String
                let version: String
                let architecture: String
                let sha256: String
                let size: Int64
                let state: String
                let profile: String?
                let literalCount: Int
                let markerCount: Int
            }
            try printJSON(StatusPayload(path: target.url.path, version: target.version,
                                        architecture: target.architecture, sha256: target.sha256,
                                        size: target.size, state: inspection.state.rawValue,
                                        profile: inspection.profile?.id,
                                        literalCount: inspection.literalCount,
                                        markerCount: inspection.markerCount))
            return .ok
        }
        print("Файл:        \(target.url.path)")
        print("Версия:      \(target.version)")
        print("Архитектура: \(target.architecture)")
        print("Размер:      \(ByteCountFormatter.string(fromByteCount: target.size, countStyle: .file))")
        print("SHA-256:     \(target.sha256)")
        print("Состояние:   \(stateName(inspection.state))")
        print("Профиль:     \(inspection.profile?.id ?? "нет")")
        print("Маркеры:     \(inspection.markerCount) пропатчено, \(inspection.literalCount) оригинальных")
        if let profile = inspection.profile, profile.clientVersion != target.version {
            print("Внимание: профиль собран для \(profile.clientVersion), а установлен \(target.version).")
        }
        return .ok
    }

    private static func derive(_ parsed: Arguments) throws -> Exit {
        let value = try target(parsed)
        let literal = parsed.values["--literal"] ?? "ineligible"
        let replacement = parsed.values["--replacement"] ?? "inexigible"
        do {
            let profile = try Engine.derive(value, from: literal, to: replacement)
            let url = try Engine.save(profile)
            if parsed.flags.contains("--json") { try printJSON(profile) } else {
                print("Профиль \(profile.id) сохранён: \(url.path)")
                print("  замена: \(literal) → \(replacement), вхождений: \(profile.rewrites[0].occurrences)")
                print("  SHA-256 после патча: \(profile.patchedSHA256)")
            }
            return .ok
        } catch {
            FileHandle.standardError.write(Data("antipatch: \(error.localizedDescription)\n".utf8))
            return .unsupported
        }
    }

    private static func patch(_ parsed: Arguments) throws -> Exit {
        let target = try self.target(parsed)
        var profiles = Engine.profiles()
        var inspection = Engine.inspect(target, profiles: profiles)

        if inspection.state == .patched {
            print("Патч уже применён — писать нечего.")
            return .ok
        }
        if inspection.state == .foreign || inspection.state == .unknown {
            throw Failure(code: .integrity,
                          message: "Файл не совпадает ни с оригиналом, ни с патчем. Сначала: antipatch restore")
        }

        let profile: CLIProfile
        if let known = inspection.profile {
            profile = known
        } else {
            let literal = parsed.values["--literal"] ?? "ineligible"
            let replacement = parsed.values["--replacement"] ?? "inexigible"
            let derived = try Engine.derive(target, from: literal, to: replacement)
            let url = try Engine.save(derived)
            print("Профиль собран по вашей сборке: \(url.path)")
            profiles = Engine.profiles()
            inspection = Engine.inspect(target, profiles: profiles)
            profile = derived
        }

        if parsed.flags.contains("--dry-run") {
            if parsed.flags.contains("--json") {
                try printJSON(profile)
            } else {
                print("План: \(profile.id)")
                print("  файл: \(target.url.path) (\(target.version), \(target.architecture))")
                for rewrite in profile.rewrites {
                    print("  замена: \(rewrite.from) → \(rewrite.to), вхождений \(rewrite.occurrences)")
                }
                print("  копия оригинала: обязательна")
                print("  подпись: локальная после патча")
                print("Это пробный прогон: ничего не изменено.")
            }
            return .ok
        }

        let directory = target.url.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: directory.path) else {
            throw Failure(code: .permissionRequired,
                          message: "Нет прав на запись в \(directory.path). Запустите от владельца файла или перенесите agy в свою папку.")
        }
        let free = (try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? 0
        if free < target.size * 3 {
            throw Failure(code: .failure,
                          message: "Мало места: нужно около \(ByteCountFormatter.string(fromByteCount: target.size * 3, countStyle: .file)).")
        }

        if !parsed.flags.contains("--yes") {
            guard confirm("Пропатчить \(target.url.lastPathComponent) \(target.version)? Оригинал будет сохранён в копию.") else {
                throw Failure(code: .usage, message: "Без подтверждения не меняю. Добавьте --yes или ответьте y.")
            }
        }

        let result = try Engine.apply(target, profile: profile, confirmed: true,
                                      sign: !parsed.flags.contains("--no-sign"),
                                      smokeTest: !parsed.flags.contains("--no-smoke"))
        if parsed.flags.contains("--json") {
            struct PatchPayload: Encodable {
                let changed: Bool
                let backup: String
                let steps: [String]
                let message: String
            }
            try printJSON(PatchPayload(changed: result.changed, backup: result.backup?.id ?? "",
                                       steps: result.steps, message: result.message))
        } else {
            for step in result.steps { print("  · \(step)") }
            print(result.message)
            if let backup = result.backup { print("Копия оригинала: \(backup.id)") }
        }
        return .ok
    }

    private static func verify(_ parsed: Arguments) throws -> Exit {
        if let identifier = parsed.positionals.first {
            let manifest = try loadBackup(identifier)
            let copy = Engine.backupDirectory.appending(path: manifest.id).appending(path: "original")
            let hash = try Hashing.sha256(copy)
            if hash == manifest.sha256 {
                print("Копия \(manifest.id) цела.")
                return .ok
            }
            throw Failure(code: .integrity, message: "Копия \(manifest.id) повреждена.")
        }
        let target = try self.target(parsed)
        let inspection = Engine.inspect(target)
        if parsed.flags.contains("--json") {
            struct VerifyPayload: Encodable {
                let state: String
                let sha256: String
                let version: String
                let markerCount: Int
            }
            try printJSON(VerifyPayload(state: inspection.state.rawValue, sha256: target.sha256,
                                        version: target.version, markerCount: inspection.markerCount))
        } else {
            print("\(target.url.path): \(stateName(inspection.state))")
            print("  SHA-256: \(target.sha256)")
        }
        switch inspection.state {
        case .foreign, .unknown: return .integrity
        default: return .ok
        }
    }

    private static func loadBackup(_ identifier: String) throws -> Engine.Backup {
        let url = Engine.backupDirectory.appending(path: identifier).appending(path: "manifest.json")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: url),
              let backup = try? decoder.decode(Engine.Backup.self, from: data) else {
            throw Failure(code: .notFound, message: "Копия \(identifier) не найдена.")
        }
        return backup
    }

    private static func restore(_ parsed: Arguments) throws -> Exit {
        if parsed.values["--path"] == nil, parsed.positionals.isEmpty {
            return try restoreEverything(parsed)
        }
        let path: String
        if let explicit = parsed.values["--path"] {
            path = URL(fileURLWithPath: (explicit as NSString).expandingTildeInPath).path
        } else {
            path = try target(parsed).url.path
        }
        let available = Engine.backups(for: path)
        guard !available.isEmpty else {
            throw Failure(code: .notFound, message: "Копий оригинала для \(path) нет.")
        }
        let backup: Engine.Backup
        if let identifier = parsed.positionals.first {
            guard let found = available.first(where: { $0.id == identifier }) else {
                throw Failure(code: .notFound, message: "Копия \(identifier) не найдена.")
            }
            backup = found
        } else {
            backup = available[0]
        }
        if !parsed.flags.contains("--yes") {
            guard confirm("Вернуть оригинал от \(backup.createdAt.formatted(date: .abbreviated, time: .shortened))?") else {
                throw Failure(code: .usage, message: "Без подтверждения не восстанавливаю. Добавьте --yes.")
            }
        }
        let url = URL(fileURLWithPath: path)
        let current = try? Hashing.sha256(url)
        if current == backup.sha256 {
            print("Файл уже совпадает с копией — ничего не изменено.")
            return .ok
        }
        try Engine.restore(backup, to: url)
        print("Оригинал восстановлен: \(path)")
        return .ok
    }

    /// Puts back every original it can find: the desktop app and the CLI.
    private static func restoreEverything(_ parsed: Arguments) throws -> Exit {
        var failures = 0
        for app in AppEngine.find() {
            guard let found = try? AppEngine.inspect(app, catalog: ProfileCatalog.load()) else { continue }
            guard found.status.state != .original else { continue }
            if !parsed.flags.contains("--yes") {
                guard confirm("Вернуть оригинал \(app.name) \(app.version)?") else {
                    throw Failure(code: .usage, message: "Без подтверждения не восстанавливаю. Добавьте --yes.")
                }
            }
            do {
                let changed = try AppEngine.restoreLatest(app)
                print("  ✓ \(app.name): " + (changed ? "оригинал восстановлен" : "уже оригинал"))
            } catch {
                failures += 1
                print("  ✗ \(app.name): \(error.localizedDescription)")
            }
        }
        if let cli = Discovery.find().first {
            let available = Engine.backups(for: cli.url.path)
            if !available.isEmpty, Engine.inspect(cli).state == .patched {
                if !parsed.flags.contains("--yes") {
                    guard confirm("Вернуть оригинал Antigravity CLI \(cli.version)?") else {
                        throw Failure(code: .usage, message: "Без подтверждения не восстанавливаю. Добавьте --yes.")
                    }
                }
                do {
                    try Engine.restore(available[0], to: cli.url)
                    print("  ✓ Antigravity CLI: оригинал восстановлен")
                } catch {
                    failures += 1
                    print("  ✗ Antigravity CLI: \(error.localizedDescription)")
                }
            }
        }
        return failures == 0 ? .ok : .operationFailed
    }

    private static func backups(_ parsed: Arguments) throws -> Exit {
        let path: String
        if let explicit = parsed.values["--path"] {
            path = URL(fileURLWithPath: (explicit as NSString).expandingTildeInPath).path
        } else {
            path = try target(parsed).url.path
        }
        let available = Engine.backups(for: path)
        if parsed.flags.contains("--json") {
            try printJSON(available)
            return .ok
        }
        guard !available.isEmpty else {
            print("Копий нет.")
            return .ok
        }
        for backup in available {
            print("\(backup.id)  \(backup.version) (\(backup.architecture))  \(backup.createdAt.formatted(date: .abbreviated, time: .shortened))")
        }
        return .ok
    }

    private static func doctor(_ parsed: Arguments) throws -> Exit {
        var problems = 0
        let value = try target(parsed)
        let directory = value.url.deletingLastPathComponent()
        func report(_ ok: Bool, _ title: String, _ detail: String, blocking: Bool = false) {
            print("[\(ok ? "ok  " : (blocking ? "FAIL" : "warn"))] \(title): \(detail)")
            if !ok && blocking { problems += 1 }
        }
        report(true, "Файл", "\(value.url.path) — \(value.version), \(value.architecture)")
        report(true, "Размер", ByteCountFormatter.string(fromByteCount: value.size, countStyle: .file))
        report(FileManager.default.isWritableFile(atPath: directory.path), "Права на запись",
               directory.path, blocking: true)
        let free = (try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? 0
        report(free > value.size * 3, "Свободное место",
               ByteCountFormatter.string(fromByteCount: free, countStyle: .file) + " свободно", blocking: true)
        report(FileManager.default.isExecutableFile(atPath: "/usr/bin/codesign"), "codesign",
               "/usr/bin/codesign", blocking: true)
        let inspection = Engine.inspect(value)
        report(true, "Состояние", stateName(inspection.state))
        report(inspection.state != .foreign, "Целостность",
               inspection.state == .foreign ? "файл изменён другой программой — сначала restore" : "ожидаемо",
               blocking: true)
        if let profile = inspection.profile {
            report(profile.clientVersion == value.version, "Профиль",
                   "\(profile.id) для \(profile.clientVersion)", blocking: false)
        } else {
            report(false, "Профиль", "для \(value.version) профиля нет — он будет собран при patch")
        }
        let writable = FileManager.default.isWritableFile(atPath: Engine.backupDirectory.path) ||
            FileManager.default.isWritableFile(atPath: Engine.supportDirectory.path) ||
            FileManager.default.isWritableFile(atPath: FileManager.default.homeDirectoryForCurrentUser.path)
        report(writable, "Папка копий", Engine.backupDirectory.path, blocking: true)
        print(problems == 0 ? "Всё готово к патчу." : "Есть блокирующие проблемы: \(problems).")
        return problems == 0 ? .ok : .operationFailed
    }

    enum Version {
        /// One source of truth: the bundle's version, or the compiled-in
        /// fallback when this binary runs outside a bundle.
        static let current = GravityVersion.current
    }
}
