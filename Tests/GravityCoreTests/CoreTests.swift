import Foundation
import Testing
@testable import GravityCore

@Suite("Core behaviour")
struct CoreTests {
    @Test("The regional 400 is distinguished from every other 400")
    func errorClassification() {
        let examples: [(String, ErrorCategory)] = [
            ("400 User location is not supported", .region), ("400 FAILED_PRECONDITION", .precondition),
            ("401 UNAUTHENTICATED", .authorization), ("403 PERMISSION_DENIED", .permission),
            ("429 RESOURCE_EXHAUSTED", .quota), ("500 INTERNAL", .server), ("503 UNAVAILABLE", .unavailable),
            ("Timeout", .timeout), ("Connection refused", .refused), ("TLS error", .tls),
            ("Language Server crashed", .crash)
        ]
        for (line, category) in examples {
            #expect(ErrorAnalyzer.classify(line) == category, "\(line)")
        }
        #expect(ErrorAnalyzer.classify("400 INVALID_ARGUMENT") == nil)
    }

    @Test("Log records keep no source text and no secrets")
    func logRecordsAreRedacted() throws {
        let root = try TemporaryDirectory("logs")
        let file = root.url.appending(path: "secret-file-name.log")
        try Data("2026-12-03T01:02:03Z 401 UNAUTHENTICATED Authorization: Bearer SECRET\n".utf8).write(to: file)
        let events = LogMonitor.recent(roots: [root.url])
        #expect(events.count == 1)
        #expect(events.first?.category == .authorization)
        #expect(events.first?.source == "Antigravity")
        #expect(events.first?.estimatedTime == false)
        let encoded = String(decoding: try JSONEncoder().encode(events), as: UTF8.self)
        #expect(!encoded.contains("SECRET"))
        #expect(!encoded.contains("secret-file-name"))
    }

    @Test("The inventory hashes bytes and tracks permission changes")
    func inventory() throws {
        let root = try TemporaryDirectory("inventory")
        let file = root.url.appending(path: "sample")
        try Data("abc".utf8).write(to: file)
        let first = try FileIntegrity.inventory(root.url)
        #expect(first.first { $0.path == "sample" }?.value
                == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        #expect(first != (try FileIntegrity.inventory(root.url)))
    }

    @Test("A symbolic link pointing outside the bundle is refused")
    func inventoryRejectsExternalLink() throws {
        let root = try TemporaryDirectory("symlink")
        try FileManager.default.createSymbolicLink(atPath: root.url.appending(path: "external").path,
                                                   withDestinationPath: "/etc")
        #expect(throws: (any Error).self) { try FileIntegrity.inventory(root.url) }
    }

    @Test("An invalid backup identifier cannot escape the repository")
    func backupIdentifierValidation() throws {
        let root = try TemporaryDirectory("backup-id")
        let store = BackupManager(root: root.url)
        #expect(throws: (any Error).self) { try store.verify("../manifest.json") }
        #expect(throws: (any Error).self) { try store.verify(String(repeating: "a", count: 64)) }
    }

    @Test("A tunnel name is only a heuristic")
    func vpnNaming() {
        #expect(VPNDetector.isTunnel("utun2"))
        #expect(VPNDetector.isTunnel("ipsec0"))
        #expect(!VPNDetector.isTunnel("en0"))
        #expect(!VPNDetector.isTunnel("tunnel"))
    }

    @Test("Discovery finds both official identifiers and ignores namesakes")
    func discovery() throws {
        let root = try TemporaryDirectory("discovery")
        for (name, identifier) in [("First", "com.google.antigravity"),
                                   ("Second", "com.google.antigravity-ide"),
                                   ("Antigravity", "com.example.antigravity")] {
            try SyntheticFixture.makeApp(in: root.url, name: name, identifier: identifier)
        }
        let apps = AppDiscovery.scan(roots: [root.url, root.url])
        #expect(apps.map(\.identifier) == ["com.google.antigravity", "com.google.antigravity-ide"])
        #expect(apps.allSatisfy { !$0.architectures.isEmpty })
    }

    @Test("A bundle whose executable escapes its package is refused")
    func discoveryRejectsEscapingExecutable() throws {
        let root = try TemporaryDirectory("escape")
        let app = try SyntheticFixture.makeApp(in: root.url)
        let metadata: [String: Any] = [
            "CFBundleIdentifier": "com.google.antigravity",
            "CFBundleExecutable": "../../../bin/sh",
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "1"
        ]
        let plist = try PropertyListSerialization.data(fromPropertyList: metadata, format: .xml, options: 0)
        try plist.write(to: app.appending(path: "Contents/Info.plist"))
        #expect(throws: (any Error).self) { try AppDiscovery.inspect(app) }
    }

    @Test("Local file state is derived from signature and profile, not from the network")
    func stateTable() {
        func status(_ state: SignatureState) -> SignatureStatus {
            SignatureStatus(state: state, validGoogleSignature: state == .originalGoogle, code: 0,
                            detail: "test", localComponents: [], brokenComponents: [])
        }
        let noProfile = ProfileAssessment.empty
        let available = ProfileAssessment(state: .available, profile: nil, targets: [],
                                          reasons: [], executableSHA256: nil)
        let applied = ProfileAssessment(state: .applied, profile: nil, targets: [],
                                        reasons: [], executableSHA256: nil)
        #expect(ClientStatus.resolveState(signature: status(.originalGoogle), profile: noProfile,
                                          hasBackup: false, architectures: ["arm64"],
                                          catalogueKnowsApp: false) == .original)
        #expect(ClientStatus.resolveState(signature: status(.originalGoogle), profile: noProfile,
                                          hasBackup: false, architectures: ["arm64"],
                                          catalogueKnowsApp: true) == .unsupported)
        #expect(ClientStatus.resolveState(signature: status(.originalGoogle), profile: available,
                                          hasBackup: false, architectures: ["arm64"],
                                          catalogueKnowsApp: true) == .profileAvailable)
        #expect(ClientStatus.resolveState(signature: status(.localAdHoc), profile: applied,
                                          hasBackup: true, architectures: ["arm64"],
                                          catalogueKnowsApp: true) == .modified)
        #expect(ClientStatus.resolveState(signature: status(.localAdHoc), profile: noProfile,
                                          hasBackup: false, architectures: ["arm64"],
                                          catalogueKnowsApp: true) == .integrityMismatch)
        #expect(ClientStatus.resolveState(signature: status(.localAdHoc), profile: noProfile,
                                          hasBackup: true, architectures: ["arm64"],
                                          catalogueKnowsApp: true) == .restoreRequired)
        #expect(ClientStatus.resolveState(signature: status(.unsigned), profile: noProfile,
                                          hasBackup: false, architectures: ["arm64"],
                                          catalogueKnowsApp: true) == .signatureError)
    }
}
