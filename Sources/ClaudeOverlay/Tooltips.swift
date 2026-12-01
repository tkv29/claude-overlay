import AppKit
import SwiftUI

/// Tooltips that work while the app is inactive. (macOS only shows `.help()` tooltips for the active
/// app, and the overlay deliberately never activates.) The label is drawn in its own small window
/// so it isn't clipped by the bar.
@MainActor
final class TooltipPanel {
    static let shared = TooltipPanel()

    private let panel: NSPanel
    private let host: NSHostingView<TooltipLabel>

    private init() {
        host = NSHostingView(rootView: TooltipLabel(text: ""))
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.contentView = host
    }

    /// Show below the anchor (screen coordinates), or above it near the bottom of the screen.
    func show(_ text: String, anchor: NSRect) {
        host.rootView = TooltipLabel(text: text)
        let size = host.fittingSize
        let screen = NSScreen.screens.first { $0.frame.intersects(anchor) } ?? NSScreen.main
        let v = screen?.visibleFrame ?? .zero
        var x = anchor.midX - size.width / 2
        x = min(max(x, v.minX + 4), v.maxX - size.width - 4)
        var y = anchor.minY - size.height - 4
        if y < v.minY { y = anchor.maxY + 4 }
        panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        panel.orderFrontRegardless()
    }

    func hide() { panel.orderOut(nil) }
}

struct TooltipLabel: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 9).padding(.vertical, 5)
            .background(Color.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 6))
            .fixedSize()
            .padding(2)
    }
}

/// Watches the mouse by polling its position (the same way the companion's hover works): tracking-area
/// hover events don't reliably reach an app that never becomes active.
@MainActor
final class TooltipCenter {
    static let shared = TooltipCenter()

    private let views = NSHashTable<TooltipAnchorView>.weakObjects()
    private var timer: Timer?
    private weak var hovered: TooltipAnchorView?
    private var hoverStart = Date()
    private var shown = false

    func register(_ view: TooltipAnchorView) {
        views.add(view)
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { _ in
            MainActor.assumeIsolated { TooltipCenter.shared.tick() }
        }
    }

    private func tick() {
        let mouse = NSEvent.mouseLocation
        let target = views.allObjects.first { v in
            guard let w = v.window, w.isVisible, !v.text.isEmpty, !v.isHiddenOrHasHiddenAncestor else { return false }
            return w.convertToScreen(v.convert(v.bounds, to: nil)).contains(mouse)
        }
        if target !== hovered {
            hovered = target
            hoverStart = Date()
            shown = false
            TooltipPanel.shared.hide()
            return
        }
        guard let target, let w = target.window else { return }
        if NSEvent.pressedMouseButtons != 0 { // clicking: hide and don't come back until the mouse leaves
            TooltipPanel.shared.hide()
            shown = true
            return
        }
        if !shown, Date().timeIntervalSince(hoverStart) >= 0.45 {
            shown = true
            TooltipPanel.shared.show(target.text, anchor: w.convertToScreen(target.convert(target.bounds, to: nil)))
            overlayLog.notice("tooltip: \(target.text, privacy: .public)")
        }
    }
}

/// Invisible marker view behind a button; it never takes clicks.
final class TooltipAnchorView: NSView {
    var text = ""
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { MainActor.assumeIsolated { TooltipCenter.shared.register(self) } }
    }
}

private struct HoverTooltip: NSViewRepresentable {
    let text: String
    func makeNSView(context: Context) -> TooltipAnchorView {
        let v = TooltipAnchorView()
        v.text = text
        return v
    }
    func updateNSView(_ v: TooltipAnchorView, context: Context) { v.text = text }
}

extension View {
    /// Tooltip that also works when the app isn't active.
    func tooltip(_ text: String) -> some View {
        background(HoverTooltip(text: text))
    }
}
