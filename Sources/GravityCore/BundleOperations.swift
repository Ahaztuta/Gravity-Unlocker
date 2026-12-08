import CryptoKit
import Darwin
import Foundation

/// Small filesystem operations shared by backup, apply and restore.
public enum BundleOperations {
    /// Copies a bundle preserving ACLs, extended attributes, resource forks and
    /// quarantine state. `ditto` is the only copy that keeps a signed bundle
    /// byte-identical to its origin.
    public static func copy(_ source: URL, to destination: URL) throws {
        let copy = Process()
        copy.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        copy.arguments = ["--rsrc", "--extattr", "--acl", "--qtn", source.path, destination.path]
        copy.standardOutput = FileHandle.nullDevice
        copy.standardError = FileHandle.nullDevice
        try copy.run()
        copy.waitUntilExit()
        guard copy.terminationStatus == 0 else {
            throw GravityError.message("Bundle copy failed (ditto \(copy.terminationStatus)).")
        }
    }

    /// Exchanges two paths atomically. Both must exist on the same volume.
    public static func swap(_ first: URL, _ second: URL) throws {
        guard renamex_np(first.path, second.path, UInt32(RENAME_SWAP)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    /// Adjusts a POSIX mode without touching the contents.
    public static func setMode(_ mode: Int, at url: URL) throws {
        guard chmod(url.path, mode_t(mode)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    /// True when the volume of `url` has at least `bytes` free.
    public static func hasFreeSpace(_ bytes: Int, at url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let free = values.volumeAvailableCapacityForImportantUsage else { return true }
        return free > Int64(bytes) + 64 * 1_048_576
    }

    /// A unique sibling path on the same volume as `bundle`, which an atomic
    /// rename can exchange with it.
    public static func sibling(of bundle: URL, label: String) -> URL {
        let suffix = bundle.pathExtension.lowercased() == "app" ? ".app" : ""
        return bundle.deletingLastPathComponent()
            .appending(path: ".gravity-\(label)-\(UUID().uuidString)\(suffix)", directoryHint: .isDirectory)
    }

    /// Deletes staging directories left behind by an interrupted run.
    ///
    /// Only directories this tool created are touched, only next to the bundle,
    /// and only when they are older than an hour.
    public static func removeStaleStages(near bundle: URL, olderThan: TimeInterval = 3600) {
        let fm = FileManager.default
        let parent = bundle.deletingLastPathComponent()
        // Staging directories are hidden, so `.skipsHiddenFiles` would hide
        // exactly the entries this function exists to find.
        guard let entries = try? fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: [.contentModificationDateKey],
                                                        options: []) else { return }
        let cutoff = Date().addingTimeInterval(-olderThan)
        for entry in entries where entry.lastPathComponent.hasPrefix(".gravity-stage-") {
            let modified = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            guard let modified, modified < cutoff else { continue }
            try? fm.removeItem(at: entry)
        }
    }

    public static func bundleSize(_ bundle: URL) -> Int {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: bundle, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else {
            return 0
        }
        var total = 0
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            if values?.isRegularFile == true { total += values?.fileSize ?? 0 }
        }
        return total
    }
}

/// A per-installation advisory lock shared by every process that can modify one
/// bundle: backups, restores, applies and the update watcher.
///
/// The lock lives outside both the bundle and the chosen backup directory so a
/// second copy of the tool with a different backup folder still collides.
public enum InstallationLock {
    public static var directory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/GravityUnlocker", directoryHint: .isDirectory)
    }

    public static func path(for app: Installation) -> URL {
        let name = FileIntegrity.hex(SHA256.hash(data: Data(app.url.path.utf8))) + ".lock"
        return directory.appending(path: name)
    }

    /// How long a second attempt waits before it is told the installation is
    /// busy. `flock` is per file, not per descriptor, so a descriptor that was
    /// closed microseconds ago by another task in the same process can still be
    /// visible for an instant. The wait is short and bounded: a real concurrent
    /// operation is still refused, it just takes 200 ms instead of 0.
    static let acquireAttempts = 6
    static let acquireDelayMicroseconds: useconds_t = 40_000

    /// Acquires the lock and returns the descriptor. The caller must close it.
    public static func acquire(_ app: Installation) throws -> Int32 {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        for attempt in 1...acquireAttempts {
            let descriptor = open(path(for: app).path, O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_RDWR, 0o600)
            guard descriptor >= 0 else { throw GravityError.message("Could not open the installation lock.") }
            if flock(descriptor, LOCK_EX | LOCK_NB) == 0 { return descriptor }
            close(descriptor)
            if attempt < acquireAttempts { usleep(acquireDelayMicroseconds) }
        }
        throw GravityError.message("Another operation is using this installation.")
    }

    /// Async variant: the descriptor stays open across `await`, which is what
    /// keeps a quit/stage/commit sequence exclusive.
    public static func withLockAsync<T>(_ app: Installation, _ body: () async throws -> T) async throws -> T {
        let descriptor = try acquire(app)
        defer { close(descriptor) }
        return try await body()
    }

    /// Runs `body` while holding an exclusive, non-blocking lock on the bundle.
    public static func withLock<T>(_ app: Installation, _ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let descriptor = try acquire(app)
        defer { close(descriptor) }
        return try body()
    }
}
