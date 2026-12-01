import AppKit
import SwiftUI

/// A previous overlay conversation, stored by Claude Code as a session transcript (.jsonl).
struct PastChat: Identifiable, Hashable {
    let id: String        // Claude Code session id
    let url: URL
    let cwd: String       // the session must be resumed from the folder it ran in
    let title: String
    let updated: Date
    let prompts: Int
}

enum PastChats {
    /// Claude Code keeps sessions under ~/.claude/projects/<folder path with non-alphanumerics as "-">.
    private static func projectDir(for path: String) -> URL {
        let slug = String(path.map { $0.isLetter || $0.isNumber ? $0 : "-" })
        return URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude/projects/\(slug)")
    }

    /// Overlay chats: everything in the overlay's working folder, plus older overlay chats that ran
    /// in the home folder (recognisable by the <screen_context> the overlay adds).
    static func list() -> [PastChat] {
        var dirs: [(URL, onlyOverlay: Bool)] = [(projectDir(for: Prefs.workingDir), false)]
        let home = NSHomeDirectory()
        if Prefs.workingDir != home { dirs.append((projectDir(for: home), true)) }

        var chats: [PastChat] = []
        let fm = FileManager.default
        for (dir, onlyOverlay) in dirs {
            let files = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]))?
                .filter { $0.pathExtension == "jsonl" } ?? []
            for file in files {
                guard let data = try? Data(contentsOf: file), let text = String(data: data, encoding: .utf8) else { continue }
                if onlyOverlay && !text.contains("<screen_context>") { continue }
                guard let summary = summarize(text) else { continue }
                let updated = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                chats.append(PastChat(id: file.deletingPathExtension().lastPathComponent, url: file,
                                      cwd: summary.cwd ?? dir.path, title: summary.title,
                                      updated: updated, prompts: summary.prompts))
            }
        }
        return chats.sorted { $0.updated > $1.updated }
    }

    private static func summarize(_ text: String) -> (title: String, cwd: String?, prompts: Int)? {
        var title: String?
        var cwd: String?
        var prompts = 0
        for line in text.split(separator: "\n") where line.contains("\"type\":\"user\"") {
            guard let obj = json(line), obj["type"] as? String == "user",
                  obj["isMeta"] as? Bool != true, obj["isSidechain"] as? Bool != true,
                  let content = (obj["message"] as? [String: Any])?["content"] else { continue }
            guard let raw = userText(content) else { continue }
            prompts += 1
            if title == nil {
                let clean = cleaned(raw).text
                title = clean.isEmpty ? "Screenshot" : String(clean.replacingOccurrences(of: "\n", with: " ").prefix(90))
                cwd = obj["cwd"] as? String
            }
        }
        guard let title else { return nil }
        return (title, cwd, prompts)
    }

    /// Rebuild the conversation for display.
    static func load(_ chat: PastChat) -> [ChatMessage] {
        guard let text = try? String(contentsOf: chat.url, encoding: .utf8) else { return [] }
        var messages: [ChatMessage] = []
        var current: Int? // index of the assistant message being assembled

        for line in text.split(separator: "\n") {
            guard line.contains("\"type\":\"user\"") || line.contains("\"type\":\"assistant\""),
                  let obj = json(line), obj["isSidechain"] as? Bool != true, obj["isMeta"] as? Bool != true,
                  let message = obj["message"] as? [String: Any] else { continue }
            let type = obj["type"] as? String
            let blocks = message["content"] as? [[String: Any]] ?? []

            if type == "user" {
                // Tool results finish the matching tool rows.
                let results = blocks.filter { $0["type"] as? String == "tool_result" }
                if !results.isEmpty, let ci = current {
                    for r in results {
                        let id = r["tool_use_id"] as? String
                        let failed = r["is_error"] as? Bool ?? false
                        for si in messages[ci].segments.indices {
                            if case var .tool(t) = messages[ci].segments[si], t.id == id {
                                t.state = failed ? .failed : .done
                                messages[ci].segments[si] = .tool(t)
                            }
                        }
                    }
                    continue
                }
                guard let raw = userText(message["content"] ?? "") else { continue }
                let parts = cleaned(raw)
                var attachments: [Attachment] = parts.quotes.map { Attachment(kind: .quote(text: $0.text, source: $0.source)) }
                for b in blocks where b["type"] as? String == "image" {
                    if let src = b["source"] as? [String: Any], let b64 = src["data"] as? String,
                       let data = Data(base64Encoded: b64), let img = NSImage(data: data) {
                        attachments.insert(Attachment(kind: .image(preview: img, data: data, label: "Screenshot")), at: 0)
                    }
                }
                messages.append(ChatMessage(role: .user, text: parts.text, attachments: attachments))
                current = nil
            } else if type == "assistant" {
                if current == nil {
                    messages.append(ChatMessage(role: .assistant))
                    current = messages.count - 1
                }
                guard let ci = current else { continue }
                for b in blocks {
                    switch b["type"] as? String {
                    case "text":
                        if let t = b["text"] as? String, !t.isEmpty { messages[ci].segments.append(.text(t)) }
                    case "tool_use":
                        var tool = ToolActivity(id: b["id"] as? String ?? UUID().uuidString, name: b["name"] as? String ?? "tool")
                        if let input = b["input"], let data = try? JSONSerialization.data(withJSONObject: input) {
                            tool.detail = ChatStore.summarize(toolInput: String(data: data, encoding: .utf8) ?? "")
                        }
                        tool.state = .done
                        messages[ci].segments.append(.tool(tool))
                    default:
                        break
                    }
                }
            }
        }
        return messages.filter { $0.role != .assistant || !$0.segments.isEmpty }
    }

    // MARK: Helpers

    private static func json(_ line: Substring) -> [String: Any]? {
        guard let data = line.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    /// The text of a real user prompt (nil for tool results and other non-prompt entries).
    private static func userText(_ content: Any) -> String? {
        if let s = content as? String { return s }
        guard let blocks = content as? [[String: Any]] else { return nil }
        if blocks.contains(where: { $0["type"] as? String == "tool_result" }) { return nil }
        return blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.first
    }

    /// Split the overlay's extra context out of a prompt: the user's words + any quoted selections.
    private static func cleaned(_ raw: String) -> (text: String, quotes: [(text: String, source: String?)]) {
        var text = raw
        var quotes: [(String, String?)] = []
        if let re = try? NSRegularExpression(pattern: "<quoted_selection(?: source=\"([^\"]*)\")?>\\n?([\\s\\S]*?)\\n?</quoted_selection>") {
            let ns = text as NSString
            for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let source = m.range(at: 1).location != NSNotFound ? ns.substring(with: m.range(at: 1)) : nil
                quotes.append((ns.substring(with: m.range(at: 2)), source))
            }
            text = re.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: ns.length), withTemplate: "")
        }
        text = text.replacingOccurrences(of: "<screen_context>[\\s\\S]*?</screen_context>", with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "(See the attached screenshot.)", with: "")
        return (text.trimmingCharacters(in: .whitespacesAndNewlines), quotes)
    }
}

