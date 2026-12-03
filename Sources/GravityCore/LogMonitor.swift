import Foundation

public enum LogMonitor {
    public static var roots: [URL] {
        let library = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library")
        return ["Logs/Antigravity", "Logs/Antigravity IDE", "Application Support/Antigravity/logs",
                "Application Support/Antigravity IDE/logs"].map { library.appending(path: $0) }
    }

    public static func roots(for app: Installation) -> [URL] {
        let product = app.identifier == "com.google.antigravity-ide" ? "Antigravity IDE" : "Antigravity"
        return roots.filter { $0.pathComponents.contains(product) }
    }

    /// The most recently modified log files across the given roots.
    ///
    /// Only the file's name, modification date and the fixed source label are
    /// ever kept; the path itself is never part of a report.
    static func candidateFiles(roots: [URL]) -> [(url: URL, modified: Date, source: String)] {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]
        var files: [(url: URL, modified: Date, source: String)] = []
        for input in roots {
            let root = input.standardizedFileURL
            guard root.resolvingSymlinksInPath().path == root.path,
                  let entries = fm.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                              options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let entry as URL in entries {
                let file = entry.standardizedFileURL
                guard file.pathExtension.lowercased() == "log", file.pathComponents.count - root.pathComponents.count <= 5,
                      let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true,
                      values.isSymbolicLink != true, file.resolvingSymlinksInPath().path.hasPrefix(root.path + "/") else { continue }
                let source = sourceLabel(file.deletingPathExtension().lastPathComponent)
                files.append((file, values.contentModificationDate ?? .now, source))
            }
        }
        return files
    }

    /// Parses the tail of the newest files into `(date, source, line)` tuples.
    /// Callers keep only what they need; raw lines never leave this function.
    static func lines(roots: [URL]) -> [(date: Date, source: String, line: String)] {
        let files = candidateFiles(roots: roots)
        let iso = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions.insert(.withFractionalSeconds)
        let local = DateFormatter()
        local.locale = Locale(identifier: "en_US_POSIX")
        local.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        var output: [(date: Date, source: String, line: String)] = []
        for item in files.sorted(by: { $0.modified > $1.modified }).prefix(32) {
            guard let handle = try? FileHandle(forReadingFrom: item.url) else { continue }
            defer { try? handle.close() }
            guard let end = try? handle.seekToEnd() else { continue }
            let start = end > 262_144 ? end - 262_144 : 0
            guard (try? handle.seek(toOffset: start)) != nil,
                  let data = try? handle.read(upToCount: 262_144) else { continue }
            let text = String(decoding: data, as: UTF8.self)
            for line in text.split(separator: "\n").dropFirst(start > 0 ? 1 : 0) {
                let match = line.prefix(60).range(of: #"\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:?\d{2})?"#,
                                                  options: .regularExpression)
                let stamp = match.map { String(line.prefix(60)[$0]) }
                let date = stamp.flatMap { fractional.date(from: $0) ?? iso.date(from: $0) ?? local.date(from: $0) }
                output.append((date ?? item.modified, item.source, String(line)))
            }
        }
        return output
    }

    /// Availability markers, including the positive one, from the same window.
    public static func availabilityEvents(roots: [URL] = roots) -> [RegionalDiagnostics.AvailabilityEvent] {
        var seen: Set<String> = []
        var result: [RegionalDiagnostics.AvailabilityEvent] = []
        for entry in lines(roots: roots) {
            guard let state = RegionalDiagnostics.classify(entry.line) else { continue }
            let event = RegionalDiagnostics.AvailabilityEvent(date: entry.date, availability: state, apiHost: nil,
                                                             httpStatus: nil, source: entry.source,
                                                             clientVersion: nil)
            guard seen.insert(event.id).inserted else { continue }
            result.append(event)
        }
        return result.sorted { $0.date > $1.date }
    }

    public static func recent(roots: [URL] = roots) -> [ClientError] {
        let files = candidateFiles(roots: roots)
        let iso = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions.insert(.withFractionalSeconds)
        let local = DateFormatter()
        local.locale = Locale(identifier: "en_US_POSIX")
        local.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        let results = files.sorted { $0.modified > $1.modified }.prefix(32).flatMap { item -> [ClientError] in
            guard let handle = try? FileHandle(forReadingFrom: item.url) else { return [] }
            defer { try? handle.close() }
            do {
                let end = try handle.seekToEnd()
                let start = end > 262_144 ? end - 262_144 : 0
                try handle.seek(toOffset: start)
                guard let data = try handle.read(upToCount: 262_144) else { return [] }
                let lines = String(decoding: data, as: UTF8.self).split(separator: "\n").dropFirst(start > 0 ? 1 : 0)
                return lines.compactMap { line in
                    guard let category = ErrorAnalyzer.classify(String(line)) else { return nil }
                    let timestamps = line.prefix(60)
                    let match = timestamps.range(of: #"\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:?\d{2})?"#,
                                                 options: .regularExpression)
                    let stamp = match.map { String(timestamps[$0]) }
                    let date = stamp.flatMap { fractional.date(from: $0) ?? iso.date(from: $0) ?? local.date(from: $0) }
                    return ClientError(category: category, date: date ?? item.modified, estimatedTime: date == nil, source: item.source)
                }
            } catch { return [] }
        }
        return Array(Set(results).sorted { $0.date > $1.date }.prefix(100))
    }

    private static func sourceLabel(_ name: String) -> String {
        switch name.lowercased() {
        case "language_server", "ls-main", "main", "renderer", "sharedprocess", "exthost", "window", "remoteagent": name
        default: "Antigravity"
        }
    }
}
