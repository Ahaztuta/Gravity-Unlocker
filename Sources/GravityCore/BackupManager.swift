import CryptoKit
import Darwin
import Foundation

public struct BackupManifest: Codable, Identifiable, Sendable {
    public let id: String
    public let createdAt: Date
    public let identifier: String
    public let version: String
    public let build: String
    public let originalPath: String
    public let entries: [FileIntegrity.Entry]
}

public struct RestoreResult: Codable, Sendable {
    public let changed: Bool
    public let previousBundle: URL?
}

public struct BackupManager: Sendable {
    public static let defaultRoot = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Library/Application Support/GravityUnlocker/Backups")
    public let root: URL

    public init(root: URL = defaultRoot) {
        self.root = root.resolvingSymlinksInPath().standardizedFileURL
    }

    public func backups(for app: Installation) throws -> [BackupManifest] {
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [], options: [.skipsHiddenFiles])
            .compactMap { try? load($0.lastPathComponent) }
            .filter { $0.originalPath == app.url.path && $0.identifier == app.identifier }
            .sorted { $0.createdAt > $1.createdAt }
    }

    /// Creates (or re-verifies) the signed original for `app`.
    ///
    /// `requireGoogleSignature` is the production default. It is lowered only for
    /// synthetic fixtures used by the test suite, never by the application.
    public func create(_ app: Installation, requireGoogleSignature: Bool = true) throws -> BackupManifest {
        try withLock(app) {
            try createUnlocked(app, requireGoogleSignature: requireGoogleSignature)
        }
    }

    /// The body of `create`, for callers that already hold the installation lock
    /// (the transaction engine takes it once around quit, backup and commit).
    public func createUnlocked(_ app: Installation, requireGoogleSignature: Bool = true) throws -> BackupManifest {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let current = try AppDiscovery.inspect(app.url)
        let signed = !requireGoogleSignature || SignatureManager.verify(app.url).validGoogleSignature
        guard current.identifier == app.identifier, current.version == app.version, current.build == app.build,
              signed else {
            throw GravityError.message("A backup requires an intact Google-signed bundle matching the selected build.")
        }
        let key = FileIntegrity.hex(SHA256.hash(data: Data(
            [app.url.path, app.identifier, app.version, app.build].joined(separator: "\u{0}").utf8
        )))
        let destination = root.appending(path: key, directoryHint: .isDirectory)
        if FileManager.default.fileExists(atPath: destination.path) {
            return try verify(key, requireGoogleSignature: requireGoogleSignature)
        }
        let stage = root.appending(path: ".backup-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: stage) }
        let copy = payload(in: stage)
        try BundleOperations.copy(app.url, to: copy)
        let entries = try FileIntegrity.inventory(copy)
        let copySigned = !requireGoogleSignature || SignatureManager.verify(copy).validGoogleSignature
        guard try FileIntegrity.inventory(app.url) == entries, copySigned else {
            throw GravityError.message("The source changed or the backup signature failed validation.")
        }
        let manifest = BackupManifest(id: key, createdAt: .now, identifier: app.identifier, version: app.version,
                                      build: app.build, originalPath: app.url.path, entries: entries)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(manifest).write(to: stage.appending(path: "manifest.json"), options: .atomic)
        try FileManager.default.moveItem(at: stage, to: destination)
        return manifest
    }

    public func verify(_ id: String, requireGoogleSignature: Bool = true) throws -> BackupManifest {
        let manifest = try load(id)
        try check(payload(in: root.appending(path: id)), against: manifest,
                  requireGoogleSignature: requireGoogleSignature)
        return manifest
    }

    public func restore(_ id: String, to app: Installation, confirmed: Bool,
                        requireGoogleSignature: Bool = true) throws -> RestoreResult {
        guard confirmed else { throw GravityError.message("Restore requires explicit confirmation.") }
        return try withLock(app) {
            let manifest = try verify(id, requireGoogleSignature: requireGoogleSignature)
            guard manifest.identifier == app.identifier, manifest.originalPath == app.url.path else {
                throw GravityError.message("This backup belongs to a different installation.")
            }
            let current = try AppDiscovery.inspect(app.url)
            guard current.identifier == app.identifier, current.build == app.build, current.version == app.version else {
                throw GravityError.message("The selected installation changed. Refresh its status first.")
            }
            let existing = try FileIntegrity.inventory(app.url)
            let alreadyOriginal = try FileIntegrity.inventory(app.url) == manifest.entries &&
                (!requireGoogleSignature || SignatureManager.verify(app.url).validGoogleSignature)
            if alreadyOriginal {
                return RestoreResult(changed: false, previousBundle: nil)
            }
            guard ProcessManager.processes(for: app).isEmpty else {
                throw GravityError.message("Save your work and quit Antigravity before restoring.")
            }
            let holding = app.url.deletingLastPathComponent().appending(path: ".gravity-recovery-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: holding, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            let staged = holding.appending(path: app.url.lastPathComponent, directoryHint: .isDirectory)
            var preserve = false
            defer { if !preserve { try? FileManager.default.removeItem(at: holding) } }
            try BundleOperations.copy(payload(in: root.appending(path: id)), to: staged)
            try check(staged, against: manifest, requireGoogleSignature: requireGoogleSignature)
            guard try FileIntegrity.inventory(app.url) == existing, ProcessManager.processes(for: app).isEmpty else {
                throw GravityError.message("Antigravity started again while the original was being prepared. Close it and repeat the restore.")
            }
            try BundleOperations.swap(app.url, staged)
            preserve = true
            do {
                try check(app.url, against: manifest, requireGoogleSignature: requireGoogleSignature)
            } catch {
                do {
                    try BundleOperations.swap(app.url, staged)
                    preserve = false
                } catch {
                    throw GravityError.message("Rollback failed. The previous bundle is at \(staged.path).")
                }
                throw error
            }
            return RestoreResult(changed: true, previousBundle: staged)
        }
    }

    private func load(_ id: String) throws -> BackupManifest {
        guard id.utf8.count == 64, id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw GravityError.message("Invalid backup identifier.")
        }
        let directory = root.appending(path: id)
        let manifestURL = directory.appending(path: "manifest.json")
        guard directory.resolvingSymlinksInPath().path == directory.path,
              manifestURL.resolvingSymlinksInPath().path == manifestURL.path else {
            throw GravityError.message("Backup path contains symbolic links.")
        }
        let manifest = try JSONDecoder().decode(BackupManifest.self, from: Data(contentsOf: manifestURL))
        guard manifest.id == id else { throw GravityError.message("Backup manifest identifier mismatch.") }
        return manifest
    }

    private func check(_ bundle: URL, against manifest: BackupManifest,
                       requireGoogleSignature: Bool = true) throws {
        guard bundle.resolvingSymlinksInPath().path == bundle.path,
              try FileIntegrity.inventory(bundle) == manifest.entries else {
            throw GravityError.message("Backup inventory or SHA-256 mismatch.")
        }
        let app = try AppDiscovery.inspect(bundle)
        let signed = !requireGoogleSignature || SignatureManager.verify(bundle).validGoogleSignature
        guard app.identifier == manifest.identifier, app.version == manifest.version, app.build == manifest.build,
              signed else {
            throw GravityError.message("Bundle identity or Google signature validation failed.")
        }
    }

    private func payload(in directory: URL) -> URL {
        directory.appending(path: "Original.app", directoryHint: .isDirectory)
    }

    /// Runs `body` under the per-installation lock, refusing a backup directory
    /// that sits inside the bundle it would copy.
    public func withLock<T>(_ app: Installation, _ body: () throws -> T) throws -> T {
        guard root.path != app.url.path, !root.path.hasPrefix(app.url.path + "/") else {
            throw GravityError.message("Choose a backup directory outside the client bundle.")
        }
        return try InstallationLock.withLock(app) {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            return try body()
        }
    }
}
