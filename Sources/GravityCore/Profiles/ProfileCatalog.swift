import Foundation

/// A profile that was read but refused. Kept visible so the interface can show
/// why a directory full of JSON produced no usable entries.
public struct RejectedProfile: Codable, Sendable, Identifiable {
    public let name: String
    public let issues: [ProfileIssue]
    public var id: String { name }
}

/// The set of profiles this process is willing to use.
///
/// Loading is deliberately strict: unknown fields are rejected by `Codable`
/// (Swift synthesises no permissive decoding), unknown operation kinds fail to
/// decode, oversized files are refused before parsing, and symbolic links are
/// not followed. Nothing from a profile is ever executed.
public struct ProfileCatalog: Sendable {
    public static let maximumProfileSize = 1_048_576

    public let profiles: [CompatibilityProfile]
    public let issues: [ProfileIssue]
    public let rejected: [RejectedProfile]
    public let searchedDirectories: [URL]

    public init(profiles: [CompatibilityProfile] = [], issues: [ProfileIssue] = [],
                rejected: [RejectedProfile] = [], searchedDirectories: [URL] = []) {
        self.profiles = profiles
        self.issues = issues
        self.rejected = rejected
        self.searchedDirectories = searchedDirectories
    }

    public var isUsable: Bool { !profiles.isEmpty }

    /// Where profiles are looked for, most specific first.
    ///
    /// The environment override exists for tests and for administrators who
    /// stage a reviewed profile without rebuilding the app.
    public static func defaultDirectories() -> [URL] {
        var directories: [URL] = []
        let environment = ProcessInfo.processInfo.environment
        if let override = environment["GRAVITY_PROFILES"], !override.isEmpty {
            directories.append(URL(fileURLWithPath: override, isDirectory: true))
        }
        directories.append(FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/GravityUnlocker/Profiles", directoryHint: .isDirectory))
        // Next to the running executable: works for the CLI on its own and for
        // the .app (Contents/MacOS/../Resources/Profiles).
        if let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() {
            let directory = executable.deletingLastPathComponent()
            directories.append(directory.appending(path: "Profiles", directoryHint: .isDirectory))
            directories.append(directory.deletingLastPathComponent()
                .appending(path: "Resources/Profiles", directoryHint: .isDirectory))
        }
        if let support = Bundle.main.resourceURL?.appending(path: "Profiles", directoryHint: .isDirectory) {
            directories.append(support)
        }
        // The SwiftPM resource bundle, used by tests and by `swift run`.
        if let bundled = resourceBundleProfiles() {
            directories.append(bundled)
        }
        return directories
    }

    public static func bundledDirectory() -> URL? {
        resourceBundleProfiles()
    }

    /// Finds the SwiftPM resource bundle without the generated `Bundle.module`
    /// accessor, which calls `fatalError` when the bundle is not where it expects
    /// it — for instance when the application runs straight from a disk image.
    /// A missing catalogue must degrade to "no profiles", never crash.
    private final class BundleToken {}

    private static func resourceBundleProfiles() -> URL? {
        let name = "GravityUnlocker_GravityCore.bundle"
        var starts: [URL] = [Bundle.main.bundleURL, Bundle(for: BundleToken.self).bundleURL]
        if let resources = Bundle.main.resourceURL { starts.append(resources) }
        if let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() {
            starts.append(executable.deletingLastPathComponent())
        }
        var seen: Set<String> = []
        for start in starts {
            var current: URL? = start
            for _ in 0..<7 {
                guard let base = current else { break }
                if seen.insert(base.path).inserted {
                    for candidate in [base.appending(path: name),
                                      base.appending(path: "Resources/\(name)")] {
                        let profiles = candidate.appending(path: "Profiles")
                        if FileManager.default.fileExists(atPath: profiles.path) { return profiles }
                        if FileManager.default.fileExists(atPath: candidate.path),
                           let bundle = Bundle(url: candidate),
                           let url = bundle.url(forResource: "Profiles", withExtension: nil) {
                            return url
                        }
                    }
                }
                current = base.deletingLastPathComponent()
            }
        }
        return nil
    }

    public static func load(directories: [URL]? = nil) -> ProfileCatalog {
        let roots = directories ?? defaultDirectories()
        var collected: [String: CompatibilityProfile] = [:]
        var issues: [ProfileIssue] = []
        var rejected: [RejectedProfile] = []
        let fm = FileManager.default

        for root in roots {
            guard fm.fileExists(atPath: root.path) else { continue }
            guard let entries = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                                                            options: [.skipsHiddenFiles]) else { continue }
            for url in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                guard url.pathExtension.lowercased() == "json" else { continue }
                let name = url.lastPathComponent
                do {
                    let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                    guard values.isRegularFile == true, values.isSymbolicLink != true else {
                        throw GravityError.message("Not a regular file.")
                    }
                    guard (values.fileSize ?? 0) <= maximumProfileSize else {
                        throw GravityError.message("Profile exceeds \(maximumProfileSize) bytes.")
                    }
                    let profile = try decode(Data(contentsOf: url))
                    let problems = ProfileValidator.validate(profile)
                    if let duplicate = collected[profile.id] {
                        // The same file reached through two search paths is not a
                        // conflict; only different content under one id is.
                        if duplicate == profile { continue }
                        issues.append(.error(profile.id, "duplicate",
                                             "\(name) repeats profile id \(profile.id) with different content."))
                        rejected.append(RejectedProfile(name: name, issues: [
                            .error(profile.id, "duplicate", "Duplicate identifier with different content.")
                        ]))
                        continue
                    }
                    let hard = problems.filter { $0.severity == .error }
                    issues.append(contentsOf: problems)
                    if hard.isEmpty {
                        collected[profile.id] = profile
                    } else {
                        rejected.append(RejectedProfile(name: name, issues: hard))
                    }
                } catch {
                    rejected.append(RejectedProfile(name: name, issues: [
                        .error(name, "decode", error.localizedDescription)
                    ]))
                }
            }
        }
        return ProfileCatalog(profiles: collected.values.sorted { $0.id < $1.id },
                              issues: issues, rejected: rejected,
                              searchedDirectories: roots)
    }

    public static func decode(_ data: Data) throws -> CompatibilityProfile {
        let decoder = JSONDecoder()
        do {
            return try decoder.decode(CompatibilityProfile.self, from: data)
        } catch let error as DecodingError {
            throw GravityError.message(Self.describe(error))
        }
    }

    private static func describe(_ error: DecodingError) -> String {
        switch error {
        case .keyNotFound(let key, let context):
            "Missing field \(key.stringValue) at \(path(context))."
        case .typeMismatch(_, let context), .valueNotFound(_, let context):
            "Wrong value at \(path(context))."
        case .dataCorrupted(let context):
            "Malformed profile data at \(path(context)): \(context.debugDescription)"
        @unknown default:
            "Malformed profile."
        }
    }

    private static func path(_ context: DecodingError.Context) -> String {
        let joined = context.codingPath.map(\.stringValue).joined(separator: ".")
        return joined.isEmpty ? "the document root" : joined
    }

    public func profile(id: String) -> CompatibilityProfile? {
        profiles.first { $0.id == id }
    }

    public func profiles(for version: String, build: String, architecture: String) -> [CompatibilityProfile] {
        profiles.filter { profile in
            profile.clientVersion == version && profile.clientBuild == build &&
                (profile.architectures.contains(architecture) || profile.architectures.contains("universal"))
        }
    }
}
