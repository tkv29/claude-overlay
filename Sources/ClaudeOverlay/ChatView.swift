import SwiftUI
import UniformTypeIdentifiers

struct ChatView: View {
    @EnvironmentObject var store: ChatStore
    @FocusState private var composerFocused: Bool
    @State private var showOpacity = false
    @State private var showHistory = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.5)
            messageList
            if let flash = store.flash {
                Text(flash)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.12))
            }
            if !store.attachments.isEmpty { attachmentStrip }
            composer
        }
        .background(.regularMaterial)
        .ignoresSafeArea()
        .onChange(of: store.focusToken) { composerFocused = true }
        .onAppear { composerFocused = true }
        .onDrop(of: [.image, .fileURL], isTargeted: nil, perform: handleDrop)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "sparkle")
                .foregroundStyle(Color(red: 0.85, green: 0.47, blue: 0.34))
            Text("Claude").font(.headline)
            if let app = store.contextLabel {
                Text("· \(app)")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .help("What \"this\" refers to: the app you were last using")
            }
            Spacer()
            HeaderButton(icon: store.pinned ? "pin.fill" : "pin",
                         help: store.pinned ? "Pinned on top of all windows – click to unpin" : "Pin on top of all windows",
                         active: store.pinned) { store.pinned.toggle() }
            HeaderButton(icon: "circle.lefthalf.filled", help: "Opacity") { showOpacity.toggle() }
                .popover(isPresented: $showOpacity, arrowEdge: .bottom) { opacityPopover }
            HeaderButton(icon: "pawprint.fill", help: "Companion mode – chat with an avatar instead") {
                store.mode = .companion
            }
            HeaderButton(icon: "clock.arrow.circlepath", help: "Past chats") { showHistory.toggle() }
                .popover(isPresented: $showHistory, arrowEdge: .bottom) {
                    PastChatsView { showHistory = false }.environmentObject(store)
                }
            HeaderButton(icon: "square.and.pencil", help: "New chat (⌘N)") { store.newChat() }
                .keyboardShortcut("n", modifiers: .command)
            HeaderButton(icon: "gearshape", help: "Settings") { store.openSettings?() }
            HeaderButton(icon: "xmark", help: "Hide (Esc)") { store.hideOverlay?() }
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
    }

    private var opacityPopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Opacity").font(.subheadline.weight(.medium))
                Spacer()
                Text("\(Int(store.opacity * 100))%").monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: $store.opacity, in: 0.25...1.0)
            HStack {
                ForEach([0.4, 0.7, 0.85, 1.0], id: \.self) { v in
                    Button("\(Int(v * 100))%") { store.opacity = v }
                        .buttonStyle(.bordered).controlSize(.small)
                }
            }
        }
        .padding(14)
        .frame(width: 240)
    }

    // MARK: Messages

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                // Non-lazy: rows must exist (and be measured) before we scroll to the newest one.
                VStack(alignment: .leading, spacing: 12) {
                    if store.messages.isEmpty { EmptyState() }
                    ForEach(store.messages) { msg in
                        MessageView(message: msg).id(msg.id)
                    }
                    if store.isBusy {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text(store.status ?? "Working…").font(.caption).foregroundStyle(.secondary)
                        }
                        .id("status")
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(12)
            }
            .defaultScrollAnchor(.bottom)
            .modifier(StickToBottom())
            .onChange(of: store.scrollToken) { scrollToBottom(proxy) }
            .onChange(of: store.messages.count) { scrollToBottom(proxy) }
            .onChange(of: store.isBusy) { scrollToBottom(proxy) }
        }
    }

    /// Scroll after SwiftUI has laid out the new content, not before.
    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        DispatchQueue.main.async {
            proxy.scrollTo("bottom", anchor: .bottom)
        }
    }

    // MARK: Attachments

    private var attachmentStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(store.attachments) { att in
                    AttachmentChip(attachment: att) { store.remove(att) }
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
        }
        .background(Color.primary.opacity(0.03))
    }

    // MARK: Composer

    private var composer: some View {
        VStack(spacing: 6) {
            Divider().opacity(0.5)
            TextField("Ask Claude, or tell it what to change…", text: $store.draft, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...8)
                .focused($composerFocused)
                .tint(Color(nsColor: OverlayPanel.accent))
                .onSubmit { store.send() }
                .onExitCommand { store.hideOverlay?() }
                .padding(.horizontal, 12).padding(.top, 6)
            HStack(spacing: 4) {
                ComposerButton(icon: "text.quote", help: "Quote highlighted text – or, if nothing is highlighted, pick it with the pen" + Shortcuts.hint(.quote)) {
                    store.quoteSelection()
                }
                ComposerButton(icon: "camera.viewfinder", help: "Attach full-screen screenshot" + Shortcuts.hint(.screenshot)) {
                    store.addFullScreenshot()
                }
                ComposerButton(icon: "rectangle.dashed", help: "Attach screenshot of a region / window" + Shortcuts.hint(.region)) {
                    store.addRegionScreenshot()
                }
                Spacer()
                if store.isBusy {
                    Button { store.stop() } label: {
                        Image(systemName: "stop.circle.fill").font(.system(size: 22))
                    }
                    .buttonStyle(.plain).help("Stop")
                } else {
                    Button { store.send() } label: {
                        Image(systemName: "arrow.up.circle.fill").font(.system(size: 22))
                            .foregroundStyle(store.canSend ? Color.accentColor : Color.secondary.opacity(0.5))
                    }
                    .buttonStyle(.plain).disabled(!store.canSend).help("Send (Return)")
                }
            }
            .padding(.horizontal, 8).padding(.bottom, 8)
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        for p in providers {
            if p.canLoadObject(ofClass: NSImage.self) {
                _ = p.loadObject(ofClass: NSImage.self) { obj, _ in
                    guard let img = obj as? NSImage else { return }
                    DispatchQueue.main.async { store.addImage(img, label: "Image") }
                }
            } else if p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    guard let url, let img = NSImage(contentsOf: url) else { return }
                    DispatchQueue.main.async { store.addImage(img, label: url.lastPathComponent) }
                }
            }
        }
        return true
    }
}

