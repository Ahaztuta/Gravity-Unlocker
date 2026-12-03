import CryptoKit
import Foundation
import Testing
@testable import GravityCore

@Suite("Regional availability")
struct RegionalTests {
    @Test("Only the documented regional message is treated as a region block")
    func regional400VersusOther400() {
        #expect(RegionalDiagnostics.classifyHTTP(status: 400, body: "User location is not supported for the API use.")
                == .regionBlocked)
        #expect(RegionalDiagnostics.classifyHTTP(status: 400, body: "INVALID_ARGUMENT: bad request") == nil)
        #expect(RegionalDiagnostics.classifyHTTP(status: 400, body: "FAILED_PRECONDITION: something else") == nil)
    }

    @Test("Account, quota and authorization statuses are not folded into the region")
    func otherStatuses() {
        #expect(RegionalDiagnostics.classifyHTTP(status: 401, body: "") == .authorizationRequired)
        #expect(RegionalDiagnostics.classifyHTTP(status: 403, body: "\"reason\": \"unsupported_location\"") == .regionBlocked)
        #expect(RegionalDiagnostics.classifyHTTP(status: 403, body: "PERMISSION_DENIED") == .accountRestricted)
        #expect(RegionalDiagnostics.classifyHTTP(status: 429, body: "") == .quotaExhausted)
        #expect(RegionalDiagnostics.classifyHTTP(status: 503, body: "") == nil)
    }

    @Test("A completed answer requires both client log markers")
    func positiveEvidence() {
        #expect(RegionalDiagnostics.classify("streamGenerateContent … ResponseID: abc") == .confirmedAvailable)
        #expect(RegionalDiagnostics.classify("streamGenerateContent finished") == nil)
        #expect(RegionalDiagnostics.classify("ResponseID: abc") == nil)
        #expect(RegionalDiagnostics.classify("status 200 OK") == nil)
    }

    @Test("A reachable socket never confirms the service")
    func reachabilityIsNotAccess() {
        let network = NetworkReport(observedAt: .now, internetPath: true, activeInterfaces: ["en0", "utun6"],
                                    vpnInterfaces: ["utun6"],
                                    endpoints: [EndpointResult(
                                        host: "daily-cloudcode-pa.googleapis.com",
                                        dns: ProbeResult(success: true, milliseconds: 5, detail: "ok", interfaces: []),
                                        tcp: ProbeResult(success: true, milliseconds: 5, detail: "ok", interfaces: []),
                                        tls: ProbeResult(success: true, milliseconds: 5, detail: "ok", interfaces: []))])
        let report = RegionalDiagnostics.report(app: nil, assessment: .empty, errors: [], network: network)
        #expect(!report.serviceConfirmed)
        #expect(report.availability == .unknown)
        #expect(report.connection.internetPath)
        #expect(report.connection.vpnInterfaces == ["utun6"])
    }

    @Test("A regional log line becomes level B evidence")
    func evidenceForRegion() throws {
        let error = ClientError(category: .region, date: .now, estimatedTime: false, source: "language_server")
        let network = NetworkReport(observedAt: .now, internetPath: true, activeInterfaces: ["en0"],
                                    vpnInterfaces: [], endpoints: [])
        let report = RegionalDiagnostics.report(app: nil, assessment: .empty, errors: [error], network: network)
        #expect(report.availability == .regionBlocked)
        #expect(report.latest?.availability.level == "B")
        #expect(report.guidance.contains { $0.contains("servers") })
    }

    @Test("A changed interface list is reported as a connection change")
    func connectionChange() {
        let first = NetworkReport(observedAt: .now, internetPath: true, activeInterfaces: ["en0"],
                                  vpnInterfaces: [], endpoints: [])
        let second = NetworkReport(observedAt: .now, internetPath: true, activeInterfaces: ["en0", "utun3"],
                                   vpnInterfaces: ["utun3"], endpoints: [])
        let fingerprint = RegionalDiagnostics.fingerprint(of: first)
        let summary = RegionalDiagnostics.connection(from: second, previousFingerprint: fingerprint,
                                                     previousChange: nil)
        #expect(summary.changedSinceLastCheck)
        #expect(summary.lastChange != nil)
        #expect(summary.vpnInterfaces == ["utun3"])
    }

    @Test("Secrets, tokens and e-mail addresses are removed from the journal")
    func redaction() {
        let text = "Authorization: Bearer ya29.a0AfH6SMBsecret access_token=abc123 user@example.com"
        let redacted = AuditLog.redact(text)
        #expect(!redacted.contains("ya29.a0AfH6SMBsecret"))
        #expect(!redacted.contains("abc123"))
        #expect(!redacted.contains("user@example.com"))
        #expect(redacted.contains("<redacted>"))
        #expect(redacted.contains("<email>"))
    }

    @Test("The positive marker is found in a real log file")
    func logAvailability() throws {
        let root = try TemporaryDirectory("availability")
        let file = root.url.appending(path: "language_server.log")
        let stamp = ISO8601DateFormatter().string(from: .now)
        try Data("\(stamp) I streamGenerateContent for model x ResponseID: 42\n".utf8).write(to: file)
        let events = LogMonitor.availabilityEvents(roots: [root.url])
        #expect(events.contains { $0.availability == .confirmedAvailable })
    }
}

