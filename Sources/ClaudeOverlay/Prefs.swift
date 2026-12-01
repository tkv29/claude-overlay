import Foundation

/// UserDefaults keys shared by the store and the SwiftUI settings view (@AppStorage uses the same keys).
enum Prefs {
    static let d = UserDefaults.standard

    enum Key {
        static let model = "model"
        static let permissionMode = "permissionMode"
        static let mcpConfig = "mcpConfig"
        static let workingDir = "workingDir"
        static let includeContext = "includeContext"
        static let claudePath = "claudePath"
        static let pinned = "pinned"
        static let opacity = "opacity"
    }

    static func registerDefaults() {
        d.register(defaults: [
            Key.model: "opus",
            Key.permissionMode: "auto",
            Key.mcpConfig: "",
            Key.workingDir: "~/Claude Overlay",
            Key.includeContext: true,
            Key.claudePath: "",
            Key.pinned: true,
            Key.opacity: 0.97,
        ])
    }

    static var model: String { d.string(forKey: Key.model) ?? "opus" }
    static var permissionMode: String { d.string(forKey: Key.permissionMode) ?? "auto" }
    static var mcpConfig: String { d.string(forKey: Key.mcpConfig) ?? "" }
    /// Where Claude runs. Defaults to its own folder so overlay chats are grouped together
    /// (`cd ~/Claude\ Overlay && claude --resume` lists just these).
    static var workingDir: String {
        let raw = d.string(forKey: Key.workingDir) ?? "~/Claude Overlay"
        let path = ((raw.isEmpty ? "~/Claude Overlay" : raw) as NSString).expandingTildeInPath
        try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        return path
    }
    static var includeContext: Bool { d.bool(forKey: Key.includeContext) }
    static var claudePath: String { d.string(forKey: Key.claudePath) ?? "" }
}

extension String {
    var nonEmpty: String? {
        let t = trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}

extension Notification.Name {
    static let fullScreenPrefChanged = Notification.Name("ClaudeOverlay.fullScreenPrefChanged")
}
