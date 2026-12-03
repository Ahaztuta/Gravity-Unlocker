import AppKit
import Darwin
import Foundation

public struct ClientProcess: Codable, Sendable {
    public let pid: Int32
    public let component: String
}

public enum ProcessManager {
    public static func processes(for app: Installation) -> [ClientProcess] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 128)
        let actual = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard actual > 0 else { return [] }
        let root = app.url.path + "/"
        return pids.prefix(Int(actual)).compactMap { pid in
            var buffer = [CChar](repeating: 0, count: 4096)
            let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
            guard length > 0 else { return nil }
            let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
            let path = URL(fileURLWithPath: String(decoding: bytes, as: UTF8.self)).standardizedFileURL.path
            guard path.hasPrefix(root) else { return nil }
            return ClientProcess(pid: pid, component: String(path.dropFirst(root.count)))
        }
    }

    /// Asks every process of this installation to quit and waits for it.
    ///
    /// The wait is bounded; a client that will not quit is reported instead of
    /// being killed, because unsaved work is the user's, not ours.
    @MainActor
    public static func terminate(_ app: Installation) async throws {
        let matches = NSWorkspace.shared.runningApplications.filter {
            $0.bundleURL?.resolvingSymlinksInPath().path == app.url.path
        }
        for running in matches where !running.isTerminated {
            guard running.terminate() else { throw GravityError.message("Antigravity declined the quit request.") }
        }
        for _ in 0..<60 {
            if processes(for: app).isEmpty { return }
            try await Task.sleep(for: .milliseconds(250))
        }
        throw GravityError.message("Antigravity is still running. Save your changes and close it.")
    }

    @MainActor
    public static func launch(_ app: Installation) async throws {
        let options = NSWorkspace.OpenConfiguration()
        options.createsNewApplicationInstance = true
        let running = try await NSWorkspace.shared.openApplication(at: app.url, configuration: options)
        try await Task.sleep(for: .seconds(2))
        guard !running.isTerminated, processes(for: app).contains(where: { $0.pid == running.processIdentifier }) else {
            throw GravityError.message("Antigravity quit before startup could be confirmed.")
        }
    }

    @MainActor
    public static func restart(_ app: Installation) async throws {
        try await terminate(app)
        try await launch(app)
    }
}
