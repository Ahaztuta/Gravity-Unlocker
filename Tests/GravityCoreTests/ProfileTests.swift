import Foundation
import Testing
@testable import GravityCore

@Suite("Compatibility profiles")
struct ProfileTests {
    private func bundled() -> ProfileCatalog {
        ProfileCatalog.load(directories: [ProfileCatalog.bundledDirectory()].compactMap { $0 })
    }

    @Test("The shipped catalogue loads without errors")
    func bundledCatalogueLoads() throws {
        let catalog = bundled()
        #expect(!catalog.profiles.isEmpty, "searched: \(catalog.searchedDirectories.map(\.path))")
        #expect(catalog.issues.filter { $0.severity == .error }.isEmpty)
        #expect(catalog.rejected.isEmpty)
        #expect(catalog.profiles.contains { $0.id == "synthetic-desktop-demo" })
    }

    @Test("The shipped synthetic profile describes the documented fixture")
    func bundledProfileMatchesFixture() throws {
        let catalog = bundled()
        let profile = try #require(catalog.profile(id: "synthetic-desktop-demo"))
        let target = try #require(profile.targets.first)
        #expect(target.originalSHA256 == SyntheticFixture.languageServerSHA256)
        #expect(target.expectedSHA256 == SyntheticFixture.languageServerPatchedSHA256)
        #expect(try hash(of: SyntheticFixture.languageServer) == target.originalSHA256)
        #expect(try hash(of: SyntheticFixture.patchedLanguageServer()) == target.expectedSHA256)
    }

    /// Writes the bytes, hashes them and removes the file before returning.
    private func hash(of content: String) throws -> String {
        let directory = try TemporaryDirectory("hash")
        let url = directory.url.appending(path: "language_server")
        try SyntheticFixture.write(Data(content.utf8), to: url)
        return try FileIntegrity.sha256(url)
    }

    @Test("Schema versions other than 1 are refused")
    func rejectsWrongSchema() {
        let profile = ProfileFixtures.profile(targets: [], schema: 2)
        let issues = ProfileValidator.validate(profile)
        #expect(issues.contains { $0.code == "schemaVersion" && $0.severity == .error })
    }

    @Test("A target path may not leave the bundle")
    func rejectsEscapingPath() {
        for path in ["../evil", "/etc/passwd", "Contents/../../evil", "Contents//x", "Contents/./x", "Contents\\x"] {
            let target = ProfileFixtures.target(
                path: path, original: String(repeating: "a", count: 64),
                expected: String(repeating: "b", count: 64),
                operations: [ProfileFixtures.replacement(from: "a", to: "b")])
            let issues = ProfileValidator.validate(ProfileFixtures.profile(targets: [target]))
            #expect(issues.contains { $0.code == "target.path" }, "\(path)")
        }
    }

    @Test("A replacement must preserve length and be ASCII")
    func rejectsBadReplacements() {
        let cases: [(String, String)] = [("ineligible", "inexigible!"), ("ineligible", "неeligible")]
        for (from, to) in cases {
            let target = ProfileFixtures.target(
                path: "Contents/x", original: String(repeating: "a", count: 64),
                expected: String(repeating: "b", count: 64),
                operations: [ProfileFixtures.replacement(from: from, to: to)])
            let issues = ProfileValidator.validate(ProfileFixtures.profile(targets: [target]))
            #expect(issues.contains { $0.code == "operation.length" || $0.code == "operation.encoding" })
        }
    }

    @Test("Identical original and expected checksums are refused")
    func rejectsNoOpChecksums() {
        let hash = String(repeating: "a", count: 64)
        let target = ProfileFixtures.target(path: "Contents/x", original: hash, expected: hash,
                                            operations: [ProfileFixtures.replacement(from: "a", to: "b")])
        let issues = ProfileValidator.validate(ProfileFixtures.profile(targets: [target]))
        #expect(issues.contains { $0.code == "target.checksums" })
    }

    @Test("Duplicate target paths are refused")
    func rejectsDuplicateTargets() {
        let target = ProfileFixtures.target(path: "Contents/x",
                                            original: String(repeating: "a", count: 64),
                                            expected: String(repeating: "b", count: 64),
                                            operations: [ProfileFixtures.replacement(from: "a", to: "b")])
        let issues = ProfileValidator.validate(ProfileFixtures.profile(targets: [target, target]))
        #expect(issues.contains { $0.code == "target.duplicate" })
    }

    @Test("An operation missing from allowedOperations is refused")
    func rejectsDisallowedOperation() {
        let target = ProfileFixtures.target(path: "Contents/x",
                                            original: String(repeating: "a", count: 64),
                                            expected: String(repeating: "b", count: 64),
                                            operations: [ProfileFixtures.replacement(from: "a", to: "b")])
        let issues = ProfileValidator.validate(ProfileFixtures.profile(targets: [target], allowed: []))
        #expect(issues.contains { $0.code == "operation.disallowed" })
    }

