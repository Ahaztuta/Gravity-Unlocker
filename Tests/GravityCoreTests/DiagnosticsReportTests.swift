import Foundation
import Testing
@testable import GravityCore

@Suite("Environment and problem reporting")
struct DiagnosticsReportTests {
    @Test("Missing Antigravity is reported with a way out")
    func missingClient() throws {
        let directory = try TemporaryDirectory("env-client")
        let store = BackupManager(root: directory.url.appending(path: "b"))
        let issues = EnvironmentCheck.run(app: nil, catalog: ProfileCatalog(profiles: []), store: store)
        #expect(issues.contains { $0.kind == .client })
        #expect(issues.allSatisfy { !$0.advice.isEmpty })
    }

    @Test("A healthy fixture produces no blocking issues")
    func healthyFixture() throws {
        let fixture = try FixtureContext(label: "env-healthy")
        let issues = EnvironmentCheck.run(app: fixture.installation, catalog: fixture.catalog,
                                          store: fixture.store)
        #expect(!issues.contains { $0.kind == .client })
        #expect(!issues.contains { $0.kind == .permissions })
        #expect(!issues.contains { $0.kind == .tools })
    }

    @Test("A rejected catalogue file is surfaced")
    func rejectsBrokenCatalogue() throws {
        let directory = try TemporaryDirectory("env-catalog")
        try Data("{ not json".utf8).write(to: directory.url.appending(path: "broken.json"))
        let catalog = ProfileCatalog.load(directories: [directory.url])
        let issues = EnvironmentCheck.run(app: nil, catalog: catalog,
                                          store: BackupManager(root: directory.url.appending(path: "b")))
        #expect(issues.contains { $0.kind == .catalogue })
    }

    @Test("Technical failures become instructions")
    func mapsErrors() {
        let permission = NSError(domain: NSPOSIXErrorDomain, code: 1,
                                 userInfo: [NSLocalizedDescriptionKey: "Operation not permitted"])
        #expect(UserFacingError.describe(permission).contains("Управление приложениями"))

        let space = NSError(domain: NSPOSIXErrorDomain, code: 28,
                            userInfo: [NSLocalizedDescriptionKey: "No space left on device"])
        #expect(UserFacingError.describe(space).contains("места"))

        let busy = GravityError.message("Another operation is using this installation.")
        #expect(UserFacingError.describe(busy).contains("другая операция"))

        let unsupported = CompatibilityError.unsupportedVersion(version: "9.9", build: "9", detail: "x")
        #expect(UserFacingError.describe(unsupported).contains("9.9"))
    }

    @Test("A permission refusal is recognised so the settings pane can be opened")
    func detectsPermissionFailure() {
        let posix = POSIXError(.EPERM)
        #expect(UserFacingError.isPermissionFailure(posix))
        let message = GravityError.message("Operation not permitted")
        #expect(UserFacingError.isPermissionFailure(message))
        let other = GravityError.message("No such file")
        #expect(!UserFacingError.isPermissionFailure(other))
    }

    @Test("A problem report carries state but no secrets")
    func reportHasNoSecrets() throws {
        let audit = AuditLog(directory: try TemporaryDirectory("env-report").url, minimumLevel: .debug)
        audit.write(.info, "apply", "Authorization: Bearer ya29.secret")
        let report = ProblemReport.make(app: nil, appVersion: "1.0.2", appBuild: "102",
                                        signature: nil, gatekeeper: nil,
                                        assessment: .empty, patchStatus: "notApplied",
                                        environment: [], catalog: ProfileCatalog(),
                                        audit: audit.records())
        let text = String(decoding: try ProblemReport.json(report), as: UTF8.self)
        #expect(text.contains("1.0.2"))
        #expect(!text.contains("ya29.secret"))
        #expect(!text.contains("<redacted>") == false || !text.contains("secret"))
    }

    @Test("The catalogue directory is found without Bundle.module")
    func catalogueLookupDoesNotTrap() {
        // The call itself is the assertion: the previous implementation called
        // fatalError when the resource bundle was not where it expected it.
        let directories = ProfileCatalog.defaultDirectories()
        #expect(!directories.isEmpty)
    }
}
