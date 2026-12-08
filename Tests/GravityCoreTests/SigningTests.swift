import Foundation
import Testing
@testable import GravityCore

/// A throwaway binary plus the plist we sign it with.
private struct SignedFixture {
    let binary: URL
    let directory: TemporaryDirectory
}

private func makeSignedFixture() throws -> SignedFixture {
    let directory = try TemporaryDirectory("signing")
    let binary = directory.url.appending(path: "fixture")
    try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: binary)
    let entitlements = """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0"><dict>
    <key>com.apple.security.cs.allow-jit</key><true/>
    </dict></plist>
    """
    let plist = directory.url.appending(path: "entitlements.plist")
    try Data(entitlements.utf8).write(to: plist)
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
    task.arguments = ["--force", "--sign", "-", "--options", "runtime",
                      "--entitlements", plist.path, binary.path]
    try task.run()
    task.waitUntilExit()
    #expect(task.terminationStatus == 0)
    return SignedFixture(binary: binary, directory: directory)
}

@Suite("Local re-signature")
struct SigningTests {
    @Test("Metadata of a hardened, entitled binary is read back")
    func readsMetadata() throws {
        let fixture = try makeSignedFixture()
        let binary = fixture.binary
        let metadata = CodeSigner.metadata(of: binary)
        #expect(metadata.runtime)
        #expect(metadata.entitlements != nil)
        #expect(metadata.identifier?.isEmpty == false)
    }

    @Test("Re-signing keeps the entitlements and drops the runtime flag on purpose")
    func keepsEntitlements() throws {
        let fixture = try makeSignedFixture()
        let binary = fixture.binary
        let before = CodeSigner.metadata(of: binary)
        try CodeSigner.signAdHoc(binary)
        let after = CodeSigner.metadata(of: binary)
        // The flag is deliberately not copied: with it, dyld refuses every
        // library that is not Apple's, and Electron aborts at startup. An ad-hoc
        // signature has no team to match against.
        #expect(after.runtime == false, "an ad-hoc signature must not claim the hardened runtime")
        #expect(after.entitlements == before.entitlements, "entitlements were dropped")
        #expect(after.identifier == before.identifier, "the code identifier changed")
    }

    @Test("A binary without entitlements is signed without them")
    func plainBinary() throws {
        let directory = try TemporaryDirectory("signing-plain")
        let binary = directory.url.appending(path: "plain")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: binary)
        try CodeSigner.signAdHoc(binary)
        let metadata = CodeSigner.metadata(of: binary)
        #expect(metadata.entitlements == nil)
        #expect(metadata.runtime == false)
    }
}
