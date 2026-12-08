import Foundation
import Testing
@testable import GravityCore

/// Builds one fixture plus the catalogue and backup store that go with it.
private struct PreflightFixture {
    let directory: TemporaryDirectory
    let app: Installation
    let catalog: ProfileCatalog
    let store: BackupManager

    init(version: String = "0.0.1", catalogVersion: String? = nil, extra: Bool = false) throws {
        directory = try TemporaryDirectory("preflight")
        let url = try SyntheticBundle.makeApp(in: directory.url, version: version, includeExtraFile: extra)
        app = try AppDiscovery.inspect(url)
        let profile = try SyntheticBundle.profile(for: url, version: catalogVersion ?? version,
                                                  includeExtraFile: extra)
        catalog = ProfileCatalog(profiles: [profile])
        store = BackupManager(root: directory.url.appending(path: "Backups", directoryHint: .isDirectory))
    }
}

@Suite("Permissions")
struct PermissionTests {
    @Test("A writable fixture reports App Management as granted")
    func writableFixtureIsGranted() throws {
        let fixture = try PreflightFixture()
        let statuses = Permissions.assess(app: fixture.app)
        let management = try #require(statuses.first { $0.kind == .appManagement })
        #expect(management.state == .granted)
        #expect(management.remedy == nil)
    }

    @Test("A denied probe names the App Management switch and nothing else")
    func deniedProbeNamesTheSwitch() throws {
        let fixture = try PreflightFixture()
        let probe = PermissionProbe(probe: { _ in .denied(EPERM) }, isWritable: { _ in true })
        let statuses = Permissions.assess(app: fixture.app, probe: probe)
        let management = try #require(statuses.first { $0.kind == .appManagement })
        #expect(management.state == .denied)
        #expect(management.remedy?.contains("Управление приложениями") == true)
        #expect(Preflight.action(for: .appManagement) == .openAppManagement)
    }

    @Test("Full Disk Access is declared not required instead of requested")
    func fullDiskAccessIsNotRequired() throws {
        let fixture = try PreflightFixture()
        let statuses = Permissions.assess(app: fixture.app)
        let full = try #require(statuses.first { $0.kind == .fullDiskAccess })
        #expect(full.state == .notRequired)
        #expect(full.remedy == nil)
    }

    @Test("A missing Info.plist is unknown, not a permission failure")
    func missingInfoPlistIsUnknown() throws {
        let fixture = try PreflightFixture()
        let probe = PermissionProbe(probe: { _ in .missing }, isWritable: { _ in true })
        let statuses = Permissions.assess(app: fixture.app, probe: probe)
        #expect(statuses.first { $0.kind == .appManagement }?.state == .unknown)
    }

    @Test("Protected home folders are recognised")
    func protectedFolders() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        #expect(Permissions.protectedFolder(of: home.appending(path: "Desktop/Antigravity.app")) == "Рабочий стол")
        #expect(Permissions.protectedFolder(of: home.appending(path: "Documents/Antigravity.app")) == "Документы")
        #expect(Permissions.protectedFolder(of: home.appending(path: "Downloads/Antigravity.app")) == "Загрузки")
        #expect(Permissions.protectedFolder(of: URL(fileURLWithPath: "/Applications/Antigravity.app")) == nil)
    }

    @Test("A permission error on the Desktop points at Files and Folders, not App Management")
    func guidanceMatchesLocation() {
        let path = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Desktop/Antigravity.app")
        let text = UserFacingError.describe(POSIXError(.EPERM), path: path)
        #expect(text.contains("Файлы и папки"))
        #expect(!text.contains("Управление приложениями"))
    }

    @Test("A permission error inside /Applications keeps the App Management advice")
    func guidanceForApplications() {
        let text = UserFacingError.describe(POSIXError(.EPERM),
                                            path: URL(fileURLWithPath: "/Applications/Antigravity.app"))
        #expect(text.contains("Управление приложениями"))
    }
}

