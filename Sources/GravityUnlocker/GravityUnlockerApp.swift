import GravityCore
import SwiftUI

@main
struct GravityUnlockerApp: App {
    @State private var coordinator = AppCoordinator()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("Gravity Unlocker", id: "main") {
            DashboardView(coordinator: coordinator)
                .frame(minWidth: 690, minHeight: 470)
                .task { await coordinator.refresh() }
        }
        .defaultSize(width: 780, height: 560)

        Settings { SettingsView(coordinator: coordinator).frame(width: 540) }

        MenuBarExtra("Gravity Unlocker", systemImage: "point.3.connected.trianglepath.dotted",
                     isInserted: Binding(get: { coordinator.background }, set: { value in
                         guard value != coordinator.background else { return }
                         Task { @MainActor in
                             if value != coordinator.background { coordinator.background = value }
                         }
                     })) {
            Text(coordinator.label(coordinator.state))
            Button(coordinator.t("Open Gravity Unlocker", "Открыть Gravity Unlocker")) {
                NSApp.activate()
                openWindow(id: "main")
            }
            Button(coordinator.t("Check status", "Проверить состояние")) {
                Task { await coordinator.refresh() }
            }
            .disabled(coordinator.busy)
            SettingsLink { Text(coordinator.t("Settings…", "Настройки…")) }
            Divider()
            Button(coordinator.t("Quit Gravity Unlocker", "Выйти из Gravity Unlocker")) { NSApp.terminate(nil) }
        }
    }
}
