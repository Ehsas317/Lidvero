#!/bin/bash
# Package BAT.app into a compressed, read-only DMG (drag-to-install).
# NOTE: arm64-only — this DMG is built on/for this arm64 Mac (binary from ./build.sh); not universal/Intel.
# Usage:
#   ./scripts/make-dmg.sh
#   SKIP_BUILD=1 ./scripts/make-dmg.sh          # reuse existing BAT.app
#   BAT_DMG_OUT=dist/BAT.dmg ./scripts/make-dmg.sh
set -euo pipefail
cd "$(dirname "$0")/.."

DMG_OUT="${BAT_DMG_OUT:-dist/BAT.dmg}"

if [[ "${SKIP_BUILD:-0}" != "1" ]]; then
  ./build.sh
else
  echo "SKIP_BUILD=1: reusing existing BAT.app"
fi

[[ -d BAT.app ]] || { echo "error: BAT.app not found (run ./build.sh first)" >&2; exit 1; }

mkdir -p "$(dirname "$DMG_OUT")"

STAGE="$(mktemp -d "${TMPDIR:-/tmp}/bat-dmg.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT

# DMG contents are exactly: BAT.app + Applications symlink.
cp -R BAT.app "$STAGE/BAT.app"
ln -s /Applications "$STAGE/Applications"

echo "== codesign verify (staged app) =="
codesign --verify --strict "$STAGE/BAT.app"
echo "codesign: OK"

echo "== creating DMG: $DMG_OUT =="
hdiutil create -volname "BAT" -srcfolder "$STAGE" -ov -format UDZO "$DMG_OUT"

echo "== hdiutil verify =="
hdiutil verify "$DMG_OUT"

echo "== DMG =="
ls -lh "$DMG_OUT"
shasum -a 256 "$DMG_OUT"
echo "Done: $DMG_OUT"
