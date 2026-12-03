import Foundation
import GravityCore

/// A throwaway directory that removes itself when the test scope ends.
final class TemporaryDirectory {
    let url: URL

    init(_ label: String = "gravity") throws {
        url = FileManager.default.temporaryDirectory
            .appending(path: "\(label)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    }

    deinit { try? FileManager.default.removeItem(at: url) }
}

/// The fixture itself lives in GravityCore so `gravity selftest`, the Swift
/// tests and the QA script all exercise exactly the same bytes.
enum SyntheticFixture {
    static let languageServer = SyntheticBundle.languageServer
    static let languageServerSHA256 = SyntheticBundle.languageServerSHA256
    static let languageServerPatchedSHA256 = SyntheticBundle.languageServerPatchedSHA256
    static let extraFile = SyntheticBundle.extraFile

    @discardableResult
    static func makeApp(in root: URL, name: String = "Fixture",
                        identifier: String = "com.google.antigravity",
                        version: String = "0.0.1", build: String = "1",
                        includeExtraFile: Bool = false) throws -> URL {
        try SyntheticBundle.makeApp(in: root, name: name, identifier: identifier,
                                    version: version, build: build,
                                    includeExtraFile: includeExtraFile)
    }

    static func write(_ data: Data, to url: URL) throws {
        try SyntheticBundle.write(data, to: url)
    }

    static func sha256(_ url: URL) throws -> String {
        try SyntheticBundle.sha256(url)
    }

    static func patchedLanguageServer() -> String {
        SyntheticBundle.patchedLanguageServer()
    }
}

enum ProfileFixtures {
    static func target(path: String, original: String, expected: String,
                       operations: [ProfileOperation]) -> ProfileTarget {
        ProfileTarget(path: path, originalSHA256: original, expectedSHA256: expected,
                      expectedMode: nil, operations: operations)
    }

    /// A syntactically valid target used where only the profile shape matters.
    static let testTargets: [ProfileTarget] = [
        target(path: "Contents/Resources/bin/language_server",
               original: String(repeating: "a", count: 64),
               expected: String(repeating: "b", count: 64),
               operations: [replacement(from: "a", to: "b")])
    ]

    static func replacement(from: String, to: String, occurrences: Int? = nil) -> ProfileOperation {
        ProfileOperation(op: .replaceEqualLength, from: from, to: to, occurrences: occurrences)
    }

    static func profile(id: String = "test-fixture-profile",
                        version: String = "0.0.1", build: String = "1",
                        architectures: [String] = ["arm64", "x86_64"],
                        targets: [ProfileTarget],
                        allowed: [ProfileOperation.Kind] = [.replaceEqualLength, .setPosixPermissions],
                        schema: Int = 1,
                        appType: ProfileAppType = .synthetic) -> CompatibilityProfile {
        CompatibilityProfile(schemaVersion: schema, id: id, displayName: "Fixture profile",
                             appType: appType, clientVersion: version, clientBuild: build,
                             architectures: architectures, allowedOperations: allowed,
                             conditions: ProfileConditions(minimumMacOS: "14.0",
                                                           requiresValidGoogleSignature: false,
                                                           requiresProcessesStopped: true,
                                                           notes: "test"),
                             backup: ProfileBackupRule(required: true, scope: "bundle"),
                             verification: ProfileVerificationRule(recomputeHashes: true,
                                                                   expectedSignature: "any"),
                             rollback: ProfileRollbackRule(strategy: "restoreBackup"),
                             testStatus: ProfileTestStatus(state: "synthetic", verifiedOn: [],
                                                           notes: "test"),
                             targets: targets)
    }
}
