import Foundation
import GravityCore
import SwiftUI

@main
struct GravityUnlockerApp: App {
    @State private var coordinator = AppCoordinator()
    @Environment(\.openWindow) private var openWindow

    /// `GravityUnlocker --self-check` proves the installed bundle can find its
    /// resources and start, then exits. It is what the QA script and CI run
    /// before anyone is asked to trust a disk image.
    init() {
        guard CommandLine.arguments.contains("--self-check") else { return }
        let report = LaunchCheck.run()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(report) {
            FileHandle.standardOutput.write(data)
            FileHandle.standardOutput.write(Data("\n".utf8))
        }
        Foundation.exit(report.passed ? 0 : 1)
    }

    var body: some Scene {
        Window("Gravity Unlocker", id: "main") {
            DashboardView(coordinator: coordinator)
                .frame(minWidth: 720, minHeight: 560)
                .background(.background)
                .task { await coordinator.refresh() }
        }
        .defaultSize(width: 820, height: 680)
        .windowStyle(.hiddenTitleBar)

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