@Suite("Preflight")
struct PreflightTests {
    @Test("A healthy fixture is ready, with warnings but without blockers")
    func healthyFixtureIsReady() throws {
        let fixture = try PreflightFixture()
        let report = Preflight.run(app: fixture.app, catalog: fixture.catalog, store: fixture.store, deep: true)
        #expect(report.blocking.isEmpty, "\(report.blocking.map { "\($0.id): \($0.detail)" })")
        #expect(report.isReady)
        #expect(report.checks.contains { $0.id == "profile" && $0.status == .passed })
        #expect(report.checks.contains { $0.id == "backups" && $0.status == .passed })
        #expect(report.permissions.contains { $0.kind == .appManagement && $0.state == .granted })
    }

    @Test("The passive report never probes the file system for permission")
    func passiveReportDoesNotProbe() throws {
        let fixture = try PreflightFixture()
        let report = Preflight.run(app: fixture.app, catalog: fixture.catalog, store: fixture.store, deep: false)
        #expect(report.permissions.isEmpty)
        #expect(!report.checks.contains { $0.id == "permission" })
    }

    @Test("A denied probe becomes a blocking check with an action")
    func deniedProbeBlocks() throws {
        let fixture = try PreflightFixture()
        let probe = PermissionProbe(probe: { _ in .denied(EPERM) }, isWritable: { _ in true })
        let report = Preflight.run(app: fixture.app, catalog: fixture.catalog, store: fixture.store,
                                   deep: true, probe: probe)
        let check = try #require(report.blocking.first { $0.id == "permission" })
        #expect(check.action == .openAppManagement)
        #expect(report.deniedPermission != nil)
        #expect(!report.isReady)
    }

    @Test("No selected application is a blocking client check")
    func missingApplicationBlocks() {
        let store = BackupManager(root: FileManager.default.temporaryDirectory
            .appending(path: "gravity-preflight-empty-\(UUID().uuidString)", directoryHint: .isDirectory))
        let report = Preflight.run(app: nil, catalog: ProfileCatalog(), store: store, deep: false)
        #expect(report.blocking.contains { $0.id == "environment.client" })
    }

    @Test("A catalogue loaded from a plain folder is enough for the standalone CLI")
    func plainFolderCatalogueIsEnough() throws {
        let fixture = try PreflightFixture()
        let report = Preflight.run(app: fixture.app, catalog: fixture.catalog, store: fixture.store, deep: false)
        #expect(!report.blocking.contains { $0.id == "environment.resources" })
    }

    @Test("A version without a profile is reported as retry after preparing one")
    func unknownVersionBlocks() throws {
        let fixture = try PreflightFixture(version: "9.9.9", catalogVersion: "0.0.1")
        let report = Preflight.run(app: fixture.app, catalog: fixture.catalog, store: fixture.store, deep: false)
        let profile = try #require(report.blocking.first { $0.id == "profile" })
        #expect(profile.action == .retry)
    }

    @Test("Modified bytes are an integrity failure, not a missing profile")
    func integrityMismatchBlocks() throws {
        let fixture = try PreflightFixture()
        let language = fixture.app.url.appending(path: "Contents/Resources/bin/language_server")
        try SyntheticBundle.write(Data(SyntheticBundle.languageServer.replacingOccurrences(
            of: "gate=ineligible", with: "gate=eligiblexx").utf8), to: language)
        let report = Preflight.run(app: fixture.app, catalog: fixture.catalog, store: fixture.store, deep: false)
        let profile = try #require(report.blocking.first { $0.id == "profile" })
        #expect(profile.detail.contains("не совпадают"))
    }

    @Test("An unwritable backup root blocks before anything is written")
    func unwritableBackupRootBlocks() throws {
        let fixture = try PreflightFixture()
        let parent = fixture.directory.url.appending(path: "Locked", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: parent.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent.path) }
        let store = BackupManager(root: parent.appending(path: "Backups", directoryHint: .isDirectory))
        let report = Preflight.run(app: fixture.app, catalog: fixture.catalog, store: store, deep: false)
        #expect(report.blocking.contains { $0.id == "backups" })
    }

    @Test("An unsigned fixture is a warning, not a blocker")
    func unsignedFixtureIsWarning() throws {
        let fixture = try PreflightFixture()
        let check = Preflight.signatureCheck(app: fixture.app)
        #expect(check.status == .warning)
    }
}

