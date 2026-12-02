import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var store: ChatStore
    @AppStorage(Prefs.Key.model) private var model = "opus"
    @AppStorage(Prefs.Key.permissionMode) private var permissionMode = "auto"
    @AppStorage(Prefs.Key.mcpConfig) private var mcpConfig = ""
    @AppStorage(Prefs.Key.workingDir) private var workingDir = "~/Claude Overlay"
    @AppStorage(Prefs.Key.includeContext) private var includeContext = true
    @AppStorage(Prefs.Key.claudePath) private var claudePath = ""
    @AppStorage("doubleCommand") private var doubleCommand = true
    @State private var shortcutsOn = Shortcuts.allEnabled
    @State private var launchAtLogin = LaunchAtLogin.isEnabled
    @AppStorage("bubbleAutoHide") private var bubbleAutoHide = 10.0
    @AppStorage("hideInFullScreen") private var hideInFullScreen = true
    @AppStorage("cheerOnStart") private var cheerOnStart = true
    @AppStorage("userName") private var userName = ""
    @AppStorage("breakInterval") private var breakInterval = 90.0
    @State private var axTrusted = SelectionGrabber.isTrusted
    @State private var screenOK = ScreenCapture.hasPermission

    var body: some View {
        Form {
            Section("General") {
                Toggle("Open at login", isOn: Binding(get: { launchAtLogin }, set: { on in
                    LaunchAtLogin.set(on)
                    launchAtLogin = LaunchAtLogin.isEnabled
                }))
                Toggle("Hide the companion when an app is full screen", isOn: $hideInFullScreen)
                    .onChange(of: hideInFullScreen) {
                        NotificationCenter.default.post(name: .fullScreenPrefChanged, object: nil)
                    }
                Toggle("Cheer me on (at start or 8–9, around 12–13 and 16–17)", isOn: $cheerOnStart)
                TextField("Your name (optional, for greetings)", text: $userName)
                Picker("Remind me to take a pause", selection: $breakInterval) {
                    Text("Every 45 min of work").tag(45.0)
                    Text("Every hour of work").tag(60.0)
                    Text("Every 90 min of work").tag(90.0)
                    Text("Every 2 hours of work").tag(120.0)
                    Text("Never").tag(0.0)
                }
                Picker("Hide speech bubble after", selection: $bubbleAutoHide) {
                    Text("3 seconds").tag(3.0)
                    Text("5 seconds").tag(5.0)
                    Text("10 seconds").tag(10.0)
                    Text("20 seconds").tag(20.0)
                    Text("30 seconds").tag(30.0)
                    Text("Never").tag(0.0)
                }
            }

            Section("Claude") {
                Picker("Model", selection: $model) {
                    Text("Opus").tag("opus")
                    Text("Sonnet").tag("sonnet")
                    Text("Haiku").tag("haiku")
                    Text("Fable").tag("fable")
                }
                Picker("Permissions", selection: $permissionMode) {
                    Text("Auto – safe actions run, risky ones are blocked").tag("auto")
                    Text("Bypass – run everything without asking").tag("bypassPermissions")
                    Text("Accept edits – file edits only").tag("acceptEdits")
                    Text("Don't ask – only pre-allowed tools").tag("dontAsk")
                }
                Toggle("Tell Claude which app/window I'm looking at", isOn: $includeContext)
                TextField("Extra MCP config (JSON file, optional)", text: $mcpConfig, prompt: Text("~/mcp.json"))
                TextField("Working directory", text: $workingDir)
                TextField("claude binary", text: $claudePath,
                          prompt: Text(ShellEnv.shared.claudePath ?? "not found – set the path"))
                Text("Changes apply to your next message; the conversation continues.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Connected MCP servers (from the current session)") {
                if store.mcpServers.isEmpty {
                    Text("Send a message to load the list.").foregroundStyle(.secondary)
                } else {
                    ForEach(store.mcpServers) { s in
                        LabeledContent(s.name, value: s.status)
                    }
                }
                Text("Add servers with `claude mcp add --scope user …` in a terminal, then authenticate once via /mcp in Claude Code.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("macOS permissions") {
                LabeledContent("Accessibility (quote selection, window titles)") {
                    if axTrusted { Text("Granted").foregroundStyle(.green) } else {
                        Button("Grant…") { SelectionGrabber.requestAccessibility() }
                    }
                }
                LabeledContent("Screen Recording (screenshots)") {
                    if screenOK { Text("Granted").foregroundStyle(.green) } else {
                        Button("Grant…") { ScreenCapture.requestPermission() }
                    }
                }
                Button("Re-check") {
                    axTrusted = SelectionGrabber.isTrusted
                    screenOK = ScreenCapture.hasPermission
                }
            }

            Section("Shortcuts") {
                Toggle("Keyboard shortcuts", isOn: Binding(get: { shortcutsOn }, set: { on in
                    shortcutsOn = on
                    Shortcuts.allEnabled = on
                }))
                Group {
                    ForEach(ShortcutAction.allCases) { action in
                        LabeledContent(action.title) { ShortcutRecorder(action: action) }
                    }
                    Toggle("Double-tap ⌘ to show / hide the overlay", isOn: $doubleCommand)
                }
                .disabled(!shortcutsOn)
                .opacity(shortcutsOn ? 1 : 0.5)
                Text("Switch a shortcut off to deactivate it (its keys are kept). Click a shortcut, then press new keys; they need ⌘, ⌥ or ⌃.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 700)
    }
}
