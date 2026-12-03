import GravityCore
import SwiftUI

struct DashboardView: View {
    @Bindable var coordinator: AppCoordinator
    @State private var confirmRestart = false
    @State private var confirmRestore = false

    var body: some View {
        TabView {
            overview.tabItem { Label(t("Overview", "Обзор"), systemImage: "gauge.with.dots.needle.50percent") }
            DiagnosticsView(coordinator: coordinator)
                .tabItem { Label(t("Diagnostics", "Диагностика"), systemImage: "waveform.path.ecg") }
            BackupView(coordinator: coordinator)
                .tabItem { Label(t("Backups", "Резервные копии"), systemImage: "archivebox") }
        }
        .padding(14)
        .confirmationDialog(t("Apply the compatible profile?", "Применить совместимый профиль?"),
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
            Text(t("Save your work. Restarting may close unsaved documents.",
                   "Сохраните работу. При перезапуске несохранённые документы могут закрыться."))
        }
        .alert(t("Restore the original client?", "Восстановить оригинальный клиент?"), isPresented: $confirmRestore) {
            Button(t("Restore", "Восстановить"), role: .destructive) {
                if let id = coordinator.backups.first?.id {
                    Task { await coordinator.restore(id) }
                }
            }
            Button(t("Cancel", "Отмена"), role: .cancel) {}
        } message: {
            Text(t("The most recent verified backup will replace the installed bundle after Antigravity quits.",
                   "Последняя проверенная копия заменит установленный пакет после завершения Antigravity."))
        }
        .alert("Gravity Unlocker", isPresented: Binding(get: { coordinator.notice != nil },
                                                        set: { if !$0 { coordinator.notice = nil } })) {
            Button("OK") { coordinator.notice = nil }
        } message: {
            Text(coordinator.notice ?? "")
        }
    }

    private func planSummary(_ plan: ApplyPlan) -> String {
        let files = plan.targets.map { "• " + $0.path }.joined(separator: "\n")
        var text = t("Profile:", "Профиль:") + " \(plan.profileID)\n" +
            t("Files to change:", "Файлов к изменению:") + " \(plan.targets.count)\n\(files)\n" +
            t("Backup is created first and verified.", "Сначала создаётся и проверяется резервная копия.") + "\n" +
            t("Antigravity will be asked to quit, then restarted.", "Antigravity будет закрыт, затем перезапущен.")
        if plan.willReSign {
            text += "\n" + t("Modified binaries will be signed locally; they will not carry Google's signature.",
                             "Изменённые бинарники будут подписаны локально и не будут нести подпись Google.")
        }
        if !plan.warnings.isEmpty { text += "\n" + plan.warnings.joined(separator: "\n") }
        return text
    }

