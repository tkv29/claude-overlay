import AppKit
import Carbon
import Combine
import SwiftUI
import os

let overlayLog = Logger(subsystem: "com.local.claude-overlay", category: "overlay")

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var panel: OverlayPanel!
    private var statusItem: NSStatusItem!
    private var settingsWindow: NSWindow?
    private let store: ChatStore
    private var cancellables = Set<AnyCancellable>()
    private var doubleCommand: DoubleCommandTap?

    override init() {
        Prefs.registerDefaults()
        store = ChatStore()
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        _ = ShellEnv.shared // resolve PATH/claude early
        setupMainMenu()
        setupPanel()
        setupStatusItem()
        setupHotKeys()
        trackFrontmostApp()
        LaunchAtLogin.applyDefault()
        store.warmUp()
        showOverlay("launch")
        if store.mode == .companion { cheerSoon() }
        startCheerSchedule()
        startBreakReminders()
        morningMessageOnWake()
    }

    // MARK: Cheering

    /// Starting message (launch / switching to companion mode). Counts as today's morning message.
    private func cheerSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self, self.canSpeak else { return }
            Prefs.d.set(Date(), forKey: "cheer.morning")
            self.store.cheer()
        }
    }

    /// If today's starting message hasn't happened yet (the app stayed open overnight), say it when
    /// the Mac wakes up in the morning (8–12).
    private func morningMessageOnWake() {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                let cal = Calendar.current, now = Date(), hour = cal.component(.hour, from: now)
                guard (8..<12).contains(hour) else { return }
                if let last = Prefs.d.object(forKey: "cheer.morning") as? Date, cal.isDate(last, inSameDayAs: now) { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    guard let self, self.canSpeak else { return }
                    Prefs.d.set(Date(), forKey: "cheer.morning")
                    overlayLog.notice("morning message on wake")
                    self.store.cheer()
                }
            }
        }
    }

    /// Only when the companion is actually on screen and not interrupting anything.
    private var canSpeak: Bool {
        store.mode == .companion && companionWindow.isVisible && !hiddenForFullScreen
            && !store.isBusy && !store.bubbleExpanded
    }

    private func cheerIfAppropriate() {
        guard canSpeak else { return }
        store.cheer()
    }

    // MARK: Pause reminders

    private var activeMinutes: Double = 0

    /// After `breakInterval` minutes of continuous activity, suggest a pause.
    /// Being away (no input) for 5+ minutes counts as a break and resets the clock.
    private func startBreakReminders() {
        Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState,
                                                                    eventType: CGEventType(rawValue: ~0)!)
                if idle >= 300 { self.activeMinutes = 0; return }
                if idle < 120 { self.activeMinutes += 1 }
                let interval = Greetings.breakInterval
                guard interval > 0, self.activeMinutes >= interval else { return }
                guard self.canSpeak else { return } // try again next minute
                self.activeMinutes = 0
                overlayLog.notice("pause reminder")
                self.store.cheer(Greetings.nextBreak())
            }
        }
    }

    /// Once a day at a random minute in each hour-long window: 8 (if no starting message yet), 10, 12, 14, 16 and 18.
    private func startCheerSchedule() {
        // "morning" is skipped when a starting message was already shown today (see cheerSoon).
        let windows = [(slot: "morning", start: 8), (slot: "midmorning", start: 10), (slot: "midday", start: 12),
                       (slot: "earlyafternoon", start: 14), (slot: "afternoon", start: 16), (slot: "evening", start: 18)]
        var targets: [String: Date] = [:]
        Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let cal = Calendar.current
                let now = Date()
                let day = cal.startOfDay(for: now)
                for w in windows {
                    let key = "cheer.\(w.slot)"
                    if let last = Prefs.d.object(forKey: key) as? Date, cal.isDate(last, inSameDayAs: now) { continue }
                    // Pick today's random moment once.
                    if targets[key].map({ !cal.isDate($0, inSameDayAs: now) }) ?? true {
                        let minute = Int.random(in: 0..<60)
                        targets[key] = cal.date(byAdding: .minute, value: w.start * 60 + minute, to: day)
                    }
                    guard let target = targets[key], now >= target,
                          now < cal.date(byAdding: .hour, value: w.start + 1, to: day)! else { continue }
                    Prefs.d.set(now, forKey: key)
                    overlayLog.notice("scheduled cheer: \(w.slot, privacy: .public)")
                    self.cheerIfAppropriate()
                }
            }
        }
    }

    /// Clicking the Dock icon (or opening the app again) brings the overlay up.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showOverlay("reopen (Dock icon / app opened again)")
        return false
    }

    // MARK: Panel

    private func setupPanel() {
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let size = NSSize(width: 420, height: min(680, screen.height - 80))
        let origin = NSPoint(x: screen.maxX - size.width - 20, y: screen.maxY - size.height - 20)
        panel = OverlayPanel(contentRect: NSRect(origin: origin, size: size))
        panel.setFrameAutosaveName("ClaudeOverlayPanel")
        panel.contentView = NSHostingView(rootView: ChatView().environmentObject(store))
        panel.onEscape = { [weak self] in self?.hideOverlay() }
        panel.onPasteImage = { [weak self] image in self?.store.addImage(image, label: "Pasted image") }

        store.showOverlay = { [weak self] in self?.showOverlay("store (quote / screenshot / pen)") }
        store.hideOverlay = { [weak self] in self?.hideOverlay() }
        store.openSettings = { [weak self] in self?.openSettings() }
        store.setOverlayHiddenTemporarily = { [weak self] hidden in self?.setTemporarilyHidden(hidden) }
        NotificationCenter.default.addObserver(forName: .fullScreenPrefChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyFullScreenBehavior() }
        }
        store.isMouseOverBubble = { [weak self] in
            guard let w = self?.bubbleWindow, w.isVisible else { return false }
            return NSMouseInRect(NSEvent.mouseLocation, w.frame, false)
        }

        setupCompanionWindows()

        store.$pinned.sink { [weak self] pinned in
            guard let self else { return }
            [self.panel, self.companionWindow, self.barWindow, self.bubbleWindow].forEach { $0?.setPinned(pinned) }
        }.store(in: &cancellables)
        store.$opacity.sink { [weak self] value in
            guard let self else { return }
            [self.panel, self.companionWindow, self.barWindow, self.bubbleWindow].forEach { $0?.alphaValue = CGFloat(value) }
        }.store(in: &cancellables)
        store.$mode.dropFirst().removeDuplicates().sink { [weak self] mode in
            DispatchQueue.main.async { self?.applyMode(mode) }
        }.store(in: &cancellables)
    }

    // MARK: Companion mode windows

    private var companionWindow: OverlayPanel!
    private var barWindow: OverlayPanel!
    private var dragStart: (mouse: NSPoint, origin: NSPoint)?
    private var hiddenForCapture: [NSWindow] = []

    private func setupCompanionWindows() {
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        // Avatar: transparent, never takes keyboard focus.
        companionWindow = OverlayPanel(contentRect: NSRect(x: screen.maxX - 360, y: screen.minY + 140, width: 320, height: 200),
                                       borderless: true, keyable: false)
        companionWindow.hasShadow = false
        companionWindow.isMovableByWindowBackground = false
        let actions = CompanionActions(
            resized: { [weak self] size in self?.fit(self?.companionWindow, to: size) },
            drag: { [weak self] ended in self?.dragCompanion(ended: ended) },
            avatarTapped: { [weak self] in
                overlayLog.notice("avatar tapped")
                self?.store.hideBubble()
                self?.toggleBar()
            },
            hideCompanion: { [weak self] in
                self?.companionWindow.orderOut(nil); self?.barWindow.orderOut(nil); self?.bubbleWindow.orderOut(nil)
            }
        )
        let companionHost = NSHostingView(rootView: CompanionView(actions: actions).environmentObject(store))
        companionHost.sizingOptions = [.intrinsicContentSize]
        self.companionHost = companionHost
        companionWindow.contentView = companionHost
        placeCompanionAtSavedSpot()

        // Speech bubble: its own window so it can sit above/below/beside the avatar.
        // Keyable so text in it can be selected and copied with ⌘C (it still never activates the app).
        bubbleWindow = OverlayPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 120), borderless: true)
        bubbleWindow.hasShadow = false
        let bubbleHost = NSHostingView(rootView: BubbleWindowView().environmentObject(store))
        bubbleHost.sizingOptions = [.intrinsicContentSize]
        bubbleWindow.contentView = bubbleHost
        self.bubbleHost = bubbleHost

        // Prompt bar: wide pill at the bottom of the screen.
        barWindow = OverlayPanel(contentRect: NSRect(x: screen.midX - 408, y: screen.minY + 20, width: 816, height: 120),
                                 borderless: true)
        barWindow.hasShadow = false
        barWindow.isMovableByWindowBackground = true
        barWindow.onEscape = { [weak self] in TooltipPanel.shared.hide(); self?.barWindow.orderOut(nil) }
        barWindow.onPasteImage = { [weak self] image in self?.store.addImage(image, label: "Pasted image") }
        let barHost = NSHostingView(rootView: PromptBar(
            onSize: { [weak self] size in self?.fit(self?.barWindow, to: size) },
            onHide: { [weak self] in self?.barWindow.orderOut(nil) },
            onDrag: { [weak self] ended in self?.dragBar(ended: ended) }
        ).environmentObject(store))
        barHost.sizingOptions = [.intrinsicContentSize]
        barWindow.contentView = barHost
        self.barHost = barHost

        // Hover tracking by polling the mouse (the app is never active, so hover events don't arrive).
        // Also makes the transparent parts of the companion click-through, so clicks there reach
        // the app underneath (e.g. a video's full-screen button) instead of the avatar.
        Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.updateCompanionHitTesting()
                self.fullScreenTick += 1
                if self.fullScreenTick % 6 == 0 { self.checkFullScreen() }
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                overlayLog.notice("active space changed")
                self?.checkFullScreen()
            }
        }
        // Scroll over the companion to resize it.
        NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, event.window === self.companionWindow else { return event }
            // Only over the avatar (bottom of the window), so the speech bubble can still scroll.
            let avatarTop = self.companionWindow.frame.minY + CGFloat(self.store.companionSize) + 16
            guard NSEvent.mouseLocation.y <= avatarTop else { return event }
            let dy = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.6 : event.scrollingDeltaY * 6
            MainActor.assumeIsolated { self.store.resizeCompanion(by: dy) }
            return nil
        }

        applyFullScreenBehavior()

        // Keep both windows sized to their content (bubble text, attachments, avatar size…).
        store.objectWillChange.sink { [weak self] _ in self?.scheduleRefit() }.store(in: &cancellables)
        scheduleRefit()
    }

    private var companionHost: NSView?
    private var barHost: NSView?
    private var bubbleHost: NSView?
    private var bubbleWindow: OverlayPanel!
    private var refitPending = false

    private func scheduleRefit() {
        guard !refitPending else { return }
        refitPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.refitPending = false
            if let h = self.companionHost { self.fit(self.companionWindow, to: h.fittingSize) }
            if let h = self.barHost { self.fit(self.barWindow, to: h.fittingSize) }
            // After the avatar window has its final frame.
            DispatchQueue.main.async { self.layoutBubble() }
        }
    }

    /// Place the speech bubble around the avatar, staying inside the screen:
    /// above it if there's room (else below), shifted sideways near edges, tail pointing at the avatar.
    private func layoutBubble() {
        guard let bubbleWindow, let host = bubbleHost, let companionWindow else { return }
        guard store.mode == .companion, companionWindow.isVisible, store.shouldShowBubble else {
            bubbleWindow.orderOut(nil)
            return
        }
        let avatar = companionWindow.frame.insetBy(dx: 8, dy: 8)
        let center = NSPoint(x: avatar.midX, y: avatar.midY)
        let screen = NSScreen.screens.first { $0.frame.contains(center) } ?? NSScreen.main
        guard let v = screen?.visibleFrame else { return }
        let size = host.fittingSize
        guard size.width > 1, size.height > 1 else { bubbleWindow.orderOut(nil); return }

        let spaceAbove = v.maxY - avatar.maxY
        let spaceBelow = avatar.minY - v.minY
        let above = size.height <= spaceAbove || spaceAbove >= spaceBelow
        let maxHeight = max(140, (above ? spaceAbove : spaceBelow) - 60)
        if abs(store.bubbleMaxHeight - maxHeight) > 2 { store.bubbleMaxHeight = maxHeight }

        var x = avatar.midX - size.width / 2
        x = min(max(x, v.minX + 4), v.maxX - size.width - 4)
        var y = above ? avatar.maxY - 4 : avatar.minY - size.height + 4
        y = min(max(y, v.minY), v.maxY - size.height)

        let tailX = avatar.midX - x
        if store.bubbleTailOnTop == above { store.bubbleTailOnTop = !above }
        if abs(store.bubbleTailX - tailX) > 1 { store.bubbleTailX = tailX }

        bubbleWindow.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        if !bubbleWindow.isVisible { bubbleWindow.orderFrontRegardless() }
    }

    /// Companion + bubble stay out of other apps' full-screen spaces (videos, presentations) unless
    /// the user turns that off. Prompt bar and chat window can still be summoned there.
    private func applyFullScreenBehavior() {
        let hide = Prefs.d.object(forKey: "hideInFullScreen") as? Bool ?? true
        let behavior: NSWindow.CollectionBehavior = hide
            ? [.canJoinAllSpaces, .stationary]
            : [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        [companionWindow, bubbleWindow].forEach { $0?.collectionBehavior = behavior }
    }

    /// Resize a window to its content, keeping its bottom edge and horizontal center in place.
    private func fit(_ window: NSWindow?, to size: CGSize) {
        guard let window, size.width > 0, size.height > 0 else { return }
        let keepTop = window === barWindow
        // Resizing during SwiftUI's layout pass gets dropped, so do it right after.
        DispatchQueue.main.async {
            let f = window.frame
            guard abs(f.width - size.width) > 0.5 || abs(f.height - size.height) > 0.5 else { return }
            let y = keepTop ? f.maxY - size.height : f.minY
            window.setFrame(NSRect(x: f.midX - size.width / 2, y: y, width: size.width, height: size.height),
                            display: true)
            if window === self.companionWindow, self.dragStart == nil { self.keepOnScreen(window) }
        }
    }

    private var barDragStart: (mouse: NSPoint, origin: NSPoint)?

    private func dragBar(ended: Bool) {
        let mouse = NSEvent.mouseLocation
        if barDragStart == nil { barDragStart = (mouse, barWindow.frame.origin) }
        guard let start = barDragStart else { return }
        barWindow.setFrameOrigin(NSPoint(x: start.origin.x + mouse.x - start.mouse.x,
                                         y: start.origin.y + mouse.y - start.mouse.y))
        if ended { barDragStart = nil }
    }

    // MARK: Full-screen apps

    private var hiddenForFullScreen = false
    private var summonedInFullScreen = false
    private var companionVisibleBeforeFullScreen = false
    private var fullScreenTick = 0

    /// Hide the companion (and its bubble / prompt bar) while the frontmost app is full screen,
    /// restore it afterwards. Summoning the overlay with a shortcut still works in full screen.
    private func checkFullScreen() {
        let enabled = Prefs.d.object(forKey: "hideInFullScreen") as? Bool ?? true
        let fullScreen = enabled && store.mode == .companion && frontAppIsFullScreen()
        if fullScreen && !hiddenForFullScreen {
            hiddenForFullScreen = true
            summonedInFullScreen = false
            companionVisibleBeforeFullScreen = companionWindow.isVisible
            overlayLog.notice("full screen detected – hiding companion")
            [companionWindow, bubbleWindow, barWindow].forEach { $0?.orderOut(nil) }
        } else if fullScreen && !summonedInFullScreen {
            // Something re-showed them without the user asking: hide again (and log it).
            for w in [companionWindow, bubbleWindow, barWindow] where w?.isVisible == true {
                overlayLog.notice("window re-appeared in full screen – hiding again")
                w?.orderOut(nil)
            }
        } else if !fullScreen && hiddenForFullScreen {
            hiddenForFullScreen = false
            summonedInFullScreen = false
            overlayLog.notice("left full screen – restoring companion")
            if companionVisibleBeforeFullScreen && store.mode == .companion {
                companionWindow.orderFrontRegardless()
                scheduleRefit()
            }
        }
    }

    /// Is the frontmost (other) app in full screen?
    /// Asks Accessibility for the focused window's AXFullScreen flag (exact, works with the notch);
    /// falls back to comparing window size with the screen when Accessibility isn't granted.
    private func frontAppIsFullScreen() -> Bool {
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return false }

        if AXIsProcessTrusted() {
            let app = AXUIElementCreateApplication(front.processIdentifier)
            var win: CFTypeRef?
            if AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &win) == .success,
               let win, CFGetTypeID(win) == AXUIElementGetTypeID() {
                var value: CFTypeRef?
                if AXUIElementCopyAttributeValue(win as! AXUIElement, "AXFullScreen" as CFString, &value) == .success,
                   let isFull = value as? Bool {
                    return isFull
                }
            }
        }

        // Fallback: a window spanning the full width and reaching from the bottom edge to at most
        // the notch / menu-bar height below the top.
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return false }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        for w in list {
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid == front.processIdentifier,
                  (w[kCGWindowLayer as String] as? Int) == 0,
                  let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: dict) else { continue }
            for screen in NSScreen.screens {
                let f = CGRect(x: screen.frame.minX, y: primaryHeight - screen.frame.maxY,
                               width: screen.frame.width, height: screen.frame.height)
                let topInset = max(screen.safeAreaInsets.top, 0) + 2
                if abs(rect.minX - f.minX) < 2, abs(rect.width - f.width) < 2,
                   abs(rect.maxY - f.maxY) < 2, rect.height >= f.height - topInset {
                    return true
                }
            }
        }
        return false
    }

    // MARK: Companion hit testing

    private func updateCompanionHitTesting() {
        guard let w = companionWindow else { return }
        // Never flip mid-gesture: a drag or resize must keep receiving events.
        if NSEvent.pressedMouseButtons != 0 || dragStart != nil { return }
        let mouse = NSEvent.mouseLocation
        // Hover (shows the resize handle) = anywhere in the avatar's square, so the handle stays
        // while the mouse travels to it over transparent pixels. Clicks are only taken on visible
        // pixels or the handle – everything else passes through to the app underneath.
        let inSquare = w.isVisible && w.frame.insetBy(dx: 8, dy: 8).contains(mouse)
        if store.companionHovered != inSquare { store.companionHovered = inSquare }
        let hit = inSquare && avatarHit(at: mouse)
        if w.ignoresMouseEvents == hit { w.ignoresMouseEvents = !hit }
    }

    /// Is this screen point on a visible part of the avatar (or its resize handle)?
    private func avatarHit(at p: NSPoint) -> Bool {
        let avatar = companionWindow.frame.insetBy(dx: 8, dy: 8)
        guard avatar.contains(p) else { return false }
        // Resize handle (bottom-right corner), shown while hovering.
        if store.companionHovered, NSRect(x: avatar.maxX - 30, y: avatar.minY, width: 30, height: 30).contains(p) {
            return true
        }
        let character = CompanionCharacter.find(store.companionID)
        guard let url = character.url, let img = ImageCache.image(for: url), img.size.width > 0 else {
            // Built-in drawings fill the middle of their square.
            return avatar.insetBy(dx: avatar.width * 0.12, dy: 0).contains(p)
        }
        // Where the image is drawn: aspect-fit, sitting slightly above the bottom (shadow space).
        let box = NSRect(x: avatar.minX, y: avatar.minY + avatar.height * 0.025,
                         width: avatar.width, height: avatar.height * 0.975)
        let scale = min(box.width / img.size.width, box.height / img.size.height)
        let w = img.size.width * scale, h = img.size.height * scale
        let drawn = NSRect(x: box.midX - w / 2, y: box.minY, width: w, height: h)
        // Check a small neighbourhood so thin parts (Clippy's wire) are still easy to grab.
        let r: CGFloat = 5
        for (dx, dy) in [(0.0, 0.0), (r, 0), (-r, 0), (0, r), (0, -r)] {
            let q = NSPoint(x: p.x + dx, y: p.y + dy)
            let unit = CGPoint(x: (q.x - drawn.minX) / drawn.width, y: (drawn.maxY - q.y) / drawn.height)
            if ImageCache.alpha(of: url, atUnit: unit) > 0.15 { return true }
        }
        return false
    }

    // MARK: Companion position

    /// Where the avatar stands: the bottom-center of its window. Saving this (not the window
    /// origin) keeps the position stable when the window size changes.
    private func saveCompanionSpot() {
        let f = companionWindow.frame
        Prefs.d.set(NSStringFromPoint(NSPoint(x: f.midX, y: f.minY)), forKey: "companionSpot")
    }

    private func placeCompanionAtSavedSpot() {
        Prefs.d.removeObject(forKey: "companionOrigin") // old format drifted on every launch
        let side = CGFloat(store.companionSize) + 16
        let spot: NSPoint
        if let saved = Prefs.d.string(forKey: "companionSpot") {
            spot = NSPointFromString(saved)
        } else {
            let v = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
            spot = NSPoint(x: v.maxX - side / 2 - 40, y: v.minY + 40) // default: bottom-right
        }
        companionWindow.setFrame(NSRect(x: spot.x - side / 2, y: spot.y, width: side, height: side), display: false)
        keepOnScreen(companionWindow)
    }

    /// Nudge a window so it's fully inside the visible area of the screen it's (mostly) on.
    private func keepOnScreen(_ window: NSWindow) {
        let f = window.frame
        let center = NSPoint(x: f.midX, y: f.midY)
        let screen = NSScreen.screens.first { $0.frame.contains(center) }
            ?? NSScreen.screens.max { $0.frame.intersection(f).width * $0.frame.intersection(f).height
                                      < $1.frame.intersection(f).width * $1.frame.intersection(f).height }
            ?? NSScreen.main
        guard let screen else { return }
        // Allowed area: the real screen edges (the avatar may sit over the Dock), below the menu bar.
        // The window's transparent padding may hang over the edge so the avatar itself can touch it.
        let full = screen.frame, top = screen.visibleFrame.maxY
        let pad: CGFloat = window === companionWindow ? 8 : 0
        var o = f.origin
        o.x = min(max(o.x, full.minX - pad), full.maxX - f.width + pad)
        o.y = min(max(o.y, full.minY - pad), top - f.height + pad)
        if o != f.origin { window.setFrameOrigin(o) }
    }

    private func dragCompanion(ended: Bool) {
        let mouse = NSEvent.mouseLocation
        if dragStart == nil { dragStart = (mouse, companionWindow.frame.origin) }
        guard let start = dragStart else { return }
        companionWindow.setFrameOrigin(NSPoint(x: start.origin.x + mouse.x - start.mouse.x,
                                               y: start.origin.y + mouse.y - start.mouse.y))
        layoutBubble()
        if ended {
            dragStart = nil
            keepOnScreen(companionWindow)
            saveCompanionSpot()
        }
    }

    private func applyMode(_ mode: ChatStore.Mode) {
        switch mode {
        case .chat:
            companionWindow.orderOut(nil)
            barWindow.orderOut(nil)
            bubbleWindow.orderOut(nil)
            showOverlay("mode → chat")
        case .companion:
            panel.orderOut(nil)
            showOverlay("mode → companion")
            cheerSoon()
        }
    }

    private func showBar() {
        if !barWindow.isVisible,
           let screen = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }) ?? NSScreen.main {
            // Default opening position: centered, upper part of the screen (like Spotlight).
            let v = screen.visibleFrame
            let top = v.maxY - v.height * 0.25
            barWindow.setFrameOrigin(NSPoint(x: v.midX - barWindow.frame.width / 2, y: top - barWindow.frame.height))
        }
        barWindow.orderFrontRegardless()
        focusPrompt(in: barWindow)
    }

    /// Gives the prompt field keyboard focus so typing just continues – e.g. after a screenshot.
    /// Re-checked shortly after, because the interactive `screencapture` tool hands focus back to the
    /// previously active app *after* it exits, and AppKit's refocus selects the whole draft.
    private func focusPrompt(in window: NSWindow) {
        store.focusToken += 1
        // Don't rely on SwiftUI's @FocusState alone: it can still read "focused" after the window was
        // hidden, so setting it again is a no-op. Claim the field in AppKit, now and once more shortly after.
        let claim = {
            guard window.isVisible else { return }
            if !window.isKeyWindow { window.makeKey() }
            if !(window.firstResponder is NSTextView), let field = Self.editableField(in: window.contentView) {
                window.makeFirstResponder(field)
            }
            // Caret to the end instead of select-all, so the next keystroke doesn't replace the draft.
            if let editor = window.firstResponder as? NSTextView {
                editor.insertionPointColor = OverlayPanel.accent
                let length = (editor.string as NSString).length
                let sel = editor.selectedRange()
                if length > 0, sel.location == 0, sel.length == length {
                    editor.setSelectedRange(NSRange(location: length, length: 0))
                }
            }
        }
        claim()
        for delay in [0.05, 0.25] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: claim)
        }
    }

    private static func editableField(in view: NSView?) -> NSView? {
        guard let view else { return nil }
        if let tv = view as? NSTextView, tv.isEditable { return tv }
        if let tf = view as? NSTextField, tf.isEditable { return tf }
        for sub in view.subviews { if let found = editableField(in: sub) { return found } }
        return nil
    }

    private func toggleBar() {
        TooltipPanel.shared.hide()
        if barWindow.isVisible && barWindow.isKeyWindow { barWindow.orderOut(nil) } else { showBar() }
    }

    private func setTemporarilyHidden(_ hidden: Bool) {
        if hidden {
            hiddenForCapture = [panel, companionWindow, barWindow, bubbleWindow].compactMap { $0 }.filter(\.isVisible)
            hiddenForCapture.forEach { $0.orderOut(nil) }
        } else {
            hiddenForCapture.forEach { $0.orderFrontRegardless() }
            hiddenForCapture = []
        }
    }

    func showOverlay(_ reason: String = "unspecified") {
        overlayLog.notice("showOverlay: \(reason, privacy: .public)")
        if store.mode == .companion {
            if hiddenForFullScreen { summonedInFullScreen = true }
            companionWindow.orderFrontRegardless()
            showBar()
        } else {
            panel.orderFrontRegardless()
            focusPrompt(in: panel)
        }
    }

    func hideOverlay() {
        TooltipPanel.shared.hide()
        if store.mode == .companion { barWindow.orderOut(nil) } else { panel.orderOut(nil) }
    }

    func toggleOverlay(_ reason: String = "unspecified") {
        overlayLog.notice("toggleOverlay: \(reason, privacy: .public)")
        if store.mode == .companion {
            if !companionWindow.isVisible { showOverlay(reason) } else { toggleBar() }
        } else if panel.isVisible && panel.isKeyWindow {
            hideOverlay()
        } else {
            showOverlay(reason)
        }
    }

    // MARK: Hotkeys

    private func setupHotKeys() {
        doubleCommand = DoubleCommandTap { [weak self] in self?.toggleOverlay("double-tap ⌘") }
        applyHotKeys()
        let nc = NotificationCenter.default
        nc.addObserver(forName: .shortcutsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyHotKeys() }
        }
        nc.addObserver(forName: .shortcutRecording, object: nil, queue: .main) { [weak self] note in
            let recording = note.userInfo?["recording"] as? Bool ?? false
            MainActor.assumeIsolated {
                // Pause global shortcuts so the recorder can capture any combination.
                if recording { HotKeyCenter.shared.unregisterAll() } else { self?.applyHotKeys() }
            }
        }
    }

    /// (Re)register the global shortcuts from Settings.
    private func applyHotKeys() {
        let hk = HotKeyCenter.shared
        hk.unregisterAll()
        for action in ShortcutAction.allCases {
            guard let sc = Shortcuts.active(action) else { continue }
            hk.register(keyCode: sc.keyCode, modifiers: sc.modifiers) { [weak self] in
                guard let self else { return }
                switch action {
                case .toggle: self.toggleOverlay("hotkey \(sc.display)")
                case .quote: self.store.quoteSelection()
                case .screenshot: self.store.addFullScreenshot()
                case .region: self.store.addRegionScreenshot()
                }
            }
        }
    }

    // MARK: Frontmost app tracking

    private func trackFrontmostApp() {
        let own = Bundle.main.bundleIdentifier
        let pid = ProcessInfo.processInfo.processIdentifier
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != pid {
            store.lastExternalApp = front
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier != pid, app.bundleIdentifier != own else { return }
            MainActor.assumeIsolated { self?.store.lastExternalApp = app }
        }
    }

    // MARK: Main menu (gives text fields the standard Edit shortcuts, incl. in Settings)

    private func setupMainMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(item("Settings…", #selector(menuSettings), key: ","))
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Claude Overlay", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        let plain = edit.addItem(withTitle: "Paste and Match Style",
                                 action: #selector(NSTextView.pasteAsPlainText(_:)), keyEquivalent: "v")
        plain.keyEquivalentModifierMask = [.command, .option, .shift]
        edit.addItem(withTitle: "Delete", action: #selector(NSText.delete(_:)), keyEquivalent: "")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = windowMenu
        main.addItem(windowItem)

        NSApp.mainMenu = main
    }

    // MARK: Menu bar

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "sparkle", accessibilityDescription: "Claude Overlay")
        let menu = NSMenu()
        menu.addItem(item("Show / Hide  (⌥Space)", #selector(menuToggle)))
        menu.addItem(item("New Chat", #selector(menuNewChat)))
        menu.addItem(.separator())
        menu.addItem(item("Settings…", #selector(menuSettings), key: ","))
        menu.addItem(.separator())
        menu.addItem(item("Quit Claude Overlay", #selector(menuQuit), key: "q"))
        statusItem.menu = menu
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.target = self
        return i
    }

    @objc private func menuToggle() { toggleOverlay("menu bar") }
    @objc private func menuNewChat() { store.newChat(); showOverlay("menu bar new chat") }
    @objc private func menuSettings() { openSettings() }
    @objc private func menuQuit() { NSApp.terminate(nil) }

    func openSettings() {
        if settingsWindow == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 620),
                             styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.title = "Claude Overlay Settings"
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: SettingsView().environmentObject(store))
            w.center()
            settingsWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.level = .statusBar + 1
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
}
