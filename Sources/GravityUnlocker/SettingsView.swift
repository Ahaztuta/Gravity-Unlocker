import SwiftUI

struct SettingsView: View {
    @Bindable var coordinator: AppCoordinator

    var body: some View {
        Form {
            Section(t("Background", "Фоновый режим")) {
                Toggle(t("Launch at login", "Запускать при входе"), isOn: Binding(
                    get: { coordinator.loginStatus == .enabled || coordinator.loginStatus == .requiresApproval },
                    set: { coordinator.setLogin($0) }
                ))
                if coordinator.loginStatus == .requiresApproval {
                    Text(t("Approve the login item in System Settings.", "Разрешите запуск при входе в Системных настройках."))
                        .foregroundStyle(.secondary)
                }
                Toggle(t("Menu bar and background monitoring", "Строка меню и фоновое наблюдение"), isOn: $coordinator.background)
                Toggle(t("Automatically check for changes to Antigravity", "Автоматически проверять обновления Antigravity"), isOn: $coordinator.checkUpdates)
                    .disabled(!coordinator.background)
                Toggle(t("Prepare a profile automatically for a new build",
                         "Автоматически готовить профиль для новой сборки"), isOn: $coordinator.autoDerive)
                    .disabled(!coordinator.background || !coordinator.checkUpdates)
                Toggle(t("Automatically apply a confirmed compatible update",
                         "Автоматически применять подтверждённое совместимое обновление"), isOn: $coordinator.autoApply)
                    .disabled(!coordinator.background || !coordinator.checkUpdates)
                Text(t("Only an update for which a verified profile and a fresh backup exist is applied automatically. Unknown versions are never changed.",
                       "Автоматически применяется только обновление, для которого есть проверенный профиль и свежая резервная копия. Неизвестные версии не изменяются."))
                    .font(.caption).foregroundStyle(.secondary)
                Toggle(t("System notifications", "Системные уведомления"), isOn: Binding(
                    get: { coordinator.notifications }, set: { value in Task { await coordinator.setNotifications(value) } }
                ))
                .disabled(!coordinator.background)
            }
            Section(t("Interface", "Интерфейс")) {
                Picker(t("Language", "Язык"), selection: $coordinator.language) {
                    Text(t("System", "Системный")).tag("system")
                    Text("English").tag("en")
                    Text("Русский").tag("ru")
                }
            }
            Section(t("Storage", "Хранилище")) {
                Text(coordinator.backupPath).font(.caption).textSelection(.enabled)
                Button(t("Choose backup folder…", "Выбрать папку резервных копий…")) {
                    Task { await coordinator.chooseBackupFolder() }
                }
                .disabled(coordinator.busy)
                Button(t("Clear operation log", "Очистить журнал операций")) { coordinator.clearJournal() }
            }
        }
        .formStyle(.grouped)
        .alert("Gravity Unlocker", isPresented: Binding(get: { coordinator.notice != nil },
                                                        set: { if !$0 { coordinator.notice = nil } })) {
            Button("OK") { coordinator.notice = nil }
        } message: {
            Text(coordinator.notice ?? "")
        }
    }

    private func t(_ en: String, _ ru: String) -> String { coordinator.t(en, ru) }
}
