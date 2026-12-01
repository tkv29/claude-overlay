import AppKit
import Carbon
import SwiftUI

/// A global keyboard shortcut: virtual key code + Carbon modifier mask.
struct Shortcut: Equatable {
    var keyCode: Int
    var modifiers: Int

    var display: String {
        var s = ""
        if modifiers & controlKey != 0 { s += "⌃" }
        if modifiers & optionKey != 0 { s += "⌥" }
        if modifiers & shiftKey != 0 { s += "⇧" }
        if modifiers & cmdKey != 0 { s += "⌘" }
        return s + Shortcut.keyName(keyCode)
    }

    var stored: String { "\(keyCode):\(modifiers)" }

    init(keyCode: Int, modifiers: Int) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    init?(stored: String) {
        let parts = stored.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2 else { return nil }
        self.init(keyCode: parts[0], modifiers: parts[1])
    }

    static func carbonModifiers(_ flags: NSEvent.ModifierFlags) -> Int {
        var m = 0
        if flags.contains(.command) { m |= cmdKey }
        if flags.contains(.option) { m |= optionKey }
        if flags.contains(.shift) { m |= shiftKey }
        if flags.contains(.control) { m |= controlKey }
        return m
    }

    static func keyName(_ code: Int) -> String {
        let special: [Int: String] = [
            kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
            kVK_Escape: "⎋", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
            kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
            kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
            kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        ]
        if let s = special[code] { return s }
        // Translate with the current keyboard layout (so it's right on non-US layouts too).
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return "?" }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
        var deadKeys: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var length = 0
        let status = data.withUnsafeBytes { raw -> OSStatus in
            guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return -1 }
            return UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                  OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeys, 4, &length, &chars)
        }
        guard status == noErr, length > 0 else { return "?" }
        return String(utf16CodeUnits: chars, count: length).uppercased()
    }
}

enum ShortcutAction: String, CaseIterable, Identifiable {
    case toggle, quote, screenshot, region
    var id: String { rawValue }

    var title: String {
        switch self {
        case .toggle: return "Show / hide overlay"
        case .quote: return "Quote highlighted text"
        case .screenshot: return "Full-screen screenshot"
        case .region: return "Region / window screenshot"
        }
    }

    var defaultShortcut: Shortcut {
        switch self {
        case .toggle: return Shortcut(keyCode: kVK_Space, modifiers: optionKey)
        case .quote: return Shortcut(keyCode: kVK_ANSI_Q, modifiers: optionKey | shiftKey)
        case .screenshot: return Shortcut(keyCode: kVK_ANSI_S, modifiers: optionKey | shiftKey)
        case .region: return Shortcut(keyCode: kVK_ANSI_A, modifiers: optionKey | shiftKey)
        }
    }

    fileprivate var prefKey: String { "hotkey.\(rawValue)" }
}

extension Notification.Name {
    static let shortcutsChanged = Notification.Name("ClaudeOverlay.shortcutsChanged")
    /// userInfo["recording"]: Bool – global hotkeys are paused while a new shortcut is being recorded.
    static let shortcutRecording = Notification.Name("ClaudeOverlay.shortcutRecording")
}

enum Shortcuts {
    /// nil = disabled. A missing pref means "use the default".
    static func current(_ action: ShortcutAction) -> Shortcut? {
        guard let stored = Prefs.d.string(forKey: action.prefKey) else { return action.defaultShortcut }
        return Shortcut(stored: stored)
    }

    static func set(_ action: ShortcutAction, _ shortcut: Shortcut?) {
        // One shortcut, one action: take it away from any other action that had it.
        if let shortcut {
            for other in ShortcutAction.allCases where other != action && current(other) == shortcut {
                Prefs.d.set("", forKey: other.prefKey)
            }
        }
        Prefs.d.set(shortcut?.stored ?? "", forKey: action.prefKey)
        notify()
    }

    /// Master switch for every global shortcut (incl. double-tap ⌘).
    static var allEnabled: Bool {
        get { Prefs.d.object(forKey: "shortcutsEnabled") as? Bool ?? true }
        set { Prefs.d.set(newValue, forKey: "shortcutsEnabled"); notify() }
    }

