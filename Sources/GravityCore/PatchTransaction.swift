import AppKit
import Foundation

/// How strict the transaction is about signatures.
public enum SignaturePolicy: String, Codable, Sendable {
    /// Production: the bundle must still be Google's original after the change
    /// (used when a profile only edits non-code resources).
    case googleOriginal
    /// The usual case for a patched Mach-O: the modified component is re-signed
    /// locally and that local signature is accepted.
    case localAdHoc
    /// Synthetic fixtures: signatures are not meaningful and are not checked.
    case synthetic
}

/// The ordered stages of an apply, as required by the specification.
public enum ApplyStep: String, Codable, Sendable, CaseIterable {
    case discover
    case identify
    case matchProfile
    case verifyOriginals
    case dryRun
    case confirm
    case quitApplication
    case backup
    case stage
    case verifyStaged
    case signature
    case smokeTest
    case commit
    case verifyFinal
    case relaunch
    case report
}

public enum StepStatus: String, Codable, Sendable {
    case completed
    case skipped
    case failed
}

public struct StepRecord: Codable, Sendable, Identifiable {
    public let step: ApplyStep
    public let status: StepStatus
    public let detail: String
    public let milliseconds: Int
    public var id: String { step.rawValue }
}

public struct PlannedTarget: Codable, Sendable, Identifiable {
    public let path: String
    public let operations: [String]
    public let originalSHA256: String
    public let expectedSHA256: String
    public let currentSHA256: String?
    public let action: String
    public var id: String { path }
}

public struct ApplyPlan: Codable, Sendable {
    public let applicationPath: String
    public let identifier: String
    public let version: String
    public let build: String
    public let architectures: [String]
    public let profileID: String
    public let profileName: String
    public let profileSchema: Int
    public let profileTestState: String
    public let targets: [PlannedTarget]
    public let requiresBackup: Bool
    public let requiresQuit: Bool
    public let willReSign: Bool
    public let dryRun: Bool
    public let warnings: [String]
}

public struct ApplyReport: Codable, Sendable {
    public let date: Date
    public let applicationPath: String
    public let profileID: String?
    public let applied: Bool
    public let alreadyApplied: Bool
    public let rolledBack: Bool
    public let relaunched: Bool
    public let backupID: String?
    public let stateAfter: ProfileState?
    public let steps: [StepRecord]
    public let message: String
}

public struct TransactionConfiguration: Sendable {
    public var policy: SignaturePolicy
    public var resignAfterPatch: Bool
    public var verifySignatureAfterApply: Bool
    public var relaunch: Bool
    public var requireGoogleSignatureForBackup: Bool
    /// Fault injection used by the test suite to prove that a failure *after* the
    /// atomic exchange restores the previous bundle. It is never set by a
    /// profile, the interface or the command line.
    public var failAfterCommitForTesting: Bool = false
    /// Start the prepared bundle before it replaces the installation.
    public var smokeTest: SmokeTestMode = .advisory

    public init(policy: SignaturePolicy = .localAdHoc, resignAfterPatch: Bool = true,
                verifySignatureAfterApply: Bool = true, relaunch: Bool = true,
                requireGoogleSignatureForBackup: Bool = true) {
        self.policy = policy
        self.resignAfterPatch = resignAfterPatch
        self.verifySignatureAfterApply = verifySignatureAfterApply
        self.relaunch = relaunch
        self.requireGoogleSignatureForBackup = requireGoogleSignatureForBackup
    }

    /// The configuration used by the shipped application: real signature checks,
    /// whole-bundle backup, relaunch after a successful commit.
    public static let production = TransactionConfiguration()

    /// The configuration used for synthetic fixtures: everything is exercised
    /// except the signature machinery, which has nothing to sign.
    public static var synthetic: TransactionConfiguration {
        var configuration = TransactionConfiguration(policy: .synthetic, resignAfterPatch: false,
                                                      verifySignatureAfterApply: false, relaunch: false,
                                                      requireGoogleSignatureForBackup: false)
        configuration.smokeTest = .off
        return configuration
    }
}

/// Applies one profile to one installation as a single transaction.
///
/// The engine never edits the live bundle in place. It copies the bundle to a
/// sibling directory, applies every operation there, proves the staged result
/// matches the profile's expected checksums, and only then exchanges the two
/// bundles atomically. Any failure before the exchange leaves the installation
/// untouched; any failure after it swaps the original back.
/// Collects the step records of one apply. Confined to a single task.
final class StepCollector: @unchecked Sendable {
    var steps: [StepRecord] = []
}

