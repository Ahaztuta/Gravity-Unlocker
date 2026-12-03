import Foundation

/// The single state the interface shows for the local installation.
///
/// It describes files only. Whether Google's API answers is a separate value
/// (`RegionalReport`), because a green local state says nothing about access.
public enum AppState: String, Codable, Sendable {
    case notInstalled = "NotInstalled"
    /// Pristine Google-signed client and no profile exists for it at all.
    case original = "Original"
    /// Pristine client for which a compatible profile is loaded.
    case profileAvailable = "ProfileAvailable"
    /// Every component matches the profile's expected result.
    case modified = "Modified"
    /// Some components match the expected result and some do not.
    case partiallyModified = "PartiallyModified"
    /// A profile exists for this application but not for this version, build or
    /// architecture. Nothing may be changed.
    case unsupported = "Unsupported"
    /// The files match neither the originals nor any expected result: this is not
    /// the build the profile was written for.
    case integrityMismatch = "IntegrityMismatch"
    /// A modified or damaged client has a verified original backup available.
    case restoreRequired = "RestoreRequired"
    case updateDetected = "UpdateDetected"
    case operationInProgress = "OperationInProgress"
    case signatureError = "SignatureError"
    case networkError = "NetworkError"
}

public struct ClientStatus: Codable, Sendable {
    public let app: Installation
    public let executableSHA256: String?
    public let signature: SignatureStatus
    public let gatekeeperAccepted: Bool?
    public let processes: [ClientProcess]
    public let profile: ProfileAssessment
    public let state: AppState
    public let profileAvailable: Bool
    public let backupIDs: [String]
    /// Modification date of the bundle's Info.plist, i.e. when it was installed
    /// or last updated by Google.
    public let lastModified: Date?
    public let latestError: ClientError?

    public static func read(_ app: Installation, store: BackupManager, catalog: ProfileCatalog,
                            gatekeeper: Bool = false) throws -> Self {
        let hash = try? FileIntegrity.sha256(app.executable)
        let signature = SignatureManager.verify(app.url)
        let profile = ProfileResolver.assess(app, catalog: catalog)
        let backups = (try? store.backups(for: app)) ?? []
        let lastModified = (try? FileManager.default
            .attributesOfItem(atPath: app.url.appending(path: "Contents/Info.plist").path))?[.modificationDate] as? Date
        let processList = ProcessManager.processes(for: app)
        let state = resolveState(signature: signature, profile: profile,
                                 hasBackup: !backups.isEmpty, architectures: app.architectures,
                                 catalogueKnowsApp: catalog.profiles.contains {
                                     ProfileResolver.appType(for: app.identifier) == $0.appType
                                 })
        return Self(app: app, executableSHA256: hash, signature: signature,
                    gatekeeperAccepted: gatekeeper ? SignatureManager.gatekeeper(app.url) : nil,
                    processes: processList, profile: profile, state: state,
                    profileAvailable: profile.state == .available,
                    backupIDs: backups.map(\.id), lastModified: lastModified,
                    latestError: LogMonitor.recent(roots: LogMonitor.roots(for: app)).first)
    }

    /// The decision table, kept in one place so the CLI and the interface cannot
    /// disagree.
    public static func resolveState(signature: SignatureStatus, profile: ProfileAssessment,
                                    hasBackup: Bool, architectures: [String],
                                    catalogueKnowsApp: Bool) -> AppState {
        if architectures.isEmpty { return .unsupported }
        switch profile.state {
        case .applied: return .modified
        case .partial: return .partiallyModified
        case .available: return .profileAvailable
        case .integrityMismatch: return .integrityMismatch
        case .noProfile:
            switch signature.state {
            case .unsigned, .invalid, .damagedBundle, .rejectedByGatekeeper:
                return hasBackup ? .restoreRequired : .signatureError
            case .localAdHoc:
                return hasBackup ? .restoreRequired : .integrityMismatch
            case .originalGoogle, .unknown:
                return catalogueKnowsApp ? .unsupported : .original
            }
        }
    }
}
