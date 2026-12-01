import Carbon
import Foundation

/// System-wide hotkeys via Carbon (does not need Accessibility permission).
final class HotKeyCenter {
    static let shared = HotKeyCenter()

    private var handlers: [UInt32: () -> Void] = [:]
    private var refs: [EventHotKeyRef?] = []
    private var nextId: UInt32 = 1
    private var installed = false

    func register(keyCode: Int, modifiers: Int, _ handler: @escaping () -> Void) {
        installIfNeeded()
        let hotKeyID = EventHotKeyID(signature: OSType(0x434C_4F56), id: nextId) // 'CLOV'
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), hotKeyID,
                                         GetApplicationEventTarget(), 0, &ref)
        if status != noErr {
            NSLog("ClaudeOverlay: hotkey \(keyCode) registration failed (\(status)) – probably taken by another app")
        }
        handlers[nextId] = handler
        refs.append(ref)
        nextId += 1
    }

    func unregisterAll() {
        refs.compactMap { $0 }.forEach { UnregisterEventHotKey($0) }
        refs = []
        handlers = [:]
    }

    private func installIfNeeded() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            let id = hk.id
            DispatchQueue.main.async { HotKeyCenter.shared.handlers[id]?() }
            return noErr
        }, 1, &spec, nil, nil)
    }
}

import AppKit

/// Detects a quick double-tap of the Command key on its own (⌘ ⌘), anywhere in the system.
/// Needs Accessibility permission for the global monitors (already required for quoting).
@MainActor
final class DoubleCommandTap {
    private var monitors: [Any] = []
    private var lastTapUp: TimeInterval = 0
    private var downAt: TimeInterval?
    private var cleanPress = false
    private let handler: () -> Void

    private let maxPressDuration: TimeInterval = 0.3
    private let maxGap: TimeInterval = 0.35

    init(handler: @escaping () -> Void) {
        self.handler = handler
        let flags: (NSEvent) -> Void = { event in MainActor.assumeIsolated { self.flagsChanged(event) } }
        let key: (NSEvent) -> Void = { _ in MainActor.assumeIsolated { self.otherInput() } }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: flags) { monitors.append(m) }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown], handler: key) {
            monitors.append(m)
        }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged, handler: { flags($0); return $0 }) {
            monitors.append(m)
        }
        if let m = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown],
                                                    handler: { key($0); return $0 }) {
            monitors.append(m)
        }
    }

    private func flagsChanged(_ event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control, .function])
        let now = event.timestamp
        if mods == .command {
            // ⌘ went down on its own.
            downAt = now
            cleanPress = true
        } else if mods.isEmpty, let down = downAt {
            // ⌘ released: count it as a tap if it was short and nothing else happened meanwhile.
            downAt = nil
            guard cleanPress, now - down <= maxPressDuration else { lastTapUp = 0; return }
            if lastTapUp > 0, now - lastTapUp <= maxGap + maxPressDuration {
                lastTapUp = 0
                if Shortcuts.doubleCommandEnabled { handler() }
            } else {
                lastTapUp = now
            }
        } else {
            // Another modifier involved (⌘⇧, ⌥…): not a plain tap.
            cleanPress = false
            lastTapUp = 0
        }
    }

    private func otherInput() {
        cleanPress = false
        lastTapUp = 0
    }
}