// MARK: - Pieces

private struct HeaderButton: View {
    let icon: String
    let help: String
    var active = false
    let action: () -> Void

    var body: some View {
        Button {
            TooltipPanel.shared.hide()
            action()
        } label: {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 26, height: 26)
                .foregroundStyle(active ? Color.accentColor : Color.secondary)
                .background(active ? Color.accentColor.opacity(0.15) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .tooltip(help)
    }
}

private struct ComposerButton: View {
    let icon: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button {
            TooltipPanel.shared.hide()
            action()
        } label: {
            Image(systemName: icon)
                .font(.system(size: 14))
                .frame(width: 28, height: 26)
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .tooltip(help)
    }
}

private struct EmptyState: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("What can I help with?").font(.title3.weight(.semibold))
            Text("I can see what you share and act in your apps through their MCP connections.")
                .font(.callout).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(ShortcutAction.allCases) { action in
                    if let sc = Shortcuts.active(action) {
                        Shortcut(keys: sc.display, text: action.title)
                    }
                }
                if Shortcuts.doubleCommandEnabled { Shortcut(keys: "⌘ ⌘", text: "Double-tap ⌘: show / hide") }
            }
            .padding(.top, 4)
            Text("Try: “Move this issue to In Progress and assign it to me”")
                .font(.callout).italic().foregroundStyle(.secondary).padding(.top, 6)
        }
        .padding(.vertical, 20)
    }

    private struct Shortcut: View {
        let keys: String
        let text: String
        var body: some View {
            HStack {
                Text(keys).font(.caption.monospaced())
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                    .frame(width: 72, alignment: .leading)
                Text(text).font(.callout)
            }
        }
    }
}

