import AppKit
import CryptoKit
import Foundation

/// Everything needed to build a profile for a build that no profile covers yet.
public struct DerivationRule: Sendable {
    public var path: String
    public var literal: String
    public var replacement: String
    /// When set, the literal must occur exactly this many times.
    public var expectedOccurrences: Int?
    public var appType: ProfileAppType?
    public var signLocally: Bool

    public init(path: String = "Contents/Resources/bin/language_server",
                literal: String, replacement: String, expectedOccurrences: Int? = nil,
                appType: ProfileAppType? = nil, signLocally: Bool = true) {
        self.path = path
        self.literal = literal
        self.replacement = replacement
        self.expectedOccurrences = expectedOccurrences
        self.appType = appType
        self.signLocally = signLocally
    }
}

public struct DerivedProfile: Sendable {
    public let profile: CompatibilityProfile
    public let json: Data
    public let warnings: [String]
    public let occurrenceCount: Int
}

public enum DerivationError: LocalizedError {
    case targetMissing(path: String)
    case unreadable(path: String)
    case literalAbsent(literal: String, path: String)
    case occurrenceMismatch(expected: Int, actual: Int)
    case invalidRule(String)
    case notAnExecutable(path: String)
    case signingFailed(String)

    public var errorDescription: String? {
        switch self {
        case .targetMissing(let path):
            "The profile target \(path) is missing from this installation."
        case .unreadable(let path):
            "The profile target \(path) could not be read."
        case .literalAbsent(let literal, let path):
            "The literal \(literal) is absent from \(path); this build cannot be described by that rule."
        case .occurrenceMismatch(let expected, let actual):
            "The literal occurs \(actual) time(s); the rule expects \(expected)."
        case .invalidRule(let reason):
            "Invalid derivation rule: \(reason)"
        case .notAnExecutable(let path):
            "\(path) is not an executable Mach-O file."
        case .signingFailed(let detail):
            "Local re-signature failed: \(detail)"
        }
    }
}

/// Builds a strict profile for the installation in front of it.
///
/// The result is an ordinary profile with exact checksums, so the runtime keeps
/// its "unknown builds are never modified" guarantee: deriving is an explicit
/// act that ends with a profile, and applying that profile is a separate,
/// confirmed step.
public enum ProfileDeriver {
    public static func derive(from app: Installation, rule: DerivationRule) throws -> DerivedProfile {
        guard !rule.literal.isEmpty, !rule.replacement.isEmpty else {
            throw DerivationError.invalidRule("literal and replacement must not be empty")
        }
        guard rule.literal.utf8.count == rule.replacement.utf8.count else {
            throw DerivationError.invalidRule("replacement must preserve length")
        }
        guard ProfileValidator.isASCII(rule.literal), ProfileValidator.isASCII(rule.replacement) else {
            throw DerivationError.invalidRule("only ASCII literals are supported")
        }
        let targetURL = app.url.appending(path: rule.path)
        guard FileManager.default.fileExists(atPath: targetURL.path) else {
            throw DerivationError.targetMissing(path: rule.path)
        }
        guard let data = try? Data(contentsOf: targetURL) else {
            throw DerivationError.unreadable(path: rule.path)
        }

        var warnings: [String] = []
        let occurrences = PatchTransaction.occurrences(of: Array(rule.literal.utf8), in: data)
        guard !occurrences.isEmpty else {
            throw DerivationError.literalAbsent(literal: rule.literal, path: rule.path)
        }
        if let expected = rule.expectedOccurrences, occurrences.count != expected {
            throw DerivationError.occurrenceMismatch(expected: expected, actual: occurrences.count)
        }

        var patched = data
        let replacement = Array(rule.replacement.utf8)
        for position in occurrences.reversed() {
            patched.replaceSubrange(position..<(position + replacement.count), with: replacement)
        }
        guard patched.count == data.count else {
            throw DerivationError.invalidRule("the operation changed the file length")
        }

        let originalHash = sha256(data)
        let expectedHash = sha256(patched)

        var signedHash: String?
        if rule.signLocally, CodeSigner.hasMachOMagic(targetURL) {
            signedHash = try signedChecksum(of: patched, like: targetURL)
            warnings.append("Ad-hoc signature is deterministic on this machine; a different macOS or codesign version may produce another checksum, and the installation would then be reported as IntegrityMismatch rather than Modified.")
        } else if rule.signLocally {
            warnings.append("Target is not a Mach-O executable, so no local signature is required.")
        }

        let architectures = app.architectures.isEmpty ? ["arm64"] : app.architectures
        let appType = rule.appType ?? ProfileResolver.appType(for: app.identifier)
        let identifier = identifier(for: app, appType: appType, architectures: architectures)
        let target = ProfileTarget(path: rule.path, originalSHA256: originalHash, expectedSHA256: expectedHash,
                                   signedSHA256: signedHash,
                                   expectedMode: (try? FileManager.default
                                       .attributesOfItem(atPath: targetURL.path)[.posixPermissions] as? NSNumber)?.intValue,
                                   operations: [ProfileOperation(op: .replaceEqualLength,
                                                                from: rule.literal, to: rule.replacement,
                                                                occurrences: occurrences.count)])
        let profile = CompatibilityProfile(
            schemaVersion: CompatibilityProfile.currentSchemaVersion,
            id: identifier,
            displayName: "\(app.name) \(app.version) \(architectures.joined(separator: "/")) (derived)",
            appType: appType,
            clientVersion: app.version,
            clientBuild: app.build,
            architectures: architectures,
            allowedOperations: [.replaceEqualLength],
            conditions: ProfileConditions(minimumMacOS: "14.0", requiresValidGoogleSignature: true,
                                          requiresProcessesStopped: true,
                                          notes: "Derived from this installation on demand; not verified by the project."),
            backup: ProfileBackupRule(required: true, scope: "bundle"),
            verification: ProfileVerificationRule(recomputeHashes: true,
                                                  expectedSignature: signedHash == nil ? "originalGoogle" : "localAdHoc"),
            rollback: ProfileRollbackRule(strategy: "restoreBackup"),
            testStatus: ProfileTestStatus(state: "derived", verifiedOn: [],
                                          notes: "Generated locally. Confirm the client starts and works before relying on it."),
            targets: [target])

        let issues = ProfileValidator.validate(profile).filter { $0.severity == .error }
        guard issues.isEmpty else {
            throw DerivationError.invalidRule(issues.map(\.message).joined(separator: "; "))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return DerivedProfile(profile: profile, json: try encoder.encode(profile),
                              warnings: warnings, occurrenceCount: occurrences.count)
    }

    /// Saves a derived profile into a catalogue directory so the interface sees it.
    @discardableResult
    public static func save(_ derived: DerivedProfile, to directory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let url = directory.appending(path: "\(derived.profile.id).json")
        try derived.json.write(to: url, options: .atomic)
        return url
    }

    /// The directory the application reads before its bundled catalogue.
    public static var userDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/GravityUnlocker/Profiles", directoryHint: .isDirectory)
    }