    /// Per-shortcut switch; turning it off keeps the key combination for later.
    static func isEnabled(_ action: ShortcutAction) -> Bool {
        Prefs.d.object(forKey: action.prefKey + ".enabled") as? Bool ?? true
    }

    static func setEnabled(_ action: ShortcutAction, _ on: Bool) {
        Prefs.d.set(on, forKey: action.prefKey + ".enabled")
        notify()
    }

    /// The shortcut that is actually live right now (nil when switched off).
    static func active(_ action: ShortcutAction) -> Shortcut? {
        guard allEnabled, isEnabled(action) else { return nil }
        return current(action)
    }

    /// " (⌥⇧Q)" for help texts, or "" when the action has no live shortcut.
    static func hint(_ action: ShortcutAction) -> String {
        active(action).map { " (\($0.display))" } ?? ""
    }

    static var doubleCommandEnabled: Bool {
        allEnabled && (Prefs.d.object(forKey: "doubleCommand") as? Bool ?? true)
    }

    static func notify() {
        NotificationCenter.default.post(name: .shortcutsChanged, object: nil)
    }
}

/// Click, then press the new key combination. Esc cancels.
struct ShortcutRecorder: View {
    let action: ShortcutAction
    @State private var current: Shortcut?
    @State private var enabled = true
    @State private var recording = false
    @State private var monitor: Any?
    @State private var hint: String?

    var body: some View {
        HStack(spacing: 6) {
            if let hint { Text(hint).font(.caption).foregroundStyle(.orange) }
            Toggle("", isOn: Binding(get: { enabled }, set: { on in
                enabled = on
                Shortcuts.setEnabled(action, on)
                if on && current == nil { save(action.defaultShortcut) }
            }))
            .toggleStyle(.switch)
            .controlSize(.mini)
            .labelsHidden()
            .help(enabled ? "Turn this shortcut off" : "Turn this shortcut on")
            Button { recording ? stop() : start() } label: {
                Text(recording ? "Press keys…" : (current?.display ?? "None"))
                    .frame(minWidth: 96)
                    .foregroundStyle(recording ? Color.accentColor : (current == nil ? .secondary : .primary))
            }
            .help("Click, then press the new shortcut (Esc cancels)")
            .disabled(!enabled)
            .opacity(enabled ? 1 : 0.5)
            Button { save(action.defaultShortcut) } label: { Image(systemName: "arrow.counterclockwise") }
                .buttonStyle(.borderless)
                .disabled(!enabled || current == action.defaultShortcut)
                .help("Reset to \(action.defaultShortcut.display)")
        }
        .onAppear {
            current = Shortcuts.current(action)
            enabled = Shortcuts.isEnabled(action) && current != nil
        }
        .onDisappear { stop() }
        .onReceive(NotificationCenter.default.publisher(for: .shortcutsChanged)) { _ in
            current = Shortcuts.current(action)
        }
    }

    private func start() {
        recording = true
        hint = nil
        NotificationCenter.default.post(name: .shortcutRecording, object: nil, userInfo: ["recording": true])
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let mods = Shortcut.carbonModifiers(event.modifierFlags)
            if Int(event.keyCode) == kVK_Escape && mods == 0 {
                stop()
                return nil
            }
            // Global shortcuts need ⌘, ⌥ or ⌃ (plain letters would break typing everywhere).
            guard mods & (cmdKey | optionKey | controlKey) != 0 else {
                hint = "Add ⌘, ⌥ or ⌃"
                NSSound.beep()
                return nil
            }
            save(Shortcut(keyCode: Int(event.keyCode), modifiers: mods))
            stop()
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if recording {
            recording = false
            NotificationCenter.default.post(name: .shortcutRecording, object: nil, userInfo: ["recording": false])
        }
    }

    private func save(_ shortcut: Shortcut?) {
        hint = nil
        Shortcuts.set(action, shortcut)
        current = shortcut
    }
}
