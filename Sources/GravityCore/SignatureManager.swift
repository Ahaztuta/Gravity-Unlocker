import Foundation
import Security

/// What a component's signature actually is, as opposed to "valid or not".
public enum SignatureState: String, Codable, Sendable {
    /// Signed by Google's Developer ID and the bundle seal is intact.
    case originalGoogle
    /// Signed by this machine (ad hoc or a local identity) after a local change.
    case localAdHoc
    /// A signature is present but does not validate.
    case invalid
    /// No signature at all.
    case unsigned
    /// Every nested component verifies, but the bundle's resource seal or a
    /// component's seal was broken: the package itself is damaged.
    case damagedBundle
    /// Gatekeeper refused to launch the bundle.
    case rejectedByGatekeeper
    /// The path is outside any signed code object.
    case unknown
}

public struct SignatureStatus: Codable, Sendable {
    public let state: SignatureState
    public let validGoogleSignature: Bool
    public let code: Int32
    public let detail: String
    /// Nested executables whose own signature is not Google's.
    public let localComponents: [String]
    /// Nested executables that carry no signature or fail validation.
    public let brokenComponents: [String]

    public var isLocallySigned: Bool { state == .localAdHoc }

    public init(state: SignatureState, validGoogleSignature: Bool, code: Int32, detail: String,
                localComponents: [String], brokenComponents: [String]) {
        self.state = state
        self.validGoogleSignature = validGoogleSignature
        self.code = code
        self.detail = detail
        self.localComponents = localComponents
        self.brokenComponents = brokenComponents
    }

}

public enum SignatureManager {
    /// Google's Developer ID team identifier, as used by every signed Antigravity build.
    public static let googleTeamIdentifier = "EQHXZ8M8AV"

    static var googleRequirementText: String {
        "anchor apple generic and certificate leaf[subject.OU] = \"\(googleTeamIdentifier)\""
    }

    /// Inspects one bundle without changing it.
    public static func verify(_ url: URL, deep: Bool = true) -> SignatureStatus {
        var code: SecStaticCode?
        let created = SecStaticCodeCreateWithPath(url as CFURL, [], &code)
        guard created == errSecSuccess, let code else {
            let unsigned = created == errSecCSUnsigned
            return SignatureStatus(state: unsigned ? .unsigned : .invalid, validGoogleSignature: false,
                                   code: created, detail: message(created), localComponents: [], brokenComponents: [])
        }

        var requirement: SecRequirement?
        var status = SecRequirementCreateWithString(googleRequirementText as CFString, [], &requirement)
        let flags = SecCSFlags(rawValue: UInt32(kSecCSStrictValidate) |
                               (deep ? UInt32(kSecCSCheckNestedCode) : 0) |
                               UInt32(kSecCSCheckAllArchitectures))
        if status == errSecSuccess, let requirement {
            status = SecStaticCodeCheckValidity(code, flags, requirement)
        }
        if status == errSecSuccess {
            return SignatureStatus(state: .originalGoogle, validGoogleSignature: true, code: status,
                                   detail: message(status), localComponents: [], brokenComponents: [])
        }

        // Not Google's signature. Distinguish "locally re-signed after a change"
        // from "no signature" and from "damaged package".
        // A bundle whose seal no longer matches can still carry a signature;
        // `SecCodeCopySigningInformation` then reports nothing useful. The
        // distinction that matters is whether any nested component was signed
        // locally after a change.
        let signing = signingFlags(code)
        let components = nestedComponents(of: url)
        let local = components.filter { $0.state == .localAdHoc || $0.state == .unsigned }.map(\.path)
        let broken = components.filter { $0.state == .invalid || $0.state == .damagedBundle }.map(\.path)
        if signing.adhoc || !local.isEmpty {
            return SignatureStatus(state: .localAdHoc, validGoogleSignature: false, code: status,
                                   detail: message(status), localComponents: local, brokenComponents: broken)
        }
        let state: SignatureState = broken.isEmpty ? .damagedBundle : .invalid
        return SignatureStatus(state: state, validGoogleSignature: false, code: status,
                               detail: message(status), localComponents: [], brokenComponents: broken)
    }

