import AppKit
import ServiceManagement
import UserNotifications

final class BackgroundAgent {
    private let center: NotificationCenter
    private let observers: [any NSObjectProtocol]

    @MainActor
    init(processChanged: @escaping @Sendable (URL) -> Void) {
        let center = NSWorkspace.shared.notificationCenter
        self.center = center
        observers = [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification].map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { notification in
                guard let running = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      let url = running.bundleURL else { return }
                processChanged(url)
            }
        }
    }

    deinit {
        for observer in observers { center.removeObserver(observer) }
    }

    @MainActor
    static var loginStatus: SMAppService.Status { SMAppService.mainApp.status }

    @MainActor
    static func setLogin(_ enabled: Bool) throws {
        if enabled { try SMAppService.mainApp.register() }
        else { try SMAppService.mainApp.unregister() }
    }

    static func requestNotifications() async throws -> Bool {
        try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }

    static func notify(id: String, title: String, body: String) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        try? await UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: id, content: content, trigger: nil)
        )
    }
}