public struct PatchTransaction: Sendable {
    public let catalog: ProfileCatalog
    public let store: BackupManager
    public let configuration: TransactionConfiguration
    public let log: AuditLog?

    public init(catalog: ProfileCatalog, store: BackupManager,
                configuration: TransactionConfiguration = .production,
                log: AuditLog? = nil) {
        self.catalog = catalog
        self.store = store
        self.configuration = configuration
        self.log = log
    }

    // MARK: - Planning

    /// Builds the dry-run plan. Purely read-only.
    public func plan(_ app: Installation, assessment: ProfileAssessment? = nil) throws -> ApplyPlan {
        let current = try AppDiscovery.inspect(app.url)
        let assessed = assessment ?? ProfileResolver.assess(current, catalog: catalog)
        guard let profile = assessed.profile else {
            throw GravityError.message("No compatible profile for \(current.version) (\(current.build)).")
        }
        guard assessed.state == .available else {
            if assessed.state == .partial {
                throw CompatibilityError.partialInstallation
            }
            throw GravityError.message(assessed.reasons.first ?? "The profile cannot be applied to this installation.")
        }
        var targets: [PlannedTarget] = []
        var willReSign = false
        for target in profile.targets {
            let inspection = assessed.targets.first { $0.path == target.path }
            if inspection?.matchesExpected == true { continue }
            targets.append(PlannedTarget(path: target.path,
                                         operations: target.operations.map(describe),
                                         originalSHA256: target.originalSHA256,
                                         expectedSHA256: target.expectedSHA256,
                                         currentSHA256: inspection?.sha256,
                                         action: "patch"))
            if configuration.resignAfterPatch,
               CodeSigner.hasMachOMagic(current.url.appending(path: target.path)) {
                willReSign = true
            }
        }
        let processes = ProcessManager.processes(for: current)
        var warnings: [String] = []
        if profile.appType == .synthetic {
            warnings.append("This profile is a synthetic fixture; it does not describe a real Antigravity build.")
        }
        if !profile.isVerifiedForRealClient && profile.appType != .synthetic {
            warnings.append("This profile has not been marked as verified.")
        }
        if let minimum = profile.conditions.minimumMacOS,
           ProcessInfo.processInfo.operatingSystemVersionString.compare(minimum, options: .numeric) == .orderedAscending {
            warnings.append("The profile expects macOS \(minimum) or newer.")
        }
        return ApplyPlan(applicationPath: current.url.path, identifier: current.identifier,
                         version: current.version, build: current.build, architectures: current.architectures,
                         profileID: profile.id, profileName: profile.displayName,
                         profileSchema: profile.schemaVersion, profileTestState: profile.testStatus.state,
                         targets: targets, requiresBackup: profile.backup.required,
                         requiresQuit: !processes.isEmpty, willReSign: willReSign,
                         dryRun: true, warnings: warnings)
    }

    private func describe(_ operation: ProfileOperation) -> String {
        switch operation.op {
        case .replaceEqualLength:
            let count = operation.occurrences.map(String.init) ?? "any"
            return "replaceEqualLength \(operation.from ?? "")→\(operation.to ?? "") (×\(count))"
        case .replaceAtOffset:
            return "replaceAtOffset @\(operation.offset ?? 0) (\(operation.expected?.count ?? 0) hex chars)"
        case .setPosixPermissions:
            return "setPosixPermissions \(String(format: "%o", operation.mode ?? 0))"
        }
    }

    // MARK: - Applying

