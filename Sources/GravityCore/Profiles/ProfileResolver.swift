import Foundation

/// What the files on disk currently look like relative to the catalogue.
public enum ProfileState: String, Codable, Sendable {
    /// No profile matches this version, build and architecture.
    case noProfile
    /// A profile matches and every target still has its original checksum.
    case available
    /// Every target already matches the profile's expected checksums.
    case applied
    /// Some targets match the expected checksums and some still match the originals.
    case partial
    /// A profile matched the version but at least one file matches neither the
    /// original nor the expected checksum: the installation is not the build the
    /// profile was written for.
    case integrityMismatch
}

public struct TargetInspection: Codable, Sendable, Identifiable {
    public let path: String
    public let exists: Bool
    public let sha256: String?
    public let mode: Int?
    public let matchesOriginal: Bool
    public let matchesExpected: Bool
    public var id: String { path }
}

public struct ProfileAssessment: Codable, Sendable {
    public let state: ProfileState
    public let profile: CompatibilityProfile?
    public let targets: [TargetInspection]
    public let reasons: [String]
    public let executableSHA256: String?

    public static let empty = ProfileAssessment(state: .noProfile, profile: nil, targets: [],
                                                reasons: ["No compatibility profile is loaded."],
                                                executableSHA256: nil)

    public var isApplicable: Bool { state == .available }
    public var isAlreadyApplied: Bool { state == .applied }

    public init(state: ProfileState, profile: CompatibilityProfile?, targets: [TargetInspection],
                reasons: [String], executableSHA256: String?) {
        self.state = state
        self.profile = profile
        self.targets = targets
        self.reasons = reasons
        self.executableSHA256 = executableSHA256
    }

}

public enum ProfileResolver {
    /// Inspects one installation against the catalogue.
    ///
    /// This only reads: it hashes each declared target, compares it with the
    /// profile's original and expected checksums, and reports what it found. It
    /// never writes, renames or re-signs anything.
    public static func assess(_ app: Installation, catalog: ProfileCatalog) -> ProfileAssessment {
        let architecture = app.architectures.first ?? "unknown"
        let executable = (try? FileIntegrity.sha256(app.executable)) ?? nil
        let candidates = catalog.profiles.filter { profile in
            guard profile.clientVersion == app.version, profile.clientBuild == app.build else { return false }
            let architectureMatches = profile.architectures.contains(architecture) || profile.architectures.contains("universal")
            guard architectureMatches else { return false }
            return profile.appType == appType(for: app.identifier) || profile.appType == .synthetic
        }
        guard !candidates.isEmpty else {
            let known = catalog.profiles
                .filter { $0.appType == appType(for: app.identifier) }
                .map { "\($0.clientVersion) (\($0.clientBuild))" }
            let detail = known.isEmpty
                ? "The catalogue contains no profile for \(app.identifier)."
                : "Known versions: " + Array(Set(known)).sorted().joined(separator: ", ") + "."
            return ProfileAssessment(state: .noProfile, profile: nil, targets: [], reasons: [
                "No profile matches Antigravity \(app.version) (\(app.build)) on \(architecture).",
                detail
            ], executableSHA256: executable)
        }

        var fallback: ProfileAssessment?
        for profile in candidates {
            let inspection = inspect(profile, app: app)
            switch classify(profile, inspection: inspection) {
            case .applied:
                return ProfileAssessment(state: .applied, profile: profile, targets: inspection,
                                         reasons: ["Every target already matches the expected checksums."],
                                         executableSHA256: executable)
            case .available:
                return ProfileAssessment(state: .available, profile: profile, targets: inspection,
                                         reasons: ["All targets still match the original checksums."],
                                         executableSHA256: executable)
            case .partial:
                if fallback == nil || fallback?.state == .integrityMismatch {
                    fallback = ProfileAssessment(state: .partial, profile: profile, targets: inspection,
                                                 reasons: ["Some targets are already modified and some are not."],
                                                 executableSHA256: executable)
                }
            case .integrityMismatch:
                if fallback == nil {
                    fallback = ProfileAssessment(state: .integrityMismatch, profile: profile,
                                                 targets: inspection,
                                                 reasons: inspection
                                                     .filter { !$0.exists || !($0.matchesOriginal || $0.matchesExpected) }
                                                     .map { "\($0.path) matches neither the original nor the expected checksum." },
                                                 executableSHA256: executable)
                }
            case .noProfile:
                continue
            }
        }
        return fallback ?? ProfileAssessment(state: .noProfile, profile: nil, targets: [],
                                             reasons: ["No usable profile."], executableSHA256: executable)
    }

    public static func appType(for identifier: String) -> ProfileAppType {
        identifier == "com.google.antigravity-ide" ? .ide : .desktop
    }

    private static func inspect(_ profile: CompatibilityProfile, app: Installation) -> [TargetInspection] {
        profile.targets.map { target in
            let url = app.url.appending(path: target.path)
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey]),
                  values.isRegularFile == true else {
                return TargetInspection(path: target.path, exists: false, sha256: nil, mode: nil,
                                        matchesOriginal: false, matchesExpected: false)
            }
            let hash = try? FileIntegrity.sha256(url)
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
            let mode = (attributes?[.posixPermissions] as? NSNumber)?.intValue
            return TargetInspection(path: target.path, exists: true, sha256: hash, mode: mode,
                                    matchesOriginal: hash == target.originalSHA256,
                                    matchesExpected: hash.map { target.acceptedHashes.contains($0) } ?? false)
        }
    }

    private static func classify(_ profile: CompatibilityProfile, inspection: [TargetInspection]) -> ProfileState {
        if inspection.contains(where: { !$0.exists || !($0.matchesOriginal || $0.matchesExpected) }) {
            return .integrityMismatch
        }
        if inspection.allSatisfy(\.matchesExpected) { return .applied }
        if inspection.allSatisfy(\.matchesOriginal) { return .available }
        return .partial
    }
}
