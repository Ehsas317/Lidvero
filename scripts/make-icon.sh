#!/bin/bash
# Regenerate Resources/Lidvero.iconset + Resources/Lidvero.icns from the 1024x1024 master
# (default: Resources/AppIcon1024.png; override with --source <png>).
# Requires only sips + iconutil (both ship with macOS; no Xcode needed).
# Idempotent: the iconset directory is rebuilt from scratch on every run.
set -euo pipefail
cd "$(dirname "$0")/.."

MASTER="Resources/AppIcon1024.png"
if [[ "${1:-}" == "--source" ]]; then
  [[ $# -eq 2 && -n "${2:-}" ]] || { echo "usage: $0 [--source <master.png>]" >&2; exit 2; }
  MASTER="$2"
elif [[ $# -gt 0 ]]; then
  echo "usage: $0 [--source <master.png>]" >&2; exit 2
fi

for tool in sips iconutil; do
  command -v "$tool" >/dev/null || { echo "error: '$tool' not found in PATH" >&2; exit 1; }
done
[[ -f "$MASTER" ]] || { echo "error: master icon not found: $MASTER" >&2; exit 1; }
W=$(sips -g pixelWidth  "$MASTER" | awk '/pixelWidth/{print $2}')
H=$(sips -g pixelHeight "$MASTER" | awk '/pixelHeight/{print $2}')
[[ "$W" == "1024" && "$H" == "1024" ]] || { echo "error: master must be 1024x1024, got ${W}x${H}: $MASTER" >&2; exit 1; }

ICONSET="Resources/Lidvero.iconset"
rm -rf "$ICONSET"
mkdir -p "$ICONSET"
gen() { sips -z "$2" "$2" "$MASTER" --out "$ICONSET/$1" >/dev/null; }
gen icon_16x16.png        16
gen "icon_16x16@2x.png"   32
gen icon_32x32.png        32
gen "icon_32x32@2x.png"   64
gen icon_128x128.png     128
gen "icon_128x128@2x.png" 256
gen icon_256x256.png     256
gen "icon_256x256@2x.png" 512
gen icon_512x512.png     512
gen "icon_512x512@2x.png" 1024

iconutil -c icns "$ICONSET" -o Resources/Lidvero.icns

echo "Master: $MASTER ($(stat -f %z "$MASTER" 2>/dev/null || stat -c %s "$MASTER") bytes)"
ls -l "$ICONSET" Resources/Lidvero.icns