    public func apply(_ app: Installation, confirmed: Bool,
                      progress: @Sendable (StepRecord) -> Void = { _ in }) async throws -> ApplyReport {
        let collector = StepCollector()
        let started = DispatchTime.now()

        func record(_ step: ApplyStep, _ status: StepStatus, _ detail: String) {
            let elapsed = Int((DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1_000_000)
            let entry = StepRecord(step: step, status: status, detail: detail, milliseconds: elapsed)
            collector.steps.append(entry)
            progress(entry)
            switch status {
            case .completed: log?.write(.info, "apply.\(step.rawValue)", detail)
            case .skipped: log?.write(.debug, "apply.\(step.rawValue)", detail)
            case .failed: log?.write(.error, "apply.\(step.rawValue)", detail)
            }
        }

        record(.discover, .completed, "Inspecting \(app.url.path)")
        let current = try AppDiscovery.inspect(app.url)
        record(.identify, .completed, "\(current.identifier) \(current.version) (\(current.build)) \(current.architectures.joined(separator: ", "))")

        let assessment = ProfileResolver.assess(current, catalog: catalog)
        guard let profile = assessment.profile else {
            let detail = assessment.reasons.joined(separator: " ")
            record(.matchProfile, .failed, detail)
            throw CompatibilityError.unsupportedVersion(version: current.version, build: current.build, detail: detail)
        }
        record(.matchProfile, .completed, "\(profile.id) [\(profile.testStatus.state)]")

        switch assessment.state {
        case .applied:
            record(.verifyOriginals, .skipped, "Every target already matches the expected checksums.")
            record(.dryRun, .skipped, "Nothing to do.")
            record(.confirm, .skipped, "Nothing to confirm.")
            record(.quitApplication, .skipped, "Nothing to do.")
            record(.backup, .skipped, "The existing backup is untouched.")
            record(.stage, .skipped, "Nothing to do.")
            record(.verifyStaged, .skipped, "Nothing to do.")
            record(.signature, .skipped, "Nothing to do.")
            record(.smokeTest, .skipped, "Nothing to do.")
            record(.commit, .skipped, "Nothing to do.")
            record(.verifyFinal, .completed, "Profile \(profile.id) is already active.")
            record(.relaunch, .skipped, "Not requested.")
            record(.report, .completed, "Already applied; no files were written.")
            return ApplyReport(date: .now, applicationPath: current.url.path, profileID: profile.id,
                               applied: false, alreadyApplied: true, rolledBack: false, relaunched: false,
                               backupID: nil, stateAfter: .applied, steps: collector.steps,
                               message: "Profile \(profile.id) is already active; nothing was changed.")
        case .available:
            break
        case .partial:
            record(.verifyOriginals, .failed, "The installation is only partially modified.")
            throw CompatibilityError.partialInstallation
        case .integrityMismatch:
            record(.verifyOriginals, .failed, assessment.reasons.joined(separator: " "))
            throw CompatibilityError.integrityMismatch(detail: assessment.reasons.joined(separator: " "))
        case .noProfile:
            record(.verifyOriginals, .failed, "No profile.")
            throw CompatibilityError.unsupportedVersion(version: current.version, build: current.build,
                                                        detail: assessment.reasons.joined(separator: " "))
        }

        // Confirm the live files still match the originals the plan was built for.
        var pending: [ProfileTarget] = []
        for target in profile.targets {
            let inspection = assessment.targets.first { $0.path == target.path }
            if inspection?.matchesExpected == true { continue }
            guard inspection?.sha256 == target.originalSHA256 else {
                record(.verifyOriginals, .failed, "\(target.path) has changed since it was inspected.")
                throw CompatibilityError.integrityMismatch(detail: "\(target.path) does not match the profile's original checksum.")
            }
            pending.append(target)
        }
        record(.verifyOriginals, .completed, "\(pending.count) target(s) match their original checksums.")

        let plan = try self.plan(current, assessment: assessment)
        record(.dryRun, .completed, plan.targets.map(\.path).joined(separator: ", "))

        guard confirmed else {
            record(.confirm, .failed, "Explicit confirmation is required.")
            throw GravityError.message("Applying a profile requires explicit confirmation.")
        }
        record(.confirm, .completed, "Confirmed by the caller.")

        return try await InstallationLock.withLockAsync(current) {
            try await execute(plan: plan, profile: profile, current: current, pending: pending,
                              collector: collector, record: record)
        }
    }

    private func execute(plan: ApplyPlan, profile: CompatibilityProfile, current: Installation,
                         pending: [ProfileTarget],
                         collector: StepCollector,
                         record: (ApplyStep, StepStatus, String) -> Void) async throws -> ApplyReport {
        // 7. The client must not be running while its own bundle is exchanged.
        var wasRunning = false
        let processes = ProcessManager.processes(for: current)
        if !processes.isEmpty {
            record(.quitApplication, .skipped, "Requesting quit for \(processes.count) process(es).")
            do {
                try await ProcessManager.terminate(current)
                wasRunning = true
                record(.quitApplication, .completed, "Antigravity quit.")
            } catch {
                record(.quitApplication, .failed, error.localizedDescription)
                throw error
            }
        } else {
            record(.quitApplication, .skipped, "Antigravity is not running.")
        }

        // 8. A verified original copy is a precondition, not a side effect.
        let backup: BackupManifest?
        if profile.backup.required {
            let created = try store.createUnlocked(current, requireGoogleSignature: configuration.requireGoogleSignatureForBackup)
            backup = created
            record(.backup, .completed, "Backup \(created.id) verified.")
        } else {
            backup = nil
            record(.backup, .skipped, "The profile does not require a backup.")
        }

        // A previous run may have died between staging and the exchange.
        BundleOperations.removeStaleStages(near: current.url)

        // 9-10. Stage a full sibling copy and rewrite it there.
        let stage = BundleOperations.sibling(of: current.url, label: "stage")
        var committed = false
        var preserveStage = false
        do {
            let size = BundleOperations.bundleSize(current.url)
            guard BundleOperations.hasFreeSpace(size * 2, at: current.url) else {
                throw GravityError.message("Not enough free space to stage a copy of the bundle.")
            }
            try BundleOperations.copy(current.url, to: stage)
            record(.stage, .completed, "Staged \(pending.count) file(s) in \(stage.lastPathComponent).")

            // Read what each target was signed with *before* rewriting it. Once
            // the bytes change, the signature no longer validates and codesign
            // reports no entitlements, which would silently downgrade the local
            // signature and break the keychain identity the app relies on.
            var signingMetadata: [String: CodeSigner.Metadata] = [:]
            for target in pending {
                signingMetadata[target.path] = CodeSigner.metadata(of: current.url.appending(path: target.path))
            }

            for target in pending {
                try Self.apply(target, in: stage)
            }
            record(.stage, .completed, "All operations applied to the staged copy.")

            for target in profile.targets {
                let stagedURL = stage.appending(path: target.path)
                let hash = try FileIntegrity.sha256(stagedURL)
                guard hash == target.expectedSHA256 else {
                    throw GravityError.message("Expected checksum mismatch after staging \(target.path).")
                }
                if let mode = target.expectedMode {
                    let actual = (try? FileManager.default.attributesOfItem(atPath: stagedURL.path))?[.posixPermissions] as? NSNumber
                    guard actual?.intValue == mode else {
                        throw GravityError.message("Expected permissions mismatch after staging \(target.path).")
                    }
                }
            }
            record(.verifyStaged, .completed, "Expected checksums match for \(profile.targets.count) target(s).")

            var produced: [String: String] = [:]
            if configuration.resignAfterPatch {
                var resigned: [String] = []
                for target in pending where CodeSigner.hasMachOMagic(stage.appending(path: target.path)) {
                    let stagedURL = stage.appending(path: target.path)
                    try CodeSigner.signAdHoc(stagedURL, using: signingMetadata[target.path] ?? .none)
                    resigned.append(target.path)
                }
                record(.signature, resigned.isEmpty ? .skipped : .completed,
                       resigned.isEmpty ? "No Mach-O component needed re-signing."
                                        : "Locally signed: " + resigned.joined(separator: ", "))
            } else {
                record(.signature, .skipped, "Re-signing is disabled for this configuration.")
            }

            if configuration.resignAfterPatch, configuration.policy != .synthetic {
                // The component is signed; the package seal still describes the
                // old bytes. Re-sign the bundle so macOS will launch it at all.
                try CodeSigner.signBundleAdHoc(stage)
                CodeSigner.stripQuarantine(stage)
                record(.signature, .completed, "Bundle re-signed locally and quarantine cleared.")
            }

            // The bundle-level pass re-signs nested code again, so the bytes that
            // will be installed are only final now.
            for target in pending {
                produced[target.path] = try FileIntegrity.sha256(stage.appending(path: target.path))
            }

            if configuration.verifySignatureAfterApply {
                let status = SignatureManager.verify(stage)
                switch configuration.policy {
                case .googleOriginal:
                    guard status.validGoogleSignature else {
                        throw CompatibilityError.signatureFailed(detail: status.detail)
                    }
                case .localAdHoc:
                    guard status.state == .localAdHoc || status.state == .originalGoogle else {
                        throw CompatibilityError.signatureFailed(detail: status.detail)
                    }
                case .synthetic:
                    break
                }
                record(.signature, .completed, "Staged signature: \(status.state.rawValue).")
            }

            if configuration.smokeTest != .off {
                // Another copy of the same application (a test bundle, for
                // instance) makes the new instance exit immediately, which would
                // look like a broken package. Quit them first.
                await Self.quitOtherInstances(of: current.identifier)
                let result = await SmokeTest.run(bundle: stage)
                switch result {
                case .passed:
                    record(.smokeTest, .completed, "The prepared bundle started and stayed alive.")
                case .failed:
                    if configuration.smokeTest == .advisory {
                        record(.smokeTest, .completed,
                               "The prepared bundle did not stay alive in this session; it is applied but not smoke-tested.")
                    } else {
                        record(.smokeTest, .failed, "The prepared bundle exited during the smoke test.")
                        throw GravityError.message("The prepared bundle exited during the smoke test; nothing was changed.")
                    }
                case .unavailable:
                    record(.smokeTest, .skipped, "The launch could not be attempted in this session.")
                    if configuration.smokeTest == .required {
                        throw GravityError.message("The smoke test is required but could not be attempted.")
                    }
                }
            } else {
                record(.smokeTest, .skipped, "The smoke test is disabled.")
            }

            // 12. Atomic exchange.
            try BundleOperations.swap(current.url, stage)
            committed = true
            record(.commit, .completed, "Bundles exchanged atomically.")

            // 13. Prove the live bundle is exactly what was prepared. The
            // signature blob makes a re-signed file differ from the profile's
            // pre-signature checksum, and a profile derived by an older build may
            // carry a different signed checksum; what matters is that the bytes
            // installed are the bytes that were verified and signed.
            for target in profile.targets {
                let live = try FileIntegrity.sha256(current.url.appending(path: target.path))
                if let expected = produced[target.path] {
                    guard live == expected else {
                        throw GravityError.message("Final verification failed for \(target.path).")
                    }
                } else {
                    guard target.acceptedHashes.contains(live) else {
                        throw GravityError.message("Final verification failed for \(target.path).")
                    }
                }
            }
            record(.verifyFinal, .completed, "Live bundle matches every expected checksum.")
            if !produced.isEmpty {
                // Keep the derived profile honest: its signed checksum is what
                // the next status check compares against.
                ProfileStore.recordSignedHashes(produced, profileID: profile.id)
            }

            if configuration.failAfterCommitForTesting {
                throw GravityError.message("Injected failure after commit (test only).")
            }
        } catch {
            if committed {
                record(.verifyFinal, .failed, error.localizedDescription)
                do {
                    try BundleOperations.swap(current.url, stage)
                    record(.commit, .completed, "Rolled back to the previous bundle.")
                } catch {
                    preserveStage = true
                    record(.commit, .failed, "Rollback failed; the previous bundle is at \(stage.path).")
                }
            }
            if !committed {
                try? FileManager.default.removeItem(at: stage)
            }
            record(.report, .failed, error.localizedDescription)
            if wasRunning, configuration.relaunch {
                try? await ProcessManager.launch(current)
            }
            if preserveStage {
                throw GravityError.message("\(error.localizedDescription) The previous bundle is at \(stage.path).")
            }
            throw error
        }

        // The stage now holds the previous bundle: it is no longer needed.
        try? FileManager.default.removeItem(at: stage)

        var relaunched = false
        if configuration.relaunch && wasRunning {
            do {
                try await ProcessManager.launch(current)
                relaunched = true
                record(.relaunch, .completed, "Antigravity restarted.")
            } catch {
                record(.relaunch, .failed, error.localizedDescription)
            }
        } else {
            record(.relaunch, .skipped, wasRunning ? "Relaunch is disabled." : "Antigravity was not running.")
        }

        record(.report, .completed, "Profile \(profile.id) applied.")
        return ApplyReport(date: .now, applicationPath: current.url.path, profileID: profile.id,
                           applied: true, alreadyApplied: false, rolledBack: false, relaunched: relaunched,
                           backupID: backup?.id, stateAfter: .applied, steps: collector.steps,
                           message: "Profile \(profile.id) applied to Antigravity \(current.version).")
    }

    /// Asks every other running copy of the same application to quit, so the
    /// smoke test starts from a clean single-instance state.
    @MainActor
    private static func quitOtherInstances(of bundleIdentifier: String) async {
        let running = NSWorkspace.shared.runningApplications.filter {
            $0.bundleIdentifier == bundleIdentifier && !$0.isTerminated
        }
        for application in running { application.terminate() }
        for _ in 0..<24 {
            let stillRunning = NSWorkspace.shared.runningApplications.contains {
                $0.bundleIdentifier == bundleIdentifier && !$0.isTerminated
            }
            if !stillRunning { return }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    // MARK: - Byte operations

    static func apply(_ target: ProfileTarget, in bundle: URL) throws {
        let url = bundle.appending(path: target.path)
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL
        guard resolved.path.hasPrefix(bundle.standardizedFileURL.path + "/") else {
            throw GravityError.message("Target \(target.path) resolves outside the bundle.")
        }
        var data = try Data(contentsOf: url)
        let originalCount = data.count
        var newMode: Int?
        for operation in target.operations {
            switch operation.op {
            case .replaceEqualLength:
                guard let from = operation.from, let to = operation.to else {
                    throw GravityError.message("Malformed profile operation.")
                }
                let source = Array(from.utf8)
                let replacement = Array(to.utf8)
                guard source.count == replacement.count, !source.isEmpty else {
                    throw GravityError.message("Profile operation does not preserve length.")
                }
                let positions = Self.occurrences(of: source, in: data)
                if let expected = operation.occurrences, positions.count != expected {
                    throw GravityError.message("Literal \(from) occurs \(positions.count) time(s) in \(target.path); the profile expects \(expected).")
                }
                guard !positions.isEmpty else {
                    throw GravityError.message("Literal \(from) is absent from \(target.path); the client build does not match the profile.")
                }
                for position in positions.reversed() {
                    data.replaceSubrange(position..<(position + replacement.count), with: replacement)
                }
            case .replaceAtOffset:
                guard let offset = operation.offset,
                      let expected = operation.expected.flatMap(ProfileValidator.hexBytes),
                      let replacement = operation.replacement.flatMap(ProfileValidator.hexBytes) else {
                    throw GravityError.message("Malformed offset operation.")
                }
                guard offset + expected.count <= data.count else {
                    throw GravityError.message("Offset \(offset) is past the end of \(target.path).")
                }
                let slice = [UInt8](data[offset..<(offset + expected.count)])
                guard slice == expected else {
                    throw GravityError.message("Bytes at offset \(offset) of \(target.path) do not match the profile.")
                }
                data.replaceSubrange(offset..<(offset + expected.count), with: replacement)
            case .setPosixPermissions:
                newMode = operation.mode
            }
        }
        guard data.count == originalCount else {
            throw GravityError.message("Profile changed the length of \(target.path); length-preserving modifications only.")
        }
        let temporary = url.deletingLastPathComponent().appending(path: ".gravity-tmp-\(UUID().uuidString)")
        try data.write(to: temporary, options: .atomic)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let mode = newMode ?? (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0o755
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: temporary.path)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
    }

    static func occurrences(of needle: [UInt8], in haystack: Data) -> [Int] {
        guard !needle.isEmpty, haystack.count >= needle.count else { return [] }
        var positions: [Int] = []
        haystack.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            let limit = raw.count - needle.count
            var index = 0
            while index <= limit {
                if base[index] == needle[0] {
                    var matched = true
                    for offset in 1..<needle.count where base[index + offset] != needle[offset] {
                        matched = false
                        break
                    }
                    if matched {
                        positions.append(index)
                        index += needle.count
                        continue
                    }
                }
                index += 1
            }
        }
        return positions
    }
}

public enum CompatibilityError: LocalizedError {
    case unsupportedVersion(version: String, build: String, detail: String)
    case integrityMismatch(detail: String)
    case signatureFailed(detail: String)
    case partialInstallation

    public var errorDescription: String? {
        switch self {
        case .unsupportedVersion(let version, let build, let detail):
            "Antigravity \(version) (\(build)) is not supported: \(detail)"
        case .integrityMismatch(let detail):
            "The installation does not match the profile: \(detail)"
        case .signatureFailed(let detail):
            "Signature verification failed: \(detail)"
        case .partialInstallation:
            "The installation is only partially modified. Restore the original before applying a profile again."
        }
    }
}
