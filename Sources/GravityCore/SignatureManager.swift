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
    public static func signAdHoc(_ url: URL) throws {
        let attempts: [[String]] = [
            ["--force", "--sign", "-", "--preserve-metadata=identifier", url.path],
            ["--force", "--sign", "-", url.path]
        ]
        var lastError = "codesign failed."
        for arguments in attempts {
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
            if task.terminationStatus == 0 { return }
            lastError = String(decoding: error.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        }
        throw GravityError.message("codesign: \(lastError.trimmingCharacters(in: .whitespacesAndNewlines))")
    }

    /// Re-signs the whole bundle after a component was modified.
    ///
    /// Signing only the modified file leaves the bundle seal describing the old
    /// bytes, and macOS then refuses to launch the package at all. Ad-hoc signing
    /// of the bundle produces a consistent, locally trusted signature instead of
    /// Google's.
    public static func signBundleAdHoc(_ url: URL) throws {
        try runCodesign(["--force", "--sign", "-", url.path])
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