@Suite("Operation journal")
struct AuditTests {
    @Test("The journal records levels and never the payload")
    func writesLevels() throws {
        let directory = try TemporaryDirectory("journal")
        let log = AuditLog(directory: directory.url, minimumLevel: .debug)
        log.write(.info, "test.event", "started", fields: ["token": "ya29.secret"])
        log.write(.error, "test.error", "failed")
        let records = log.records()
        #expect(records.count == 2)
        #expect(records.first?.level == "debug" || records.first?.level == "info")
        let text = String(decoding: try Data(contentsOf: log.fileURL), as: UTF8.self)
        #expect(!text.contains("ya29.secret"))
    }

    @Test("A debug record is dropped when the minimum level is info")
    func minimumLevel() throws {
        let directory = try TemporaryDirectory("journal-level")
        let log = AuditLog(directory: directory.url, minimumLevel: .info)
        log.write(.debug, "noise", "nope")
        #expect(log.records().isEmpty)
        log.write(.warning, "important", "yes")
        #expect(log.records().count == 1)
    }

    @Test("The journal rotates instead of growing without bound")
    func rotation() throws {
        let directory = try TemporaryDirectory("journal-rotation")
        let log = AuditLog(directory: directory.url, minimumLevel: .debug, rotateAt: 4_096)
        let payload = String(repeating: "x", count: 256)
        for index in 0..<40 {
            log.write(.info, "event\(index)", payload)
        }
        let rotated = directory.url.appending(path: "gravity.1.log")
        #expect(FileManager.default.fileExists(atPath: rotated.path))
        let size = (try FileManager.default.attributesOfItem(atPath: log.fileURL.path)[.size] as? NSNumber)?.intValue ?? 0
        #expect(size < log.rotateAt)
        // The newest record survives, and the rotated file keeps older ones.
        #expect(log.records().contains { $0.event == "event39" })
        // Older records live in whichever rotated file kept them; the journal
        // retains five generations, so scan all of them.
        let older = (1...AuditLog.retainedFiles).compactMap { index -> String? in
            let url = directory.url.appending(path: "gravity.\(index).log")
            guard let data = try? Data(contentsOf: url) else { return nil }
            return String(decoding: data, as: UTF8.self)
        }.joined()
        #expect(older.contains("event0"))
    }

    @Test("A long message is clipped before redaction")
    func clipping() {
        let huge = String(repeating: "x", count: 50_000)
        let clipped = AuditLog.clip(huge)
        #expect(clipped.count <= AuditLog.maximumMessageLength + 16)
        #expect(clipped.hasSuffix("(truncated)"))
        #expect(AuditLog.clip("short") == "short")
    }
}

@Suite("Update cycle")
struct UpdateTests {
    @Test("A version change is an update, a rebuild is not")
    func changeDetection() {
        let a = ClientFingerprint(version: "1", build: "1", hashes: ["x": "a"])
        let b = ClientFingerprint(version: "2", build: "2", hashes: ["x": "a"])
        let c = ClientFingerprint(version: "1", build: "1", hashes: ["x": "b"])
        #expect(UpdateCycle.compare(previous: a, current: b) == .versionChanged)
        #expect(UpdateCycle.compare(previous: a, current: c) == .componentChanged)
        #expect(UpdateCycle.compare(previous: a, current: a) == .none)
        #expect(UpdateCycle.compare(previous: nil, current: a) == .installed)
    }

    @Test("An unknown version produces Unsupported and no automatic change")
    func unknownVersionIsUnsupported() throws {
        let directory = try TemporaryDirectory("update-unknown")
        let app = try SyntheticFixture.makeApp(in: directory.url, version: "0.0.2")
        let installation = try AppDiscovery.inspect(app)
        let store = BackupManager(root: directory.url.appending(path: "Backups", directoryHint: .isDirectory))
        // The catalogue knows this application but only for another build.
        let known = ProfileFixtures.profile(id: "desktop-other", version: "1.0", build: "1",
                                            targets: ProfileFixtures.testTargets, appType: .desktop)
        let outcome = UpdateCycle.evaluate(app: installation, previous: nil,
                                           catalog: ProfileCatalog(profiles: [known]), store: store,
                                           signature: Self.signed)
        #expect(outcome.state == .unsupported)
        #expect(!outcome.canApplyAutomatically)
        #expect(outcome.message.contains("no compatible profile"))
    }

    static let signed = SignatureStatus(state: .originalGoogle, validGoogleSignature: true, code: 0,
                                        detail: "test", localComponents: [], brokenComponents: [])

    @Test("A known version with a profile can be applied automatically")
    func knownVersionIsApplicable() throws {
        let directory = try TemporaryDirectory("update-known")
        let app = try SyntheticFixture.makeApp(in: directory.url)
        let installation = try AppDiscovery.inspect(app)
        let store = BackupManager(root: directory.url.appending(path: "Backups", directoryHint: .isDirectory))
        let profile = ProfileFixtures.profile(targets: [
            ProfileFixtures.target(path: "Contents/Resources/bin/language_server",
                                   original: try FileIntegrity.sha256(app.appending(path: "Contents/Resources/bin/language_server")),
                                   expected: SyntheticFixture.languageServerPatchedSHA256,
                                   operations: [ProfileFixtures.replacement(from: "ineligible", to: "inexigible")])
        ])
        let outcome = UpdateCycle.evaluate(app: installation, previous: nil,
                                           catalog: ProfileCatalog(profiles: [profile]), store: store,
                                           signature: Self.signed)
        #expect(outcome.state == .profileAvailable)
        #expect(outcome.canApplyAutomatically)

        // Without a Google-signed original the same update is never automatic.
        let unsigned = UpdateCycle.evaluate(app: installation, previous: nil,
                                            catalog: ProfileCatalog(profiles: [profile]), store: store)
        #expect(!unsigned.canApplyAutomatically)
    }
}
