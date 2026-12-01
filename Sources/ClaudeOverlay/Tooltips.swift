import AppKit
import SwiftUI

/// Tooltips that work while the app is inactive. (macOS only shows `.help()` tooltips for the active
/// app, and the overlay deliberately never activates.) A tracking area that is "always active"
/// notices the hover; the label is drawn in its own small window so it isn't clipped.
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

/// Invisible view that watches the mouse over its area and shows the tooltip after a short delay.
private struct HoverTooltip: NSViewRepresentable {
    let text: String

    final class TrackingView: NSView {
        var text = ""
        private var pending: DispatchWorkItem?

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                           owner: self, userInfo: nil))
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil } // clicks go to the button

        override func mouseEntered(with event: NSEvent) {
            pending?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, let window = self.window, window.isVisible, !self.text.isEmpty else { return }
                let rect = window.convertToScreen(self.convert(self.bounds, to: nil))
                MainActor.assumeIsolated { TooltipPanel.shared.show(self.text, anchor: rect) }
            }
            pending = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
        }

        override func mouseExited(with event: NSEvent) {
            pending?.cancel()
            MainActor.assumeIsolated { TooltipPanel.shared.hide() }
        }

        override func viewDidMoveToWindow() {
            if window == nil { pending?.cancel() }
        }
    }

    func makeNSView(context: Context) -> TrackingView {
        let v = TrackingView()
        v.text = text
        return v
    }

    func updateNSView(_ v: TrackingView, context: Context) { v.text = text }
}

extension View {
    /// Tooltip that also works when the app isn't active.
    func tooltip(_ text: String) -> some View {
        background(HoverTooltip(text: text))
    }
}
