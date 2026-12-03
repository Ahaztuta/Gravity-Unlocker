import AppKit
import Darwin
import Foundation

public struct Installation: Codable, Identifiable, Hashable, Sendable {
    public let url: URL
    public let identifier: String
    public let name: String
    public let version: String
    public let build: String
    public let executable: URL
    public let architectures: [String]
    public let components: [String]
    public var id: URL { url }
}

public enum GravityError: LocalizedError {
    case message(String)
    public var errorDescription: String? {
        switch self { case .message(let value): value }
    }
}

public enum AppDiscovery {
    public static let identifiers: Set<String> = ["com.google.antigravity", "com.google.antigravity-ide"]

    public static func scan(roots: [URL] = [
        URL(fileURLWithPath: "/Applications", isDirectory: true),
        FileManager.default.homeDirectoryForCurrentUser.appending(path: "Applications")
    ]) -> [Installation] {
        let fm = FileManager.default
        var paths: Set<URL> = []
        return roots.flatMap { root -> [Installation] in
            guard let entries = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                              options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
            return entries.compactMap { item in
                guard let url = item as? URL, url.pathExtension.lowercased() == "app",
                      let app = try? inspect(url), paths.insert(app.url).inserted else { return nil }
                return app
            }
        }.sorted { $0.url.path < $1.url.path }
    }

    public static func inspect(_ input: URL) throws -> Installation {
        let url = input.resolvingSymlinksInPath().standardizedFileURL
        let info = url.appending(path: "Contents/Info.plist")
        let data = try Data(contentsOf: info)
        guard let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let identifier = plist["CFBundleIdentifier"] as? String, identifiers.contains(identifier),
              let executableName = plist["CFBundleExecutable"] as? String,
              !executableName.isEmpty, !executableName.contains("/"), executableName != ".", executableName != "..",
              let version = plist["CFBundleShortVersionString"] as? String, !version.isEmpty,
              let build = plist["CFBundleVersion"] as? String, !build.isEmpty else {
            throw GravityError.message("Unsupported Antigravity bundle metadata.")
        }
        let executable = url.appending(path: "Contents/MacOS").appending(path: executableName)
        guard executable.resolvingSymlinksInPath().path.hasPrefix(url.path + "/") else {
            throw GravityError.message("The bundle executable points outside the installation.")
        }
        let architectures = Bundle(url: url)?.executableArchitectures ?? []
        let archNames = architectures.map { number in
            switch number.int32Value {
            case CPU_TYPE_ARM64: "arm64"
            case CPU_TYPE_X86_64: "x86_64"
            default: "CPU \(number)"
            }
        }
        let fm = FileManager.default
        var components: [String] = []
        if let entries = fm.enumerator(at: url.appending(path: "Contents"), includingPropertiesForKeys: [.isRegularFileKey],
                                      options: [.skipsHiddenFiles]) {
            for case let file as URL in entries {
                let name = file.lastPathComponent
                let relative = String(file.standardizedFileURL.path.dropFirst(url.path.count + 1))
                if (name == "language_server" || name.hasPrefix("language_server_") || relative.contains("/Contents/MacOS/")),
                   (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                   fm.isExecutableFile(atPath: file.path) {
                    components.append(relative)
                }
            }
        }
        return Installation(url: url, identifier: identifier,
                            name: (plist["CFBundleDisplayName"] ?? plist["CFBundleName"]) as? String ?? url.deletingPathExtension().lastPathComponent,
                            version: version, build: build, executable: executable,
                            architectures: archNames, components: components.sorted())
    }
}
