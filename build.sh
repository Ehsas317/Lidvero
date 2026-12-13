#!/bin/bash
# Build BAT.app (full Xcode toolchain when present, else CLT) and optionally
# install + register the LaunchAgent, or notarize+staple the app (--notarize).
set -euo pipefail
cd "$(dirname "$0")"

# Xcode 27.2 is installed but xcode-select still points at CLT (switching needs
# sudo), so prefer Xcode via DEVELOPER_DIR when present; an explicit
# DEVELOPER_DIR always wins and CLT remains the fallback when Xcode is absent.
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
echo "Toolchain: DEVELOPER_DIR=${DEVELOPER_DIR:-$(xcode-select -p 2>/dev/null || echo none)} swift=$(xcrun --find swift 2>/dev/null || echo '?') sdk=$(xcrun --show-sdk-path 2>/dev/null || echo '?')"

INSTALL=0; NOTARIZE=0
for arg in "$@"; do
  case "$arg" in
    install) INSTALL=1 ;;
    --notarize) NOTARIZE=1 ;;
    *) echo "error: unknown argument '$arg' (usage: ./build.sh [install] [--notarize])" >&2; exit 2 ;;
  esac
done
# BAT_NOTARY_PROFILE alone never triggers notarization; require --notarize explicitly (audit M4).

print_dev_id_help() {
  echo "  Create a Developer ID Application certificate (owner-only: needs your Apple ID + paid Apple Developer Program):" >&2
  echo "    Xcode → Settings → Accounts → sign in → Manage Certificates → + → Developer ID Application" >&2
  echo "  Confirm it appears in your keychain:" >&2
  echo "    security find-identity -v -p codesigning" >&2
  echo "  Then build release with: BAT_SIGN_IDENTITY=\"Developer ID Application: <Name> (<TEAMID>)\" ./build.sh" >&2
}

