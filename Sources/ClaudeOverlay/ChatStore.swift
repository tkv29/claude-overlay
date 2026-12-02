import AppKit
import SwiftUI

struct Attachment: Identifiable {
    enum Kind {
        case image(preview: NSImage, data: Data, label: String)
        case quote(text: String, source: String?)
    }
    let id = UUID()
    let kind: Kind
}

struct ToolActivity {
    enum State { case running, done, failed }
    let id: String
    let name: String
    var rawInput = ""
    var detail: String?
    var state: State = .running

    var prettyName: String {
        if name.hasPrefix("mcp__") {
            let parts = name.dropFirst(5).components(separatedBy: "__")
            let server = (parts.first ?? "")
                .replacingOccurrences(of: "claude_ai_", with: "")
                .replacingOccurrences(of: "_", with: " ")
            let tool = parts.dropFirst().joined(separator: " ").replacingOccurrences(of: "_", with: " ")
            return "\(server) · \(tool)"
        }
        return name
    }
}

enum Segment {
    case text(String)
    case tool(ToolActivity)
}

struct ChatMessage: Identifiable {
    enum Role { case user, assistant, notice, error }
    let id = UUID()
    var role: Role
    var text = ""
    var attachments: [Attachment] = []
    var segments: [Segment] = []
}

struct MCPServerInfo: Identifiable {
    var id: String { name }
    let name: String
    let status: String
}

@MainActor
final class ChatStore: ObservableObject {
    @Published var messages: [ChatMessage] = []
    @Published var draft = ""
    @Published var attachments: [Attachment] = []
    @Published var isBusy = false
    @Published var status: String?
    @Published var mcpServers: [MCPServerInfo] = []
    @Published var focusToken = 0
    @Published var scrollToken = 0
    @Published var flash: String?

    @Published var pinned: Bool = Prefs.d.bool(forKey: Prefs.Key.pinned) {
        didSet { Prefs.d.set(pinned, forKey: Prefs.Key.pinned) }
    }
    @Published var opacity: Double = Prefs.d.double(forKey: Prefs.Key.opacity) {
        didSet { Prefs.d.set(opacity, forKey: Prefs.Key.opacity) }
    }

    enum Mode: String { case chat, companion }
    @Published var mode: Mode = Mode(rawValue: Prefs.d.string(forKey: "mode") ?? "") ?? .chat {
        didSet { Prefs.d.set(mode.rawValue, forKey: "mode") }
    }
    @Published var companionID: String = Prefs.d.string(forKey: "companion") ?? "dog" {
        didSet { Prefs.d.set(companionID, forKey: "companion") }
    }
    @Published var companionSize: Double = (Prefs.d.object(forKey: "companionSize") as? Double) ?? 150 {
        didSet { Prefs.d.set(companionSize, forKey: "companionSize") }
    }
    @Published var bubbleVisible = true
    /// Speech bubble shows the whole conversation instead of just the latest reply.
    @Published var bubbleExpanded = false
    /// Placement computed from the avatar's position on screen.
    @Published var bubbleTailOnTop = false
    @Published var bubbleTailX: CGFloat = 160
    @Published var bubbleMaxHeight: CGFloat = 480

    /// Set by AppDelegate: is the mouse over the speech bubble right now?
    var isMouseOverBubble: (() -> Bool)?
    private var autoHideTask: Task<Void, Never>?