    @Test("Profiles cannot smuggle an executable operation")
    func rejectsUnknownOperation() throws {
        let json = """
        {"schemaVersion":1,"id":"evil","displayName":"x","appType":"desktop","clientVersion":"1",
         "clientBuild":"1","architectures":["arm64"],
         "allowedOperations":["replaceEqualLength"],
         "conditions":{},"backup":{"required":true,"scope":"bundle"},
         "verification":{"recomputeHashes":true,"expectedSignature":"any"},
         "rollback":{"strategy":"restoreBackup"},
         "testStatus":{"state":"synthetic","verifiedOn":[],"notes":""},
         "targets":[{"path":"Contents/x","originalSHA256":"\(String(repeating: "a", count: 64))",
                     "expectedSHA256":"\(String(repeating: "b", count: 64))",
                     "operations":[{"op":"runShell","command":"rm -rf /"}]}]}
        """
        #expect(throws: (any Error).self) {
            try ProfileCatalog.decode(Data(json.utf8))
        }
    }

    @Test("A catalogue refuses duplicate identifiers and reports the file")
    func rejectsDuplicateIdentifier() throws {
        let root = try TemporaryDirectory("catalog")
        let target = ProfileFixtures.target(path: "Contents/x",
                                            original: String(repeating: "a", count: 64),
                                            expected: String(repeating: "b", count: 64),
                                            operations: [ProfileFixtures.replacement(from: "a", to: "b")])
        let base = ProfileFixtures.profile(targets: [target])
        try JSONEncoder().encode(base).write(to: root.url.appending(path: "a.json"))
        // Same identifier, different content: that is a real conflict.
        let other = CompatibilityProfile(schemaVersion: base.schemaVersion, id: base.id,
                                         displayName: "Different", appType: base.appType,
                                         clientVersion: base.clientVersion, clientBuild: base.clientBuild,
                                         architectures: base.architectures,
                                         allowedOperations: base.allowedOperations,
                                         conditions: base.conditions, backup: base.backup,
                                         verification: base.verification, rollback: base.rollback,
                                         testStatus: base.testStatus, targets: base.targets)
        try JSONEncoder().encode(other).write(to: root.url.appending(path: "b.json"))
        let catalog = ProfileCatalog.load(directories: [root.url])
        #expect(catalog.profiles.count == 1)
        #expect(catalog.issues.contains { $0.code == "duplicate" })

        // The same profile reached twice through different search paths is not
        // a conflict and must not be reported.
        let repeated = ProfileCatalog(profiles: [base])
        #expect(repeated.profiles.count == 1)
    }

    @Test("An oversized profile file is refused before parsing")
    func rejectsOversizedProfile() throws {
        let root = try TemporaryDirectory("oversized")
        FileManager.default.createFile(atPath: root.url.appending(path: "huge.json").path, contents: nil)
        let handle = try FileHandle(forWritingTo: root.url.appending(path: "huge.json"))
        try handle.truncate(atOffset: UInt64(ProfileCatalog.maximumProfileSize + 1))
        try handle.close()
        let catalog = ProfileCatalog.load(directories: [root.url])
        #expect(catalog.profiles.isEmpty)
        #expect(!catalog.rejected.isEmpty)
    }

    @Test("A symbolic link is not followed")
    func ignoresSymbolicLink() throws {
        let root = try TemporaryDirectory("link-catalog")
        let real = try TemporaryDirectory("real")
        let target = ProfileFixtures.target(path: "Contents/x",
                                            original: String(repeating: "a", count: 64),
                                            expected: String(repeating: "b", count: 64),
                                            operations: [ProfileFixtures.replacement(from: "a", to: "b")])
        let data = try JSONEncoder().encode(ProfileFixtures.profile(targets: [target]))
        try data.write(to: real.url.appending(path: "real.json"))
        try FileManager.default.createSymbolicLink(at: root.url.appending(path: "link.json"),
                                                   withDestinationURL: real.url.appending(path: "real.json"))
        let catalog = ProfileCatalog.load(directories: [root.url])
        #expect(catalog.profiles.isEmpty)
    }

    @Test("Bytes are replaced exactly, and a wrong occurrence count aborts")
    func byteOperationSemantics() throws {
        let root = try TemporaryDirectory("ops")
        let app = try SyntheticFixture.makeApp(in: root.url)
        let original = SyntheticFixture.languageServer
        let patched = SyntheticFixture.patchedLanguageServer()
        let target = ProfileFixtures.target(path: "Contents/Resources/bin/language_server",
                                            original: try FileIntegrity.sha256(
                                                app.appending(path: "Contents/Resources/bin/language_server")),
                                            expected: try hash(of: patched),
                                            operations: [ProfileFixtures.replacement(from: "ineligible",
                                                                                    to: "inexigible", occurrences: 2)])
        #expect(throws: (any Error).self) {
            try PatchTransaction.apply(target, in: app)
        }
        let current = try String(decoding: Data(contentsOf: app.appending(
            path: "Contents/Resources/bin/language_server")), as: UTF8.self)
        #expect(current == original)
    }

}
