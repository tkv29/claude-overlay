import AppKit

/// Floating, non-activating panel: typing into it does not steal "frontmost app" status from the
/// app you're working in, so selections and context stay attached to that app.
final class OverlayPanel: NSPanel {
    var onEscape: (() -> Void)?
    /// Called on ⌘V when the clipboard holds an image but no text.
    var onPasteImage: ((NSImage) -> Void)?

    private let keyable: Bool

    /// `borderless`: no title bar/resize chrome (companion + prompt bar). `keyable`: can take keyboard focus.
    init(contentRect: NSRect, borderless: Bool = false, keyable: Bool = true) {
        self.keyable = keyable
        super.init(contentRect: contentRect,
                   styleMask: borderless ? [.borderless, .nonactivatingPanel]
                                         : [.nonactivatingPanel, .titled, .resizable, .fullSizeContentView, .closable],
                   backing: .buffered, defer: false)
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
        standardWindowButton(.closeButton)?.isHidden = true
        standardWindowButton(.miniaturizeButton)?.isHidden = true
        standardWindowButton(.zoomButton)?.isHidden = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        minSize = NSSize(width: 340, height: 360)
    }

    /// Claude orange (as in the logo) – used for the text caret instead of the system blue.
    static let accent = NSColor(srgbRed: 0.85, green: 0.47, blue: 0.34, alpha: 1)

    override var canBecomeKey: Bool { keyable }

    override func fieldEditor(_ createFlag: Bool, for object: Any?) -> NSText? {
        let editor = super.fieldEditor(createFlag, for: object)
        (editor as? NSTextView)?.insertionPointColor = Self.accent
        return editor
    }
    override var canBecomeMain: Bool { false }

    /// Pinned = stays above every window (incl. full-screen apps). Unpinned = behaves like a normal window.
    func setPinned(_ pinned: Bool) {
        isFloatingPanel = pinned
        level = pinned ? .statusBar : .normal
    }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    /// Standard editing shortcuts (⌘A/C/V/X/Z, ⇧⌘Z). The panel never makes the app active, so
    /// we route them to the first responder ourselves instead of relying on the menu bar.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: event) { return true }
        guard event.type == .keyDown else { return false }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        var action: Selector?
        if flags == .command {
            switch key {
            case "a": action = #selector(NSText.selectAll(_:))
            case "c": action = #selector(NSText.copy(_:))
            case "v":
                let pb = NSPasteboard.general
                if pb.string(forType: .string) == nil,
                   let image = NSImage(pasteboard: pb), let onPasteImage {
                    onPasteImage(image)
                    return true
                }
                action = #selector(NSText.paste(_:))
            case "x": action = #selector(NSText.cut(_:))
            case "z": action = Selector(("undo:"))
            case "w": onEscape?(); return true
            default: break
            }
        } else if flags == [.command, .shift], key == "z" {
            action = Selector(("redo:"))
        } else if flags == [.command, .option, .shift], key == "v" {
            action = #selector(NSTextView.pasteAsPlainText(_:))
        }
        guard let action else { return false }
        return NSApp.sendAction(action, to: nil, from: self)
    }
}
