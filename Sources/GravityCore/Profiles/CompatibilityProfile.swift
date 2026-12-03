import Foundation

// A compatibility profile is data, never code. Everything a profile can do is
// expressed with the closed set of operations below, each of which is length
// preserving and reversible by construction. There is deliberately no field
// that names a command, a script, a dynamic library or a URL.

public enum ProfileAppType: String, Codable, Sendable, CaseIterable {
    case desktop
    case ide
    case synthetic
}

/// The closed set of transformations a profile may request.
///
/// Two of them rewrite bytes in place and never change the file length, which
/// keeps Mach-O offsets and the layout of the rest of the bundle untouched. The
/// third only adjusts a POSIX mode.
public struct ProfileOperation: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case replaceEqualLength
        case replaceAtOffset
        case setPosixPermissions
    }

    public let op: Kind
    public let from: String?
    public let to: String?
    public let occurrences: Int?
    public let offset: Int?
    public let expected: String?
    public let replacement: String?
    public let mode: Int?

    public init(op: Kind, from: String? = nil, to: String? = nil, occurrences: Int? = nil,
                offset: Int? = nil, expected: String? = nil, replacement: String? = nil, mode: Int? = nil) {
        self.op = op
        self.from = from
        self.to = to
        self.occurrences = occurrences
        self.offset = offset
        self.expected = expected
        self.replacement = replacement
        self.mode = mode
    }
}

public struct ProfileTarget: Codable, Hashable, Sendable {
    public let path: String
    public let originalSHA256: String
    /// Checksum of the target after the declared operations, before any local
    /// re-signature.
    public let expectedSHA256: String
    /// Checksum after the ad-hoc re-signature a modified Mach-O needs. Ad-hoc
    /// signing embeds a signature blob, so the bytes legitimately differ from
    /// `expectedSHA256`; both values count as "the profile is active".
    public let signedSHA256: String?
    public let expectedMode: Int?
    public let operations: [ProfileOperation]

    public init(path: String, originalSHA256: String, expectedSHA256: String,
                signedSHA256: String? = nil, expectedMode: Int? = nil,
                operations: [ProfileOperation]) {
        self.path = path
        self.originalSHA256 = originalSHA256
        self.expectedSHA256 = expectedSHA256
        self.signedSHA256 = signedSHA256
        self.expectedMode = expectedMode
        self.operations = operations
    }

    /// Every checksum that counts as "this target already matches the profile".
    public var acceptedHashes: Set<String> {
        var hashes: Set<String> = [expectedSHA256]
        if let signedSHA256 { hashes.insert(signedSHA256) }
        return hashes
    }
}

public struct ProfileConditions: Codable, Hashable, Sendable {
    public let minimumMacOS: String?
    public let requiresValidGoogleSignature: Bool?
    public let requiresProcessesStopped: Bool?
    public let notes: String?

    public init(minimumMacOS: String? = nil, requiresValidGoogleSignature: Bool? = nil,
                requiresProcessesStopped: Bool? = nil, notes: String? = nil) {
        self.minimumMacOS = minimumMacOS
        self.requiresValidGoogleSignature = requiresValidGoogleSignature
        self.requiresProcessesStopped = requiresProcessesStopped
        self.notes = notes
    }

}

public struct ProfileBackupRule: Codable, Hashable, Sendable {
    public let required: Bool
    public let scope: String

    public init(required: Bool, scope: String) {
        self.required = required
        self.scope = scope
    }

}

public struct ProfileVerificationRule: Codable, Hashable, Sendable {
    public let recomputeHashes: Bool
    public let expectedSignature: String

    public init(recomputeHashes: Bool, expectedSignature: String) {
        self.recomputeHashes = recomputeHashes
        self.expectedSignature = expectedSignature
    }

}

public struct ProfileRollbackRule: Codable, Hashable, Sendable {
    public let strategy: String

    public init(strategy: String) {
        self.strategy = strategy
    }

}

public struct ProfileTestStatus: Codable, Hashable, Sendable {
    public let state: String
    public let verifiedOn: [String]
    public let notes: String

    public init(state: String, verifiedOn: [String], notes: String) {
        self.state = state
        self.verifiedOn = verifiedOn
        self.notes = notes
    }

}

public struct CompatibilityProfile: Codable, Hashable, Sendable, Identifiable {
    public static let currentSchemaVersion = 1
    public static let identifierCharacterSet = "abcdefghijklmnopqrstuvwxyz0123456789-"

    public let schemaVersion: Int
    public let id: String
    public let displayName: String
    public let appType: ProfileAppType
    public let clientVersion: String
    public let clientBuild: String
    public let architectures: [String]
    public let allowedOperations: [ProfileOperation.Kind]
    public let conditions: ProfileConditions
    public let backup: ProfileBackupRule
    public let verification: ProfileVerificationRule
    public let rollback: ProfileRollbackRule
    public let testStatus: ProfileTestStatus
    public let targets: [ProfileTarget]

