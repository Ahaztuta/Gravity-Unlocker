import CryptoKit
import Foundation
import Testing
@testable import GravityCore

/// One fixture bundle plus everything a test needs to drive it.
///
/// The directory is a stored property so that it outlives the individual
/// assertions; a discarded tuple would deallocate it and delete the fixture.
final class FixtureContext {
    let directory: TemporaryDirectory
    let app: URL
    let installation: Installation
    let store: BackupManager
    let catalog: ProfileCatalog
    let profile: CompatibilityProfile

    init(label: String, extra: Bool = false, expectedOverride: String? = nil,
         version: String = "0.0.1") throws {
        directory = try TemporaryDirectory(label)
        app = try SyntheticFixture.makeApp(in: directory.url, version: version, includeExtraFile: extra)
        installation = try AppDiscovery.inspect(app)
        store = BackupManager(root: directory.url.appending(path: "Backups", directoryHint: .isDirectory))
        profile = try Self.profile(for: app, extra: extra, expectedOverride: expectedOverride,
                                   version: version)
        catalog = ProfileCatalog(profiles: [profile])
    }

    static let extraPatchedSHA256: String = {
        let data = Data(SyntheticFixture.extraFile.replacingOccurrences(of: "false", with: "true ").utf8)
        return SHA256Hex.digest(data)
    }()

    static func profile(for app: URL, extra: Bool, expectedOverride: String? = nil,
                        version: String = "0.0.1") throws -> CompatibilityProfile {
        let languageTarget = ProfileFixtures.target(
            path: "Contents/Resources/bin/language_server",
            original: try FileIntegrity.sha256(app.appending(path: "Contents/Resources/bin/language_server")),
            expected: expectedOverride ?? SyntheticFixture.languageServerPatchedSHA256,
            operations: [ProfileFixtures.replacement(from: "ineligible", to: "inexigible", occurrences: 1),
                         ProfileFixtures.replacement(from: "https_proxy", to: "AG_LS_PROXY", occurrences: 1)])
        var targets = [languageTarget]
        if extra {
            targets.append(ProfileFixtures.target(
                path: "Contents/Resources/app.js",
                original: try FileIntegrity.sha256(app.appending(path: "Contents/Resources/app.js")),
                expected: extraPatchedSHA256,
                operations: [ProfileFixtures.replacement(from: "false", to: "true ", occurrences: 1)]))
        }
        return ProfileFixtures.profile(version: version, targets: targets)
    }

    var languageServer: URL { app.appending(path: "Contents/Resources/bin/language_server") }

    func hash() throws -> String { try FileIntegrity.sha256(languageServer) }

    func transaction(_ configuration: TransactionConfiguration = .synthetic) -> PatchTransaction {
        PatchTransaction(catalog: catalog, store: store, configuration: configuration)
    }
}

@Suite("Profile resolution")
struct ResolverTests {
    @Test("A pristine fixture resolves to an available profile")
    func resolvesAvailable() throws {
        let fixture = try FixtureContext(label: "resolve")
        let assessment = ProfileResolver.assess(fixture.installation, catalog: fixture.catalog)
        #expect(assessment.state == .available)
        #expect(assessment.profile != nil)
        #expect(assessment.targets.allSatisfy { $0.matchesOriginal })
    }

    @Test("A patched fixture resolves to an applied profile")
    func resolvesApplied() throws {
        let fixture = try FixtureContext(label: "applied")
        try SyntheticFixture.write(Data(SyntheticFixture.patchedLanguageServer().utf8), to: fixture.languageServer)
        #expect(ProfileResolver.assess(fixture.installation, catalog: fixture.catalog).state == .applied)
    }

    @Test("Half-patched files resolve to a partial installation")
    func resolvesPartial() throws {
        let fixture = try FixtureContext(label: "partial", extra: true)
        try SyntheticFixture.write(Data(SyntheticFixture.patchedLanguageServer().utf8), to: fixture.languageServer)
        #expect(ProfileResolver.assess(fixture.installation, catalog: fixture.catalog).state == .partial)
    }

    @Test("Unknown bytes resolve to an integrity mismatch")
    func resolvesIntegrityMismatch() throws {
        let fixture = try FixtureContext(label: "mismatch")
        try SyntheticFixture.write(Data(SyntheticFixture.languageServer.replacingOccurrences(
            of: "gate=ineligible", with: "gate=eligiblexx").utf8), to: fixture.languageServer)
        #expect(ProfileResolver.assess(fixture.installation, catalog: fixture.catalog).state == .integrityMismatch)
    }

