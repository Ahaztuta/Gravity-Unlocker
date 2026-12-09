import Darwin
import Foundation

/// One place that knows the version, so the window, the command line and the
/// self test cannot drift apart.
public enum GravityVersion {
    /// Used when no bundle carries the version (the standalone `gravity`
    /// executable). Keep it in step with Resources/Info.plist.
    public static let fallback = "1.0.21"

    public static var current: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? fallback
    }

    public static var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "121"
    }
}

/// The throwaway bundle every automated test and `gravity selftest` uses.
///
/// The bytes are fixed, so the checksums in
/// `Resources/Profiles/synthetic-desktop-demo.json` stay meaningful and the test
/// that compares them keeps the profile and the fixture in step.
public enum SyntheticBundle {
    public static let languageServer = "#!/bin/sh\n"
        + "# synthetic language-server stand-in for the Gravity Unlocker profile tests\n"
        + "gate=ineligible\n"
        + "proxy=https_proxy\n"
        + "echo \"$gate $proxy\"\n"

    public static let languageServerSHA256 = "461eb39c1a58cea3a79b1dcecd5df958e9088529627e130f2240c4dff2bad614"
    public static let languageServerPatchedSHA256 = "8f2123902636471cd10476f5d66f48abe71dca6c9b12d48fc3506074a1d06521"

    public static let extraFile = "{\"isEligible\":false,\"note\":\"synthetic fixture\"}\n"

    public static func patchedLanguageServer() -> String {
        languageServer.replacingOccurrences(of: "ineligible", with: "inexigible")
            .replacingOccurrences(of: "https_proxy", with: "AG_LS_PROXY")
    }

    @discardableResult
    public static func makeApp(in root: URL, name: String = "Fixture",
                               identifier: String = "com.google.antigravity",
                               version: String = "0.0.1", build: String = "1",
                               includeExtraFile: Bool = false) throws -> URL {
        let app = root.appending(path: "\(name).app", directoryHint: .isDirectory)
        let contents = app.appending(path: "Contents", directoryHint: .isDirectory)
        let macOS = contents.appending(path: "MacOS", directoryHint: .isDirectory)
        let bin = contents.appending(path: "Resources/bin", directoryHint: .isDirectory)
        for directory in [macOS, bin] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let metadata: [String: Any] = [
            "CFBundleIdentifier": identifier,
            "CFBundleExecutable": "fixture",
            "CFBundleShortVersionString": version,
            "CFBundleVersion": build,
            "CFBundleName": name
        ]
        let plist = try PropertyListSerialization.data(fromPropertyList: metadata, format: .xml, options: 0)
        try plist.write(to: contents.appending(path: "Info.plist"))
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"),
                                         to: macOS.appending(path: "fixture"))
        try write(Data(languageServer.utf8), to: bin.appending(path: "language_server"))
        if includeExtraFile {
            try write(Data(extraFile.utf8), to: contents.appending(path: "Resources/app.js"))
        }
        return app
    }

    public static func write(_ data: Data, to url: URL) throws {
        try data.write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    public static func sha256(_ url: URL) throws -> String {
        try FileIntegrity.sha256(url)
    }

    /// The in-memory profile for a fixture, derived from the bytes on disk so a
    /// fixture edit cannot silently invalidate the expected checksums.
    public static func profile(for app: URL, version: String = "0.0.1",
                               includeExtraFile: Bool = false,
                               expectedLanguageServer: String? = nil) throws -> CompatibilityProfile {
        let language = app.appending(path: "Contents/Resources/bin/language_server")
        var targets = [ProfileTarget(
            path: "Contents/Resources/bin/language_server",
            originalSHA256: try sha256(language),
            expectedSHA256: expectedLanguageServer ?? languageServerPatchedSHA256,
            expectedMode: 0o755,
            operations: [
                ProfileOperation(op: .replaceEqualLength, from: "ineligible", to: "inexigible", occurrences: 1),
                ProfileOperation(op: .replaceEqualLength, from: "https_proxy", to: "AG_LS_PROXY", occurrences: 1)
            ])]
        if includeExtraFile {
            let extra = app.appending(path: "Contents/Resources/app.js")
            let patched = extraFile.replacingOccurrences(of: "false", with: "true ")
            targets.append(ProfileTarget(
                path: "Contents/Resources/app.js",
                originalSHA256: try sha256(extra),
                expectedSHA256: FileIntegrity.sha256(Data(patched.utf8)),
                operations: [ProfileOperation(op: .replaceEqualLength, from: "false", to: "true ", occurrences: 1)]))
        }
        return CompatibilityProfile(
            schemaVersion: 1, id: "synthetic-selftest",
            displayName: "Synthetic fixture (built-in self test)", appType: .synthetic,
            clientVersion: version, clientBuild: "1", architectures: ["arm64", "x86_64"],
            allowedOperations: [.replaceEqualLength, .setPosixPermissions],
            conditions: ProfileConditions(minimumMacOS: "14.0", requiresValidGoogleSignature: false,
                                          requiresProcessesStopped: true, notes: "Throwaway files only."),
            backup: ProfileBackupRule(required: true, scope: "bundle"),
            verification: ProfileVerificationRule(recomputeHashes: true, expectedSignature: "any"),
            rollback: ProfileRollbackRule(strategy: "restoreBackup"),
            testStatus: ProfileTestStatus(state: "synthetic", verifiedOn: [], notes: "Built-in self test."),
            targets: targets)
    }
}

