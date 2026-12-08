import Foundation
import GravityCore

/// Patching the desktop application, driven from the same terminal command.
///
/// The heavy lifting is GravityCore's transactional engine — the one the window
/// uses — so the terminal and the app cannot disagree about what "patched"
/// means. Everything here is orchestration: find, explain, confirm, apply.
enum AppEngine {
    struct Found: Sendable {
        let app: Installation
        let status: ClientStatus
    }

    static var store: BackupManager { BackupManager() }

    static func find() -> [Installation] { AppDiscovery.scan() }

    static func inspect(_ app: Installation, catalog: ProfileCatalog) throws -> Found {
        Found(app: app, status: try ClientStatus.read(app, store: store, catalog: catalog, gatekeeper: false))
    }

    static func needsPatch(_ state: AppState) -> Bool {
        switch state {
        case .original, .profileAvailable, .unsupported: return true
        default: return false
        }
    }

    static func describe(_ state: AppState) -> String {
        switch state {
        case .notInstalled: return "не установлен"
        case .original: return "оригинальный клиент"
        case .profileAvailable: return "готов к патчу"
        case .modified: return "пропатчен"
        case .partiallyModified: return "пропатчен частично"
        case .unsupported: return "нет профиля для этой сборки"
        case .integrityMismatch: return "изменён другой программой"
        case .restoreRequired: return "нужно восстановление"
        case .updateDetected: return "клиент обновился"
        case .operationInProgress: return "операция выполняется"
        case .signatureError: return "ошибка подписи"
        case .networkError: return "ошибка сети"
        }
    }

    /// Builds a profile for this exact build when the catalogue has none.
    /// Refuses when the bundle was already changed: a profile must describe
    /// Google's bytes, not somebody else's edit.
    static func ensureProfile(_ found: Found, catalog: inout ProfileCatalog,
                              literal: String, replacement: String) throws {
        guard found.status.profile.state == .noProfile else { return }
        guard found.status.signature.state == .originalGoogle else {
            throw CLIPatchError.message(
                "Профиль строится только по неизменённому клиенту с подписью Google, а этот уже изменён. Сначала верните оригинал.")
        }
        let rule = DerivationRule(literal: literal, replacement: replacement)
        let derived = try ProfileDeriver.derive(from: found.app, rule: rule)
        _ = try ProfileDeriver.save(derived, to: ProfileDeriver.userDirectory)
        catalog = ProfileCatalog.load()
    }

    static func apply(_ found: Found, catalog: ProfileCatalog, relaunch: Bool) async throws -> ApplyReport {
        var configuration = TransactionConfiguration.production
        configuration.relaunch = relaunch
        // A terminal session usually cannot start a GUI app, and the smoke test
        // is advisory anyway: off here, on in the window.
        configuration.smokeTest = .off
        let transaction = PatchTransaction(catalog: catalog, store: store,
                                           configuration: configuration, log: AuditLog())
        return try await transaction.apply(found.app, confirmed: true)
    }

    static func restoreLatest(_ app: Installation) throws -> Bool {
        let backups = try store.backups(for: app)
        guard let newest = backups.first else {
            throw CLIPatchError.message("Проверенных копий оригинала для \(app.name) нет.")
        }
        return try store.restore(newest.id, to: app, confirmed: true).changed
    }
}