    /// Hide the speech bubble a few seconds after a reply (Settings → "Hide speech bubble after").
    /// Waits while the history is open or the mouse is over the bubble.
    func scheduleBubbleAutoHide(minimum: Double = 0) {
        autoHideTask?.cancel()
        let setting = Prefs.d.object(forKey: "bubbleAutoHide") as? Double ?? 10
        guard setting > 0 else { return }
        let seconds = max(setting, minimum)
        autoHideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            while let self, !Task.isCancelled {
                if self.isBusy { return }
                if self.bubbleExpanded || (self.isMouseOverBubble?() ?? false) {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    continue
                }
                self.bubbleVisible = false
                self.greeting = nil
                return
            }
        }
    }

    /// Close the speech bubble now (e.g. the avatar was clicked).
    func hideBubble() {
        autoHideTask?.cancel()
        greeting = nil
        bubbleExpanded = false
        bubbleVisible = false
    }

    /// A cheering line from the companion (on start and every couple of hours through the day).
    @Published var greeting: String?

    /// Say something encouraging in the speech bubble, with a happy hop.
    func cheer(_ text: String? = nil) {
        guard !isBusy else { return }
        guard let line = text ?? (Greetings.enabled ? Greetings.next() : nil) else { return }
        greeting = line
        bubbleExpanded = false
        bubbleVisible = true
        companionCelebrate = Date()
        scheduleBubbleAutoHide(minimum: 10) // give it time to be read
    }

    var shouldShowBubble: Bool {
        bubbleVisible && (greeting != nil || bubbleExpanded || !latestTurn.isEmpty || isBusy || flash != nil)
    }
    /// Mouse is over the companion (tracked by polling – hover events don't reach an inactive app).
    @Published var companionHovered = false
    @Published var companionPoke: Date?
    @Published var companionCelebrate: Date?

    func resizeCompanion(by delta: Double) {
        companionSize = min(360, max(70, companionSize + delta))
    }

    /// Messages since the last user message (what the companion's speech bubble shows).
    var latestTurn: [ChatMessage] {
        guard let lastUser = messages.lastIndex(where: { $0.role == .user }) else {
            return messages.filter { $0.role != .user }
        }
        return Array(messages[(lastUser + 1)...])
    }

    /// Window hooks, wired up by AppDelegate.
    var showOverlay: (() -> Void)?
    var hideOverlay: (() -> Void)?
    var openSettings: (() -> Void)?
    var setOverlayHiddenTemporarily: ((Bool) -> Void)?

    /// The last app the user was in that isn't us – that's what "this" refers to.
    var lastExternalApp: NSRunningApplication?

    private let claude = ClaudeProcess()
    private var sessionId: String?
    /// Folder a reopened past chat ran in (nil = the configured working directory).
    private var sessionCwd: String?
    var currentSessionId: String? { sessionId }
    private var currentAssistant: Int?
    private var blockMap: [Int: Int] = [:] // content-block index -> segment index

    init() {
        claude.onEvent = { [weak self] ev in self?.handle(ev) }
        claude.onExit = { [weak self] code, stderr in self?.processExited(code: code, stderr: stderr) }
    }

    /// Settings that change the CLI invocation take effect on the next message (the session is resumed).
    private var launchSignature = ""
    private var currentSignature: String {
        [Prefs.model, Prefs.permissionMode, Prefs.mcpConfig, sessionCwd ?? Prefs.workingDir, Prefs.claudePath]
            .joined(separator: "|")
    }

    // MARK: - Sending

    var canSend: Bool {
        !isBusy && (draft.nonEmpty != nil || !attachments.isEmpty)
    }

    func send() {
        guard canSend else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let atts = attachments

        var blocks: [[String: Any]] = []
        var parts: [String] = []
        for att in atts {
            switch att.kind {
            case let .image(_, data, _):
                blocks.append(["type": "image",
                               "source": ["type": "base64", "media_type": "image/jpeg",
                                          "data": data.base64EncodedString()]])
            case let .quote(q, source):
                let src = source.map { " source=\"\($0)\"" } ?? ""
                parts.append("<quoted_selection\(src)>\n\(q)\n</quoted_selection>")
            }
        }
        // The user's words go first – Claude Code titles the session from the start of the first message.
        parts.insert(text.isEmpty ? "(See the attached screenshot.)" : text, at: 0)
        if Prefs.includeContext, let ctx = currentContext() {
            parts.append("<screen_context>\(ctx)</screen_context>")
        }
        blocks.append(["type": "text", "text": parts.joined(separator: "\n\n")])

        messages.append(ChatMessage(role: .user, text: text, attachments: atts))
        draft = ""
        attachments = []

        do {
            try ensureProcess()
            try claude.send(content: blocks)
        } catch {
            messages.append(ChatMessage(role: .error, text: error.localizedDescription))
            return
        }
        isBusy = true
        autoHideTask?.cancel()
        greeting = nil
        bubbleVisible = true
        status = "Thinking…"
        messages.append(ChatMessage(role: .assistant))
        currentAssistant = messages.count - 1
        blockMap = [:]
        scrollToken += 1
    }

    private func ensureProcess() throws {
        if !claude.isRunning || launchSignature != currentSignature {
            try claude.start(resume: sessionId, systemPrompt: Self.systemPrompt, cwd: sessionCwd)
            launchSignature = currentSignature
        }
    }

    /// Start Claude Code ahead of time: MCP servers (Linear, GitHub, Notion, claude.ai connectors…)
    /// take several seconds to connect, and a message sent before then wouldn't see their tools.
    func warmUp() {
        try? ensureProcess()
    }

    func stop() {
        claude.stop() // the session is resumed by the warmed-up process
        finishTurn()
        messages.append(ChatMessage(role: .notice, text: "Stopped."))
        warmUp()
    }

    /// Reopen a previous conversation: show its messages and resume the Claude Code session,
    /// so Claude continues with the full context.
    func openPastChat(_ chat: PastChat) {
        guard chat.id != sessionId else { return }
        claude.stop()
        finishTurn()
        sessionId = chat.id
        sessionCwd = chat.cwd
        messages = PastChats.load(chat)
        attachments = []
        greeting = nil
        if mode == .companion {
            bubbleVisible = true
            bubbleExpanded = true
        }
        scrollToken += 1
        focusToken += 1
        warmUp()
    }

    func newChat() {
        claude.stop()
        sessionId = nil
        sessionCwd = nil
        messages = []
        attachments = []
        finishTurn()
        focusToken += 1
        warmUp()
    }

    private func finishTurn() {
        if isBusy {
            companionCelebrate = Date()
            scheduleBubbleAutoHide()
        }
        isBusy = false
        status = nil
        if let i = currentAssistant, messages.indices.contains(i) {
            for s in messages[i].segments.indices {
                if case var .tool(t) = messages[i].segments[s], t.state == .running {
                    t.state = .done
                    messages[i].segments[s] = .tool(t)
                }
            }
            if messages[i].segments.isEmpty { messages.remove(at: i) }
        }
        currentAssistant = nil
    }

    // MARK: - Attachments

    func addFullScreenshot() {
        Task {
            guard ensureScreenPermission() else { return }
            do {
                let cg = try await ScreenCapture.captureCurrentDisplay()
                addImage(cg, label: "Screen")
            } catch {
                showFlash("Screenshot failed: \(error.localizedDescription)")
            }
        }
    }

    func addRegionScreenshot() {
        Task {
            guard ensureScreenPermission() else { return }
            setOverlayHiddenTemporarily?(true)
            try? await Task.sleep(nanoseconds: 120_000_000)
            let cg = await ScreenCapture.captureInteractiveRegion()
            setOverlayHiddenTemporarily?(false)
            if let cg { addImage(cg, label: "Region") }
            showOverlay?()
        }
    }

    func addImage(_ cg: CGImage, label: String) {
        guard let enc = ScreenCapture.encode(cg) else { return }
        attachments.append(Attachment(kind: .image(preview: enc.preview, data: enc.data, label: label)))
        showOverlay?()
        focusToken += 1
    }

    func addImage(_ image: NSImage, label: String) {
        guard let enc = ScreenCapture.encode(image) else { return }
        attachments.append(Attachment(kind: .image(preview: enc.preview, data: enc.data, label: label)))
        focusToken += 1
    }

    func quoteSelection() {
        Task {
            guard SelectionGrabber.isTrusted else {
                SelectionGrabber.requestAccessibility()
                showFlash("Allow Claude Overlay in System Settings → Privacy & Security → Accessibility, then try again.")
                showOverlay?()
                return
            }
            let app = lastExternalApp
            var text = await SelectionGrabber.selectedTextViaAX(in: app)
            if text == nil, app != nil {
                // Send ⌘C straight to the app's process – the overlay stays visible.
                text = await SelectionGrabber.selectedTextViaCopy(from: app, direct: true)
            }
            guard let text else {
                // Nothing selected: switch to the pen so the user can highlight what they mean.
                startPenMode()
                return
            }
            showOverlay?()
            attachments.append(Attachment(kind: .quote(text: text, source: app?.localizedName)))
            focusToken += 1
        }
    }

    func startPenMode() {
        PenMode.shared.begin(
            onSelection: { [weak self] app in await self?.quoteSelection(madeIn: app) ?? false },
            onCancel: { [weak self] in self?.showOverlay?() }
        )
    }

    /// Called by pen mode after the user selected text; returns true once it has been quoted.
    private func quoteSelection(madeIn app: NSRunningApplication?) async -> Bool {
        if let app { lastExternalApp = app }
        var text = await SelectionGrabber.selectedTextViaAX(in: app)
        if text == nil, app != nil {
            text = await SelectionGrabber.selectedTextViaCopy(from: app, direct: true)
        }
        guard let text else { return false } // keep the pen until a readable selection is made
        attachments.append(Attachment(kind: .quote(text: text, source: app?.localizedName)))
        showOverlay?()
        focusToken += 1
        return true
    }

    func remove(_ att: Attachment) { attachments.removeAll { $0.id == att.id } }

    private func ensureScreenPermission() -> Bool {
        if ScreenCapture.hasPermission { return true }
        ScreenCapture.requestPermission()
        showFlash("Allow Claude Overlay in System Settings → Privacy & Security → Screen Recording, then relaunch the app.")
        showOverlay?()
        return false
    }

    func showFlash(_ text: String) {
        flash = text
        let current = text
        Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if flash == current { flash = nil }
        }
    }

    var contextLabel: String? {
        guard let app = lastExternalApp else { return nil }
        return app.localizedName
    }

    private func currentContext() -> String? {
        guard let app = lastExternalApp else { return nil }
        var s = "The user is currently looking at the app \"\(app.localizedName ?? "?")\""
        if let bid = app.bundleIdentifier { s += " (\(bid))" }
        if SelectionGrabber.isTrusted, let title = SelectionGrabber.windowTitle(of: app) {
            s += ", window title: \"\(title)\""
        }
        return s + "."
    }

    // MARK: - Stream handling

    private func handle(_ ev: [String: Any]) {
        switch ev["type"] as? String {
        case "system":
            if ev["subtype"] as? String == "init" {
                sessionId = ev["session_id"] as? String ?? sessionId
                mcpServers = (ev["mcp_servers"] as? [[String: Any]] ?? []).map {
                    MCPServerInfo(name: $0["name"] as? String ?? "?", status: $0["status"] as? String ?? "")
                }
            }
        case "stream_event":
            // Ignore sub-agent chatter; only render the main conversation.
            if let parent = ev["parent_tool_use_id"], !(parent is NSNull) { return }
            if let e = ev["event"] as? [String: Any] { handleStream(e) }
        case "user":
            guard let msg = ev["message"] as? [String: Any],
                  let content = msg["content"] as? [[String: Any]] else { return }
            for block in content where block["type"] as? String == "tool_result" {
                let id = block["tool_use_id"] as? String ?? ""
                updateTool(id: id) { $0.state = (block["is_error"] as? Bool ?? false) ? .failed : .done }
            }
            if isBusy { status = "Thinking…" }
        case "result":
            if ev["is_error"] as? Bool == true {
                let detail = ev["result"] as? String ?? (ev["subtype"] as? String ?? "unknown error")
                messages.append(ChatMessage(role: .error, text: detail))
            }
            finishTurn()
            scrollToken += 1
        default:
            break
        }
    }

    private func handleStream(_ e: [String: Any]) {
        guard let ai = currentAssistant, messages.indices.contains(ai) else { return }
        switch e["type"] as? String {
        case "message_start":
            blockMap = [:]
        case "content_block_start":
            guard let index = e["index"] as? Int, let block = e["content_block"] as? [String: Any] else { return }
            switch block["type"] as? String {
            case "text":
                messages[ai].segments.append(.text(""))
                blockMap[index] = messages[ai].segments.count - 1
                status = nil
            case "tool_use":
                let tool = ToolActivity(id: block["id"] as? String ?? UUID().uuidString,
                                        name: block["name"] as? String ?? "tool")
                messages[ai].segments.append(.tool(tool))
                blockMap[index] = messages[ai].segments.count - 1
                status = "Using \(tool.prettyName)…"
            case "thinking", "redacted_thinking":
                status = "Thinking…"
            default:
                break
            }
        case "content_block_delta":
            guard let index = e["index"] as? Int, let si = blockMap[index],
                  let delta = e["delta"] as? [String: Any] else { return }
            switch delta["type"] as? String {
            case "text_delta":
                if case let .text(t) = messages[ai].segments[si] {
                    messages[ai].segments[si] = .text(t + (delta["text"] as? String ?? ""))
                    scrollToken += 1
                }
            case "input_json_delta":
                if case var .tool(t) = messages[ai].segments[si] {
                    t.rawInput += delta["partial_json"] as? String ?? ""
                    messages[ai].segments[si] = .tool(t)
                }
            default:
                break
            }
        case "content_block_stop":
            guard let index = e["index"] as? Int, let si = blockMap[index],
                  case var .tool(t) = messages[ai].segments[si] else { return }
            t.detail = Self.summarize(toolInput: t.rawInput)
            t.rawInput = ""
            messages[ai].segments[si] = .tool(t)
            status = "Running \(t.prettyName)…"
            scrollToken += 1
        default:
            break
        }
    }

    private func updateTool(id: String, _ change: (inout ToolActivity) -> Void) {
        for mi in messages.indices.reversed() where messages[mi].role == .assistant {
            for si in messages[mi].segments.indices {
                if case var .tool(t) = messages[mi].segments[si], t.id == id {
                    change(&t)
                    messages[mi].segments[si] = .tool(t)
                    return
                }
            }
        }
    }

    nonisolated static func summarize(toolInput raw: String) -> String? {
        guard let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        for key in ["description", "command", "title", "query", "id", "issueId", "name", "url", "file_path", "pattern"] {
            if let v = obj[key] as? String, let s = v.nonEmpty {
                let one = s.replacingOccurrences(of: "\n", with: " ")
                return one.count > 90 ? String(one.prefix(90)) + "…" : one
            }
        }
        return nil
    }

    private func processExited(code: Int32, stderr: String) {
        guard isBusy else { return }
        finishTurn()
        let tail = stderr.trimmingCharacters(in: .whitespacesAndNewlines).suffix(600)
        messages.append(ChatMessage(role: .error,
                                    text: "Claude Code exited (code \(code)).\(tail.isEmpty ? "" : "\n\(tail)")"))
    }

    static let systemPrompt = """
    You are Claude, running inside "Claude Overlay": a small floating chat panel on top of the user's Mac screen. \
    You are not in a coding session unless the user makes it one.

    Each user message may include:
    - <screen_context>: the app and window the user is currently looking at.
    - <quoted_selection>: text the user highlighted in that app.
    - Screenshots of what the user currently sees.
    Use these to resolve references like "this", "here", "this issue", "this ticket".

    When the user asks you to change something in one of their apps, do it in the background:
    1. Prefer the MCP tools for that app (e.g. Linear, Slack, Notion, GitHub) when they are available. \
    Identify the exact item from the screenshot, window title or quote (e.g. an issue key like ENG-123).
    2. Otherwise you may script Mac apps with AppleScript/JXA via `osascript` in Bash, or use the app's CLI or URL scheme.
    3. Never move the mouse or type into the user's windows.
    Ask before destructive or outward-facing actions (deleting things, messaging other people) unless the user clearly asked for exactly that. \
    After acting, confirm what changed in one or two lines, with a link when you have one.

    The panel is narrow: keep answers short and skimmable, use simple markdown, avoid wide tables.
    """
}