public struct SelfTestStep: Codable, Sendable, Identifiable {
    public enum Status: String, Codable, Sendable {
        case passed
        case failed
        case skipped
    }

    public let id: String
    public let title: String
    public let status: Status
    public let detail: String
    public let milliseconds: Int
}

public struct SelfTestReport: Codable, Sendable {
    public let generatedAt: Date
    public let passed: Bool
    public let durationMilliseconds: Int
    public let steps: [SelfTestStep]
    public let message: String
    /// The throwaway directory the run used. Kept only with `--keep`, so a
    /// failed run can be inspected instead of guessed about.
    public let workspace: String
}

/// Drives the whole engine once against throwaway files: plan, apply, verify,
/// back up, restore. It is the same path a real installation takes, with the
/// signature machinery switched off because a fixture has nothing to sign.
///
/// This is what `gravity selftest` and the window's launch check use; it needs no
/// Antigravity installation and touches nothing outside a temporary directory.
public enum SelfTest {
    public static func run(baseDirectory: URL? = nil, failAfterCommit: Bool = false,
                           keepWorkspace: Bool = false) async -> SelfTestReport {
        let started = Date()
        let fileManager = FileManager.default
        let base = baseDirectory ?? fileManager.temporaryDirectory
        let root = base.appending(path: "gravity-selftest-\(UUID().uuidString)", directoryHint: .isDirectory)
        var steps: [SelfTestStep] = []

        func record(_ id: String, _ title: String, status: SelfTestStep.Status,
                    detail: String, since: Date) {
            steps.append(SelfTestStep(id: id, title: title, status: status, detail: detail,
                                      milliseconds: Int(Date().timeIntervalSince(since) * 1000)))
        }

        func fail(_ id: String, _ title: String, _ detail: String) -> SelfTestReport {
            record(id, title, status: .failed, detail: detail, since: started)
            return SelfTestReport(generatedAt: .now, passed: false,
                                  durationMilliseconds: Int(Date().timeIntervalSince(started) * 1000),
                                  steps: steps, message: "Самопроверка не пройдена: \(detail)",
                                  workspace: root.path)
        }

        var mark = Date()
        do {
            try fileManager.createDirectory(at: root, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
            record("workspace", "Временная папка", status: .passed,
                   detail: "Создана \(root.path)", since: mark)
        } catch {
            return fail("workspace", "Временная папка", UserFacingError.describe(error))
        }
        defer { if !keepWorkspace { try? fileManager.removeItem(at: root) } }

        mark = Date()
        let appURL: URL
        do {
            appURL = try SyntheticBundle.makeApp(in: root)
            record("fixture", "Тестовый пакет", status: .passed,
                   detail: "Создана копия с теми же файлами, что описывает эталонный профиль.", since: mark)
        } catch {
            return fail("fixture", "Тестовый пакет", UserFacingError.describe(error))
        }

        mark = Date()
        let installation: Installation
        do {
            installation = try AppDiscovery.inspect(appURL)
            guard installation.identifier == "com.google.antigravity", installation.version == "0.0.1" else {
                return fail("discovery", "Распознавание пакета",
                            "Пакет прочитан неверно: \(installation.identifier) \(installation.version).")
            }
            record("discovery", "Распознавание пакета", status: .passed,
                   detail: "\(installation.name) \(installation.version) (\(installation.build)), \(installation.architectures.joined(separator: "+"))",
                   since: mark)
        } catch {
            return fail("discovery", "Распознавание пакета", UserFacingError.describe(error))
        }

        mark = Date()
        let store = BackupManager(root: root.appending(path: "Backups", directoryHint: .isDirectory))
        let profile: CompatibilityProfile
        let catalog: ProfileCatalog
        do {
            profile = try SyntheticBundle.profile(for: appURL)
            catalog = ProfileCatalog(profiles: [profile])
            let assessment = ProfileResolver.assess(installation, catalog: catalog)
            guard assessment.state == .available else {
                return fail("resolve", "Сопоставление профиля",
                            "Профиль не подходит к созданному пакету: \(assessment.state.rawValue).")
            }
            record("resolve", "Сопоставление профиля", status: .passed,
                   detail: "Профиль \(profile.id) подходит; цели: \(assessment.targets.count).", since: mark)
        } catch {
            return fail("resolve", "Сопоставление профиля", UserFacingError.describe(error))
        }

        let transaction = PatchTransaction(catalog: catalog, store: store, configuration: .synthetic)
        let languageServer = appURL.appending(path: "Contents/Resources/bin/language_server")
        let original = (try? FileIntegrity.sha256(languageServer)) ?? "—"

        mark = Date()
        do {
            let plan = try transaction.plan(installation)
            guard plan.targets.count == 1, plan.requiresBackup else {
                return fail("plan", "План применения",
                            "План неполон: целей \(plan.targets.count), копия \(plan.requiresBackup).")
            }
            record("plan", "План применения", status: .passed,
                   detail: "Целей: \(plan.targets.count); копия обязательна; подпись: \(plan.willReSign ? "да" : "нет").",
                   since: mark)
        } catch {
            return fail("plan", "План применения", UserFacingError.describe(error))
        }

        mark = Date()
        if failAfterCommit {
            // Proves the recovery path: the engine must put the original back.
            var configuration = TransactionConfiguration.synthetic
            configuration.failAfterCommitForTesting = true
            let failing = PatchTransaction(catalog: catalog, store: store, configuration: configuration)
            do {
                _ = try await failing.apply(installation, confirmed: true)
                return fail("rollback", "Откат после сбоя", "Сбой был пропущен: применение неожиданно удалось.")
            } catch {
                let after = (try? FileIntegrity.sha256(languageServer)) ?? "—"
                guard after == original else {
                    return fail("rollback", "Откат после сбоя",
                                "После сбоя файл не вернулся к оригиналу.")
                }
                record("rollback", "Откат после сбоя", status: .passed,
                       detail: "Сбой после фиксации обнаружен, оригинал восстановлен.", since: mark)
            }
        } else {
            do {
                let report = try await transaction.apply(installation, confirmed: true)
                guard report.applied, report.backupID != nil else {
                    return fail("apply", "Применение",
                                "Движок не подтвердил применение: \(report.message)")
                }
                record("apply", "Применение", status: .passed,
                       detail: "Шагов: \(report.steps.count), копия: \(report.backupID ?? "—").", since: mark)

                mark = Date()
                let text = (try? String(decoding: Data(contentsOf: languageServer), as: UTF8.self)) ?? ""
                let state = ProfileResolver.assess(installation, catalog: catalog).state
                guard state == .applied, text == SyntheticBundle.patchedLanguageServer() else {
                    return fail("verify", "Проверка результата",
                                "После применения состояние \(state.rawValue).")
                }
                record("verify", "Проверка результата", status: .passed,
                       detail: "Файл совпадает с ожидаемым, состояние «применён».", since: mark)

                mark = Date()
                do {
                    _ = try store.verify(report.backupID ?? "", requireGoogleSignature: false)
                    record("backup", "Целостность копии", status: .passed,
                           detail: "Контрольные суммы копии оригинала совпадают.", since: mark)
                } catch {
                    return fail("backup", "Целостность копии", UserFacingError.describe(error))
                }

                mark = Date()
                do {
                    _ = try store.restore(report.backupID ?? "", to: installation, confirmed: true,
                                          requireGoogleSignature: false)
                    let restored = (try? FileIntegrity.sha256(languageServer)) ?? "—"
                    let restoredState = ProfileResolver.assess(installation, catalog: catalog).state
                    guard restored == original, restoredState == .available else {
                        return fail("restore", "Восстановление",
                                    "Файл не вернулся к оригиналу (состояние \(restoredState.rawValue)).")
                    }
                    record("restore", "Восстановление", status: .passed,
                           detail: "Оригинал возвращён, состояние «доступен профиль».", since: mark)
                } catch {
                    return fail("restore", "Восстановление", UserFacingError.describe(error))
                }
            } catch {
                return fail("apply", "Применение", UserFacingError.describe(error))
            }
        }

        let valid = steps.allSatisfy { $0.status == .passed }
        return SelfTestReport(generatedAt: .now, passed: valid,
                              durationMilliseconds: Int(Date().timeIntervalSince(started) * 1000),
                              steps: steps,
                              message: valid ? "Самопроверка пройдена: движок применяет, проверяет, копирует и откатывает."
                                             : "Самопроверка не пройдена.",
                              workspace: root.path)
    }
}
