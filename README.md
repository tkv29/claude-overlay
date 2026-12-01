# Claude Overlay

A floating Claude chat panel for macOS. It runs on top of your screen, sees what you share (selections, screenshots, the app you're in) and acts in your apps through MCP. The backend is headless **Claude Code** (`claude -p --input-format stream-json`), so it uses your Claude login, your MCP servers and Claude Code's tools.

## Build & run
```bash
./build.sh            # -> build/Claude Overlay.app
./build.sh --install  # also copies it to /Applications
open "build/Claude Overlay.app"
```
It lives in the menu bar (✦ icon) and has no Dock icon.

## Shortcuts
| Keys | Action |
|---|---|
| ⌥ Space or ⌘ ⌘ (double-tap Command) | Show / hide overlay |
| ⌥⇧ Q | Quote the text highlighted in the current app. If nothing is highlighted, the cursor turns into a pen: select text as usual (drag, double- or triple-click) and it's quoted when you let go. Esc cancels |
| ⌥⇧ S | Attach a screenshot of the whole screen (the overlay is left out) |
| ⌥⇧ A | Attach a screenshot of a region or window |
| Return / Esc | Send / hide |

Header buttons: 📌 pin (stay on top of all windows, full-screen apps included; unpinned, it acts like a normal window), ◐ opacity slider, new chat, settings.

## Permissions (macOS asks the first time)
- **Accessibility**: reads highlighted text and window titles.
- **Screen Recording**: takes screenshots. Relaunch the app after granting it.
- **Automation**: shows up when Claude uses AppleScript to control an app.

The build is signed ad hoc, so macOS may ask for these again after each rebuild. To avoid that, build with `SIGN_ID="Your Identity" ./build.sh`.

## Connecting apps (e.g. Linear)
The overlay starts Claude Code in the background as soon as it launches, so your MCP servers have connected by the time you send something. That includes your claude.ai connectors (Slack, Figma, Drive, …) and these user-scope servers:
```bash
claude mcp add --transport http --scope user linear https://mcp.linear.app/mcp
claude mcp add --transport http --scope user notion https://mcp.notion.com/mcp
claude mcp add --transport http --scope user github https://api.githubcopilot.com/mcp/ \
  -H "Authorization: Bearer $(gh auth token)"
claude            # then /mcp to log in to any server marked "needs auth"
```
Without an MCP server, Claude falls back to AppleScript (`osascript`).
