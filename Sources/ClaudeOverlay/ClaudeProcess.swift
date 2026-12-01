import Foundation

/// Resolves the user's login-shell PATH and the `claude` binary (GUI apps start with a minimal PATH).
final class ShellEnv {
    static let shared = ShellEnv()

    let path: String
    let claudePath: String?

    private init() {
        let home = NSHomeDirectory()
        var shellPath = ""
        var shellClaude: String?

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-ilc", "printf '__P__%s\\n' \"$PATH\"; printf '__C__%s\\n' \"$(command -v claude)\""]
        p.standardInput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        p.standardOutput = pipe
        if (try? p.run()) != nil {
            let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: killer)
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            killer.cancel()
            for line in (String(data: data, encoding: .utf8) ?? "").split(separator: "\n") {
                if line.hasPrefix("__P__") { shellPath = String(line.dropFirst(5)) }
                if line.hasPrefix("__C__") { shellClaude = String(line.dropFirst(5)).nonEmpty }
            }
        }

        let extras = ["\(home)/.local/bin", "\(home)/.claude/local", "/opt/homebrew/bin", "/usr/local/bin",
                      "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        var parts = shellPath.split(separator: ":").map(String.init)
        for e in extras where !parts.contains(e) { parts.append(e) }
        path = parts.joined(separator: ":")

        let fm = FileManager.default
        if let c = shellClaude, fm.isExecutableFile(atPath: c) {
            claudePath = c
        } else {
            claudePath = ["\(home)/.local/bin/claude", "\(home)/.claude/local/claude",
                          "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
                .first { fm.isExecutableFile(atPath: $0) }
        }
    }
}

/// A long-lived headless Claude Code session speaking the stream-json protocol over stdin/stdout.
/// Using Claude Code (instead of the raw API) gives the overlay your login, your MCP servers and its tools.
final class ClaudeProcess {
    enum StartError: LocalizedError {
        case claudeNotFound
        var errorDescription: String? {
            "Couldn't find the `claude` CLI. Install Claude Code or set its path in Settings."
        }
    }

    var onEvent: (([String: Any]) -> Void)?
    var onExit: ((Int32, String) -> Void)?

    private var process: Process?
    private var stdin: FileHandle?
    private var buffer = Data()
    private var stderrTail = ""
    private var generation = 0

    var isRunning: Bool { process?.isRunning ?? false }

    /// `cwd`: folder to run in (a resumed session must run where it was created).
    func start(resume sessionId: String?, systemPrompt: String, cwd: String? = nil) throws {
        stop()
        generation += 1
        let gen = generation

        let env = ShellEnv.shared
        guard let claude = Prefs.claudePath.nonEmpty ?? env.claudePath else { throw StartError.claudeNotFound }

        var args = ["-p",
                    "--input-format", "stream-json",
                    "--output-format", "stream-json",
                    "--verbose",
                    "--include-partial-messages",
                    "--model", Prefs.model,
                    "--permission-mode", Prefs.permissionMode,
                    "--append-system-prompt", systemPrompt]
        if let mcp = Prefs.mcpConfig.nonEmpty {
            args += ["--mcp-config", (mcp as NSString).expandingTildeInPath]
        }
        if let sessionId { args += ["--resume", sessionId] }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: claude)
        p.arguments = args
        p.currentDirectoryURL = URL(fileURLWithPath: cwd ?? Prefs.workingDir)
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = env.path
        environment.removeValue(forKey: "CLAUDECODE")
        environment.removeValue(forKey: "CLAUDE_CODE_ENTRYPOINT")
        p.environment = environment

        let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = errPipe

        buffer = Data()
        stderrTail = ""
        outPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil; return }
            self?.ingest(data, gen: gen)
        }
        errPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil; return }
            let s = String(data: data, encoding: .utf8) ?? ""
            DispatchQueue.main.async {
                guard let self, self.generation == gen else { return }
                self.stderrTail = String((self.stderrTail + s).suffix(2000))
            }
        }
        p.terminationHandler = { [weak self] proc in
            DispatchQueue.main.async {
                guard let self, self.generation == gen else { return }
                self.process = nil
                self.stdin = nil
                self.onExit?(proc.terminationStatus, self.stderrTail)
            }
        }

        try p.run()
        process = p
        stdin = inPipe.fileHandleForWriting
    }

    /// Sends one user turn. `content` is an array of Messages-API content blocks (text / image).
    func send(content: [[String: Any]]) throws {
        let msg: [String: Any] = ["type": "user", "message": ["role": "user", "content": content]]
        var data = try JSONSerialization.data(withJSONObject: msg)
        data.append(0x0A)
        try stdin?.write(contentsOf: data)
    }

    func stop() {
        generation += 1 // ignore callbacks from the old process
        try? stdin?.close()
        if let p = process, p.isRunning { p.terminate() }
        process = nil
        stdin = nil
    }

    private func ingest(_ data: Data, gen: Int) {
        buffer.append(data)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer.subdata(in: buffer.startIndex..<nl)
            buffer.removeSubrange(buffer.startIndex...nl)
            guard !line.isEmpty,
                  let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == gen else { return }
                self.onEvent?(obj)
            }
        }
    }
}
