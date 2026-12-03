import AppKit

/// Opens the exact System Settings pane a user has to change.
///
/// The URL scheme differs between macOS releases, so several are attempted and
/// the first one the system accepts wins.
enum SettingsOpener {
    private static let appManagementURLs = [
        "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AppBundles",
        "x-apple.systempreferences:com.apple.preference.security?Privacy_AppBundles",
        "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension"
    ]

    @discardableResult
    static func openAppManagement() -> Bool {
        for candidate in appManagementURLs {
            if let url = URL(string: candidate), NSWorkspace.shared.open(url) {
                return true
            }
        }
        // Last resort: open the privacy pane itself.
        return NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
    }
}