    /// Signs the patched bytes on their own, which produces the same checksum as
    /// signing them inside the bundle.
    private static func signedChecksum(of data: Data, like original: URL) throws -> String {
        let temporary = FileManager.default.temporaryDirectory
            .appending(path: "gravity-derive-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try data.write(to: temporary)
        let mode = (try? FileManager.default.attributesOfItem(atPath: original.path)[.posixPermissions] as? NSNumber)?.intValue
        try FileManager.default.setAttributes([.posixPermissions: mode ?? 0o755], ofItemAtPath: temporary.path)
        do {
            try CodeSigner.signAdHoc(temporary, using: CodeSigner.metadata(of: original))
        } catch {
            throw DerivationError.signingFailed(error.localizedDescription)
        }
        guard let signed = try? Data(contentsOf: temporary) else {
            throw DerivationError.unreadable(path: temporary.path)
        }
        return sha256(signed)
    }

    private static func identifier(for app: Installation, appType: ProfileAppType,
                                   architectures: [String]) -> String {
        let product = appType == .ide ? "ide" : "desktop"
        let version = app.version.replacingOccurrences(of: ".", with: "-")
        let build = app.build.replacingOccurrences(of: ".", with: "-")
        let arch = architectures.joined(separator: "-")
        let raw = "\(product)-\(version)-\(build)-\(arch)".lowercased()
        let allowed = CompatibilityProfile.identifierCharacterSet
        let cleaned = String(raw.map { allowed.contains($0) ? $0 : "-" })
        return String(cleaned.prefix(64)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// Result of starting the prepared bundle before it replaces the installation.
public enum SmokeTestResult: String, Codable, Sendable {
    case passed
    case failed
    /// The launch could not be attempted at all (for example a non-interactive
    /// session); it is not evidence either way.
    case unavailable
}

public enum SmokeTestMode: String, Codable, Sendable {
    case off
    /// A failure is recorded as a warning and the operation continues. This is
    /// the default: launching a prepared copy from a background context is not a
    /// reliable signal, and the real check is the user opening the client.
    case advisory
    /// A failure aborts; an unavailable launch only warns.
    case bestEffort
    /// A failure or an unavailable launch both abort.
    case required
}

public enum SmokeTest {
    /// Starts the prepared bundle, waits, and reports whether it stayed alive.
    ///
    /// This is a coarse check: it proves the package is not rejected and the
    /// process does not die immediately, not that every feature works.
    @MainActor
    public static func run(bundle: URL, seconds: UInt64 = 8) async -> SmokeTestResult {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        guard let running = try? await NSWorkspace.shared.openApplication(at: bundle, configuration: configuration) else {
            return .unavailable
        }
        try? await Task.sleep(for: .seconds(seconds))
        let alive = !running.isTerminated
        if alive {
            running.terminate()
            try? await Task.sleep(for: .seconds(2))
        }
        return alive ? .passed : .failed
    }
}