    @Test("Another client version resolves to no profile")
    func resolvesUnknownVersion() throws {
        let fixture = try FixtureContext(label: "unknown")
        let other = ProfileCatalog(profiles: [try FixtureContext.profile(for: fixture.app, extra: false,
                                                                         version: "9.9.9")])
        #expect(ProfileResolver.assess(fixture.installation, catalog: other).state == .noProfile)
    }

    @Test("Another architecture resolves to no profile")
    func resolvesUnknownArchitecture() throws {
        let fixture = try FixtureContext(label: "arch")
        // Simulate an installation whose architecture the profile does not list.
        let unknown = Installation(url: fixture.installation.url, identifier: fixture.installation.identifier,
                                   name: fixture.installation.name, version: fixture.installation.version,
                                   build: fixture.installation.build, executable: fixture.installation.executable,
                                   architectures: ["mips"], components: fixture.installation.components)
        #expect(ProfileResolver.assess(unknown, catalog: fixture.catalog).state == .noProfile)
        #expect(ProfileResolver.assess(fixture.installation, catalog: fixture.catalog).state == .available)
    }
}

@Suite("Transactional apply")
struct TransactionTests {
    @Test("A dry run changes nothing")
    func dryRunIsReadOnly() async throws {
        let fixture = try FixtureContext(label: "dryrun")
        let before = try fixture.hash()
        let plan = try fixture.transaction().plan(fixture.installation)
        #expect(plan.targets.count == 1)
        #expect(plan.dryRun)
        #expect(try fixture.hash() == before)
        #expect(try fixture.store.backups(for: fixture.installation).isEmpty)
    }

    @Test("Apply writes the expected bytes and keeps a verified original")
    func applyWritesAndBacksUp() async throws {
        let fixture = try FixtureContext(label: "apply")
        let report = try await fixture.transaction().apply(fixture.installation, confirmed: true)
        #expect(report.applied)
        #expect(!report.alreadyApplied)
        #expect(report.backupID != nil)
        let text = try String(decoding: Data(contentsOf: fixture.languageServer), as: UTF8.self)
        #expect(text == SyntheticFixture.patchedLanguageServer())
        #expect(report.steps.contains { $0.step == .commit && $0.status == .completed })
        #expect(report.steps.contains { $0.step == .verifyFinal && $0.status == .completed })

        let backups = try fixture.store.backups(for: fixture.installation)
        #expect(backups.count == 1)
        let id = try #require(backups.first?.id)
        let original = fixture.store.root.appending(path: id)
            .appending(path: "Original.app/Contents/Resources/bin/language_server")
        #expect(try String(decoding: Data(contentsOf: original), as: UTF8.self) == SyntheticFixture.languageServer)
        #expect(ProfileResolver.assess(fixture.installation, catalog: fixture.catalog).state == .applied)
    }

    @Test("Applying an active profile again writes nothing and keeps the original backup")
    func applyIsIdempotent() async throws {
        let fixture = try FixtureContext(label: "idempotent")
        _ = try await fixture.transaction().apply(fixture.installation, confirmed: true)
        let backups = try fixture.store.backups(for: fixture.installation)
        let afterFirst = try fixture.hash()
        let second = try await fixture.transaction().apply(fixture.installation, confirmed: true)
        #expect(second.alreadyApplied)
        #expect(!second.applied)
        #expect(try fixture.hash() == afterFirst)
        #expect(try fixture.store.backups(for: fixture.installation).count == backups.count)
        #expect(second.steps.allSatisfy { $0.status != .failed })
    }

