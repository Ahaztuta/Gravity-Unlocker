import GravityCore
import SwiftUI

struct DiagnosticsView: View {
    let coordinator: AppCoordinator

    var body: some View {
        Form {
            Section(t("Environment", "Окружение")) {
                if coordinator.environment.isEmpty {
                    Label(t("No problems found on this Mac.", "Проблем на этом Mac не найдено."),
                          systemImage: "checkmark.circle")
                        .foregroundStyle(.green)
                } else {
                    ForEach(coordinator.environment) { issue in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(issue.message).font(.callout)
                            Text(issue.advice).font(.caption).foregroundStyle(.secondary)
                            if issue.kind == .permissions {
                                Button(t("Open App Management settings", "Открыть «Управление приложениями»")) {
                                    coordinator.openAppManagementSettings()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                Text(t("After enabling the switch, quit and reopen Gravity Unlocker.",
                                       "После включения переключателя закройте и откройте Gravity Unlocker."))
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                HStack {
                    Button(t("Save problem report…", "Сохранить отчёт о проблеме…")) {
                        coordinator.saveProblemReport()
                    }
                    Button(t("Export diagnostics…", "Экспортировать диагностику…")) {
                        coordinator.exportReport()
                    }
                }
                Text(t("The report contains versions, states and the operation log — no tokens, no account data, no file contents.",
                       "Отчёт содержит версии, состояния и журнал операций — без токенов, данных аккаунта и содержимого файлов."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            PermissionsSection(coordinator: coordinator)
            Section(t("Service availability", "Доступность сервиса")) {
                HStack {
                    Text(coordinator.serviceLabel(coordinator.serviceState)).font(.headline)
                    Spacer()
                    if coordinator.serviceConfirmed {
                        Label(t("Confirmed by the client", "Подтверждено клиентом"), systemImage: "checkmark.seal")
                            .foregroundStyle(.green)
                    } else {
                        Label(t("Not confirmed", "Не подтверждено"), systemImage: "questionmark.circle")
                            .foregroundStyle(.secondary)
                    }
                }
                if let regional = coordinator.regional {
                    ForEach(regional.guidance, id: \.self) { line in
                        Text(line).font(.caption)
                    }
                    ForEach(regional.notes, id: \.self) { line in
                        Text(line).font(.caption).foregroundStyle(.secondary)
                    }
                    if let latest = regional.latest {
                        evidence(latest)
                    }
                    if regional.recent.count > 1 {
                        DisclosureGroup(t("Earlier events", "Предыдущие события")) {
                            ForEach(regional.recent.dropFirst()) { event in
                                evidence(event)
                            }
                        }
                    }
                } else {
                    Text(t("Run diagnostics to collect evidence.", "Запустите диагностику, чтобы собрать данные."))
                        .foregroundStyle(.secondary)
                }
            }
            Section(t("Network", "Сеть")) {
                HStack {
                    Button(t("Run diagnostics", "Запустить диагностику")) { Task { await coordinator.diagnose() } }
                    Button(t("Check external IP via ipapi.co", "Проверить внешний IP через ipapi.co")) {
                        Task { await coordinator.diagnose(includeIP: true) }
                    }
                    Button(t("Export report…", "Экспортировать отчёт…")) { coordinator.exportReport() }
                    if coordinator.busy { ProgressView().controlSize(.small) }
                }
                .disabled(coordinator.busy)
                if let ip = coordinator.externalIP {
                    LabeledContent(t("External IP and estimated country", "Внешний IP и предполагаемая страна"), value: "\(ip.ip) · \(ip.country)")
                }
                if let network = coordinator.network {
                    LabeledContent(t("System network path", "Системный сетевой маршрут"),
                                   value: network.internetPath ? t("Available", "Доступен") : t("Unavailable", "Недоступен"))
                    LabeledContent(t("Active interfaces", "Активные интерфейсы"), value: network.activeInterfaces.joined(separator: ", "))
                    LabeledContent(t("VPN interfaces", "Интерфейсы VPN"),
                                   value: network.vpnInterfaces.isEmpty ? t("None detected", "Не обнаружены")
                                        : network.vpnInterfaces.joined(separator: ", "))
                    ForEach(network.endpoints) { endpoint in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(endpoint.host).font(.system(.body, design: .monospaced))
                            HStack {
                                probe("DNS", endpoint.dns)
                                probe("TCP", endpoint.tcp)
                                probe("TLS", endpoint.tls)
                            }
                            if !endpoint.tls.interfaces.isEmpty {
                                Text(t("Interfaces on the probe path", "Интерфейсы на маршруте проверки") + " · " + endpoint.tls.interfaces.joined(separator: ", "))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    Text(t("The probes use Gravity Unlocker’s route. App-specific VPN rules and Google account access require separate verification.",
                           "Проверки используют маршрут Gravity Unlocker. Правила VPN для Antigravity и доступ аккаунта Google проверяются отдельно."))
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            Section(t("Compatibility profiles", "Профили совместимости")) {
                LabeledContent(t("Loaded profiles", "Загружено профилей"), value: String(coordinator.catalog.profiles.count))
                if coordinator.catalog.profiles.isEmpty {
                    Text(t("Only synthetic fixtures are shipped. A real profile is added after verification on the exact build.",
                           "В поставке только синтетические фикстуры. Реальный профиль добавляется после проверки на конкретной сборке."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(coordinator.catalog.profiles) { profile in
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(profile.displayName) · \(profile.id)").font(.caption)
                        Text("\(profile.clientVersion) (\(profile.clientBuild)) · \(profile.testStatus.state) · \(profile.targets.count) " +
                             t("target(s)", "цел."))
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
                ForEach(coordinator.catalog.rejected) { rejected in
                    Text("\(rejected.name): " + rejected.issues.map(\.message).joined(separator: "; "))
                        .font(.caption2).foregroundStyle(.orange)
                }
            }
            if let status = coordinator.status {
                Section(t("Files", "Файлы")) {
                    LabeledContent("SHA-256") { Text(status.executableSHA256 ?? "—").font(.system(.caption, design: .monospaced)).textSelection(.enabled) }
                    LabeledContent(t("Signature status", "Результат проверки подписи"), value: status.signature.detail)
                    if !status.signature.localComponents.isEmpty {
                        Text(t("Locally signed components:", "Компоненты с локальной подписью:") + " " +
                             status.signature.localComponents.joined(separator: ", "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(status.app.components, id: \.self) { Text($0).font(.caption).textSelection(.enabled) }
                }
            }
            Section(t("Client errors", "Ошибки клиента")) {
                if coordinator.errors.isEmpty { Text(t("No recognized errors in recent logs.", "В последних журналах распознанных ошибок нет.")) }
                ForEach(coordinator.errors) { event in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(category(event.category, coordinator)).font(.headline)
                        HStack {
                            Text(event.source)
                            Text(event.date, format: .dateTime.day().month().hour().minute().second())
                            if event.estimatedTime { Text(t("Estimated time", "Примерное время")) }
                        }
                        .font(.caption).foregroundStyle(.secondary)
                        let ru = russianAdvice(event.category)
                        Text(t(event.category.advice.cause, ru.0))
                        Text(t(event.category.advice.action, ru.1)).foregroundStyle(.secondary)
                        if let network = coordinator.network {
                            Text(t("Latest network test", "Последняя проверка сети") + " · \(network.endpoints.filter(\.tls.success).count)/\(network.endpoints.count) TLS")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Section(t("Operation log", "Журнал операций")) {
                ForEach(coordinator.journal) { item in
                    LabeledContent(item.operation) {
                        Text(item.succeeded ? t("Completed", "Выполнено") : t("Failed", "Ошибка"))
                        Text(item.date, style: .time)
                    }
                }
                if coordinator.journal.isEmpty { Text(t("No recorded operations.", "Записей пока нет.")) }
            }
        }
        .formStyle(.grouped)
    }

    private func evidence(_ event: AvailabilityEvidence) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(coordinator.serviceLabel(event.availability)).font(.caption).bold()
                Spacer()
                Text(event.observedAt, format: .dateTime.day().month().hour().minute().second())
                    .font(.caption2).foregroundStyle(.secondary)
            }
            Text("\(t("Level", "Уровень")) \(event.availability.level) · \(event.source) · \(event.clientVersion) (\(event.clientBuild))")
                .font(.caption2).foregroundStyle(.secondary)
            HStack {
                Text(t("VPN:", "VPN:") + " " + (event.vpnActive ? t("active", "активен") : t("none", "нет")))
                Text("DNS " + status(event.dnsReachable) + " TCP " + status(event.tcpReachable) + " TLS " + status(event.tlsReachable))
            }
            .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    private func status(_ value: Bool?) -> String {
        guard let value else { return "—" }
        return value ? "✓" : "✗"
    }

    private func probe(_ name: String, _ result: ProbeResult) -> some View {
        Label("\(name) · \(result.milliseconds) \(t("ms", "мс"))",
              systemImage: result.success ? "checkmark.circle" : "exclamationmark.triangle")
            .font(.caption)
            .foregroundStyle(result.success ? Color.secondary : Color.orange)
            .help(result.detail)
            .accessibilityValue(result.success ? t("Succeeded", "Выполнено") : result.detail)
    }

    private func russianAdvice(_ category: ErrorCategory) -> (String, String) {
        switch category {
        case .region: ("Сервис отклонил местоположение.", "Проверьте страну аккаунта и список поддерживаемых территорий Google.")
        case .precondition: ("Не выполнено условие API.", "Проверьте требования к аккаунту и организации.")
        case .authorization: ("Сессия отсутствует или истекла.", "Повторите вход в официальном клиенте.")
        case .permission: ("У аккаунта недостаточно прав.", "Проверьте настройки доступа и политику организации.")
        case .quota: ("Сервис сообщил о лимите.", "Проверьте квоту и повторите после сброса лимита.")
        case .server: ("Сервер сообщил о внутренней ошибке.", "Повторите позже.")
        case .unavailable: ("Сервис временно недоступен.", "Запустите диагностику сети и повторите позже.")
        case .timeout: ("Истекло время ожидания.", "Проверьте DNS, задержку и текущий маршрут VPN.")
        case .refused: ("Локальный или удалённый узел отклонил соединение.", "Проверьте TCP и настройки брандмауэра.")
        case .tls: ("Защищённое соединение установить не удалось.", "Проверьте системное время и запустите проверку TLS.")
        case .crash: ("Процесс Language Server аварийно завершился.", "Сохраните работу, перезапустите клиент и проверьте подпись.")
        }
    }

    private func t(_ en: String, _ ru: String) -> String { coordinator.t(en, ru) }
}
