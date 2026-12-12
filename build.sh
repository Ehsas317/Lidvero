#!/bin/bash
# Build Sentinel.app (no Xcode needed) and optionally install + register the LaunchAgent.
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
BIN=".build/release/Sentinel"
APP="Sentinel.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Sentinel"
cp Resources/Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"   # ad-hoc; fail fast (a swallowed failure breaks TCC/Keychain grants silently)
echo "Built $APP"

if [[ "${1:-}" == "install" ]]; then
  rm -rf /Applications/Sentinel.app
  cp -R "$APP" /Applications/Sentinel.app
  mkdir -p "$HOME/Library/Logs/Sentinel" "$HOME/Library/LaunchAgents"
  sed "s|/Users/USER|$HOME|g" Resources/com.sentinel.app.plist > "$HOME/Library/LaunchAgents/com.sentinel.app.plist"
  launchctl bootout "gui/$(id -u)/com.sentinel.app" 2>/dev/null || true
  launchctl bootstrap "gui/$(id -u)" "$HOME/Library/LaunchAgents/com.sentinel.app.plist"
  echo "Installed /Applications/Sentinel.app + LaunchAgent (KeepAlive). Grant Bluetooth permission when prompted."
fi
