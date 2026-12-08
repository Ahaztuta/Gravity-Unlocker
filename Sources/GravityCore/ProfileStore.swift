import Foundation

/// Keeps a derived profile in step with the signature this build produces.
///
/// A profile records the checksum of a target after the local re-signature. That
/// checksum depends on the signing metadata (entitlements, runtime flag,
/// identifier), so when the signing code changes, profiles derived by an older
/// build would make a freshly patched installation look "modified by something
/// else". Updating the stored value after a successful apply keeps the state
/// honest instead of asking the user to rebuild the profile by hand.
public enum ProfileStore {
    public static func recordSignedHashes(_ hashes: [String: String], profileID: String) {
        let directory = ProfileDeriver.userDirectory
        let url = directory.appending(path: "\(profileID).json")
        guard FileManager.default.fileExists(atPath: url.path),
              var json = (try? Data(contentsOf: url))
                .flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }),
              var targets = json["targets"] as? [[String: Any]] else { return }
        var changed = false
        for index in targets.indices {
            guard let path = targets[index]["path"] as? String,
                  let hash = hashes[path] else { continue }
            if targets[index]["signedSHA256"] as? String != hash {
                targets[index]["signedSHA256"] = hash
                changed = true
            }
        }
        guard changed else { return }
        json["targets"] = targets
        guard let data = try? JSONSerialization.data(withJSONObject: json,
                                                     options: [.prettyPrinted, .sortedKeys]) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