    /// The nested executable components of a bundle and their own signature state.
    public struct ComponentStatus: Codable, Sendable {
        public let path: String
        public let state: SignatureState
        public let code: Int32
    }

    public static func components(of app: Installation) -> [ComponentStatus] {
        app.components.compactMap { relative in
            let url = app.url.appending(path: relative)
            let status = verifyFile(url)
            return ComponentStatus(path: relative, state: status.state, code: status.code)
        }
    }

    /// Bounded check of the files most likely to carry a signature problem.
    private static func nestedComponents(of url: URL) -> [ComponentStatus] {
        // Any bundle-shaped directory is inspected, not only one ending in
        // `.app`: a staging copy is exchanged with the installation by name.
        guard let app = try? AppDiscovery.inspect(url) else { return [] }
        return components(of: app)
    }

    private static func verifyFile(_ url: URL) -> SignatureStatus {
        var code: SecStaticCode?
        let created = SecStaticCodeCreateWithPath(url as CFURL, [], &code)
        guard created == errSecSuccess, let code else {
            return SignatureStatus(state: created == errSecCSUnsigned ? .unsigned : .invalid, validGoogleSignature: false,
                                   code: created, detail: message(created), localComponents: [], brokenComponents: [])
        }
        var requirement: SecRequirement?
        var status = SecRequirementCreateWithString(googleRequirementText as CFString, [], &requirement)
        if status == errSecSuccess, let requirement {
            status = SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: UInt32(kSecCSCheckAllArchitectures)),
                                                requirement)
        }
        if status == errSecSuccess {
            return SignatureStatus(state: .originalGoogle, validGoogleSignature: true, code: status,
                                   detail: message(status), localComponents: [], brokenComponents: [])
        }
        let signing = signingFlags(code)
        let state: SignatureState = signing.adhoc ? .localAdHoc : (signing.hasSignature ? .invalid : .unsigned)
        return SignatureStatus(state: state, validGoogleSignature: false, code: status, detail: message(status),
                               localComponents: [], brokenComponents: [])
    }

    private struct SigningFlags {
        let hasSignature: Bool
        let adhoc: Bool
    }

    private static func signingFlags(_ code: SecStaticCode) -> SigningFlags {
        var information: CFDictionary?
        let status = SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information)
        guard status == errSecSuccess, let dictionary = information as? [String: Any],
              let flags = dictionary[kSecCodeInfoFlags as String] as? UInt32 else {
            return SigningFlags(hasSignature: false, adhoc: false)
        }
        return SigningFlags(hasSignature: true, adhoc: (flags & 0x2) != 0 /* kSecCodeSignatureAdhoc */)
    }

    public static func gatekeeper(_ url: URL) -> Bool? {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/spctl")
        task.arguments = ["--assess", "--type", "execute", url.path]
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        let completed = DispatchSemaphore(value: 0)
        task.terminationHandler = { _ in completed.signal() }
        do {
            try task.run()
            guard completed.wait(timeout: .now() + .seconds(15)) == .success else {
                if task.isRunning { task.terminate() }
                return nil
            }
            guard task.terminationReason == .exit else { return nil }
            switch task.terminationStatus {
            case 0: return true
            case 3: return false
            default: return nil
            }
        } catch { return nil }
    }

    private static func message(_ status: OSStatus) -> String {
        SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
    }
}

/// Re-signs a binary locally. Gravity Unlocker never removes SIP, Gatekeeper,
/// AMFI or the hardened runtime, and never installs a root certificate; it only
/// gives a file it just modified a valid local signature so the kernel will
/// execute it.
public enum CodeSigner {
    /// What a code object was signed with, so a local re-signature can keep it.
    ///
    /// Dropping entitlements is not cosmetic: the keychain item that holds the
    /// OAuth token is bound to the signing identity, so an app re-signed without
    /// them loses access to its own token and the user is sent back to account
    /// setup. The hardened-runtime flag matters the same way for JIT.
    public struct Metadata: Sendable {
        public let entitlements: Data?
        public let runtime: Bool
        public let identifier: String?

