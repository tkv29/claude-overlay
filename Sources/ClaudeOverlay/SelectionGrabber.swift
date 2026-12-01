import AppKit
import ApplicationServices

/// Reads the text the user has highlighted in another app, and describes what they're looking at.
enum SelectionGrabber {
    static var isTrusted: Bool { AXIsProcessTrusted() }

    @discardableResult
    static func requestAccessibility() -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    /// Electron apps (Linear, Slack, VS Code…) only expose their AX tree when asked.
    static func enableElectronAccessibility(_ app: NSRunningApplication) {
        let el = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetAttributeValue(el, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(el, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
    }

    /// Reads the selection through the Accessibility API. Electron/Chromium build their AX tree lazily,
    /// so this retries briefly and also tries the text-marker API used by web content.
    static func selectedTextViaAX(in app: NSRunningApplication?) async -> String? {
        if let app { enableElectronAccessibility(app) }
        for attempt in 0..<4 {
            if let text = readSelection(in: app) { return text }
            if attempt < 3 { try? await Task.sleep(nanoseconds: 120_000_000) }
        }
        return nil
    }

    private static func readSelection(in app: NSRunningApplication?) -> String? {
        let root = app.map { AXUIElementCreateApplication($0.processIdentifier) } ?? AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(root, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        // Walk up from the focused element: the selection may live on an ancestor (e.g. the web area).
        var el: AXUIElement? = (focused as! AXUIElement)
        for _ in 0..<6 {
            guard let current = el else { break }
            if let t = selectedText(of: current) { return t }
            var parent: CFTypeRef?
            if AXUIElementCopyAttributeValue(current, kAXParentAttribute as CFString, &parent) == .success,
               let parent, CFGetTypeID(parent) == AXUIElementGetTypeID() {
                el = (parent as! AXUIElement)
            } else { el = nil }
        }
        return nil
    }

    private static func selectedText(of el: AXUIElement) -> String? {
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(el, kAXSelectedTextAttribute as CFString, &value) == .success,
           let s = (value as? String)?.nonEmpty { return s }
        var range: CFTypeRef?
        if AXUIElementCopyAttributeValue(el, "AXSelectedTextMarkerRange" as CFString, &range) == .success, let range {
            var str: CFTypeRef?
            if AXUIElementCopyParameterizedAttributeValue(el, "AXStringForTextMarkerRange" as CFString, range, &str) == .success,
               let s = (str as? String)?.nonEmpty { return s }
            if AXUIElementCopyParameterizedAttributeValue(el, "AXAttributedStringForTextMarkerRange" as CFString, range, &str) == .success,
               let a = str as? NSAttributedString, let s = a.string.nonEmpty { return s }
        }
        return nil
    }

    /// Fallback: press ⌘C in the app, read the clipboard, then restore it.
    /// `direct`: deliver the keystroke straight to the app's process, so the overlay can keep focus and stay visible.
    /// Otherwise the keystroke goes to whatever has keyboard focus (the caller hides the overlay first).
    static func selectedTextViaCopy(from app: NSRunningApplication?, direct: Bool) async -> String? {
        let pb = NSPasteboard.general
        let saved: [NSPasteboardItem] = (pb.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types { if let data = item.data(forType: type) { copy.setData(data, forType: type) } }
            return copy
        }
        let before = pb.changeCount

        if !direct { app?.activate() }
        // Wait for the hotkey's modifiers (⌥⇧) to be released so they don't turn ⌘C into ⌥⇧⌘C.
        for _ in 0..<25 where !NSEvent.modifierFlags.intersection([.option, .shift, .control, .command]).isEmpty {
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        try? await Task.sleep(nanoseconds: 180_000_000)

        let src = CGEventSource(stateID: .privateState)
        let down = CGEvent(keyboardEventSource: src, virtualKey: 0x08, keyDown: true) // 'c'
        let up = CGEvent(keyboardEventSource: src, virtualKey: 0x08, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        if direct, let pid = app?.processIdentifier {
            down?.postToPid(pid)
            up?.postToPid(pid)
        } else {
            down?.post(tap: .cghidEventTap)
            up?.post(tap: .cghidEventTap)
        }

        var result: String?
        for _ in 0..<15 {
            try? await Task.sleep(nanoseconds: 40_000_000)
            if pb.changeCount != before {
                result = pb.string(forType: .string)?.nonEmpty
                break
            }
        }
        if pb.changeCount != before {
            pb.clearContents()
            if !saved.isEmpty { pb.writeObjects(saved) }
        }
        return result
    }

    /// "Linear — ENG-123 Fix login bug" style description of the window the user is looking at.
    static func windowTitle(of app: NSRunningApplication) -> String? {
        let appEl = AXUIElementCreateApplication(app.processIdentifier)
        var win: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXFocusedWindowAttribute as CFString, &win) == .success,
              let win, CFGetTypeID(win) == AXUIElementGetTypeID() else { return nil }
        var title: CFTypeRef?
        AXUIElementCopyAttributeValue(win as! AXUIElement, kAXTitleAttribute as CFString, &title)
        return (title as? String)?.nonEmpty
    }
}