    public var isSynthetic: Bool { appType == .synthetic }

    /// True when this profile was produced and exercised against throwaway files
    /// only, so the interface must not present it as a verified real-client patch.
    public var isVerifiedForRealClient: Bool { testStatus.state == "verified" }

    public init(schemaVersion: Int, id: String, displayName: String, appType: ProfileAppType,
                clientVersion: String, clientBuild: String, architectures: [String],
                allowedOperations: [ProfileOperation.Kind], conditions: ProfileConditions,
                backup: ProfileBackupRule, verification: ProfileVerificationRule,
                rollback: ProfileRollbackRule, testStatus: ProfileTestStatus,
                targets: [ProfileTarget]) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.displayName = displayName
        self.appType = appType
        self.clientVersion = clientVersion
        self.clientBuild = clientBuild
        self.architectures = architectures
        self.allowedOperations = allowedOperations
        self.conditions = conditions
        self.backup = backup
        self.verification = verification
        self.rollback = rollback
        self.testStatus = testStatus
        self.targets = targets
    }

}

public struct ProfileIssue: Codable, Hashable, Sendable, Identifiable {
    public enum Severity: String, Codable, Sendable {
        case error
        case warning
    }

    public let profileID: String
    public let severity: Severity
    public let code: String
    public let message: String
    public var id: String { "\(profileID)|\(code)|\(message)" }

    public static func error(_ id: String, _ code: String, _ message: String) -> Self {
        Self(profileID: id, severity: .error, code: code, message: message)
    }

    public static func warning(_ id: String, _ code: String, _ message: String) -> Self {
        Self(profileID: id, severity: .warning, code: code, message: message)
    }
}

public enum ProfileValidationError: LocalizedError {
    case rejected(id: String, issues: [ProfileIssue])

    public var errorDescription: String? {
        switch self {
        case .rejected(let id, let issues):
            "Profile \(id) is not valid: " + issues.map(\.message).joined(separator: "; ")
        }
    }
}

public enum ProfileValidator {
    public static func validate(_ profile: CompatibilityProfile) -> [ProfileIssue] {
        var issues: [ProfileIssue] = []
        let id = profile.id.isEmpty ? "<unnamed>" : profile.id

        if profile.schemaVersion != CompatibilityProfile.currentSchemaVersion {
            issues.append(.error(id, "schemaVersion",
                                 "Unsupported profile schema \(profile.schemaVersion); this build reads schema \(CompatibilityProfile.currentSchemaVersion)."))
        }
        if profile.id.isEmpty || profile.id.count > 64 ||
            !profile.id.allSatisfy({ CompatibilityProfile.identifierCharacterSet.contains($0) }) ||
            profile.id.first == "-" {
            issues.append(.error(id, "id", "Profile identifier must be 1-64 characters of [a-z0-9-] and must not start with a dash."))
        }
        if profile.displayName.trimmingCharacters(in: .whitespaces).isEmpty {
            issues.append(.error(id, "displayName", "Profile needs a display name."))
        }
        if profile.clientVersion.isEmpty || profile.clientBuild.isEmpty {
            issues.append(.error(id, "client", "Profile must name the client version and build it applies to."))
        }
        let knownArchitectures: Set<String> = ["arm64", "x86_64", "universal"]
        let architectures = Set(profile.architectures)
        if architectures.isEmpty || !architectures.isSubset(of: knownArchitectures) {
            issues.append(.error(id, "architectures", "Architectures must be a non-empty subset of arm64, x86_64, universal."))
        }
        if profile.targets.isEmpty {
            issues.append(.error(id, "targets", "Profile must declare at least one target."))
        }
        if profile.backup.scope != "bundle" {
            issues.append(.error(id, "backup.scope", "Only whole-bundle backups are supported."))
        }
        if profile.rollback.strategy != "restoreBackup" && profile.rollback.strategy != "reversePatch" {
            issues.append(.error(id, "rollback.strategy", "Unknown rollback strategy."))
        }
        if profile.verification.expectedSignature != "originalGoogle"
            && profile.verification.expectedSignature != "localAdHoc"
            && profile.verification.expectedSignature != "any" {
            issues.append(.error(id, "verification.expectedSignature", "Unknown expected signature kind."))
        }
        if profile.testStatus.state != "synthetic" && profile.testStatus.state != "verified"
            && profile.testStatus.state != "unverified" {
            issues.append(.error(id, "testStatus.state", "Test status must be synthetic, unverified or verified."))
        }

        var seenPaths: Set<String> = []
        for target in profile.targets {
            issues.append(contentsOf: validateTarget(target, profile: profile))
            let normalised = target.path.lowercased()
            if !seenPaths.insert(normalised).inserted {
                issues.append(.error(id, "target.duplicate", "Target path \(target.path) is declared twice."))
            }
        }
        return issues
    }

