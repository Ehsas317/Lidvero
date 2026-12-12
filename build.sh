#!/bin/bash
# Build Sentinel.app (no Xcode needed) and optionally install + register the LaunchAgent.
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
BIN=".build/release/Sentinel"
APP="BAT.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Bat"  # stage 2 renames the binary itself
cp Resources/Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"   # ad-hoc; fail fast (a swallowed failure breaks TCC/Keychain grants silently)
echo "Built $APP"

if [[ "${1:-}" == "install" ]]; then
  rm -rf /Applications/BAT.app
  cp -R "$APP" /Applications/BAT.app
  mkdir -p "$HOME/Library/Logs/Bat" "$HOME/Library/LaunchAgents"
  sed "s|/Users/USER|$HOME|g" Resources/com.bat.app.plist > "$HOME/Library/LaunchAgents/com.bat.app.plist"
  launchctl bootout "gui/$(id -u)/com.sentinel.app" 2>/dev/null || true
  launchctl bootstrap "gui/$(id -u)" "$HOME/Library/LaunchAgents/com.bat.app.plist"
  echo "Installed /Applications/BAT.app + LaunchAgent (KeepAlive). Grant Bluetooth permission when prompted."
fi
