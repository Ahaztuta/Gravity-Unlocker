import GravityCore
import SwiftUI

struct DashboardView: View {
    @Bindable var coordinator: AppCoordinator
    @State private var confirmRestart = false
    @State private var confirmRestore = false
    @State private var showDetails = false
    @State private var showAdvanced = false
    @State private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            main.tabItem { Label(t("Main", "Главное"), systemImage: "house") }
                .tag(0)
            DiagnosticsView(coordinator: coordinator)
                .tabItem { Label(t("Diagnostics", "Диагностика"), systemImage: "waveform.path.ecg") }
                .tag(1)
            BackupView(coordinator: coordinator)
                .tabItem { Label(t("Backups", "Копии"), systemImage: "archivebox") }
                .tag(2)
        }
        .padding(16)
        .confirmationDialog(t("Apply the patch?", "Применить патч?"),
                            isPresented: Binding(get: { coordinator.pendingPlan != nil },
                                                 set: { if !$0 { coordinator.pendingPlan = nil } }),
                            titleVisibility: .visible, presenting: coordinator.pendingPlan) { plan in
            Button(t("Apply and restart Antigravity", "Применить и перезапустить Antigravity"), role: .destructive) {
                Task { await coordinator.confirmApply() }
            }
            Button(t("Cancel", "Отмена"), role: .cancel) { coordinator.pendingPlan = nil }
        } message: { plan in
            Text(planSummary(plan))
        }
        .alert(t("Restart Antigravity?", "Перезапустить Antigravity?"), isPresented: $confirmRestart) {
            Button(t("Restart", "Перезапустить")) { Task { await coordinator.restart() } }
            Button(t("Cancel", "Отмена"), role: .cancel) {}
        } message: {
            Text(t("Save your work first.", "Сначала сохраните работу."))
        }
        .alert(t("Restore the original client?", "Восстановить оригинальный клиент?"), isPresented: $confirmRestore) {
            Button(t("Restore", "Восстановить"), role: .destructive) {
                if let id = coordinator.backups.first?.id { Task { await coordinator.restore(id) } }
            }
            Button(t("Cancel", "Отмена"), role: .cancel) {}
        } message: {
            Text(t("The verified original will replace the patched bundle.",
                   "Проверенный оригинал заменит пропатченный пакет."))
        }
        .alert("Gravity Unlocker", isPresented: Binding(get: { coordinator.notice != nil },
                                                        set: { if !$0 { coordinator.notice = nil } })) {
            Button("OK") { coordinator.notice = nil }
        } message: {
            Text(coordinator.notice ?? "")
        }
    }

    // MARK: - Main screen

    private var main: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                hero
                if !coordinator.environment.isEmpty { environmentCard }
                serviceRow
                details
            }
            .padding(.bottom, 8)
        }
    }

    private var hero: some View {
        HStack(alignment: .top, spacing: 18) {
            Image(systemName: heroIcon)
                .font(.system(size: 46))
                .foregroundStyle(heroColor)
                .frame(width: 56)
            VStack(alignment: .leading, spacing: 6) {
                Text(heroTitle).font(.title2.weight(.semibold))
                Text(heroSubtitle).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    primaryButton
                    if coordinator.patchStatus == .applied {
                        Button(t("Restore original", "Вернуть оригинал")) { confirmRestore = true }
                            .disabled(coordinator.backups.isEmpty || coordinator.busy)
                    }
                }
                .padding(.top, 4)
            }
            Spacer()
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16).fill(heroColor.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(heroColor.opacity(0.35), lineWidth: 1))
    }

    @ViewBuilder private var primaryButton: some View {
        if coordinator.busy {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(t("Working…", "Выполняется…"))
            }
            .padding(.vertical, 6)
        } else if coordinator.selected == nil {
            Button(t("Choose Antigravity…", "Выбрать Antigravity…")) { Task { await coordinator.chooseApp() } }
                .buttonStyle(.borderedProminent).controlSize(.large)
        } else if coordinator.patchStatus == .applied {
            Button(t("Check again", "Проверить снова")) { Task { await coordinator.refresh() } }
                .buttonStyle(.bordered).controlSize(.large)
        } else if coordinator.profile.state == .available {
            Button(t("Apply patch", "Пропатчить")) { Task { await coordinator.prepareApply() } }
                .buttonStyle(.borderedProminent).controlSize(.large)
        } else if canDerive {
            Button(t("Prepare patch for this version", "Подготовить патч для этой версии")) {
                Task { await coordinator.deriveProfile() }
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
        } else {
            Button(t("Check again", "Проверить снова")) { Task { await coordinator.refresh() } }
                .buttonStyle(.bordered).controlSize(.large)
        }
    }

    private var environmentCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(t("Needs attention", "Нужно внимание")).font(.callout.weight(.semibold))
                Spacer()
                Button(t("More", "Подробнее")) { tab = 1 }
                    .buttonStyle(.link)
            }
            ForEach(coordinator.environment) { issue in
                VStack(alignment: .leading, spacing: 4) {
                    Text(issue.message).font(.callout)
                    Text(issue.advice).font(.caption).foregroundStyle(.secondary)
                    if issue.kind == .permissions {
                        Button(t("Open settings", "Открыть настройки")) {
                            coordinator.openAppManagementSettings()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.orange.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.orange.opacity(0.35), lineWidth: 1))
    }

    private var serviceRow: some View {
        HStack(spacing: 12) {
            Image(systemName: serviceIcon).foregroundStyle(serviceColor).font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(serviceTitle).font(.callout.weight(.medium))
                Text(serviceText).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(t("Check", "Проверить")) {
                Task { await coordinator.refreshRegional() }
            }
            .buttonStyle(.bordered)
            .disabled(coordinator.busy)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(.quaternary.opacity(0.25)))
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            DisclosureGroup(isExpanded: $showDetails) {
                VStack(alignment: .leading, spacing: 8) {
                    LabeledContent(t("Antigravity", "Antigravity"),
                                   value: coordinator.selected.map { "\($0.name) \($0.version)" } ?? "—")
                    LabeledContent(t("Files", "Файлы"), value: filesSummary)
                    LabeledContent(t("Signature", "Подпись"), value: signature)
                    LabeledContent(t("Gatekeeper", "Gatekeeper"), value: gatekeeper)
                    LabeledContent(t("Last change", "Последнее изменение"),
                                   value: coordinator.status?.lastModified.map {
                                       $0.formatted(date: .abbreviated, time: .shortened)
                                   } ?? "—")
                    LabeledContent(t("Last action", "Последнее действие"),
                                   value: coordinator.lastOperation.map {
                                       "\(operationName($0.operation)) · \($0.succeeded ? t("done", "готово") : t("failed", "ошибка"))"
                                   } ?? "—")
                    if let message = coordinator.lastOperation?.message {
                        Text(message).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    if let profile = coordinator.profile.profile {
                        LabeledContent(t("Patch", "Патч"), value: "\(profile.id) · \(profile.testStatus.state)")
                    }
                    HStack(spacing: 10) {
                        Button(t("Restart Antigravity", "Перезапустить Antigravity")) { confirmRestart = true }
                            .disabled(coordinator.selected == nil || coordinator.busy)
                        Button(t("Re-check status", "Проверить состояние")) { Task { await coordinator.refresh() } }
                            .disabled(coordinator.busy)
                    }
                    .padding(.top, 4)
                }
                .padding(.top, 8)
            } label: {
                Text(t("Details", "Подробности")).font(.callout.weight(.medium))
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 12).fill(.quaternary.opacity(0.18)))
        }
    }

    private func planSummary(_ plan: ApplyPlan) -> String {
        var text = t("Patch:", "Патч:") + " \(plan.profileID)\n" +
            t("Antigravity will close, the patch will be applied and the client will restart.",
              "Antigravity закроется, патч применится, клиент запустится снова.") + "\n" +
            t("A verified copy of the original is created first.",
              "Сначала создаётся и проверяется копия оригинала.")
        if !plan.warnings.isEmpty {
            text += "\n\n" + t("Note:", "Примечание:") + " " + plan.warnings.joined(separator: " ")
        }
        return text
    }

    // MARK: - Derived labels

    private var heroIcon: String {
        switch coordinator.patchStatus {
        case .applied: "checkmark.seal.fill"
        case .partiallyApplied, .foreignModification: "exclamationmark.triangle.fill"
        case .notApplied, .unavailable: "shield.lefthalf.filled"
        }
    }

    private var heroColor: Color {
        switch coordinator.patchStatus {
        case .applied: .green
        case .partiallyApplied, .foreignModification: .orange
        case .notApplied, .unavailable: .secondary
        }
    }

    private var heroTitle: String {
        switch coordinator.patchStatus {
        case .applied:
            return t("Patched", "Пропатчено")
        case .notApplied:
            return coordinator.profile.state == .available
                ? t("Patch available", "Патч доступен")
                : t("Not patched", "Патч не применён")
        case .partiallyApplied:
            return t("Partially patched", "Патч применён частично")
        case .foreignModification:
            return t("Client was modified", "Клиент изменён")
        case .unavailable:
            return t("Antigravity not found", "Antigravity не найден")
        }
    }

    private var heroSubtitle: String {
        switch coordinator.patchStatus {
        case .applied:
            return t("The patch is active. Just open Antigravity.",
                     "Патч активен. Просто откройте Antigravity.")
        case .notApplied:
            if let profile = coordinator.profile.profile, coordinator.profile.state == .available {
                return t("Antigravity \(coordinator.selected?.version ?? "") is original and a matching patch is ready.",
                         "Antigravity \(coordinator.selected?.version ?? "") оригинальный, и подходящий патч готов.")
            }
            return t("The client is original. No patch is available for this version yet.",
                     "Клиент оригинальный. Для этой версии патча пока нет.")
        case .partiallyApplied:
            return t("Some files are patched and some are not. Restore the original first.",
                     "Часть файлов пропатчена, часть нет. Сначала верните оригинал.")
        case .foreignModification:
            return t("The client differs from the original. Restore it before patching.",
                     "Клиент отличается от оригинала. Верните оригинал перед патчем.")
        case .unavailable:
            return t("Install Antigravity or point to its application bundle.",
                     "Установите Antigravity или укажите путь к приложению.")
        }
    }

    private var filesSummary: String {
        guard let targets = coordinator.status?.profile.targets, !targets.isEmpty else {
            return t("—", "—")
        }
        let patched = targets.filter(\.matchesExpected).count
        return "\(patched) / \(targets.count) " + t("patched", "пропатчено")
    }

    private var signature: String {
        guard let status = coordinator.status?.signature else { return "—" }
        switch status.state {
        case .originalGoogle: return t("Google", "Google")
        case .localAdHoc: return t("Local (patched)", "Локальная (патч)")
        case .invalid: return t("Invalid", "Недействительна")
        case .unsigned: return t("Unsigned", "Без подписи")
        case .damagedBundle: return t("Damaged", "Повреждена")
        case .rejectedByGatekeeper: return t("Rejected", "Отклонена")
        case .unknown: return t("Unknown", "Неизвестна")
        }
    }

    private var gatekeeper: String {
        guard let accepted = coordinator.status?.gatekeeperAccepted else { return "—" }
        return accepted ? t("Accepted", "Принимает") : t("Rejects", "Не принимает")
    }

    private var serviceIcon: String {
        switch coordinator.serviceState {
        case .confirmedAvailable: "checkmark.circle.fill"
        case .regionBlocked, .accountRestricted, .organizationRestricted: "exclamationmark.circle.fill"
        case .unknown: "questionmark.circle"
        default: "wifi.exclamationmark"
        }
    }

    private var serviceColor: Color {
        switch coordinator.serviceState {
        case .confirmedAvailable: .green
        case .regionBlocked, .accountRestricted, .organizationRestricted: .orange
        default: .secondary
        }
    }

    private var serviceTitle: String {
        switch coordinator.serviceState {
        case .confirmedAvailable:
            return t("Service responds", "Сервис отвечает")
        case .regionBlocked:
            return t("Region is restricted", "Регион ограничен")
        case .unknown:
            return t("Service not checked", "Сервис не проверен")
        default:
            return t("Service: \(coordinator.serviceLabel(coordinator.serviceState))",
                     "Сервис: \(coordinator.serviceLabel(coordinator.serviceState))")
        }
    }

    private var serviceText: String {
        if coordinator.serviceConfirmed {
            return t("Confirmed by a successful request from Antigravity.",
                     "Подтверждено успешным запросом из Antigravity.")
        }
        return t("This is separate from the patch state.",
                 "Это отдельно от состояния патча.")
    }

    private func operationName(_ name: String) -> String {
        switch name {
        case "apply": t("patch", "патч")
        case "apply-plan": t("plan", "план")
        case "restore": t("restore", "восстановление")
        case "backup": t("backup", "копия")
        case "status": t("check", "проверка")
        case "diagnose": t("diagnostics", "диагностика")
        case "restart": t("restart", "перезапуск")
        case "derive-profile": t("prepare patch", "подготовка патча")
        default: name
        }
    }

    private var canDerive: Bool {
        !coordinator.busy && coordinator.selected != nil &&
            coordinator.profile.state == .noProfile &&
            coordinator.status?.signature.state == .originalGoogle
    }

    private func t(_ en: String, _ ru: String) -> String { coordinator.t(en, ru) }
}

@MainActor
func category(_ category: ErrorCategory, _ coordinator: AppCoordinator) -> String {
    let labels: [ErrorCategory: (String, String)] = [
        .region: ("Region restriction", "Ограничение региона"), .precondition: ("Failed precondition", "Нарушение предварительных условий"),
        .authorization: ("Authorization", "Авторизация"), .permission: ("Permissions", "Права доступа"),
        .quota: ("Quota", "Квота"), .server: ("Server error", "Ошибка сервера"), .unavailable: ("Service unavailable", "Сервис недоступен"),
        .timeout: ("Timeout", "Тайм-аут"), .refused: ("Connection refused", "Соединение отклонено"),
        .tls: ("TLS error", "Ошибка TLS"), .crash: ("Language Server crash", "Падение Language Server")
    ]
    let label = labels[category] ?? (category.rawValue, category.rawValue)
    return coordinator.t(label.0, label.1)
}
