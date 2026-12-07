import CryptoKit
import Foundation

/// A standalone command-line program this tool can patch.
///
/// Unlike Antigravity, the CLI is a single file outside any bundle: there is no
/// seal to keep consistent and no nested components, so a patch is one file, one
/// backup and one atomic rename.
struct CLITarget: Sendable {
    let url: URL
    let version: String
    let architecture: String
    let sha256: String
    let size: Int64
}

/// One literal-to-literal rewrite, length preserving so the Mach-O layout and
/// every internal offset stay exactly where the compiler put them.
struct Rewrite: Codable, Sendable, Hashable {
    let from: String
    let to: String
    let occurrences: Int
}

/// A profile for a CLI build: data only, never code.
struct CLIProfile: Codable, Sendable, Identifiable {
    var schemaVersion = 1
    let id: String
    let displayName: String
    let clientVersion: String
    let architectures: [String]
    let targetPath: String
    let originalSHA256: String
    /// Checksum of the bytes after the rewrite, before any local re-signature.
    let patchedSHA256: String
    let rewrites: [Rewrite]
    let testStatus: String
    let notes: String

    var marker: String { rewrites.first?.to ?? "" }
    var expectedMarkerCount: Int { rewrites.reduce(0) { $0 + $1.occurrences } }
}

enum CLIPatchError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let text): text
        }
    }
}

enum Hashing {
    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func sha256(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty { hash.update(data: chunk) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

enum Discovery {
    /// Every place `agy` is installed by the official installer, plus PATH.
    static func candidates() -> [URL] {
        var paths: [URL] = []
        let home = FileManager.default.homeDirectoryForCurrentUser
        paths.append(home.appending(path: ".local/bin/agy"))
        paths.append(URL(fileURLWithPath: "/usr/local/bin/agy"))
        paths.append(URL(fileURLWithPath: "/opt/homebrew/bin/agy"))
        paths.append(URL(fileURLWithPath: "/Applications/Gemini.app/Contents/Helpers/agy"))
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            for directory in path.split(separator: ":") {
                paths.append(URL(fileURLWithPath: String(directory)).appending(path: "agy"))
            }
        }
        var seen: Set<String> = []
        return paths.filter { seen.insert($0.standardizedFileURL.path).inserted }
    }

    static func find() -> [CLITarget] {
        candidates().compactMap { url in
            guard FileManager.default.isExecutableFile(atPath: url.path) else { return nil }
            return try? inspect(url)
        }
    }

    static func inspect(_ url: URL) throws -> CLITarget {
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL
        guard FileManager.default.isExecutableFile(atPath: resolved.path) else {
            throw CLIPatchError.message("Файл \(resolved.path) не исполняемый или не существует.")
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: resolved.path)
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 1_000_000 else {
            throw CLIPatchError.message("Это не Antigravity CLI: файл слишком мал (\(size) байт).")
        }
        guard let version = run(resolved, ["--version"])?.split(separator: "\n").first?
            .trimmingCharacters(in: .whitespaces), !version.isEmpty, version.count < 40 else {
            throw CLIPatchError.message("Antigravity CLI не ответил на --version: \(resolved.path)")
        }
        return CLITarget(url: resolved, version: version,
                         architecture: architecture(of: resolved),
                         sha256: try Hashing.sha256(resolved), size: size)
    }

    /// Reads the Mach-O CPU type directly; `file` would work too, but this needs
    /// no subprocess and cannot be confused by a wrapper script.
    static func architecture(of url: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "unknown" }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 8), header.count == 8 else { return "unknown" }
        let magic = header.withUnsafeBytes { $0.load(as: UInt32.self) }
        let cpu = header.withUnsafeBytes { $0.load(fromByteOffset: 4, as: UInt32.self) }
        let is64 = magic == 0xfeedfacf || magic == 0xcffaedfe
        guard is64 else { return "unknown" }
        switch cpu {
        case 0x0100_000c: return "arm64"
        case 0x0100_0007: return "x86_64"
        default: return String(format: "cpu 0x%x", cpu)
        }
    }

