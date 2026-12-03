import CryptoKit
import Foundation

public enum FileIntegrity {
    public static func sha256(_ file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty { hash.update(data: chunk) }
        return hex(hash.finalize())
    }

    public static func sha256(_ data: Data) -> String {
        hex(SHA256.hash(data: data))
    }

    static func hex<D: Sequence>(_ bytes: D) -> String where D.Element == UInt8 {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    public struct Entry: Codable, Equatable, Sendable {
        public let path: String
        public let mode: Int
        public let kind: String
        public let value: String
    }

    public static func inventory(_ root: URL) throws -> [Entry] {
        let fm = FileManager.default
        var enumerationError: Error?
        guard let entries = fm.enumerator(at: root, includingPropertiesForKeys: [],
                                          errorHandler: { _, error in enumerationError = error; return false }) else {
            throw GravityError.message("Could not read the bundle.")
        }
        let normalizedPath = root.standardizedFileURL.path
        var result: [Entry] = []
        for url in [root] + entries.compactMap({ $0 as? URL }) {
            let absolute = url.standardizedFileURL.path
            guard absolute == normalizedPath || absolute.hasPrefix(normalizedPath + "/") else {
                throw GravityError.message("The bundle inventory contains a path outside its root.")
            }
            let path = absolute == normalizedPath ? "." : String(absolute.dropFirst(normalizedPath.count + 1))
            let attributes = try fm.attributesOfItem(atPath: url.path)
            let mode = (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0
            let type = attributes[.type] as? FileAttributeType
            switch type {
            case .typeDirectory:
                result.append(Entry(path: path, mode: mode, kind: "directory", value: ""))
            case .typeRegular:
                result.append(Entry(path: path, mode: mode, kind: "file", value: try sha256(url)))
            case .typeSymbolicLink:
                let link = try fm.destinationOfSymbolicLink(atPath: url.path)
                guard !link.hasPrefix("/"), url.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(normalizedPath + "/") else {
                    throw GravityError.message("The bundle contains a symbolic link outside its root.")
                }
                result.append(Entry(path: path, mode: mode, kind: "symlink", value: link))
            default: throw GravityError.message("Unsupported filesystem item in bundle.")
            }
        }
        if let enumerationError { throw enumerationError }
        return result.sorted { $0.path < $1.path }
    }
}