struct AttachmentChip: View {
    let attachment: Attachment
    var onRemove: (() -> Void)?

    var body: some View {
        ZStack(alignment: .topTrailing) {
            switch attachment.kind {
            case let .image(preview, _, label):
                Image(nsImage: preview)
                    .resizable().aspectRatio(contentMode: .fill)
                    .frame(width: 72, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.15)))
                    .help(label)
            case let .quote(text, source):
                VStack(alignment: .leading, spacing: 2) {
                    Label(source ?? "Quote", systemImage: "text.quote")
                        .font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    Text(text).font(.caption).lineLimit(2)
                }
                .padding(6)
                .frame(width: 180, height: 48, alignment: .topLeading)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
            }
            if let onRemove {
                Button(action: onRemove) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.white, .black.opacity(0.6))
                }
                .buttonStyle(.plain)
                .offset(x: 5, y: -5)
            }
        }
    }
}

struct MessageView: View {
    let message: ChatMessage

    var body: some View {
        switch message.role {
        case .user:
            VStack(alignment: .trailing, spacing: 6) {
                if !message.attachments.isEmpty {
                    HStack { ForEach(message.attachments) { AttachmentChip(attachment: $0) } }
                }
                if !message.text.isEmpty {
                    Text(message.text)
                        .textSelection(.enabled)
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .background(Color.accentColor.opacity(0.18), in: RoundedRectangle(cornerRadius: 10))
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        case .assistant:
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(message.segments.enumerated()), id: \.offset) { _, seg in
                    switch seg {
                    case let .text(t) where !t.isEmpty:
                        MarkdownText(text: t)
                    case let .tool(tool):
                        ToolRow(tool: tool)
                    default:
                        EmptyView()
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .notice:
            Text(message.text).font(.caption).foregroundStyle(.secondary)
        case .error:
            Text(message.text)
                .font(.caption).foregroundStyle(.red)
                .textSelection(.enabled)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        }
    }
}

struct ToolRow: View {
    let tool: ToolActivity

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            switch tool.state {
            case .running: ProgressView().controlSize(.mini)
            case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(tool.prettyName).font(.caption.weight(.medium))
                if let d = tool.detail {
                    Text(d).font(.caption2.monospaced()).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
    }
}

/// Lightweight markdown: inline formatting per paragraph, monospaced code fences.
struct MarkdownText: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                if block.isCode {
                    Text(block.text)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                } else {
                    Text(Self.inline(block.text)).textSelection(.enabled)
                }
            }
        }
    }

    private struct Block { var text: String; var isCode: Bool }

    private var blocks: [Block] {
        var out: [Block] = []
        var inCode = false
        var buf: [String] = []
        func flush() {
            let t = buf.joined(separator: "\n")
            if !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                out.append(Block(text: inCode ? t : t.trimmingCharacters(in: .newlines), isCode: inCode))
            }
            buf = []
        }
        for line in text.components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                flush(); inCode.toggle()
            } else {
                buf.append(line)
            }
        }
        flush()
        return out
    }

    private static func inline(_ s: String) -> AttributedString {
        // Render "# Heading" lines as bold, "- item" as bullets; the rest via inline markdown.
        let lines = s.components(separatedBy: "\n").map { line -> String in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let r = trimmed.range(of: "^#{1,6} ", options: .regularExpression) {
                return "**\(trimmed[r.upperBound...])**"
            }
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                let indent = String(line.prefix { $0 == " " })
                return indent + "• " + trimmed.dropFirst(2)
            }
            return line
        }
        let joined = lines.joined(separator: "\n")
        let opts = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: joined, options: opts)) ?? AttributedString(joined)
    }
}

/// Keep the view pinned to the bottom while content grows (streaming replies), on macOS 15+.
private struct StickToBottom: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.defaultScrollAnchor(.bottom, for: .sizeChanges)
        } else {
            content
        }
    }
}
