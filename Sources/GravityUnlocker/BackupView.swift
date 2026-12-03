import GravityCore
import SwiftUI

struct BackupView: View {
    let coordinator: AppCoordinator
    @State private var selectedBackup: BackupManifest?

    var body: some View {
        Form {
            Section(t("Signed originals", "Подписанные оригиналы")) {
                Button(t("Create backup", "Создать резервную копию")) { Task { await coordinator.createBackup() } }
                    .disabled(coordinator.busy || coordinator.status?.signature.validGoogleSignature != true)
                if coordinator.backups.isEmpty {
                    Text(t("There are no backups for this installation.", "Для этой установки пока нет резервных копий."))
                }
                ForEach(coordinator.backups) { backup in
                    HStack {
                        VStack(alignment: .leading) {
                            Text("\(backup.version) (\(backup.build))")
                            Text(backup.createdAt, format: .dateTime.day().month().year().hour().minute())
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(t("Verify", "Проверить")) { Task { await coordinator.verifyBackup(backup.id) } }
                        Button(t("Restore…", "Восстановить…")) { selectedBackup = backup }
                    }
                    .disabled(coordinator.busy)
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(t("Restore the selected Antigravity version?", "Восстановить выбранную версию Antigravity?"),
                            isPresented: Binding(get: { selectedBackup != nil }, set: { if !$0 { selectedBackup = nil } }),
                            titleVisibility: .visible, presenting: selectedBackup) { backup in
            Button(t("Restore", "Восстановить"), role: .destructive) { Task { await coordinator.restore(backup.id) } }
            Button(t("Cancel", "Отмена"), role: .cancel) {}
        } message: { backup in
            Text(t("Save your work and quit Antigravity. Version \(backup.version) will replace the installed bundle.",
                   "Сохраните работу и закройте Antigravity. Версия \(backup.version) заменит установленный пакет."))
        }
    }

    private func t(_ en: String, _ ru: String) -> String { coordinator.t(en, ru) }
}
