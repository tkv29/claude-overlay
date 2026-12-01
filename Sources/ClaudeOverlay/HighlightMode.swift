import AppKit
import SwiftUI

// Private CoreGraphics call that lets a background app set the cursor while the mouse is over other apps.
@_silgen_name("_CGSDefaultConnection") private func _CGSDefaultConnection() -> Int32
@_silgen_name("CGSSetConnectionProperty")
private func CGSSetConnectionProperty(_ cid: Int32, _ target: Int32, _ key: CFString, _ value: CFTypeRef) -> Int32

/// "Pen mode": the cursor becomes a pen and the user selects text the normal way in any app.
/// As soon as a selection is made (drag, double- or triple-click), it is read and quoted.
@MainActor
final class PenMode {
    static let shared = PenMode()

    private var monitors: [Any] = []
    private var hint: NSPanel?
    private var downPoint: NSPoint?
    private var onSelection: ((NSRunningApplication?) async -> Bool)?
    private var onCancel: (() -> Void)?

    var isActive: Bool { !monitors.isEmpty }

    /// `onSelection` gets the app the selection was made in and returns true once it quoted something.
    func begin(onSelection: @escaping (NSRunningApplication?) async -> Bool, onCancel: @escaping () -> Void) {
        tearDown()
        self.onSelection = onSelection
        self.onCancel = onCancel

        Self.setBackgroundCursor(true)
        Self.penCursor.set()

        add(NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { _ in
            PenMode.penCursor.set() // apps reset the cursor (e.g. to an I-beam); keep showing the pen
        })
        add(NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { _ in
            MainActor.assumeIsolated {
                PenMode.shared.downPoint = NSEvent.mouseLocation
                PenMode.penCursor.set()
            }
        })
        add(NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { event in
            let clicks = event.clickCount
            MainActor.assumeIsolated { PenMode.shared.mouseUp(clickCount: clicks) }
        })
        add(NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { MainActor.assumeIsolated { PenMode.shared.cancel() } }
        })
        add(NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 53 else { return event }
            MainActor.assumeIsolated { PenMode.shared.cancel() }
            return nil
        })
        showHint()
    }

    func cancel() {
        let cb = onCancel
        tearDown()
        cb?()
    }

    private func mouseUp(clickCount: Int) {
        guard let down = downPoint else { return }
        downPoint = nil
        let up = NSEvent.mouseLocation
        // A drag or a double/triple click makes a selection; a plain click doesn't.
        guard hypot(up.x - down.x, up.y - down.y) > 3 || clickCount >= 2 else { return }
        let app = SyntheticMouse.app(at: up)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 120_000_000) // let the app finish updating its selection
            guard self.isActive, let handler = self.onSelection else { return }
            if await handler(app) { self.tearDown() }
        }
    }

    private func add(_ monitor: Any?) {
        if let monitor { monitors.append(monitor) }
    }

    private func tearDown() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
        hint?.orderOut(nil)
        hint = nil
        downPoint = nil
        onSelection = nil
        onCancel = nil
        NSCursor.arrow.set()
        Self.setBackgroundCursor(false)
    }

    private func showHint() {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main
        else { return }
        let view = NSHostingView(rootView: PenHint())
        let size = view.fittingSize
        let frame = NSRect(x: screen.visibleFrame.midX - size.width / 2, y: screen.visibleFrame.maxY - size.height - 12,
                           width: size.width, height: size.height)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = view
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.orderFrontRegardless()
        hint = panel
    }

    private static func setBackgroundCursor(_ on: Bool) {
        let cid = _CGSDefaultConnection()
        _ = CGSSetConnectionProperty(cid, cid, "SetsCursorInBackground" as CFString,
                                     (on ? kCFBooleanTrue : kCFBooleanFalse) as CFTypeRef)
    }

    static let penCursor: NSCursor = {
        let image = NSImage(size: NSSize(width: 28, height: 28), flipped: false) { _ in
            let config = NSImage.SymbolConfiguration(pointSize: 19, weight: .medium)
                .applying(.init(paletteColors: [.black]))
            guard let symbol = NSImage(systemSymbolName: "pencil", accessibilityDescription: nil)?
                .withSymbolConfiguration(config) else { return false }
            let shadow = NSShadow()
            shadow.shadowColor = .white
            shadow.shadowBlurRadius = 2.5
            shadow.shadowOffset = .zero
            shadow.set()
            symbol.draw(in: NSRect(origin: NSPoint(x: 2, y: 2), size: symbol.size))
            return true
        }
        // Pencil tip = bottom-left of the symbol (hot spot uses a top-left origin).
        return NSCursor(image: image, hotSpot: NSPoint(x: 3, y: 25))
    }()
}

private struct PenHint: View {
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "pencil")
            Text("Select the text you want to quote")
            Text("Esc to cancel").foregroundStyle(.white.opacity(0.6))
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(.white)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(Color.black.opacity(0.8), in: Capsule())
        .padding(4)
    }
}

enum SyntheticMouse {
    /// Cocoa global coordinates (bottom-left origin) -> Quartz global coordinates (top-left origin).
    static func quartz(_ p: NSPoint) -> CGPoint {
        CGPoint(x: p.x, y: (NSScreen.screens.first?.frame.height ?? 0) - p.y)
    }

    /// The app owning the topmost normal window under a point (ignoring our own windows).
    static func app(at point: NSPoint) -> NSRunningApplication? {
        let p = quartz(point)
        let own = ProcessInfo.processInfo.processIdentifier
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else { return nil }
        for w in list {
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != own,
                  (w[kCGWindowLayer as String] as? Int) == 0,
                  let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: dict), rect.contains(p) else { continue }
            return NSRunningApplication(processIdentifier: pid)
        }
        return nil
    }
}
