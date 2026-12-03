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

/// Builds the same synthetic bundle the shipped profile describes.
///
/// The bytes are fixed so the SHA-256 values in
/// `Resources/Profiles/synthetic-desktop-demo.json` are reproducible; the test
/// that compares them is what keeps the profile and the fixture in step.
enum SyntheticFixture {
    static let languageServer = "#!/bin/sh\n"
        + "# synthetic language-server stand-in for the Gravity Unlocker profile tests\n"
        + "gate=ineligible\n"
        + "proxy=https_proxy\n"
        + "echo \"$gate $proxy\"\n"

    static let languageServerSHA256 = "461eb39c1a58cea3a79b1dcecd5df958e9088529627e130f2240c4dff2bad614"
    static let languageServerPatchedSHA256 = "8f2123902636471cd10476f5d66f48abe71dca6c9b12d48fc3506074a1d06521"

    static let extraFile = "{\"isEligible\":false,\"note\":\"synthetic fixture\"}\n"

    @discardableResult
    static func makeApp(in root: URL, name: String = "Fixture",
                        identifier: String = "com.google.antigravity",
                        version: String = "0.0.1", build: String = "1",
                        includeExtraFile: Bool = false) throws -> URL {
        let app = root.appending(path: "\(name).app", directoryHint: .isDirectory)
        let contents = app.appending(path: "Contents", directoryHint: .isDirectory)
        let macOS = contents.appending(path: "MacOS", directoryHint: .isDirectory)
        let bin = contents.appending(path: "Resources/bin", directoryHint: .isDirectory)
        for directory in [macOS, bin] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let metadata: [String: Any] = [
            "CFBundleIdentifier": identifier,
            "CFBundleExecutable": "fixture",
            "CFBundleShortVersionString": version,
            "CFBundleVersion": build,
            "CFBundleName": name
        ]
        let plist = try PropertyListSerialization.data(fromPropertyList: metadata, format: .xml, options: 0)
        try plist.write(to: contents.appending(path: "Info.plist"))
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"),
                                         to: macOS.appending(path: "fixture"))
        try write(Data(languageServer.utf8), to: bin.appending(path: "language_server"))
        if includeExtraFile {
            try write(Data(extraFile.utf8), to: contents.appending(path: "Resources/app.js"))
        }
        return app
    }

    static func write(_ data: Data, to url: URL) throws {
        try data.write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    static func sha256(_ url: URL) throws -> String {
        try FileIntegrity.sha256(url)
    }

    static func patchedLanguageServer() -> String {
        languageServer.replacingOccurrences(of: "ineligible", with: "inexigible")
            .replacingOccurrences(of: "https_proxy", with: "AG_LS_PROXY")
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
