import Foundation

/// What changed between two scans of the same installation.
public enum ClientChange: String, Codable, Sendable {
    case none
    case versionChanged
    case buildChanged
    case componentChanged
    case installed
    case removed
}

/// The result of completing the update cycle after a file system event.
///
/// The cycle is deliberately conservative: an unknown version produces
/// `unsupported` and nothing is written. A backup of the *old* version is never
/// used to reconstruct a *new* one.
public struct UpdateOutcome: Codable, Sendable {
    public let observedAt: Date
    public let change: ClientChange
    public let previousVersion: String?
    public let currentVersion: String?
    public let previousBuild: String?
    public let currentBuild: String?
    public let state: AppState
    public let profileID: String?
    public let profileName: String?
    public let backupMatchesCurrentVersion: Bool
    public let canApplyAutomatically: Bool
    public let message: String
}

public enum UpdateCycle {
    public static func compare(previous: ClientFingerprint?, current: ClientFingerprint) -> ClientChange {
        guard let previous else { return .installed }
        if previous.version != current.version { return .versionChanged }
        if previous.build != current.build { return .buildChanged }
        if previous.hashes != current.hashes { return .componentChanged }
        return .none
    }

    /// Finishes the cycle: rescan, match a profile, check the backup, decide what
    /// the interface should say.
    public static func evaluate(app: Installation, previous: ClientFingerprint?,
                                catalog: ProfileCatalog, store: BackupManager,
                                signature override: SignatureStatus? = nil) -> UpdateOutcome {
        let current = ClientFingerprint.read(app)
        let change = compare(previous: previous, current: current)
        let assessment = ProfileResolver.assess(app, catalog: catalog)
        let backups = (try? store.backups(for: app)) ?? []
        let backupCurrent = backups.contains { $0.version == app.version && $0.build == app.build }
        let signature = override ?? SignatureManager.verify(app.url, deep: false)
        let state = ClientStatus.resolveState(signature: signature, profile: assessment,
                                              hasBackup: !backups.isEmpty,
                                              architectures: app.architectures,
                                              catalogueKnowsApp: catalog.profiles.contains {
                                                  ProfileResolver.appType(for: app.identifier) == $0.appType
                                              })
        let automatic = assessment.state == .available && signature.validGoogleSignature
        let message: String
        switch state {
        case .unsupported:
            message = "Antigravity \(app.version) (\(app.build)) has no compatible profile; nothing will be changed."
        case .profileAvailable, .original:
            message = "A profile is available for \(app.version) (\(app.build))."
        case .modified:
            message = "The compatible profile is already active."
        case .partiallyModified, .integrityMismatch, .restoreRequired, .signatureError:
            message = "The installation needs attention before it can be used."
        default:
            message = change == .none ? "No change." : "Update detected."
        }
        return UpdateOutcome(observedAt: .now, change: change,
                             previousVersion: previous?.version, currentVersion: app.version,
                             previousBuild: previous?.build, currentBuild: app.build,
                             state: state, profileID: assessment.profile?.id,
                             profileName: assessment.profile?.displayName,
                             backupMatchesCurrentVersion: backupCurrent,
                             canApplyAutomatically: automatic && !backupCurrent,
                             message: message)
    }

    /// Waits until the installation's files stop changing, so a half-written
    /// update is never inspected. Returns nil if the deadline passes first.
    public static func waitForStability(_ app: Installation, interval: Duration = .milliseconds(400),
                                        deadline: Duration = .seconds(90)) async -> ClientFingerprint? {
        let started = ContinuousClock.now
        var lastSeen: ClientFingerprint?
        while ContinuousClock.now - started < deadline {
            guard let current = try? AppDiscovery.inspect(app.url) else {
                lastSeen = nil
                try? await Task.sleep(for: interval)
                continue
            }
            let fingerprint = ClientFingerprint.read(current)
            if fingerprint == lastSeen { return fingerprint }
            lastSeen = fingerprint
            try? await Task.sleep(for: interval)
        }
        return lastSeen
    }
}

/// Wraps an FSEvents watcher as an async sequence with a debounce, so a burst of
/// file system activity produces one cycle instead of hundreds.
public final class WatcherSequence: @unchecked Sendable {
    public let events: AsyncStream<Void>
    private let watcher: UpdateWatcher?
    private let continuation: AsyncStream<Void>.Continuation

    private final class Debouncer: @unchecked Sendable {
        private let lock = NSLock()
        private let continuation: AsyncStream<Void>.Continuation
        private let debounce: Duration
        private var pending: Task<Void, Never>?

        init(continuation: AsyncStream<Void>.Continuation, debounce: Duration) {
            self.continuation = continuation
            self.debounce = debounce
        }

        func touch() {
            lock.lock()
            pending?.cancel()
            pending = Task { [debounce, continuation] in
                guard (try? await Task.sleep(for: debounce)) != nil else { return }
                continuation.yield()
            }
            lock.unlock()
        }

        func cancel() {
            lock.lock()
            pending?.cancel()
            pending = nil
            lock.unlock()
            continuation.finish()
        }
    }

    public init?(roots: [URL], matching: [URL]? = nil, debounce: Duration = .seconds(1)) {
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        let debouncer = Debouncer(continuation: continuation, debounce: debounce)
        guard let watcher = UpdateWatcher(roots: roots, matching: matching, handler: { debouncer.touch() }) else {
            return nil
        }
        self.watcher = watcher
        self.events = stream
        self.continuation = continuation
        continuation.onTermination = { _ in debouncer.cancel() }
    }

    public func cancel() { continuation.finish() }
}
