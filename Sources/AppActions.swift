import AppKit
import ServiceManagement

/// Actions both interfaces offer.
enum AppActions {
    static var opensAtLogin: Bool { SMAppService.mainApp.status == .enabled }

    static func toggleLogin() {
        do {
            if opensAtLogin { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() }
        } catch { NSAlert(error: error).runModal() }
    }

    static func openPrivacySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }
}