    private static func validateTarget(_ target: ProfileTarget, profile: CompatibilityProfile) -> [ProfileIssue] {
        var issues: [ProfileIssue] = []
        let id = profile.id

        if target.path.isEmpty || target.path.hasPrefix("/") || target.path.contains("..") ||
            target.path.contains("\\") || target.path.hasSuffix("/") ||
            target.path.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0.isEmpty || $0 == "." }) {
            issues.append(.error(id, "target.path", "Target path must be a normalised relative path inside the bundle: \(target.path)"))
        }
        if !isSHA256(target.originalSHA256) {
            issues.append(.error(id, "target.originalSHA256", "Original checksum of \(target.path) must be 64 lowercase hex characters."))
        }
        if !isSHA256(target.expectedSHA256) {
            issues.append(.error(id, "target.expectedSHA256", "Expected checksum of \(target.path) must be 64 lowercase hex characters."))
        }
        if target.originalSHA256 == target.expectedSHA256 {
            issues.append(.error(id, "target.checksums", "Target \(target.path) declares identical original and expected checksums, which would make the operation a no-op."))
        }
        if let signed = target.signedSHA256 {
            if !isSHA256(signed) {
                issues.append(.error(id, "target.signedSHA256", "Signed checksum of \(target.path) must be 64 lowercase hex characters."))
            }
            if signed == target.originalSHA256 {
                issues.append(.error(id, "target.signedSHA256", "Signed checksum of \(target.path) equals the original checksum."))
            }
        }
        if let mode = target.expectedMode, mode < 0 || mode > 0o7777 {
            issues.append(.error(id, "target.expectedMode", "POSIX mode of \(target.path) is out of range."))
        }
        if target.operations.isEmpty {
            issues.append(.error(id, "target.operations", "Target \(target.path) has no operations."))
        }
        for operation in target.operations {
            if !profile.allowedOperations.contains(operation.op) {
                issues.append(.error(id, "operation.disallowed",
                                     "Operation \(operation.op.rawValue) on \(target.path) is not listed in allowedOperations."))
            }
            issues.append(contentsOf: validate(operation, path: target.path, id: id))
        }
        return issues
    }

    private static func validate(_ operation: ProfileOperation, path: String, id: String) -> [ProfileIssue] {
        var issues: [ProfileIssue] = []
        switch operation.op {
        case .replaceEqualLength:
            guard let from = operation.from, let to = operation.to else {
                return [.error(id, "operation.missing", "replaceEqualLength on \(path) needs from and to.")]
            }
            if from.isEmpty || to.isEmpty {
                issues.append(.error(id, "operation.empty", "replaceEqualLength on \(path) needs non-empty from and to."))
            }
            if !isASCII(from) || !isASCII(to) {
                issues.append(.error(id, "operation.encoding", "replaceEqualLength on \(path) only accepts ASCII literals."))
            }
            if from.utf8.count != to.utf8.count {
                issues.append(.error(id, "operation.length", "replaceEqualLength on \(path) must preserve length (\(from.utf8.count) != \(to.utf8.count))."))
            }
            if from == to {
                issues.append(.error(id, "operation.identity", "replaceEqualLength on \(path) replaces a literal with itself."))
            }
            if let occurrences = operation.occurrences, occurrences < 1 {
                issues.append(.error(id, "operation.occurrences", "replaceEqualLength on \(path) must expect at least one occurrence."))
            }
        case .replaceAtOffset:
            guard let offset = operation.offset, offset >= 0 else {
                return [.error(id, "operation.offset", "replaceAtOffset on \(path) needs a non-negative offset.")]
            }
            guard let expected = operation.expected, let replacement = operation.replacement,
                  let expectedBytes = hexBytes(expected), let replacementBytes = hexBytes(replacement) else {
                return [.error(id, "operation.hex", "replaceAtOffset on \(path) needs valid hexadecimal expected and replacement bytes.")]
            }
            if expectedBytes.isEmpty || expectedBytes.count != replacementBytes.count {
                issues.append(.error(id, "operation.length", "replaceAtOffset on \(path) must preserve byte length."))
            }
        case .setPosixPermissions:
            guard let mode = operation.mode, mode >= 0, mode <= 0o7777 else {
                return [.error(id, "operation.mode", "setPosixPermissions on \(path) needs a mode between 0 and 0o7777.")]
            }
        }
        return issues
    }

    public static func isSHA256(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func isASCII(_ value: String) -> Bool {
        value.unicodeScalars.allSatisfy { $0.value < 128 }
    }

    static func hexBytes(_ value: String) -> [UInt8]? {
        guard value.utf8.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(value.utf8.count / 2)
        var index = value.utf8.startIndex
        while index < value.utf8.endIndex {
            let next = value.utf8.index(index, offsetBy: 2)
            guard let byte = UInt8(value[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        return bytes
    }
}