@Suite("Self test")
struct SelfTestTests {
    @Test("The built-in self test applies, verifies, backs up and restores")
    func selfTestPasses() async {
        let report = await SelfTest.run()
        #expect(report.passed, "\(report.message)")
        let ids = Set(report.steps.map(\.id))
        #expect(ids.isSuperset(of: ["fixture", "resolve", "plan", "apply", "verify", "backup", "restore"]))
        #expect(report.steps.allSatisfy { $0.status == .passed })
    }

    @Test("The self test proves that a failure after commit restores the original")
    func selfTestProvesRollback() async {
        let report = await SelfTest.run(failAfterCommit: true)
        #expect(report.passed, "\(report.message)")
        #expect(report.steps.contains { $0.id == "rollback" && $0.status == .passed })
    }

    @Test("The self test leaves no temporary directory behind")
    func selfTestCleansUp() async {
        let report = await SelfTest.run()
        #expect(!FileManager.default.fileExists(atPath: report.workspace))
    }

    @Test("--keep leaves the workspace for inspection and reports where it is")
    func keepWorkspace() async {
        let report = await SelfTest.run(keepWorkspace: true)
        defer { try? FileManager.default.removeItem(atPath: report.workspace) }
        #expect(FileManager.default.fileExists(atPath: report.workspace))
        #expect(report.workspace.contains("gravity-selftest-"))
    }
}

@Suite("Launch check")
struct LaunchCheckTests {
    private func assemble(in directory: URL) throws -> URL {
        let app = directory.appending(path: "GravityUnlocker.app", directoryHint: .isDirectory)
        let contents = app.appending(path: "Contents", directoryHint: .isDirectory)
        let macOS = contents.appending(path: "MacOS", directoryHint: .isDirectory)
        let profiles = contents.appending(path: "Resources/Profiles", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: profiles, withIntermediateDirectories: true)
        let metadata: [String: Any] = [
            "CFBundleIdentifier": "local.gravityunlocker",
            "CFBundleExecutable": "GravityUnlocker",
            "CFBundleShortVersionString": GravityVersion.fallback,
            "CFBundleVersion": GravityVersion.build,
            "CFBundleName": "GravityUnlocker",
            "CFBundlePackageType": "APPL"
        ]
        let plist = try PropertyListSerialization.data(fromPropertyList: metadata, format: .xml, options: 0)
        try plist.write(to: contents.appending(path: "Info.plist"))
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"),
                                         to: macOS.appending(path: "GravityUnlocker"))
        let profile = try SyntheticBundle.profile(for: try SyntheticBundle.makeApp(in: directory))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(profile).write(to: profiles.appending(path: "synthetic.json"))
        try CodeSigner.signBundleAdHoc(app)
        return app
    }

    @Test("A signed bundle with resources passes every launch check")
    func signedBundlePasses() throws {
        let directory = try TemporaryDirectory("launch")
        let app = try assemble(in: directory.url)
        let bundle = try #require(Bundle(url: app))
        let catalog = ProfileCatalog.load(directories: [app.appending(path: "Contents/Resources/Profiles")])
        let report = LaunchCheck.run(bundle: bundle, catalog: catalog)
        #expect(report.passed, "\(report.failures.map { "\($0.id): \($0.detail)" })")
        #expect(report.checks.contains { $0.id == "resources" && $0.status == .passed })
        #expect(report.checks.contains { $0.id == "catalogue" && $0.status == .passed })
    }

    @Test("A bundle without its profile resources fails loudly instead of crashing")
    func missingResourcesFail() throws {
        let directory = try TemporaryDirectory("launch-empty")
        let app = try assemble(in: directory.url)
        try FileManager.default.removeItem(at: app.appending(path: "Contents/Resources/Profiles"))
        let bundle = try #require(Bundle(url: app))
        let report = LaunchCheck.run(bundle: bundle, catalog: ProfileCatalog())
        #expect(!report.passed)
        #expect(report.failures.contains { $0.id == "resources" })
        #expect(report.failures.contains { $0.id == "catalogue" })
    }

    @Test("A bare executable is not presented as a launchable application")
    func bareExecutableFails() {
        let report = LaunchCheck.run(bundle: Bundle(url: URL(fileURLWithPath: "/usr/bin")) ?? .main,
                                     catalog: ProfileCatalog())
        #expect(!report.passed)
        #expect(report.failures.contains { $0.id == "bundle" })
    }
}