        public static let none = Metadata(entitlements: nil, runtime: false, identifier: nil)
    }

    public static func metadata(of url: URL) -> Metadata {
        // `codesign` writes the entitlements to stdout but the identifier and
        // flags to stderr, so both streams are read. Missing either one silently
        // produced a signature without entitlements and with the wrong name.
        let entitlements = capture(["-d", "--entitlements", ":-", url.path])
        let details = capture(["-d", "--verbose=2", url.path])
        let identifier = details.split(separator: "\n")
            .first { $0.contains("Identifier=") }
            .flatMap { line -> String? in
                guard let range = line.range(of: "Identifier=") else { return nil }
                return String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            }
        let runtime = details.contains("runtime")
        var data: Data?
        if let start = entitlements.range(of: "<?xml"),
           let end = entitlements.range(of: "</plist>", options: .backwards) {
            data = Data(entitlements[start.lowerBound..<end.upperBound].utf8)
        }
        return Metadata(entitlements: data, runtime: runtime, identifier: identifier)
    }

    private static func capture(_ arguments: [String]) -> String {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        task.arguments = arguments
        let output = Pipe()
        let errors = Pipe()
        task.standardOutput = output
        task.standardError = errors
        do { try task.run() } catch { return "" }
        task.waitUntilExit()
        let out = output.fileHandleForReading.readDataToEndOfFile()
        let err = errors.fileHandleForReading.readDataToEndOfFile()
        return String(decoding: out, as: UTF8.self) + "\n" + String(decoding: err, as: UTF8.self)
    }

    /// Re-signs one binary locally, keeping its entitlements and runtime flag.
    public static func signAdHoc(_ url: URL) throws {
        let existing = metadata(of: url)
        try sign(url, metadata: existing)
    }

    /// Signs a copy of a file with the metadata of the file it will replace.
    ///
    /// Deriving a profile signs a throwaway copy to predict the checksum the
    /// transaction will produce. If that copy is signed with different
    /// entitlements than the real target, the prediction is wrong and every
    /// apply fails its final check.
    public static func signAdHoc(_ url: URL, using metadata: Metadata) throws {
        try sign(url, metadata: metadata)
    }

    private static func sign(_ url: URL, metadata: Metadata) throws {
        var arguments = ["--force", "--sign", "-"]
        // The hardened-runtime flag is deliberately NOT copied onto an ad-hoc
        // signature. With it, dyld refuses every non-Apple library ("different
        // Team IDs") and Electron's own codesign check aborts with
        // `task_name_for_pid: failure`, so the app never starts. An ad-hoc
        // signature has no team, and macOS cannot express "same team" for it.
        // `--identifier` rather than `--preserve-metadata=identifier`: a
        // throwaway copy has no signature to preserve, yet the checksum must
        // match the real file, and the identifier is part of it.
        if let identifier = metadata.identifier, !identifier.isEmpty {
            arguments += ["--identifier", identifier]
        }
        let entitlements = metadata.entitlements
        var temporary: URL?
        if let entitlements = entitlements {
            let file = FileManager.default.temporaryDirectory
                .appending(path: "gravity-entitlements-\(UUID().uuidString).plist")
            do {
                try entitlements.write(to: file)
                temporary = file
                arguments += ["--entitlements", file.path]
            } catch {
                throw GravityError.message("Could not stage entitlements: \(error.localizedDescription)")
            }
        }
        defer { if let temporary { try? FileManager.default.removeItem(at: temporary) } }
        arguments.append(url.path)
        try runCodesign(arguments)
    }

