import Foundation

/// One line of Gravity Unlocker's own operation journal.
public struct AuditRecord: Codable, Sendable, Identifiable {
    public let id: UUID
    public let timestamp: Date
    public let level: String
    public let event: String
    public let message: String
    public let fields: [String: String]
}

/// Gravity Unlocker's own journal: line-delimited JSON, four levels, rotated by
/// size.
///
/// The journal records *what the tool did*, never the contents of a user's
/// requests, an authorization header or a token. `redact` is applied to every
/// message and to every field value before it reaches the file, so a caller that
/// passes an unexpected string by accident still cannot leak it.
public final class AuditLog: @unchecked Sendable {
    public enum Level: String, Codable, Sendable, CaseIterable, Comparable {
        case debug, info, warning, error

        private var rank: Int {
            switch self {
            case .debug: 0
            case .info: 1
            case .warning: 2
            case .error: 3
            }
        }

        public static func < (lhs: Level, rhs: Level) -> Bool { lhs.rank < rhs.rank }
    }

    public static let maximumBytes = 1_048_576
    public static let retainedFiles = 5
    /// Upper bound on a single message before redaction. It keeps the journal
    /// readable and stops a pathological string from making redaction quadratic.
    public static let maximumMessageLength = 2_000

    public static var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Logs/GravityUnlocker", directoryHint: .isDirectory)
    }

    private let directory: URL
    private let lock = NSLock()
    private var minimumLevel: Level
    /// Rotate above this size. Configurable so the rotation itself can be tested
    /// without writing a megabyte.
    public let rotateAt: Int

    public init(directory: URL = AuditLog.defaultDirectory, minimumLevel: Level = .info,
                rotateAt: Int = AuditLog.maximumBytes) {
        self.directory = directory
        self.minimumLevel = minimumLevel
        self.rotateAt = rotateAt
    }

    public var fileURL: URL { directory.appending(path: "gravity.log") }

    public func setMinimumLevel(_ level: Level) {
        lock.withLock { minimumLevel = level }
    }

    public func write(_ level: Level, _ event: String, _ message: String, fields: [String: String] = [:]) {
        let allowed = lock.withLock { level >= minimumLevel }
        guard allowed else { return }
        let record = AuditRecord(id: UUID(), timestamp: .now, level: level.rawValue,
                                 event: Self.redact(Self.clip(event)),
                                 message: Self.redact(Self.clip(message)),
                                 fields: fields.mapValues { Self.redact(Self.clip($0)) })
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let line = try? encoder.encode(record) else { return }
        lock.withLock {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                rotateIfNeeded()
                if !FileManager.default.fileExists(atPath: fileURL.path) {
                    FileManager.default.createFile(atPath: fileURL.path, contents: nil,
                                                   attributes: [.posixPermissions: 0o600])
                }
                let handle = try FileHandle(forWritingTo: fileURL)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: line + Data("\n".utf8))
            } catch {
                // A journal that cannot be written must never fail an operation.
            }
        }
    }

    public func records(limit: Int = 200) -> [AuditRecord] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let lines = data.split(separator: UInt8(ascii: "\n"))
        return lines.suffix(limit).compactMap { try? decoder.decode(AuditRecord.self, from: Data($0)) }
    }

    public func clear() {
        lock.withLock {
            for index in 1...Self.retainedFiles {
                try? FileManager.default.removeItem(at: directory.appending(path: "gravity.\(index).log"))
            }
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    private func rotateIfNeeded() {
        let fm = FileManager.default
        guard let size = try? fm.attributesOfItem(atPath: fileURL.path)[.size] as? NSNumber,
              size.intValue >= rotateAt else { return }
        for index in stride(from: Self.retainedFiles - 1, through: 1, by: -1) {
            let source = directory.appending(path: "gravity.\(index).log")
            let destination = directory.appending(path: "gravity.\(index + 1).log")
            guard fm.fileExists(atPath: source.path) else { continue }
            try? fm.removeItem(at: destination)
            try? fm.moveItem(at: source, to: destination)
        }
        let first = directory.appending(path: "gravity.1.log")
        try? fm.removeItem(at: first)
        try? fm.moveItem(at: fileURL, to: first)
    }

    /// Removes credentials, account identifiers and the user's home directory
    /// from a string.
    public static func redact(_ text: String) -> String {
        var value = text
        // Every quantifier is bounded: an unbounded `+` before a required
        // character backtracks quadratically on a long homogeneous string.
        let rules: [(String, String)] = [
            (#"(?i)\b(Bearer|Basic)[ \t]+[A-Za-z0-9._~+/=-]{1,2048}"#, "$1 <redacted>"),
            (#"\bya29\.[A-Za-z0-9._-]{1,2048}"#, "<redacted-token>"),
            (#"\bya29_[A-Za-z0-9._-]{1,2048}"#, "<redacted-token>"),
            (#"\b1//[A-Za-z0-9._-]{10,2048}"#, "<redacted-token>"),
            (#"\bAIza[0-9A-Za-z_-]{35}\b"#, "<redacted-key>"),
            (#"(?i)\b(access_token|refresh_token|id_token|api_key|code)=([^&\s]{1,2048})"#, "$1=<redacted>"),
            (#"[A-Za-z0-9._%+-]{1,64}@[A-Za-z0-9.-]{1,255}\.[A-Za-z]{2,24}"#, "<email>")
        ]
        for (pattern, template) in rules {
            value = value.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if !home.isEmpty { value = value.replacingOccurrences(of: home, with: "~") }
        return value
    }

    /// Bounds a value before it reaches a regular expression.
    static func clip(_ text: String) -> String {
        guard text.count > maximumMessageLength else { return text }
        return String(text.prefix(maximumMessageLength)) + "…(truncated)"
    }
}
