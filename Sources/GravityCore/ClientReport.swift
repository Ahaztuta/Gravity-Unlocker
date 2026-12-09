import Foundation

/// A full description of what is on this Mac, gathered only from local files.
///
/// It deliberately performs no network request: the question "why did the patch
/// not help" is answered by the client's own bytes, signature and log, not by
/// pinging Google.
public struct ClientReport: Codable, Sendable {
    public struct Bundle: Codable, Sendable {
        public let path: String
        public let identifier: String
        public let version: String
        public let build: String
        public let architectures: [String]
        public let signature: SignatureStatus
        public let runtimeFlag: Bool
        public let entitlements: [String]
    }

    public struct Target: Codable, Sendable {
        public let path: String
        public let size: Int64
        public let sha256: String?
        public let ineligible: Int
        public let inexigible: Int
        public let matchesOriginal: Bool
        public let matchesExpected: Bool
    }

    public struct Backup: Codable, Sendable {
        public let id: String
        public let version: String
        public let build: String
        public let createdAt: Date
        public let verified: Bool
    }

    public struct LogLine: Codable, Sendable {
        public let date: Date
        public let category: String
        public let source: String
    }

    public struct Environment: Codable, Sendable {
        public let macOS: String
        public let architecture: String
        public let appVersion: String
        public let freeSpace: Int64?
    }

    public let generatedAt: Date
    public let environment: Environment
    public let bundle: Bundle?
    public let profile: String?
    public let profileState: String
    public let profileTestStatus: String?
    public let targets: [Target]
    public let backups: [Backup]
    public let errors: [LogLine]
    public let state: String
}

public enum ClientReportBuilder {
    public static func make(app: Installation?, catalog: ProfileCatalog, store: BackupManager,
                            appVersion: String) -> ClientReport {
        let signature = app.map { SignatureManager.verify($0.url) } ?? SignatureStatus(
            state: .unknown, validGoogleSignature: false, code: 0, detail: "no installation",
            localComponents: [], brokenComponents: [])
        var runtime = false
        var entitlements: [String] = []
        if let app {
            let metadata = CodeSigner.metadata(of: app.url)
            runtime = metadata.runtime
            if let data = metadata.entitlements,
               let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
                entitlements = plist.keys.sorted()
            }
        }
        let assessment = app.map { ProfileResolver.assess($0, catalog: catalog) } ?? .empty
        var targets: [ClientReport.Target] = []
        if let app {
            for target in assessment.targets {
                let url = app.url.appending(path: target.path)
                let data = (try? Data(contentsOf: url, options: .mappedIfSafe)) ?? Data()
                let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?
                    .int64Value ?? 0
                targets.append(ClientReport.Target(
                    path: target.path, size: size, sha256: target.sha256,
                    ineligible: occurrences(of: "ineligible", in: data),
                    inexigible: occurrences(of: "inexigible", in: data),
                    matchesOriginal: target.matchesOriginal,
                    matchesExpected: target.matchesExpected))
            }
        }
        var backups: [ClientReport.Backup] = []
        if let app, let manifests = try? store.backups(for: app) {
            backups = manifests.map { manifest in
                let verified = (try? store.verify(manifest.id)) != nil
                return ClientReport.Backup(id: manifest.id, version: manifest.version,
                                           build: manifest.build, createdAt: manifest.createdAt,
                                           verified: verified)
            }
        }
        let errors = app.map { LogMonitor.recent(roots: LogMonitor.roots(for: $0)) } ?? LogMonitor.recent()
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let free = (try? FileManager.default.attributesOfFileSystem(forPath: "/"))?[.systemFreeSize] as? NSNumber
        return ClientReport(
            generatedAt: .now,
            environment: ClientReport.Environment(
                macOS: "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
                architecture: architectureName(), appVersion: appVersion,
                freeSpace: free?.int64Value),
            bundle: app.map {
                ClientReport.Bundle(path: $0.url.path, identifier: $0.identifier, version: $0.version,
                                    build: $0.build, architectures: $0.architectures, signature: signature,
                                    runtimeFlag: runtime, entitlements: entitlements)
            },
            profile: assessment.profile?.id,
            profileState: assessment.state.rawValue,
            profileTestStatus: assessment.profile?.testStatus.state,
            targets: targets,
            backups: backups,
            errors: errors.suffix(15).map {
                ClientReport.LogLine(date: $0.date, category: $0.category.rawValue, source: $0.source)
            },
            state: app == nil ? "notInstalled" : "inspected")
    }

    static func occurrences(of needle: String, in data: Data) -> Int {
        guard let token = needle.data(using: .utf8), !token.isEmpty else { return 0 }
        var count = 0
        var index = data.startIndex
        while let range = data.range(of: token, in: index..<data.endIndex) {
            count += 1
            index = range.upperBound
        }
        return count
    }

    private static func architectureName() -> String {
        #if arch(arm64)
        "arm64"
        #elseif arch(x86_64)
        "x86_64"
        #else
        "unknown"
        #endif
    }
}

public extension ClientReport {
    /// Plain text for a chat message: no JSON, no paths to secrets.
    func text() -> String {
        var lines: [String] = []
        lines.append("Gravity Unlocker \(environment.appVersion) · отчёт о клиенте")
        lines.append("macOS \(environment.macOS), \(environment.architecture)")
        if let free = environment.freeSpace {
            lines.append("Свободно на диске: \(ByteCountFormatter.string(fromByteCount: free, countStyle: .file))")
        }
        lines.append("")
        if let bundle {
            lines.append("Клиент: \(bundle.path)")
            lines.append("Версия: \(bundle.version) (\(bundle.build)), \(bundle.architectures.joined(separator: "+"))")
            lines.append("Подпись: \(bundle.signature.state.rawValue) — \(bundle.signature.detail)")
            lines.append("Hardened runtime: \(bundle.runtimeFlag ? "да" : "нет")")
            lines.append("Entitlements: \(bundle.entitlements.isEmpty ? "нет" : bundle.entitlements.joined(separator: ", "))")
            if !bundle.signature.localComponents.isEmpty {
                lines.append("Локально подписаны: \(bundle.signature.localComponents.joined(separator: ", "))")
            }
            if !bundle.signature.brokenComponents.isEmpty {
                lines.append("Сломанные подписи: \(bundle.signature.brokenComponents.joined(separator: ", "))")
            }
        } else {
            lines.append("Клиент: не найден")
        }
        lines.append("")
        lines.append("Профиль: \(profile ?? "нет") · \(profileState) · тест: \(profileTestStatus ?? "—")")
        for target in targets {
            lines.append("Файл \(target.path)")
            lines.append("  размер: \(ByteCountFormatter.string(fromByteCount: target.size, countStyle: .file))")
            lines.append("  SHA-256: \(target.sha256 ?? "—")")
            lines.append("  вхождений: ineligible \(target.ineligible), inexigible \(target.inexigible)")
            lines.append("  совпадает: оригинал \(target.matchesOriginal ? "да" : "нет"), патч \(target.matchesExpected ? "да" : "нет")")
        }
        lines.append("")
        lines.append("Копий оригинала: \(backups.count)")
        for backup in backups.prefix(5) {
            lines.append("  \(backup.id.prefix(16)) · \(backup.version) (\(backup.build)) · \(backup.verified ? "цела" : "повреждена")")
        }
        if !errors.isEmpty {
            lines.append("")
            lines.append("Последние события журнала клиента:")
            for line in errors {
                lines.append("  \(line.date.formatted(.iso8601)) · \(line.category) · \(line.source)")
            }
        }
        return lines.joined(separator: "\n")
    }
}
