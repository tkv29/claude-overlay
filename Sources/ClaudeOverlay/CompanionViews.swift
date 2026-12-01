import AppKit
import SwiftUI

// MARK: - Size reporting (windows are resized to fit their SwiftUI content)

private struct SizeKey: PreferenceKey {
    static var defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) { value = nextValue() }
}

extension View {
    func reportSize(_ onChange: @escaping (CGSize) -> Void) -> some View {
        background(GeometryReader { g in Color.clear.preference(key: SizeKey.self, value: g.size) })
            .onPreferenceChange(SizeKey.self, perform: onChange)
    }
}

/// Window-level actions the companion views need (implemented by AppDelegate).
struct CompanionActions {
    var resized: (CGSize) -> Void
    var drag: (_ ended: Bool) -> Void
    var avatarTapped: () -> Void
    var hideCompanion: () -> Void
}

// MARK: - Avatar + speech bubble

struct CompanionView: View {
    @EnvironmentObject var store: ChatStore
    let actions: CompanionActions
    @State private var resizeStart: (size: Double, mouse: NSPoint)?
    @State private var pinchStart: Double?

    var body: some View {
        let character = CompanionCharacter.find(store.companionID)
        VStack(spacing: 0) {
            ZStack(alignment: .bottomTrailing) {
                AvatarView(character: character, talking: store.isBusy,
                           poke: store.companionPoke, celebrate: store.companionCelebrate)
                    .id(character.id) // rebuild the avatar when the character changes
                    .frame(width: store.companionSize, height: store.companionSize)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 3)
                        .onChanged { _ in actions.drag(false) }
                        .onEnded { _ in actions.drag(true) })
                    .onTapGesture {
                        store.companionPoke = Date()
                        actions.avatarTapped()
                    }
                    .simultaneousGesture(MagnifyGesture()
                        .onChanged { value in
                            if pinchStart == nil { pinchStart = store.companionSize }
                            store.companionSize = min(360, max(70, (pinchStart ?? 150) * value.magnification))
                        }
                        .onEnded { _ in pinchStart = nil })
                    .help("Click to talk · drag to move · scroll or pinch to resize · right-click for options")
                if store.companionHovered || resizeStart != nil { resizeHandle }
            }
            .contextMenu { menu(character) }
        }
        .padding(8)
        .fixedSize()
        .reportSize(actions.resized)
    }

    private var resizeHandle: some View {
        Image(systemName: "arrow.up.left.and.arrow.down.right")
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 22, height: 22)
            .background(Color.black.opacity(0.55), in: Circle())
            .gesture(DragGesture(minimumDistance: 1)
                .onChanged { _ in
                    let m = NSEvent.mouseLocation
                    if resizeStart == nil { resizeStart = (store.companionSize, m) }
                    guard let s = resizeStart else { return }
                    // Dragging right or down makes the companion bigger.
                    let delta = (m.x - s.mouse.x) - (m.y - s.mouse.y)
                    store.companionSize = min(360, max(70, s.size + delta))
                }
                .onEnded { _ in resizeStart = nil })
            .help("Drag to resize")
    }

    @ViewBuilder
    private func menu(_ current: CompanionCharacter) -> some View {
        Button("Talk to \(current.shortName)…") { actions.avatarTapped() }
        Button("Chat history") { store.bubbleVisible = true; store.bubbleExpanded = true }
        Button(store.bubbleVisible ? "Hide speech bubble" : "Show speech bubble") { store.bubbleVisible.toggle() }
        Divider()
        Menu("Character") {
            ForEach(CompanionCharacter.all()) { c in
                Button { store.companionID = c.id } label: {
                    if c.id == current.id { Label(c.name, systemImage: "checkmark") } else { Text(c.name) }
                }
            }
            Divider()
            Button("Add your own (PNG / GIF)…") { NSWorkspace.shared.open(CompanionCharacter.folder) }
        }
        Menu("Size") {
            Button("Small") { store.companionSize = 100 }
            Button("Medium") { store.companionSize = 150 }
            Button("Large") { store.companionSize = 220 }
            Button("Huge") { store.companionSize = 320 }
        }
        Menu("Opacity") {
            ForEach([0.4, 0.7, 0.85, 1.0], id: \.self) { v in
                Button("\(Int(v * 100))%") { store.opacity = v }
            }
        }
        Toggle("Always on top", isOn: $store.pinned)
        Divider()
        Button("New chat") { store.newChat() }
        Button("Switch to chat window") { store.mode = .chat }
        Button("Settings…") { store.openSettings?() }
        Button("Hide \(current.shortName)") { actions.hideCompanion() }
    }
}