    private var overview: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: patchIcon)
                        .font(.title2)
                        .foregroundStyle(patchColor)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(coordinator.patchSummary).font(.headline)
                        Text(coordinator.patchDetail).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if coordinator.profile.state == .available {
                        Button(t("Apply patch", "Применить патч")) { Task { await coordinator.prepareApply() } }
                            .disabled(coordinator.busy)
                    }
                }
            }
            Section(t("Installation", "Установка")) {
                if !coordinator.apps.isEmpty {
                    Picker(t("Antigravity", "Antigravity"), selection: Binding(
                        get: { coordinator.selection }, set: { selected in Task { await coordinator.select(selected) } }
                    )) {
                        ForEach(coordinator.apps) { app in
                            Text("\(app.name) \(app.version) · \(app.url.deletingLastPathComponent().path)").tag(Optional(app.url))
                        }
                    }
                    .disabled(coordinator.busy)
                }
                Button(t("Choose application…", "Выбрать приложение…")) { Task { await coordinator.chooseApp() } }
                    .disabled(coordinator.busy)
                LabeledContent(t("Version", "Версия"),
                               value: coordinator.selected.map { "\($0.version) (\($0.build))" } ?? "—")
                LabeledContent(t("Architecture", "Архитектура"),
                               value: coordinator.selected?.architectures.joined(separator: ", ") ?? "—")
                LabeledContent(t("Last updated", "Последнее обновление Antigravity"),
                               value: coordinator.status?.lastModified.map {
                                   $0.formatted(date: .abbreviated, time: .shortened)
                               } ?? "—")
            }
            Section(t("Local components", "Локальные компоненты")) {
                LabeledContent(t("Patch", "Патч"), value: coordinator.patchSummary)
                LabeledContent(t("State", "Состояние"), value: coordinator.label(coordinator.state))
                LabeledContent(t("Compatibility profile", "Профиль совместимости"), value: profileSummary)
                LabeledContent(t("Profile state", "Состояние профиля"), value: profileStateLabel)
                LabeledContent(t("Signature", "Подпись"), value: signature)
                LabeledContent(t("Gatekeeper", "Gatekeeper"), value: gatekeeper)
                if let targets = coordinator.status?.profile.targets, !targets.isEmpty {
                    ForEach(targets) { target in
                        HStack {
                            Image(systemName: target.matchesExpected ? "checkmark.circle.fill"
                                  : (target.matchesOriginal ? "circle" : "exclamationmark.triangle.fill"))
                                .foregroundStyle(target.matchesExpected ? Color.green
                                                 : (target.matchesOriginal ? Color.secondary : Color.orange))
                            Text(target.path).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        }
                    }
                } else {
                    Text(t("No target files are declared for this installation.",
                           "Для этой установки не объявлено целевых файлов."))
                        .foregroundStyle(.secondary)
                }
                if let reasons = coordinator.status?.profile.reasons, !reasons.isEmpty {
                    ForEach(reasons, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                }
            }
            Section(t("Service availability", "Доступность сервиса")) {
                LabeledContent(t("Service", "Сервис"),
                               value: coordinator.serviceLabel(coordinator.serviceState))
                LabeledContent(t("Confirmed by the client", "Подтверждено клиентом"),
                               value: coordinator.serviceConfirmed ? t("Yes", "Да") : t("No", "Нет"))
                LabeledContent(t("Connection", "Подключение"), value: connectionSummary)
                LabeledContent(t("Last regional error", "Последняя региональная ошибка"), value: lastRegionalError)
                if coordinator.connectionNeedsAttention {
                    Text(t("The service state and the local file state are independent: a successful local operation does not mean the API accepts this account.",
                           "Состояние сервиса и состояние локальных файлов независимы: успешная локальная операция не означает, что API принимает этот аккаунт."))
                        .font(.footnote).foregroundStyle(.orange)
                }
            }
            Section(t("Last operation", "Последняя операция")) {
                LabeledContent(t("Operation", "Операция"),
                               value: coordinator.lastOperation.map {
                                   "\($0.operation) · \($0.succeeded ? t("completed", "выполнено") : t("failed", "ошибка"))"
                               } ?? "—")
                if let message = coordinator.lastOperation?.message {
                    Text(message).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                if coordinator.busy, let last = coordinator.applySteps.last {
                    Text("\(last.step.rawValue) · \(last.detail)").font(.caption).foregroundStyle(.secondary)
                }
            }
            Section {
                HStack {
                    Button(t("Check status", "Проверить состояние")) { Task { await coordinator.refresh() } }
                    Button(t("Apply compatible profile", "Применить совместимый профиль")) {
                        Task { await coordinator.prepareApply() }
                    }
                    .disabled(!canApply)
                    if canDerive {
                        Button(t("Prepare profile for this build", "Подготовить профиль для этой сборки")) {
                            Task { await coordinator.deriveProfile() }
                        }
                    }
                }
                HStack {
                    Button(t("Restart Antigravity…", "Перезапустить Antigravity…")) { confirmRestart = true }
                        .disabled(coordinator.selected == nil || coordinator.busy)
                    Button(t("Restore original", "Восстановить оригинал")) { confirmRestore = true }
                        .disabled(coordinator.backups.isEmpty || coordinator.busy)
                    Button(t("Re-run diagnostics", "Повторить диагностику")) {
                        Task {
                            await coordinator.diagnose()
                            await coordinator.refreshRegional()
                        }
                    }
                    if coordinator.busy { ProgressView().controlSize(.small) }
                }
                .disabled(coordinator.busy)
            }
        }
        .formStyle(.grouped)
    }

    private var patchIcon: String {
        switch coordinator.patchStatus {
        case .applied: "checkmark.seal.fill"
        case .partiallyApplied, .foreignModification: "exclamationmark.triangle.fill"
        case .notApplied, .unavailable: "circle.dashed"
        }
    }

    private var patchColor: Color {
        switch coordinator.patchStatus {
        case .applied: .green
        case .partiallyApplied, .foreignModification: .orange
        case .notApplied, .unavailable: .secondary
        }
    }

    private var canDerive: Bool {
        !coordinator.busy && coordinator.selected != nil &&
            coordinator.profile.state == .noProfile &&
            coordinator.status?.signature.state == .originalGoogle
    }

    private var canApply: Bool {
        guard !coordinator.busy, coordinator.selected != nil else { return false }
        guard coordinator.profile.state == .available || coordinator.profile.state == .partial else { return false }
        return true
    }

    private var profileSummary: String {
        guard let profile = coordinator.profile.profile else {
            return t("No approved profile", "Нет утверждённого профиля")
        }
        return "\(profile.id) · \(profile.clientVersion) (\(profile.clientBuild)) · v\(profile.schemaVersion) · \(profile.testStatus.state)"
    }

    private var profileStateLabel: String {
        switch coordinator.profile.state {
        case .noProfile: t("No profile for this build", "Нет профиля для этой сборки")
        case .available: t("Available", "Доступен")
        case .applied: t("Applied", "Применён")
        case .partial: t("Partially applied", "Применён частично")
        case .integrityMismatch: t("Checksums do not match", "Контрольные суммы не совпадают")
        }
    }

    private var connectionSummary: String {
        guard let connection = coordinator.regional?.connection else { return "—" }
        var parts: [String] = []
        parts.append(connection.internetPath ? t("path up", "маршрут доступен") : t("path down", "маршрут недоступен"))
        parts.append(connection.vpnInterfaces.isEmpty
                     ? t("no VPN interface", "нет интерфейса VPN")
                     : t("VPN", "VPN") + ": " + connection.vpnInterfaces.joined(separator: ", "))
        if connection.systemProxyConfigured {
            parts.append(t("system proxy", "системный прокси") + ": " + (connection.systemProxyHost ?? "—"))
        }
        if connection.changedSinceLastCheck { parts.append(t("changed just now", "изменилось только что")) }
        return parts.joined(separator: " · ")
    }

    private var lastRegionalError: String {
        guard let latest = coordinator.regional?.latest, latest.availability != .confirmedAvailable else {
            return coordinator.regional == nil ? "—" : t("None in the recent log window", "В последних журналах нет")
        }
        return "\(coordinator.serviceLabel(latest.availability)) · \(latest.observedAt.formatted(date: .abbreviated, time: .shortened))"
    }

    private var signature: String {
        guard let status = coordinator.status?.signature else { return "—" }
        switch status.state {
        case .originalGoogle: return t("Valid Google signature", "Действительная подпись Google")
        case .localAdHoc: return t("Locally signed (modified)", "Подписан локально (изменён)")
        case .invalid: return t("Invalid signature", "Недействительная подпись")
        case .unsigned: return t("Unsigned", "Без подписи")
        case .damagedBundle: return t("Damaged bundle", "Повреждённый пакет")
        case .rejectedByGatekeeper: return t("Rejected by Gatekeeper", "Отклонён Gatekeeper")
        case .unknown: return t("Unknown", "Неизвестно")
        }
    }

    private var gatekeeper: String {
        guard let accepted = coordinator.status?.gatekeeperAccepted else { return "—" }
        return accepted ? t("Accepted", "Одобрено") : t("Rejected", "Отклонено")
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