@Suite("Version")
struct VersionTests {
    @Test("The fallback version matches the shipped Info.plist")
    func fallbackMatchesInfoPlist() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appending(path: "Resources/Info.plist"))
        let plist = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        #expect(plist["CFBundleShortVersionString"] as? String == GravityVersion.fallback)
    }
}

@Suite("Stale profile")
struct StaleProfileTests {
    @Test("A mismatched profile on an unmodified client is not called a foreign change")
    func mismatchExplainsItself() throws {
        let fixture = try PreflightFixture()
        let stale = try SyntheticBundle.profile(for: fixture.app.url)
        let mismatched = CompatibilityProfile(
            schemaVersion: stale.schemaVersion, id: stale.id, displayName: stale.displayName,
            appType: stale.appType, clientVersion: stale.clientVersion, clientBuild: stale.clientBuild,
            architectures: stale.architectures, allowedOperations: stale.allowedOperations,
            conditions: stale.conditions, backup: stale.backup, verification: stale.verification,
            rollback: stale.rollback, testStatus: stale.testStatus,
            targets: stale.targets.map {
                ProfileTarget(path: $0.path, originalSHA256: String(repeating: "a", count: 64),
                              expectedSHA256: $0.expectedSHA256, expectedMode: $0.expectedMode,
                              operations: $0.operations)
            })
        let check = Preflight.profileCheck(app: fixture.app, catalog: ProfileCatalog(profiles: [mismatched]))
        // The fixture is not Google-signed, so the remedy must stay "restore or
        // reinstall" — the re-derive advice is reserved for a signed client.
        #expect(check.status == .failure)
        #expect(check.remedy?.contains("Переустановите") == true || check.remedy?.contains("Верните оригинал") == true)
    }

    @Test("A profile built from another binary of the same version is replaced by a fresh derive")
    func rederiveFixesMismatch() throws {
        let fixture = try PreflightFixture()
        // Simulate a profile that describes a different build of the same version.
        let stale = try SyntheticBundle.profile(for: fixture.app.url)
        let mismatched = CompatibilityProfile(
            schemaVersion: stale.schemaVersion, id: stale.id, displayName: stale.displayName,
            appType: stale.appType, clientVersion: stale.clientVersion, clientBuild: stale.clientBuild,
            architectures: stale.architectures, allowedOperations: stale.allowedOperations,
            conditions: stale.conditions, backup: stale.backup, verification: stale.verification,
            rollback: stale.rollback, testStatus: stale.testStatus,
            targets: stale.targets.map {
                ProfileTarget(path: $0.path, originalSHA256: String(repeating: "a", count: 64),
                              expectedSHA256: $0.expectedSHA256, expectedMode: $0.expectedMode,
                              operations: $0.operations)
            })
        let catalog = ProfileCatalog(profiles: [mismatched])
        #expect(ProfileResolver.assess(fixture.app, catalog: catalog).state == .integrityMismatch)

        let derived = try ProfileDeriver.derive(from: fixture.app,
                                                rule: DerivationRule(literal: "ineligible", replacement: "inexigible"))
        let repaired = ProfileCatalog(profiles: [derived.profile])
        #expect(ProfileResolver.assess(fixture.app, catalog: repaired).state == .available)
    }
}
