import Foundation
import Testing
@testable import AntiPatch

/// A throwaway directory that removes itself.
private final class Temp {
    let url: URL
    init() throws {
        url = FileManager.default.temporaryDirectory.appending(path: "antipatch-\(UUID().uuidString)",
                                                              directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    }
    deinit { try? FileManager.default.removeItem(at: url) }
}

/// A fake CLI: a shell script that answers `--version`, so the real discovery,
/// patch, smoke test and rollback paths run without a 250 MB binary.
private func makeFakeCLI(in directory: URL, body: String = "1.0.0") throws -> URL {
    let url = directory.appending(path: "agy")
    // The real discovery refuses anything smaller than a megabyte, because that
    // is how a mistaken path (a wrapper script, a symlink to a folder) is caught
    // before a 250 MB binary is rewritten. The fixture is padded to pass that
    // check instead of weakening it.
    let padding = String(repeating: "#", count: 1_100_000)
    let script = """
    #!/bin/sh
    #\(padding)
    if [ "$1" = "--version" ]; then echo "\(body)"; exit 0; fi
    echo "gate=ineligible"
    """
    try Data(script.utf8).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    return url
}

@Suite("Antigravity CLI patcher")
struct EngineTests {
    @Test("A profile is derived from the bytes on this machine")
    func deriveProfile() throws {
        let temp = try Temp()
        let cli = try makeFakeCLI(in: temp.url)
        let target = try Discovery.inspect(cli)
        let profile = try Engine.derive(target, from: "ineligible", to: "inexigible")
        #expect(profile.clientVersion == "1.0.0")
        #expect(profile.rewrites.first?.occurrences == 1)
        #expect(profile.originalSHA256 == target.sha256)
        #expect(profile.targetPath == cli.resolvingSymlinksInPath().path)
    }

    @Test("A literal that is absent is refused instead of writing an empty patch")
    func deriveRefusesMissingLiteral() throws {
        let temp = try Temp()
        let cli = try makeFakeCLI(in: temp.url)
        let target = try Discovery.inspect(cli)
        #expect(throws: (any Error).self) {
            try Engine.derive(target, from: "not-there", to: "nor-here-x")
        }
    }

    @Test("A replacement of a different length is refused")
    func deriveRefusesUnequalLength() throws {
        let temp = try Temp()
        let cli = try makeFakeCLI(in: temp.url)
        let target = try Discovery.inspect(cli)
        #expect(throws: (any Error).self) {
            try Engine.derive(target, from: "ineligible", to: "short")
        }
    }

    @Test("Apply rewrites the bytes, keeps a verified original and reports patched")
    func applyAndInspect() throws {
        let temp = try Temp()
        let cli = try makeFakeCLI(in: temp.url)
        let target = try Discovery.inspect(cli)
        let profile = try Engine.derive(target, from: "ineligible", to: "inexigible")
        let result = try Engine.apply(target, profile: profile, confirmed: true, sign: false, smokeTest: true)
        #expect(result.changed)
        #expect(result.backup != nil)
        let text = try String(decoding: Data(contentsOf: cli), as: UTF8.self)
        #expect(text.contains("inexigible"))
        #expect(!text.contains("ineligible"))
        let after = try Discovery.inspect(cli)
        #expect(Engine.inspect(after, profiles: [profile]).state == .patched)
    }

    @Test("Applying twice writes nothing the second time")
    func applyIsIdempotent() throws {
        let temp = try Temp()
        let cli = try makeFakeCLI(in: temp.url)
        let target = try Discovery.inspect(cli)
        let profile = try Engine.derive(target, from: "ineligible", to: "inexigible")
        _ = try Engine.apply(target, profile: profile, confirmed: true, sign: false, smokeTest: false)
        let patched = try Data(contentsOf: cli)
        let second = try Engine.apply(try Discovery.inspect(cli), profile: profile,
                                      confirmed: true, sign: false, smokeTest: false)
        #expect(!second.changed)
        #expect(try Data(contentsOf: cli) == patched)
    }

    @Test("Apply without confirmation refuses")
    func applyNeedsConfirmation() throws {
        let temp = try Temp()
        let cli = try makeFakeCLI(in: temp.url)
        let target = try Discovery.inspect(cli)
        let profile = try Engine.derive(target, from: "ineligible", to: "inexigible")
        let before = try Data(contentsOf: cli)
        #expect(throws: (any Error).self) {
            try Engine.apply(target, profile: profile, confirmed: false, sign: false, smokeTest: false)
        }
        #expect(try Data(contentsOf: cli) == before)
    }

    @Test("A file that does not match the profile is refused, not patched")
    func refusesForeignFile() throws {
        let temp = try Temp()
        let cli = try makeFakeCLI(in: temp.url)
        let target = try Discovery.inspect(cli)
        let profile = try Engine.derive(target, from: "ineligible", to: "inexigible")
        try Data("#!/bin/sh\necho something else\n".utf8).write(to: cli)
        #expect(throws: (any Error).self) {
            try Engine.apply(try Discovery.inspect(cli), profile: profile,
                             confirmed: true, sign: false, smokeTest: false)
        }
    }

    @Test("A prepared file that does not start never reaches the installation")
    func failedSmokeTestLeavesOriginal() throws {
        let temp = try Temp()
        // Answers --version once (discovery), then fails: the prepared copy is
        // broken while the installed file is still fine.
        let cli = temp.url.appending(path: "agy")
        let padding = String(repeating: "#", count: 1_100_000)
        let script = """
        #!/bin/sh
        #\(padding)
        if [ "$1" = "--version" ]; then
          calls="$0.calls"
          n=$(cat "$calls" 2>/dev/null || echo 0)
          n=$((n+1)); echo $n > "$calls"
          if [ "$n" -le 1 ]; then echo "1.0.0"; exit 0; else exit 1; fi
        fi
        gate=ineligible
        """
        try Data(script.utf8).write(to: cli)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)
        let target = try Discovery.inspect(cli)
        let profile = try Engine.derive(target, from: "ineligible", to: "inexigible")
        let before = try Data(contentsOf: cli)
        #expect(throws: (any Error).self) {
            try Engine.apply(target, profile: profile, confirmed: true, sign: false, smokeTest: true)
        }
        #expect(try Data(contentsOf: cli) == before)
    }

    @Test("Restore returns the exact original bytes")
    func restoreReturnsOriginal() throws {
        let temp = try Temp()
        let cli = try makeFakeCLI(in: temp.url)
        let target = try Discovery.inspect(cli)
        let original = try Data(contentsOf: cli)
        let profile = try Engine.derive(target, from: "ineligible", to: "inexigible")
        let result = try Engine.apply(target, profile: profile, confirmed: true, sign: false, smokeTest: false)
        let backup = try #require(result.backup)
        try Engine.restore(backup, to: cli)
        #expect(try Data(contentsOf: cli) == original)
    }

    @Test("A corrupted backup is detected before it overwrites the installation")
    func corruptedBackupIsRefused() throws {
        let temp = try Temp()
        let cli = try makeFakeCLI(in: temp.url)
        let target = try Discovery.inspect(cli)
        let profile = try Engine.derive(target, from: "ineligible", to: "inexigible")
        let result = try Engine.apply(target, profile: profile, confirmed: true, sign: false, smokeTest: false)
        let backup = try #require(result.backup)
        let copy = Engine.backupDirectory.appending(path: backup.id).appending(path: "original")
        try Data("corrupted".utf8).write(to: copy)
        #expect(throws: (any Error).self) { try Engine.restore(backup, to: cli) }
    }
}