    @Test("Apply without confirmation refuses and writes nothing")
    func applyNeedsConfirmation() async throws {
        let fixture = try FixtureContext(label: "confirm")
        let before = try fixture.hash()
        await #expect(throws: (any Error).self) {
            try await fixture.transaction().apply(fixture.installation, confirmed: false)
        }
        #expect(try fixture.hash() == before)
        #expect(try fixture.store.backups(for: fixture.installation).isEmpty)
    }

    @Test("A staged result that does not match the profile never reaches the bundle")
    func stagingMismatchLeavesInstallationUntouched() async throws {
        let fixture = try FixtureContext(label: "stagemismatch",
                                         expectedOverride: String(repeating: "c", count: 64))
        let before = try fixture.hash()
        await #expect(throws: (any Error).self) {
            try await fixture.transaction().apply(fixture.installation, confirmed: true)
        }
        #expect(try fixture.hash() == before)
        // A verified original may already have been taken before staging failed;
        // what matters is that the installation itself is untouched.
        #expect(ProfileResolver.assess(fixture.installation, catalog: fixture.catalog).state == .available)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: fixture.app.deletingLastPathComponent().path)
            .filter { $0.hasPrefix(".gravity-stage-") }
        #expect(leftovers.isEmpty, "staging directory was left behind: \(leftovers)")
    }

    @Test("A failure after the atomic exchange restores the previous bundle")
    func rollbackAfterCommit() async throws {
        let fixture = try FixtureContext(label: "rollback")
        let before = try fixture.hash()
        var configuration = TransactionConfiguration.synthetic
        configuration.failAfterCommitForTesting = true
        await #expect(throws: (any Error).self) {
            try await fixture.transaction(configuration).apply(fixture.installation, confirmed: true)
        }
        #expect(try fixture.hash() == before)
        #expect(ProfileResolver.assess(fixture.installation, catalog: fixture.catalog).state == .available)
    }

    @Test("A partially modified installation is refused, not completed")
    func partialInstallationIsRefused() async throws {
        let fixture = try FixtureContext(label: "partial-refuse", extra: true)
        try SyntheticFixture.write(Data(SyntheticFixture.patchedLanguageServer().utf8), to: fixture.languageServer)
        await #expect(throws: CompatibilityError.self) {
            try await fixture.transaction().apply(fixture.installation, confirmed: true)
        }
    }

    @Test("A second operation on the same installation is refused while the lock is held")
    func parallelOperationIsRefused() async throws {
        let fixture = try FixtureContext(label: "lock")
        let before = try fixture.hash()
        let descriptor = try InstallationLock.acquire(fixture.installation)
        defer { close(descriptor) }
        await #expect(throws: (any Error).self) {
            try await fixture.transaction().apply(fixture.installation, confirmed: true)
        }
        #expect(try fixture.hash() == before)
    }

    @Test("Staging directories left by an interrupted run are removed")
    func staleStageIsRemoved() async throws {
        let fixture = try FixtureContext(label: "stale")
        let stale = fixture.app.deletingLastPathComponent()
            .appending(path: ".gravity-stage-stale", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: stale, withIntermediateDirectories: false)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-7200)],
                                              ofItemAtPath: stale.path)
        _ = try await fixture.transaction().apply(fixture.installation, confirmed: true)
        #expect(!FileManager.default.fileExists(atPath: stale.path))
    }

    @Test("A bundle whose directory is read-only is left untouched")
    func readOnlyDirectoryFailsCleanly() async throws {
        let fixture = try FixtureContext(label: "readonly")
        let parent = fixture.app.deletingLastPathComponent()
        let before = try fixture.hash()
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: parent.path)
        await #expect(throws: (any Error).self) {
            try await fixture.transaction().apply(fixture.installation, confirmed: true)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: parent.path)
        #expect(try fixture.hash() == before)
    }

    @Test("A corrupted backup is detected")
    func corruptedBackupIsDetected() async throws {
        let fixture = try FixtureContext(label: "corrupt")
        let report = try await fixture.transaction().apply(fixture.installation, confirmed: true)
        let id = try #require(report.backupID)
        let payload = fixture.store.root.appending(path: id)
            .appending(path: "Original.app/Contents/Resources/bin/language_server")
        let handle = try FileHandle(forWritingTo: payload)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("corruption".utf8))
        try handle.close()
        #expect(throws: (any Error).self) { try fixture.store.verify(id) }
    }

    @Test("Restoring after an apply returns the original bytes")
    func restoreAfterApply() async throws {
        let fixture = try FixtureContext(label: "restore")
        let before = try fixture.hash()
        let report = try await fixture.transaction().apply(fixture.installation, confirmed: true)
        let id = try #require(report.backupID)
        let result = try fixture.store.restore(id, to: fixture.installation, confirmed: true,
                                               requireGoogleSignature: false)
        #expect(result.changed)
        #expect(try fixture.hash() == before)
        #expect(ProfileResolver.assess(fixture.installation, catalog: fixture.catalog).state == .available)
    }
}

/// Small SHA-256 helper for fixture expectations.
enum SHA256Hex {
    static func digest(_ data: Data) -> String {
        var hash = SHA256()
        hash.update(data: data)
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