/// Contents of the separate speech-bubble window (placed around the avatar by AppDelegate).
struct BubbleWindowView: View {
    @EnvironmentObject var store: ChatStore
    var body: some View {
        Group {
            if store.shouldShowBubble {
                SpeechBubble(character: CompanionCharacter.find(store.companionID))
                    .padding(10) // room for the shadow
            }
        }
        .fixedSize()
    }
}

private struct SpeechBubble: View {
    @EnvironmentObject var store: ChatStore
    let character: CompanionCharacter

    private var expanded: Bool { store.bubbleExpanded }
    private var width: CGFloat { expanded ? 380 : 300 }

    var body: some View {
        VStack(spacing: 0) {
            if store.bubbleTailOnTop { tail(pointingUp: true) }
            VStack(spacing: 0) {
                header
                ViewThatFits(in: .vertical) {
                    content
                    ScrollViewReader { proxy in
                        ScrollView {
                            content
                            Color.clear.frame(height: 1).id("end")
                        }
                        .onChange(of: store.scrollToken) { proxy.scrollTo("end", anchor: .bottom) }
                        .onChange(of: store.bubbleExpanded) {
                            DispatchQueue.main.async { proxy.scrollTo("end", anchor: .bottom) }
                        }
                        .onAppear { proxy.scrollTo("end", anchor: .bottom) }
                    }
                }
                .frame(maxHeight: min(expanded ? 480 : 300, store.bubbleMaxHeight))
                .contentShape(Rectangle())
                // Clicking the message area dismisses the bubble.
                .simultaneousGesture(TapGesture().onEnded { dismiss() })
            }
            .background(bubbleFill, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.black.opacity(0.35), lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 14))
            if !store.bubbleTailOnTop { tail(pointingUp: false) }
        }
        .frame(width: width)
        .environment(\.colorScheme, .light)
        .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
        .animation(.easeOut(duration: 0.15), value: expanded)
    }

    private var bubbleFill: Color { Color(red: 1, green: 1, blue: 0.9) }

    /// The tail slides along the edge so it always points at the avatar.
    private func tail(pointingUp: Bool) -> some View {
        let x = min(max(store.bubbleTailX - 10, 22), width - 22) // bubble-local, minus window padding
        return BubbleTail(up: pointingUp)
            .fill(bubbleFill)
            .overlay(BubbleTail(up: pointingUp).stroke(Color.black.opacity(0.35), lineWidth: 1))
            .frame(width: 22, height: 12)
            .offset(x: x - width / 2, y: pointingUp ? 1 : -1)
            .frame(width: width)
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: expanded ? "chevron.down" : "clock.arrow.circlepath")
                .font(.system(size: 10, weight: .semibold))
            Text(expanded ? "Chat history · click to collapse" : "Chat history")
                .font(.system(size: 10.5, weight: .medium))
            Spacer()
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                    .frame(width: 18, height: 18).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(Color.black.opacity(0.45))
        .padding(.horizontal, 12).padding(.top, 7).padding(.bottom, 3)
        .contentShape(Rectangle())
        // Clicking the top strip opens / closes the whole conversation.
        .onTapGesture { store.bubbleExpanded.toggle() }
        .help(expanded ? "Show only the latest reply" : "Show the whole conversation")
    }

    private func dismiss() {
        store.greeting = nil
        store.bubbleExpanded = false
        store.bubbleVisible = false
    }

    @ViewBuilder
    private var content: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let greeting = store.greeting, !expanded {
                Text(greeting)
                    .font(.system(size: 14, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(expanded ? store.messages : (store.greeting != nil ? [] : store.latestTurn)) { msg in
                switch msg.role {
                case .assistant:
                    ForEach(Array(msg.segments.enumerated()), id: \.offset) { _, seg in
                        switch seg {
                        case let .text(t) where !t.isEmpty: MarkdownText(text: t)
                        case let .tool(tool): ToolRow(tool: tool)
                        default: EmptyView()
                        }
                    }
                case .error: Text(msg.text).foregroundStyle(.red).font(.caption)
                case .notice: Text(msg.text).foregroundStyle(.secondary).font(.caption)
                case .user:
                    if expanded { UserLine(message: msg) }
                }
            }
            if store.isBusy {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(store.status ?? "Working…").font(.caption).foregroundStyle(.secondary)
                }
            }
            if let flash = store.flash {
                Text(flash).font(.caption).foregroundStyle(.orange)
            }
            if expanded && store.messages.isEmpty {
                Text("No messages yet.").foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(.black)
        .padding(.horizontal, 14).padding(.top, 4).padding(.bottom, 11)
        .frame(width: width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The user's own message inside the history view.
private struct UserLine: View {
    let message: ChatMessage
    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            if !message.attachments.isEmpty {
                HStack { ForEach(message.attachments) { AttachmentChip(attachment: $0) } }
            }
            if !message.text.isEmpty {
                Text(message.text)
                    .padding(.horizontal, 9).padding(.vertical, 6)
                    .background(Color.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.top, 4)
    }
}

private struct BubbleTail: Shape {
    var up = false
    func path(in r: CGRect) -> Path {
        var p = Path()
        if up {
            p.move(to: CGPoint(x: r.minX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.midX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        } else {
            p.move(to: CGPoint(x: r.minX, y: r.minY))
            p.addLine(to: CGPoint(x: r.midX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        }
        return p
    }
}

// MARK: - Prompt bar

struct PromptBar: View {
    @EnvironmentObject var store: ChatStore
    let onSize: (CGSize) -> Void
    let onHide: () -> Void
    let onDrag: (_ ended: Bool) -> Void
    @FocusState private var focused: Bool
    @State private var showHistory = false

    private let accent = Color(red: 0.85, green: 0.47, blue: 0.34)

    var body: some View {
        VStack(spacing: 0) {
            if !store.attachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(store.attachments) { att in AttachmentChip(attachment: att) { store.remove(att) } }
                    }
                    .padding(.horizontal, 22).padding(.top, 14).padding(.bottom, 2)
                }
            }
            HStack(spacing: 14) {
                Image(systemName: "asterisk")
                    .font(.system(size: 26, weight: .bold))
                    .foregroundStyle(accent)
                    .contentShape(Rectangle())
                    .gesture(dragGesture)
                    .help("Drag to move")
                TextField("What can I help you with today?", text: $store.draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 19))
                    .lineLimit(1...5)
                    .focused($focused)
                    .onSubmit { store.send() }
                    .onExitCommand { onHide() }
                HStack(spacing: 2) {
                    BarButton(icon: "text.quote", help: "Quote highlighted text" + Shortcuts.hint(.quote)) { store.quoteSelection() }
                    BarButton(icon: "camera.viewfinder", help: "Full-screen screenshot" + Shortcuts.hint(.screenshot)) { store.addFullScreenshot() }
                    BarButton(icon: "rectangle.dashed", help: "Region / window screenshot" + Shortcuts.hint(.region)) { store.addRegionScreenshot() }
                    if !store.messages.isEmpty {
                        BarButton(icon: "square.and.pencil", help: "New chat") { store.newChat() }
                    }
                    BarButton(icon: "clock.arrow.circlepath", help: "Past chats") { showHistory.toggle() }
                        .popover(isPresented: $showHistory, arrowEdge: .bottom) {
                            PastChatsView { showHistory = false }.environmentObject(store)
                        }
                    BarButton(icon: "macwindow", help: "Switch to the chat window") { store.mode = .chat }
                    BarButton(icon: "gearshape", help: "Settings") { store.openSettings?() }
                }
                // No send button (Return sends) – only a stop button while Claude is working.
                if store.isBusy {
                    Button { store.stop() } label: {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 46, height: 46)
                            .background(accent, in: RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                    .help("Stop")
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 16)
        }
        .frame(width: 780)
        .background {
            // The bar's background (margins around the controls) is a drag handle.
            RoundedRectangle(cornerRadius: 22)
                .fill(Color(nsColor: .controlBackgroundColor))
                .gesture(dragGesture)
        }
        .overlay(RoundedRectangle(cornerRadius: 22).stroke(Color.primary.opacity(0.08)))
        .shadow(color: .black.opacity(0.18), radius: 14, y: 4)
        .padding(18) // room for the shadow
        .fixedSize()
        .reportSize(onSize)
        .onChange(of: store.focusToken) { focused = true }
        .onAppear { focused = true }
        .onDrop(of: [.image, .fileURL], isTargeted: nil) { providers in
            for p in providers where p.canLoadObject(ofClass: NSImage.self) {
                _ = p.loadObject(ofClass: NSImage.self) { obj, _ in
                    guard let img = obj as? NSImage else { return }
                    DispatchQueue.main.async { store.addImage(img, label: "Image") }
                }
            }
            return true
        }
    }
}

extension PromptBar {
    fileprivate var dragGesture: some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { _ in onDrag(false) }
            .onEnded { _ in onDrag(true) }
    }
}

private struct BarButton: View {
    let icon: String
    let help: String
    let action: () -> Void
    var body: some View {
        Button {
            TooltipPanel.shared.hide()
            action()
        } label: {
            Image(systemName: icon).font(.system(size: 15)).foregroundStyle(.secondary)
                .frame(width: 30, height: 30).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .tooltip(help)
    }
}
