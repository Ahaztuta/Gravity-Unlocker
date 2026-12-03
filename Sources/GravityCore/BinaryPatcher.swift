import Foundation

public struct PatchProfile: Codable, Sendable {
    public let schema: Int
    public let identifier: String
    public let version: String
    public let build: String
    public let executableSHA256: String
}

public enum BinaryPatcher {
    // A profile must be distributed and reviewed with the app before it can match.
    private static let profiles: [PatchProfile] = []

    public static func dryRun(_ app: Installation, executableSHA256: String) -> PatchProfile? {
        guard !app.architectures.isEmpty else { return nil }
        return profiles.first {
            $0.schema == 1 && $0.identifier == app.identifier && $0.version == app.version &&
                $0.build == app.build && $0.executableSHA256 == executableSHA256
        }
    }
}