swift build -c release
BIN=".build/release/BAT"
APP="BAT.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/BAT"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/BAT.icns "$APP/Contents/Resources/BAT.icns"
mkdir -p "$APP/Contents/Resources/MenuBar"
cp Resources/MenuBar/*.png "$APP/Contents/Resources/MenuBar/"
plutil -lint Resources/Info.plist Resources/com.bat.app.plist
SHORT=$(git rev-parse --short HEAD 2>/dev/null || echo nogit)
DIRTY=""; git diff --quiet HEAD 2>/dev/null || DIRTY="-dirty"
BVER="$(git rev-list --count HEAD 2>/dev/null || echo 1)+$SHORT$DIRTY"; /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BVER" "$APP/Contents/Info.plist"
# Stamp the pre-sign binary hash: codesign rewrites the executable (and bundle
# signing changes its load commands), so no post-sign hash can be compared
# against .build/release/BAT. make-dmg.sh verifies .build/release/BAT against
# this stamp, and its codesign --verify proves the app was not altered since.
shasum -a 256 "$APP/Contents/MacOS/BAT" > .build/BAT-built.sha256
IDENTITY="${BAT_SIGN_IDENTITY:-BAT Local Signing}"
# Developer ID signatures need hardened runtime + a secure timestamp to notarize.
SIGN_EXTRA=""
case "$IDENTITY" in
  "Developer ID Application:"*) SIGN_EXTRA="--options runtime --timestamp" ;;
esac
if security find-identity -p codesigning 2>/dev/null | grep -q "$IDENTITY"; then
  # $SIGN_EXTRA word-splitting is intentional (empty, or the two flags above).
  codesign --force $SIGN_EXTRA --sign "$IDENTITY" --identifier com.bat.app "$APP"
  SIGNED_IDENTITY="$IDENTITY"
elif [ -n "${BAT_SIGN_IDENTITY:-}" ]; then
  echo "ERROR: BAT_SIGN_IDENTITY='$IDENTITY' not found in keychain; refusing ad-hoc fallback (would churn TCC/Keychain grants)" >&2
  print_dev_id_help
  exit 1
else
  echo "WARNING: signing identity '$IDENTITY' not found — falling back to AD-HOC. Bluetooth/Keychain grants WILL churn next rebuild. See README signing setup." >&2
  print_dev_id_help
  codesign --force --sign - --identifier com.bat.app "$APP"
  SIGNED_IDENTITY="adhoc"
fi
codesign --verify --strict "$APP" || { echo "ERROR: codesign verify failed" >&2; exit 1; }
# Post-sign CDHash stamp: make-dmg.sh compares the staged app against it
# (catches a substituted binary inside BAT.app; audit H1).
codesign -dvv "$APP" 2>/dev/null | awk '/^CDHash=/{print $2}' > .build/BAT-cdhash.txt
codesign -d -r- "$APP" 2>/dev/null | grep -q 'certificate leaf' || echo "WARNING: DR is not cert-pinned (cdhash churn expected)" >&2
echo "Built $APP"

# Opt-in only: runs only when --notarize was passed (BAT_NOTARY_PROFILE must also be set).
if [[ "$NOTARIZE" == "1" ]]; then
  echo "== notarize (opt-in) =="
  if [[ -z "${BAT_NOTARY_PROFILE:-}" ]]; then
    echo "ERROR: notarization requested but BAT_NOTARY_PROFILE is not set." >&2
    echo "  One-time owner setup (interactive; credentials stay in your keychain, never in this repo):" >&2
    echo "    DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer} xcrun notarytool store-credentials bat-notary" >&2
    echo "  Then re-run: BAT_NOTARY_PROFILE=bat-notary ./build.sh --notarize" >&2
    exit 1
  fi
  case "$SIGNED_IDENTITY" in
    "Developer ID Application:"*) ;;
    *) echo "ERROR: notarization requires a Developer ID Application identity (resolved: '$SIGNED_IDENTITY')." >&2; print_dev_id_help; exit 1 ;;
  esac
  if ! xcrun --find notarytool >/dev/null 2>&1; then
    echo "ERROR: notarytool not found via xcrun (DEVELOPER_DIR=${DEVELOPER_DIR:-<default>}); install Xcode or set DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer" >&2; exit 1
  fi
  ZIPDIR="$(mktemp -d "${TMPDIR:-/tmp}/bat-notarize.XXXXXX")"
  ZIP="$ZIPDIR/BAT.zip"
  trap 'rm -rf "$ZIPDIR"' EXIT
  ditto -c -k --keepParent "$APP" "$ZIP"
  if ! xcrun notarytool submit --wait --keychain-profile "$BAT_NOTARY_PROFILE" "$ZIP"; then
    echo "ERROR: notarytool submit failed. Check the keychain profile exists (create it with 'xcrun notarytool store-credentials $BAT_NOTARY_PROFILE'), the Developer ID identity is valid, and you are online. Profile contents are never printed." >&2
    exit 1
  fi
  xcrun stapler staple "$APP"
  xcrun stapler validate "$APP"
  echo "Notarized + stapled: $APP"
fi

if [[ "$INSTALL" == "1" ]]; then
  launchctl bootout "gui/$(id -u)/com.bat.app" 2>/dev/null || true  # stop running instance so cp -R doesn't clash
  # Atomic swap: stage beside the target, rename over, keep old as backup
  # until the new one is in place (audit M5 — never leave no app behind).
  rm -rf /Applications/BAT.app.new /Applications/BAT.app.old
  cp -R "$APP" /Applications/BAT.app.new
  mv /Applications/BAT.app /Applications/BAT.app.old 2>/dev/null || true
  if ! mv /Applications/BAT.app.new /Applications/BAT.app; then
    echo "error: atomic install swap failed; restoring previous app" >&2
    mv /Applications/BAT.app.old /Applications/BAT.app 2>/dev/null || true
    exit 1
  fi
  rm -rf /Applications/BAT.app.old
  mkdir -p -m 0700 "$HOME/Library/Logs/BAT" "$HOME/Library/LaunchAgents"
  # Primary-hold sudoers rule (Insomnia-style): exactly two pmset commands.
  # visudo-checked before install; refreshed only when content differs (audit L5).
  tmp=$(mktemp); sed "s|__USER__|$USER|g" Resources/bat.sudoers > "$tmp"
  if sudo visudo -cf "$tmp" >/dev/null 2>&1; then
    if [ ! -f /etc/sudoers.d/bat ] || ! sudo cmp -s "$tmp" /etc/sudoers.d/bat; then
      if sudo install -o root -g wheel -m 0440 "$tmp" /etc/sudoers.d/bat; then echo "Installed pmset sudoers rule"; else echo "Warning: could not install sudoers rule (selector-12 fallback only)"; fi
    fi
  else
    echo "Warning: sudoers rule failed visudo check; not installed" >&2
  fi
  rm -f "$tmp"
  [ -f "$HOME/Library/Logs/Sentinel/events.jsonl" ] && [ ! -f "$HOME/Library/Logs/BAT/events.jsonl" ] && mv "$HOME/Library/Logs/Sentinel/events.jsonl" "$HOME/Library/Logs/BAT/events.jsonl" || true
  [ -f "$HOME/Library/Logs/Bat/stdout.log" ] && [ ! -f "$HOME/Library/Logs/BAT/stdout.log" ] && mv "$HOME/Library/Logs/Bat/stdout.log" "$HOME/Library/Logs/BAT/stdout.log" || true
  [ -f "$HOME/Library/Logs/Bat/stderr.log" ] && [ ! -f "$HOME/Library/Logs/BAT/stderr.log" ] && mv "$HOME/Library/Logs/Bat/stderr.log" "$HOME/Library/Logs/BAT/stderr.log" || true
  sed "s|/Users/USER|$HOME|g" Resources/com.bat.app.plist > "$HOME/Library/LaunchAgents/com.bat.app.plist"
  launchctl bootout "gui/$(id -u)/com.bat.app" 2>/dev/null || true
  launchctl bootout "gui/$(id -u)/com.sentinel.app" 2>/dev/null || true
  rm -f "$HOME/Library/LaunchAgents/com.sentinel.app.plist"
  launchctl bootstrap "gui/$(id -u)" "$HOME/Library/LaunchAgents/com.bat.app.plist"
  sleep 2
  if launchctl print "gui/$(id -u)/com.bat.app" 2>/dev/null | grep -q "state = running"; then
    echo "Installed /Applications/BAT.app + LaunchAgent (running)."
  else
    echo "Warning: com.bat.app not running after bootstrap; check ~/Library/Logs/BAT/stderr.log"
  fi
fi
