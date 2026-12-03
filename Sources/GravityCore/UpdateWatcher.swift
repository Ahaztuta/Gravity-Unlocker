import CoreServices
import Foundation

public struct ClientFingerprint: Codable, Equatable, Sendable {
    public let version: String
    public let build: String
    public let hashes: [String: String]

    public static func read(_ app: Installation) -> Self {
        let main = String(app.executable.path.dropFirst(app.url.path.count + 1))
        let files = [main] + app.components
        var hashes: [String: String] = [:]
        for relative in files {
            hashes[relative] = (try? FileIntegrity.sha256(app.url.appending(path: relative))) ?? "unreadable"
        }
        return Self(version: app.version, build: app.build, hashes: hashes)
    }

    public init(version: String, build: String, hashes: [String: String]) {
        self.version = version
        self.build = build
        self.hashes = hashes
    }

}

public final class UpdateWatcher {
    private let stream: FSEventStreamRef

    public init?(roots: [URL], matching: [URL]? = nil, handler: @escaping @Sendable () -> Void) {
        let paths = roots.map { $0.standardizedFileURL.path }
        guard !paths.isEmpty else { return nil }
        let callback = Callback(paths: (matching ?? roots).map { $0.standardizedFileURL.path }, action: handler)
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(callback).toOpaque(),
            retain: { pointer in
                guard let pointer else { return nil }
                _ = Unmanaged<Callback>.fromOpaque(pointer).retain()
                return pointer
            },
            release: { pointer in
                if let pointer { Unmanaged<Callback>.fromOpaque(pointer).release() }
            }, copyDescription: nil)
        guard let stream = FSEventStreamCreate(
            nil, { _, info, count, eventPaths, flags, _ in
                guard let info else { return }
                let callback = Unmanaged<Callback>.fromOpaque(info).takeUnretainedValue()
                let changes = unsafeBitCast(eventPaths, to: CFArray.self) as NSArray
                for index in 0..<count {
                    let rescan = UInt32(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged)
                    if flags[index] & rescan != 0 ||
                        (changes[index] as? String).map(callback.matches) == true {
                        callback.action()
                        return
                    }
                }
            }, &context, paths as CFArray, UInt64(kFSEventStreamEventIdSinceNow), 0.9,
            UInt32(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot)
        ) else { return nil }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, DispatchQueue(label: "gravity.events", qos: .utility))
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return nil
        }
    }

    deinit {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    private final class Callback: Sendable {
        let paths: [String]
        let action: @Sendable () -> Void

        init(paths: [String], action: @escaping @Sendable () -> Void) {
            self.paths = paths
            self.action = action
        }

        func matches(_ change: String) -> Bool {
            let path = URL(fileURLWithPath: change).standardizedFileURL.path
            return paths.contains { path == $0 || path.hasPrefix($0 + "/") || $0.hasPrefix(path + "/") }
        }
    }
}