/// Searchable list of past chats; picking one reopens it (Claude keeps its full context).
struct PastChatsView: View {
    @EnvironmentObject var store: ChatStore
    var onPick: () -> Void = {}
    @State private var chats: [PastChat]?
    @State private var query = ""

    private static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Past chats").font(.headline)
                Spacer()
                Button { store.newChat(); onPick() } label: { Label("New chat", systemImage: "square.and.pencil") }
                    .buttonStyle(.borderless)
            }
            .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 8)
            TextField("Search", text: $query)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, 14).padding(.bottom, 8)
            Divider()
            Group {
                if let chats {
                    let shown = filtered(chats)
                    if shown.isEmpty {
                        Text(chats.isEmpty ? "No past chats yet." : "No matches.")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 120)
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 2) {
                                ForEach(shown) { chat in row(chat) }
                            }
                            .padding(6)
                        }
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 120)
                }
            }
            .frame(height: 340)
        }
        .frame(width: 380)
        .task {
            let list = await Task.detached(priority: .userInitiated) { PastChats.list() }.value
            chats = list
        }
    }

    private func filtered(_ chats: [PastChat]) -> [PastChat] {
        guard let q = query.nonEmpty?.lowercased() else { return chats }
        return chats.filter { $0.title.lowercased().contains(q) }
    }

    private func row(_ chat: PastChat) -> some View {
        let isCurrent = chat.id == store.currentSessionId
        return Button {
            store.openPastChat(chat)
            onPick()
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(chat.title).lineLimit(2).font(.system(size: 13, weight: isCurrent ? .semibold : .regular))
                HStack(spacing: 6) {
                    Text(Self.relative.localizedString(for: chat.updated, relativeTo: Date()))
                    Text("·")
                    Text("\(chat.prompts) message\(chat.prompts == 1 ? "" : "s")")
                    if isCurrent { Text("· current").foregroundStyle(Color.accentColor) }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(isCurrent ? Color.accentColor.opacity(0.1) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
