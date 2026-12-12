#!/bin/bash
# Build BAT.app (no Xcode needed) and optionally install + register the LaunchAgent.
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
BIN=".build/release/BAT"
APP="BAT.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/BAT"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/BAT.icns "$APP/Contents/Resources/BAT.icns"
plutil -lint Resources/Info.plist Resources/com.bat.app.plist
BVER=$(git rev-list --count HEAD 2>/dev/null || echo 1); /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BVER" "$APP/Contents/Info.plist"
IDENTITY="${BAT_SIGN_IDENTITY:-BAT Local Signing}"
if security find-identity -p codesigning 2>/dev/null | grep -q "$IDENTITY"; then
  codesign --force --sign "$IDENTITY" --identifier com.bat.app "$APP"
elif [ -n "${BAT_SIGN_IDENTITY:-}" ]; then
  echo "ERROR: BAT_SIGN_IDENTITY='$IDENTITY' not found in keychain; refusing ad-hoc fallback (would churn TCC/Keychain grants)" >&2; exit 1
else
  echo "WARNING: signing identity '$IDENTITY' not found — falling back to AD-HOC. Bluetooth/Keychain grants WILL churn next rebuild. See README signing setup." >&2
  codesign --force --sign - --identifier com.bat.app "$APP"
fi
codesign --verify --strict "$APP" || { echo "ERROR: codesign verify failed" >&2; exit 1; }
codesign -d -r- "$APP" 2>/dev/null | grep -q 'certificate leaf' || echo "WARNING: DR is not cert-pinned (cdhash churn expected)" >&2
echo "Built $APP"

if [[ "${1:-}" == "install" ]]; then
  launchctl bootout "gui/$(id -u)/com.bat.app" 2>/dev/null || true  # stop running instance so cp -R doesn't clash
  rm -rf /Applications/BAT.app
  cp -R "$APP" /Applications/BAT.app
  mkdir -p "$HOME/Library/Logs/BAT" "$HOME/Library/LaunchAgents"
  # Fallback-only sudoers rule (Insomnia-style): used only if the selector-12 hold disappears.
  if [ ! -f /etc/sudoers.d/bat ]; then
    tmp=$(mktemp); sed "s|__USER__|$USER|g" Resources/bat.sudoers > "$tmp"
    if sudo install -o root -g wheel -m 0440 "$tmp" /etc/sudoers.d/bat 2>/dev/null; then echo "Installed pmset fallback sudoers rule"; else echo "Warning: could not install sudoers rule (selector-12 path unaffected)"; fi
    rm -f "$tmp"
  fi
  [ -f "$HOME/Library/Logs/Sentinel/events.jsonl" ] && [ ! -f "$HOME/Library/Logs/BAT/events.jsonl" ] && mv "$HOME/Library/Logs/Sentinel/events.jsonl" "$HOME/Library/Logs/BAT/events.jsonl" || true
  [ -f "$HOME/Library/Logs/Bat/stdout.log" ] && [ ! -f "$HOME/Library/Logs/BAT/stdout.log" ] && mv "$HOME/Library/Logs/Bat/stdout.log" "$HOME/Library/Logs/BAT/stdout.log" || true
  [ -f "$HOME/Library/Logs/Bat/stderr.log" ] && [ ! -f "$HOME/Library/Logs/BAT/stderr.log" ] && mv "$HOME/Library/Logs/Bat/stderr.log" "$HOME/Library/Logs/BAT/stderr.log" || true
  sed "s|/Users/USER|$HOME|g" Resources/com.bat.app.plist > "$HOME/Library/LaunchAgents/com.bat.app.plist"
  launchctl bootout "gui/$(id -u)/com.bat.app" 2>/dev/null || true
  launchctl bootout "gui/$(id -u)/com.sentinel.app" 2>/dev/null || true
  rm -f "$HOME/Library/LaunchAgents/com.sentinel.app.plist"
  launchctl bootstrap "gui/$(id -u)" "$HOME/Library/LaunchAgents/com.bat.app.plist"
  launchctl print "gui/$(id -u)/com.bat.app" >/dev/null || echo "Warning: com.bat.app did not load after bootstrap; check ~/Library/Logs/BAT/stderr.log"
  echo "Installed /Applications/BAT.app + LaunchAgent (KeepAlive). Grant Bluetooth permission when prompted."
fi
