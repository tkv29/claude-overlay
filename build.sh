#!/bin/bash
# Builds Claude Overlay.app into ./build. Usage: ./build.sh [--install]  (--install copies to /Applications)
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release
APP="build/Claude Overlay.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/ClaudeOverlay "$APP/Contents/MacOS/ClaudeOverlay"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# Signing: see below.
# Prefer the stable local identity (created once) so macOS keeps permissions across rebuilds.
if [[ -z "${SIGN_ID:-}" ]] && security find-identity -p codesigning | grep -q "Claude Overlay Local Signing"; then
  SIGN_ID=$(security find-identity -p codesigning | awk '/Claude Overlay Local Signing/ {print $2; exit}')
fi
codesign --force --deep --sign "${SIGN_ID:--}" "$APP"
echo "Built: $APP"
if [[ "${1:-}" == "--install" ]]; then
  rm -rf "/Applications/Claude Overlay.app"
  cp -R "$APP" /Applications/
  echo "Installed to /Applications/Claude Overlay.app"
fi
