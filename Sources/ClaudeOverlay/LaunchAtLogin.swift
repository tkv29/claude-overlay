import Foundation
import ServiceManagement

/// "Open at login" via the system login-items service (shows under System Settings → General → Login Items).
enum LaunchAtLogin {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    static func set(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            NSLog("ClaudeOverlay: launch-at-login \(on ? "register" : "unregister") failed: \(error)")
        }
        Prefs.d.set(on, forKey: "launchAtLogin")
    }

    /// On by default: enable once on first launch; afterwards respect the user's choice.
    static func applyDefault() {
        if Prefs.d.object(forKey: "launchAtLogin") == nil { set(true) }
    }
}
