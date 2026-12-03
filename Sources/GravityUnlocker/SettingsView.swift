import SwiftUI

struct SettingsView: View {
    @Bindable var coordinator: AppCoordinator
    @State private var showAdvanced = false

    var body: some View {
        Form {
            Section(t("General", "Общие")) {
                Picker(t("Language", "Язык"), selection: $coordinator.language) {
                    Text(t("System", "Системный")).tag("system")
                    Text("English").tag("en")
                    Text("Русский").tag("ru")
                }
                Toggle(t("Launch at login", "Запускать при входе"), isOn: Binding(
                    get: { coordinator.loginStatus == .enabled || coordinator.loginStatus == .requiresApproval },
                    set: { coordinator.setLogin($0) }
                ))
                if coordinator.loginStatus == .requiresApproval {
                    Text(t("Approve the login item in System Settings.",
                           "Разрешите запуск при входе в Системных настройках."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Toggle(t("Show in the menu bar", "Показывать в строке меню"), isOn: $coordinator.background)
            }

            Section(t("Updates", "Обновления")) {
                Toggle(t("Watch Antigravity for updates", "Следить за обновлениями Antigravity"),
                       isOn: $coordinator.checkUpdates)
                    .disabled(!coordinator.background)
                Toggle(t("Prepare a patch automatically for a new version",
                         "Автоматически готовить патч для новой версии"), isOn: $coordinator.autoDerive)
                    .disabled(!coordinator.background || !coordinator.checkUpdates)
                Toggle(t("Apply a new patch without asking", "Применять новый патч без спроса"),
                       isOn: $coordinator.autoApply)
                    .disabled(!coordinator.background || !coordinator.checkUpdates || !coordinator.autoDerive)
                Text(t("Preparation only builds the patch and shows what would change. Turning off the last switch always asks you first.",
                       "Подготовка только собирает патч и показывает, что изменится. Без последнего переключателя применение всегда спрашивает подтверждение."))
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section(t("Notifications", "Уведомления")) {
                Toggle(t("Notify about crashes and updates", "Уведомлять о сбоях и обновлениях"), isOn: Binding(
                    get: { coordinator.notifications },
                    set: { value in Task { await coordinator.setNotifications(value) } }
                ))
                .disabled(!coordinator.background)
            }

            Section {
                DisclosureGroup(isExpanded: $showAdvanced) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(t("Backup folder", "Папка копий"))
                            .font(.caption).foregroundStyle(.secondary)
                        Text(coordinator.backupPath)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                        HStack {
                            Button(t("Choose folder…", "Выбрать папку…")) {
                                Task { await coordinator.chooseBackupFolder() }
                            }
                            .disabled(coordinator.busy)
                            Button(t("Clear operation log", "Очистить журнал")) { coordinator.clearJournal() }
                        }
                        Text(t("Gravity Unlocker keeps the verified original here before any change.",
                               "Перед любым изменением Gravity Unlocker сохраняет сюда проверенный оригинал."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.top, 6)
                } label: {
                    Text(t("Advanced", "Дополнительно")).font(.callout.weight(.medium))
                }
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