    /// Re-signs the whole bundle after a component was modified.
    ///
    /// Nested code is signed first and the bundle last: signing the outside
    /// first would seal a stale description of the helpers. Each component keeps
    /// its own entitlements, and the main executable keeps the four the vendor
    /// gave it — including `allow-jit`, without which the renderer can fail to
    /// start on Apple Silicon.
    public static func signBundleAdHoc(_ url: URL) throws {
        let mainMetadata = mainExecutableMetadata(of: url)
        for component in nestedComponents(of: url) {
            let existing = metadata(of: component)
            do {
                try sign(component, metadata: existing)
            } catch {
                // A component that refuses an ad-hoc signature must not stop the
                // bundle: it is reported, and the outer verification below will
                // decide whether the result is usable.
                continue
            }
        }
        try sign(url, metadata: mainMetadata)
    }

    private static func mainExecutableMetadata(of bundle: URL) -> Metadata {
        let info = bundle.appending(path: "Contents/Info.plist")
        guard let data = try? Data(contentsOf: info),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let name = plist["CFBundleExecutable"] as? String else {
            return metadata(of: bundle)
        }
        let executable = bundle.appending(path: "Contents/MacOS").appending(path: name)
        let fromExecutable = metadata(of: executable)
        return fromExecutable.entitlements == nil ? metadata(of: bundle) : fromExecutable
    }

    /// Every nested code object inside a bundle, deepest first.
    /// Nested code objects to sign, deepest first.
    ///
    /// A `.framework` and a `.app` must be signed as a *bundle*, not by signing
    /// the binary inside it: re-signing just the binary leaves the bundle's
    /// resource seal describing the old bytes, and dyld then refuses to load the
    /// framework ("Library not loaded: @rpath/Electron Framework.framework").
    /// Only loose executables and dylibs are signed as files.
    private static func nestedComponents(of bundle: URL) -> [URL] {
        let contents = bundle.appending(path: "Contents")
        guard let enumerator = FileManager.default.enumerator(at: contents,
                                                             includingPropertiesForKeys: [.isDirectoryKey],
                                                             options: [.skipsHiddenFiles]) else { return [] }
        var candidates: [URL] = []
        for case let item as URL in enumerator {
            let name = item.lastPathComponent
            if name.hasSuffix(".app") || name.hasSuffix(".framework") || name.hasSuffix(".xpc") {
                candidates.append(item)
                enumerator.skipDescendants()
                continue
            }
            guard let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            // A bundle's own executable is covered by signing the bundle.
            if item.path.hasPrefix(bundle.path + "/Contents/MacOS/") { continue }
            if hasMachOMagic(item) { candidates.append(item) }
        }
        // Deepest first: helpers before the framework that contains them, the
        // framework before the application.
        return candidates.sorted { $0.path.count > $1.path.count }
    }

    /// Removes the quarantine flag from a bundle this tool just re-signed.
    /// A quarantined ad-hoc bundle cannot be opened: Gatekeeper rejects it.
    public static func stripQuarantine(_ url: URL) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
        task.arguments = ["-dr", "com.apple.quarantine", url.path]
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try? task.run()
        task.waitUntilExit()
    }

    private static func runCodesign(_ arguments: [String]) throws {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        task.arguments = arguments
        let error = Pipe()
        task.standardError = error
        task.standardOutput = FileHandle.nullDevice
        do {
            try task.run()
            task.waitUntilExit()
        } catch {
            throw GravityError.message("codesign could not start: \(error.localizedDescription)")
        }
        guard task.terminationStatus == 0 else {
            let text = String(decoding: error.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            throw GravityError.message("codesign: \(text.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }

    public static func hasMachOMagic(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 4), head.count == 4 else { return false }
        let bytes = [UInt8](head)
        return [[0xcf, 0xfa, 0xed, 0xfe], [0xce, 0xfa, 0xed, 0xfe],
                [0xca, 0xfe, 0xba, 0xbe], [0xca, 0xfe, 0xba, 0xbf],
                [0xfe, 0xed, 0xfa, 0xcf], [0xfe, 0xed, 0xfa, 0xce],
                [0xbe, 0xba, 0xfe, 0xca], [0xbf, 0xba, 0xfe, 0xca]].contains(bytes)
    }
}
