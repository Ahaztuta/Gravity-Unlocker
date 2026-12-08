import GravityCore
import SwiftUI

struct DashboardView: View {
    @Bindable var coordinator: AppCoordinator
    @State private var confirmRestart = false
    @State private var confirmRestore = false
    @State private var showDetails = false
    @State private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            main
                .tabItem { Label(t("Main", "Главное"), systemImage: "house") }
                .tag(0)
            DiagnosticsView(coordinator: coordinator)
                .tabItem { Label(t("Diagnostics", "Диагностика"), systemImage: "waveform.path.ecg") }
                .tag(1)
            BackupView(coordinator: coordinator)
                .tabItem { Label(t("Backups", "Копии"), systemImage: "archivebox") }
                .tag(2)
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 14)
        .padding(.top, 30)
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

    // MARK: - Main

    private var main: some View {
        ScrollView {
            VStack(spacing: Theme.gap) {
                hero
                if !coordinator.environment.isEmpty { environmentCard }
                serviceCard
                detailsCard
                footer
            }
            .padding(.top, 8)
        }
        .scrollIndicators(.never)
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 16) {
                ZStack {
                    Circle().fill(tint.opacity(0.16)).frame(width: 62, height: 62)
                    Image(systemName: heroIcon)
                        .font(.system(size: 28, weight: .semibold))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(tint)
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(heroTitle)
                        .font(.system(size: 26, weight: .semibold, design: .rounded))
                    Text(heroSubtitle)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                statusPill
            }
            HStack(spacing: 10) {
                primaryButton
                if coordinator.patchStatus == .applied {
                    Button(t("Restore original", "Вернуть оригинал")) { confirmRestore = true }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .controlSize(.large)
                        .disabled(coordinator.backups.isEmpty || coordinator.busy)
                }
            }
        }
        .padding(Theme.padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface(tint)
    }

    @ViewBuilder private var primaryButton: some View {
        if coordinator.busy {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(t("Working…", "Выполняется…")).font(.callout)
            }
            .padding(.vertical, 8)
        } else if coordinator.selected == nil {
            Button(t("Choose Antigravity…", "Выбрать Antigravity…")) { Task { await coordinator.chooseApp() } }
                .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large)
        } else if coordinator.patchStatus == .applied {
            Button(t("Check again", "Проверить снова")) { Task { await coordinator.refresh() } }
                .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.large)
        } else if coordinator.profile.state == .available {
            Button(t("Apply patch", "Пропатчить")) { Task { await coordinator.prepareApply() } }
                .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large)
                .tint(tint)
        } else if canDerive {
            Button(coordinator.profile.state == .integrityMismatch
                   ? t("Rebuild the patch for my client", "Пересобрать патч под мой клиент")
                   : t("Prepare patch for this version", "Подготовить патч для этой версии")) {
                Task { await coordinator.deriveProfile() }
            }
            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large)
            .tint(tint)
        } else {
            Button(t("Check again", "Проверить снова")) { Task { await coordinator.refresh() } }
                .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.large)
        }
    }

    private var statusPill: some View {
        HStack(spacing: 6) {
            Circle().fill(tint).frame(width: 7, height: 7)
            Text(pillText).font(.caption.weight(.medium))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(tint.opacity(0.12)))
    }

    private var environmentCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.orange)
                Text(t("Needs attention", "Нужно внимание"))
                    .font(.callout.weight(.semibold))
                Spacer()
                Button(t("Details", "Подробнее")) { tab = 1 }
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
                        .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small)
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface(.orange)
    }

    private var serviceCard: some View {
        HStack(spacing: 12) {
            Image(systemName: serviceIcon)
                .font(.title3)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(serviceColor)
            VStack(alignment: .leading, spacing: 3) {
                Text(serviceTitle).font(.callout.weight(.medium))
                Text(serviceText).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(t("Check", "Проверить")) { Task { await coordinator.refreshRegional() } }
                .buttonStyle(.bordered).buttonBorderShape(.capsule)
                .disabled(coordinator.busy)
        }
        .padding(14)
        .cardSurface()
    }

    private var detailsCard: some View {
        DisclosureGroup(isExpanded: $showDetails) {
            VStack(spacing: 0) {
                detailRow(t("Antigravity", "Antigravity"),
                          coordinator.selected.map { "\($0.name) \($0.version)" } ?? "—")
                Divider().opacity(0.5)
                detailRow(t("Files", "Файлы"), filesSummary)
                Divider().opacity(0.5)
                detailRow(t("Signature", "Подпись"), signature)
                Divider().opacity(0.5)
                detailRow(t("Gatekeeper", "Gatekeeper"), gatekeeper)
                Divider().opacity(0.5)
                detailRow(t("Last change", "Последнее изменение"),
                          coordinator.status?.lastModified.map {
                              $0.formatted(date: .abbreviated, time: .shortened)
                          } ?? "—")
                Divider().opacity(0.5)
                detailRow(t("Last action", "Последнее действие"),
                          coordinator.lastOperation.map {
                              "\(operationName($0.operation)) · \($0.succeeded ? t("done", "готово") : t("failed", "ошибка"))"
                          } ?? "—")
                if let message = coordinator.lastOperation?.message {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 8)
                        .textSelection(.enabled)
                }
                HStack(spacing: 10) {
                    Button(t("Restart Antigravity", "Перезапустить Antigravity")) { confirmRestart = true }
                        .disabled(coordinator.selected == nil || coordinator.busy)
                    Button(t("Save report…", "Сохранить отчёт…")) { coordinator.saveProblemReport() }
                }
                .buttonStyle(.bordered).buttonBorderShape(.capsule)
                .padding(.top, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.top, 10)
        } label: {
            Label(t("Details", "Подробности"), systemImage: "info.circle")
                .font(.callout.weight(.medium))
        }
        .padding(16)
        .cardSurface()
    }

    private func detailRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(value).textSelection(.enabled)
        }
        .font(.callout)
        .padding(.vertical, 6)
    }

    private var footer: some View {
        HStack {
            Text("Gravity Unlocker \(coordinator.appVersion)")
                .font(.caption2)
                .foregroundStyle(.tertiary)
            Spacer()
            if coordinator.selected != nil {
                Text(coordinator.label(coordinator.state))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 6)
    }

    // MARK: - Words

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

    private var tint: Color {
        switch coordinator.patchStatus {
        case .applied:
            return .green
        case .partiallyApplied, .foreignModification:
            return .orange
        case .notApplied:
            return coordinator.profile.state == .available ? .accentColor : Color.secondary
        case .unavailable:
            return Color.secondary
        }
    }

    private var heroIcon: String {
        switch coordinator.patchStatus {
        case .applied: "checkmark.seal.fill"
        case .partiallyApplied, .foreignModification: "exclamationmark.triangle.fill"
        case .notApplied, .unavailable: "shield.lefthalf.filled"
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
            if coordinator.profile.state == .available {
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

    private var pillText: String {
        switch coordinator.patchStatus {
        case .applied: t("Active", "Активно")
        case .notApplied: t("Ready", "Готово")
        case .partiallyApplied: t("Incomplete", "Не завершено")
        case .foreignModification: t("Modified", "Изменено")
        case .unavailable: t("Waiting", "Ожидание")
        }
    }

    private var filesSummary: String {
        guard let targets = coordinator.status?.profile.targets, !targets.isEmpty else { return "—" }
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
        case .confirmedAvailable:
            return .green
        case .regionBlocked, .accountRestricted, .organizationRestricted:
            return .orange
        default:
            return Color.secondary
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
        guard !coordinator.busy, coordinator.selected != nil,
              coordinator.status?.signature.state == .originalGoogle else { return false }
        // A profile that describes a different binary of the same version (Google
        // rebuilds builds without changing the number) must be replaceable from
        // the UI: telling the user to "restore the original" is wrong when the
        // client is already original.
        return coordinator.profile.state == .noProfile ||
            coordinator.profile.state == .integrityMismatch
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