    static func run(_ url: URL, _ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = url
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = Pipe()
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let deadline = Date().addingTimeInterval(20)
        while process.isRunning, Date() < deadline { usleep(50_000) }
        if process.isRunning {
            process.terminate()
            usleep(200_000)
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            return nil
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum State: String, Codable, Sendable {
    case original
    case patched
    case foreign
    case unknown
}

struct Inspection: Sendable {
    let target: CLITarget
    let state: State
    let profile: CLIProfile?
    let literalCount: Int
    let markerCount: Int
}

enum Engine {
    static var supportDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/GravityUnlocker/CLI", directoryHint: .isDirectory)
    }
    static var profileDirectory: URL { supportDirectory.appending(path: "Profiles", directoryHint: .isDirectory) }
    static var backupDirectory: URL { supportDirectory.appending(path: "Backups", directoryHint: .isDirectory) }

    // MARK: - Profiles

    static func profiles() -> [CLIProfile] {
        guard let entries = try? FileManager.default.contentsOfDirectory(at: profileDirectory,
                                                                        includingPropertiesForKeys: nil) else { return [] }
        let decoder = JSONDecoder()
        return entries.filter { $0.pathExtension == "json" }.compactMap { url in
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? decoder.decode(CLIProfile.self, from: data)
        }
    }

    static func save(_ profile: CLIProfile) throws -> URL {
        try FileManager.default.createDirectory(at: profileDirectory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let url = profileDirectory.appending(path: "\(profile.id).json")
        try encoder.encode(profile).write(to: url, options: .atomic)
        return url
    }

    /// Byte-exact replacement. `Data` has no `replacingOccurrences`, and using
    /// `String` here would corrupt a binary that is not valid UTF-8.
    static func replacing(_ data: Data, _ old: Data, with new: Data) -> Data {
        var result = Data()
        result.reserveCapacity(data.count)
        var index = data.startIndex
        while let range = data.range(of: old, in: index..<data.endIndex) {
            result.append(data[index..<range.lowerBound])
            result.append(new)
            index = range.upperBound
        }
        result.append(data[index...])
        return result
    }

    static func count(_ needle: String, in data: Data) -> Int {
        guard let token = needle.data(using: .utf8), !token.isEmpty else { return 0 }
        var count = 0
        var index = data.startIndex
        while let range = data.range(of: token, in: index..<data.endIndex) {
            count += 1
            index = range.upperBound
        }
        return count
    }

    /// Builds a profile from the file on disk, so the checksums describe the
    /// build the user actually has rather than a build the author guessed.
    static func derive(_ target: CLITarget, from literal: String, to replacement: String) throws -> CLIProfile {
        guard !literal.isEmpty, !replacement.isEmpty else {
            throw CLIPatchError.message("Литерал и замена не могут быть пустыми.")
        }
        guard literal.utf8.count == replacement.utf8.count else {
            throw CLIPatchError.message("Замена должна быть той же длины: \(literal) → \(replacement).")
        }
        let data = try Data(contentsOf: target.url, options: .mappedIfSafe)
        let occurrences = count(literal, in: data)
        guard occurrences > 0 else {
            throw CLIPatchError.message("Литерал «\(literal)» не найден в \(target.url.lastPathComponent). Для этой сборки патч не нужен или устроен иначе.")
        }
        guard let old = literal.data(using: .utf8), let new = replacement.data(using: .utf8) else {
            throw CLIPatchError.message("Литерал должен быть в ASCII.")
        }
        let patched = replacing(data, old, with: new)
        let version = target.version.replacingOccurrences(of: ".", with: "-")
        return CLIProfile(
            id: "antigravity-cli-\(version)-\(target.architecture)",
            displayName: "Antigravity CLI \(target.version) (\(target.architecture))",
            clientVersion: target.version,
            architectures: [target.architecture],
            targetPath: target.url.path,
            originalSHA256: target.sha256,
            patchedSHA256: Hashing.sha256(patched),
            rewrites: [Rewrite(from: literal, to: replacement, occurrences: occurrences)],
            testStatus: "derived",
            notes: "Профиль построен по файлу на этом Mac. Замена равнодлинная, файл переподписан локально после патча.")
    }

    // MARK: - Inspection

    static func inspect(_ target: CLITarget, profiles: [CLIProfile]? = nil) -> Inspection {
        let known = profiles ?? Self.profiles()
        let profile = known.first { $0.clientVersion == target.version &&
            $0.architectures.contains(target.architecture) }
        let data = (try? Data(contentsOf: target.url, options: .mappedIfSafe)) ?? Data()
        let literal = profile?.rewrites.first?.from ?? "ineligible"
        let marker = profile?.rewrites.first?.to ?? "inexigible"
        let literalCount = count(literal, in: data)
        let markerCount = count(marker, in: data)
        let state: State
        if target.sha256 == profile?.originalSHA256 {
            state = .original
        } else if let profile, markerCount == profile.expectedMarkerCount, literalCount == 0 {
            state = .patched
        } else if markerCount > 0, literalCount == 0 {
            state = .patched
        } else if literalCount > 0 {
            state = .original
        } else {
            state = .unknown
        }
        return Inspection(target: target, state: state, profile: profile,
                          literalCount: literalCount, markerCount: markerCount)
    }

    // MARK: - Backups

    struct Backup: Codable, Sendable, Identifiable {
        let id: String
        let createdAt: Date
        let version: String
        let architecture: String
        let originalPath: String
        let sha256: String
        let mode: Int
        var fileName: String { "original" }
    }

    static func backups(for path: String) -> [Backup] {
        guard let entries = try? FileManager.default.contentsOfDirectory(at: backupDirectory,
                                                                        includingPropertiesForKeys: nil) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return entries.compactMap { directory -> Backup? in
            let manifest = directory.appending(path: "manifest.json")
            guard let data = try? Data(contentsOf: manifest),
                  let backup = try? decoder.decode(Backup.self, from: data),
                  backup.originalPath == path else { return nil }
            return backup
        }.sorted { $0.createdAt > $1.createdAt }
    }

    static func createBackup(_ target: CLITarget) throws -> Backup {
        let identifier = Hashing.sha256(Data("\(target.url.path)|\(target.sha256)|\(Date().timeIntervalSince1970)".utf8))
            .prefix(16)
        let directory = backupDirectory.appending(path: String(identifier), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let mode = (try? FileManager.default.attributesOfItem(atPath: target.url.path)[.posixPermissions] as? NSNumber)?
            .intValue ?? 0o755
        let copy = directory.appending(path: "original")
        try FileManager.default.copyItem(at: target.url, to: copy)
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: copy.path)
        guard try Hashing.sha256(copy) == target.sha256 else {
            try? FileManager.default.removeItem(at: directory)
            throw CLIPatchError.message("Копия оригинала получилась с другими байтами — копирование остановлено.")
        }
        let backup = Backup(id: String(identifier), createdAt: Date(), version: target.version,
                            architecture: target.architecture, originalPath: target.url.path,
                            sha256: target.sha256, mode: mode)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(backup).write(to: directory.appending(path: "manifest.json"), options: .atomic)
        return backup
    }

    // MARK: - Apply

    struct Result: Sendable {
        let changed: Bool
        let backup: Backup?
        let steps: [String]
        let message: String
    }

    static func apply(_ target: CLITarget, profile: CLIProfile, confirmed: Bool,
                      sign: Bool, smokeTest: Bool) throws -> Result {
        guard confirmed else { throw CLIPatchError.message("Применение требует подтверждения.") }
        var steps: [String] = []
        let inspection = inspect(target, profiles: [profile])
        switch inspection.state {
        case .patched:
            return Result(changed: false, backup: nil, steps: ["already"], message: "Патч уже применён — писать нечего.")
        case .original:
            break
        case .foreign, .unknown:
            throw CLIPatchError.message("Файл не совпадает ни с оригиналом, ни с пропатченной версией. Верните оригинал из копии.")
        }

        let data = try Data(contentsOf: target.url, options: .mappedIfSafe)
        guard Hashing.sha256(data) == profile.originalSHA256 else {
            throw CLIPatchError.message("Файл изменился с момента проверки. Запустите проверку заново.")
        }
        var patched = data
        for rewrite in profile.rewrites {
            guard let old = rewrite.from.data(using: .utf8), let new = rewrite.to.data(using: .utf8) else {
                throw CLIPatchError.message("Литералы должны быть в ASCII.")
            }
            guard count(rewrite.from, in: patched) == rewrite.occurrences else {
                throw CLIPatchError.message("Ожидалось \(rewrite.occurrences) вхождений «\(rewrite.from)», найдено другое число.")
            }
            patched = replacing(patched, old, with: new)
        }
        guard Hashing.sha256(patched) == profile.patchedSHA256 else {
            throw CLIPatchError.message("Патч не совпал с ожидаемым результатом — файл не тронут.")
        }
        steps.append("patch: переписано \(profile.rewrites.reduce(0) { $0 + $1.occurrences }) вхождений")

        let backup = try createBackup(target)
        steps.append("backup: \(backup.id)")

        let directory = target.url.deletingLastPathComponent()
        let temporary = directory.appending(path: ".\(target.url.lastPathComponent).antipatch-\(UUID().uuidString)")
        try patched.write(to: temporary, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: backup.mode], ofItemAtPath: temporary.path)
        steps.append("stage: \(temporary.path)")

        if sign {
            try signAdHoc(temporary)
            steps.append("sign: локальная подпись")
        }
        if smokeTest {
            guard let output = Discovery.run(temporary, ["--version"]), output.contains(target.version) else {
                try? FileManager.default.removeItem(at: temporary)
                throw CLIPatchError.message("Подготовленный файл не запустился — установка не изменена.")
            }
            steps.append("smoke: \(output)")
        }

        // Atomic exchange: rename(2) replaces the target in one step, so a crash
        // leaves either the old file or the new one, never half of each.
        do {
            _ = try FileManager.default.replaceItemAt(target.url, withItemAt: temporary,
                                                      backupItemName: nil, options: [.usingNewMetadataOnly])
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw CLIPatchError.message("Не удалось заменить файл: \(error.localizedDescription). Оригинал не тронут.")
        }
        steps.append("commit: \(target.url.path)")

        let after = (try? Discovery.inspect(target.url)) ?? target
        let check = inspect(after, profiles: [profile])
        if check.state != .patched {
            try? restore(backup, to: target.url)
            throw CLIPatchError.message("После замены файл не выглядит пропатченным — оригинал возвращён.")
        }
        steps.append("verify: \(check.markerCount) маркеров")
        return Result(changed: true, backup: backup, steps: steps,
                      message: "Патч применён: \(target.url.path) (\(target.version))")
    }

    static func signAdHoc(_ url: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        process.arguments = ["--force", "--sign", "-", url.path]
        let error = Pipe()
        process.standardError = error
        process.standardOutput = FileHandle.nullDevice
        do { try process.run() } catch {
            throw CLIPatchError.message("codesign не запустился: \(error.localizedDescription)")
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let text = String(decoding: error.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            throw CLIPatchError.message("codesign: \(text.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }

    static func restore(_ backup: Backup, to path: URL) throws {
        let directory = backupDirectory.appending(path: backup.id, directoryHint: .isDirectory)
        let copy = directory.appending(path: "original")
        guard FileManager.default.fileExists(atPath: copy.path) else {
            throw CLIPatchError.message("Файл копии \(backup.id) пропал.")
        }
        guard try Hashing.sha256(copy) == backup.sha256 else {
            throw CLIPatchError.message("Копия повреждена: контрольная сумма не совпадает.")
        }
        let temporary = path.deletingLastPathComponent()
            .appending(path: ".\(path.lastPathComponent).antipatch-restore-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: copy, to: temporary)
        try FileManager.default.setAttributes([.posixPermissions: backup.mode], ofItemAtPath: temporary.path)
        _ = try FileManager.default.replaceItemAt(path, withItemAt: temporary, backupItemName: nil,
                                                  options: [.usingNewMetadataOnly])
        guard try Hashing.sha256(path) == backup.sha256 else {
            throw CLIPatchError.message("После восстановления контрольная сумма не совпала с оригиналом.")
        }
    }
}
