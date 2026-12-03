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

    private static let filesAndFoldersURLs = [
        "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_FilesAndFolders",
        "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders"
    ]

    private static let fullDiskAccessURLs = [
        "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles",
        "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
    ]

    @discardableResult
    static func open(_ candidates: [String]) -> Bool {
        for candidate in candidates {
            if let url = URL(string: candidate), NSWorkspace.shared.open(url) { return true }
        }
        return false
    }

    @discardableResult
    static func openFilesAndFolders() -> Bool {
        open(filesAndFoldersURLs) || NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
    }

    @discardableResult
    static func openFullDiskAccess() -> Bool {
        open(fullDiskAccessURLs) || NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/System Settings.app"))
    }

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
