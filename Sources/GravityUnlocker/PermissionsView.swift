import GravityCore
import SwiftUI

/// The permission and self-test section of Diagnostics.
///
/// It exists as its own view because the honest answer to "does this Mac allow
/// the change?" cannot be read from a preference: only a real write probe knows,
/// and the probe is what makes macOS show its consent dialog. Keeping the section
/// separate also keeps the long Form body type-checkable.
struct PermissionsSection: View {
    let coordinator: AppCoordinator

    var body: some View {
        Section {
            if coordinator.permissions.isEmpty {
                Text(coordinator.t("No probe has run yet. Checking asks macOS for the App Management decision now, instead of failing silently later.",
                                   "Проверка ещё не запускалась. Она спросит macOS о разрешении «Управление приложениями» сейчас, а не промолчит при применении."))
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(coordinator.permissions) { permission in
                    PermissionRow(permission: permission, coordinator: coordinator)
                }
            }
            HStack {
                Button(coordinator.t("Check permissions", "Проверить разрешения")) {
                    Task { await coordinator.checkPermissions() }
                }
                Button(coordinator.t("Run engine self test", "Самопроверка движка")) {
                    Task { await coordinator.runSelfTest() }
                }
                if coordinator.busy { ProgressView().controlSize(.small) }
            }
            .disabled(coordinator.busy || coordinator.selected == nil)
            if let test = coordinator.selfTest {
                ForEach(test.steps) { step in
                    SelfTestRow(step: step, coordinator: coordinator)
                }
                Text(test.message).font(.caption2).foregroundStyle(.secondary)
            }
            Text(coordinator.t("Full Disk Access is not requested: the app never reads Mail, Messages, Safari or the TCC database.",
                               "Полный доступ к диску не запрашивается: приложение не читает Почту, Сообщения, Safari и базу TCC."))
                .font(.caption2).foregroundStyle(.secondary)
        } header: {
            Text(coordinator.t("Permissions and self test", "Разрешения и самопроверка"))
        }
    }
}

private struct PermissionRow: View {
    let permission: PermissionStatus
    let coordinator: AppCoordinator

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(color)
            VStack(alignment: .leading, spacing: 2) {
                Text(permission.kind.title).font(.callout)
                Text(permission.detail).font(.caption).foregroundStyle(.secondary)
                if let remedy = permission.remedy {
                    Text(remedy).font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if permission.isDenied {
                Button(coordinator.t("Open settings", "Открыть настройки")) {
                    coordinator.openSettings(for: Preflight.action(for: permission.kind))
                }
                .buttonStyle(.bordered).controlSize(.small)
            }
        }
    }

    private var symbol: String {
        switch permission.state {
        case .granted: "checkmark.seal"
        case .denied: "xmark.seal"
        case .unknown: "questionmark.circle"
        case .notRequired: "minus.circle"
        }
    }

    private var color: Color {
        switch permission.state {
        case .granted: .green
        case .denied: .red
        case .unknown, .notRequired: .secondary
        }
    }
}

private struct SelfTestRow: View {
    let step: SelfTestStep
    let coordinator: AppCoordinator

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: step.status == .passed ? "checkmark.circle" : "xmark.octagon")
                .foregroundStyle(step.status == .passed ? Color.green : Color.red)
            Text(step.title).font(.caption)
            Spacer()
            Text("\(step.milliseconds) \(coordinator.t("ms", "мс"))")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}
