#!/bin/bash
# Package BAT.app into a compressed, read-only DMG (drag-to-install).
# NOTE: arm64-only — this DMG is built on/for this arm64 Mac (binary from ./build.sh); not universal/Intel.
# Default: rebuild from current sources via ./build.sh (never silently package
# a stale BAT.app), verify the app binary matches .build/release/BAT, sign
# app+DMG when a codesigning identity resolves, else warn LOUDLY (unsigned).
# Usage:
#   ./scripts/make-dmg.sh
#   SKIP_BUILD=1 ./scripts/make-dmg.sh          # reuse existing BAT.app; freshness stamp required (fails closed unless BAT_ALLOW_UNVERIFIED_APP=1)
#   BAT_DMG_OUT=dist/BAT.dmg ./scripts/make-dmg.sh
set -euo pipefail
cd "$(dirname "$0")/.."

# Same toolchain default as build.sh (./build.sh also does this; needed here
# for xcrun stapler when preserving an already-stapled app).
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

# arm64-only pipeline (audit L2): refuse host-arch surprises.
[[ "$(uname -m)" == "arm64" ]] || { echo "error: this DMG pipeline is arm64-only (uname -m = $(uname -m))" >&2; exit 1; }

DMG_OUT="${BAT_DMG_OUT:-dist/BAT.dmg}"

if [[ "${SKIP_BUILD:-0}" != "1" ]]; then
  ./build.sh
else
  echo "SKIP_BUILD=1: reusing existing BAT.app (explicit opt-out of rebuild)"
fi

[[ -d BAT.app ]] || { echo "error: BAT.app not found (run ./build.sh first)" >&2; exit 1; }

# Resolve signing identity with the same semantics as build.sh: default local
# identity, explicit BAT_SIGN_IDENTITY hard-fails when missing, otherwise the
# DMG is produced UNSIGNED (the app inside is only ad-hoc signed by build.sh).
IDENTITY="${BAT_SIGN_IDENTITY:-BAT Local Signing}"
SIGN_EXTRA=""; DMG_EXTRA=""
case "$IDENTITY" in
  "Developer ID Application:"*) SIGN_EXTRA="--options runtime --timestamp"; DMG_EXTRA="--timestamp" ;;
esac
SIGNED=0
if security find-identity -p codesigning 2>/dev/null | grep -q "$IDENTITY"; then
  SIGNED=1
elif [[ -n "${BAT_SIGN_IDENTITY:-}" ]]; then
  echo "ERROR: BAT_SIGN_IDENTITY='$IDENTITY' not found in keychain; refusing to package" >&2; exit 1
fi

mkdir -p "$(dirname "$DMG_OUT")"

STAGE="$(mktemp -d "${TMPDIR:-/tmp}/bat-dmg.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT

# Verify BAT.app was assembled from the current .build/release/BAT. codesign
# rewrites the executable (bundle signing also changes load commands/CD), so a
# raw post-sign hash can never match; build.sh stamps the pre-sign SHA-256 in
# .build/BAT-built.sha256 instead. Compare that stamp with the current
# .build/release/BAT hash and print both sizes/timestamps/hashes; the strict
# codesign verify below then proves the app was not altered after signing.
# Refuse a stale mismatch.
echo "== verify packaged binary matches .build/release/BAT =="
if [[ -f .build/release/BAT && -f .build/BAT-built.sha256 ]]; then
  BUILT_HASH="$(awk '{print $1}' .build/BAT-built.sha256)"
  SRC_HASH="$(shasum -a 256 .build/release/BAT | awk '{print $1}')"
  echo ".build/release/BAT         size=$(stat -f %z .build/release/BAT) mtime=$(stat -f %Sm -t '%Y-%m-%d %H:%M:%S' .build/release/BAT) sha256=$SRC_HASH"
  echo "BAT.app/Contents/MacOS/BAT size=$(stat -f %z BAT.app/Contents/MacOS/BAT) mtime=$(stat -f %Sm -t '%Y-%m-%d %H:%M:%S' BAT.app/Contents/MacOS/BAT) pre-sign-sha256(stamp)=$BUILT_HASH"
  [[ "$SRC_HASH" == "$BUILT_HASH" ]] || { echo "error: BAT.app was not assembled from current .build/release/BAT (stale artifact?) — refusing to package; rerun without SKIP_BUILD=1" >&2; exit 1; }
  echo "binary match: OK"
else
  echo "error: cannot verify BAT.app freshness (.build/release/BAT and/or .build/BAT-built.sha256 stamp missing) — refusing to package an unverified app. Rebuild without SKIP_BUILD=1, or set BAT_ALLOW_UNVERIFIED_APP=1 to override explicitly." >&2
  [[ "${BAT_ALLOW_UNVERIFIED_APP:-0}" == "1" ]] || exit 1
  echo "WARNING: packaging UNVERIFIED app (BAT_ALLOW_UNVERIFIED_APP=1)" >&2
fi

# DMG contents are exactly: BAT.app + Applications symlink.
cp -R BAT.app "$STAGE/BAT.app"
# Post-sign identity check (audit H1): on the unsigned path nothing re-signs
# the staged copy, so its CDHash must equal build.sh's stamp — a substituted
# binary inside BAT.app is caught here. (Signed path re-signs below.)
if [[ "$SIGNED" != "1" && -f .build/BAT-cdhash.txt ]]; then
  STAMPED_CD="$(tr -d '[:space:]' < .build/BAT-cdhash.txt)"
  STAGED_CD="$(codesign -dvv "$STAGE/BAT.app" 2>/dev/null | awk '/^CDHash=/{print $2}')"
  if [[ -n "$STAMPED_CD" && "$STAGED_CD" != "$STAMPED_CD" ]]; then
    echo "error: staged BAT.app CDHash ($STAGED_CD) != build stamp ($STAMPED_CD) — refusing to package substituted binary" >&2; exit 1
  fi
  echo "CDHash match: OK"
fi
ln -s /Applications "$STAGE/Applications"

if [[ "$SIGNED" == "1" ]]; then
  # Sign the staged app with the resolved identity unless it already carries a
  # valid staple (re-signing would invalidate the notarization ticket).
  if xcrun stapler validate -q "$STAGE/BAT.app" 2>/dev/null; then
    echo "app: already stapled — preserving signature/ticket"
  else
    echo "== codesign app with '$IDENTITY' =="
    # $SIGN_EXTRA word-splitting is intentional (empty, or the two flags above).
    codesign --force $SIGN_EXTRA --sign "$IDENTITY" --identifier com.bat.app "$STAGE/BAT.app"
  fi
else
  echo "WARNING: UNSIGNED DMG — no codesigning identity '$IDENTITY' found (see README signing setup). The app inside is only ad-hoc signed, so Gatekeeper WILL block it on other Macs. Packaging anyway." >&2
fi

echo "== codesign verify (staged app) =="
codesign --verify --strict "$STAGE/BAT.app"
echo "codesign: OK"

# Detach any stale mount of this volume first (audit L3).
for vol in /Volumes/BAT*; do
  [[ -d "$vol" ]] || continue
  hdiutil detach "$vol" -quiet 2>/dev/null || true
done

echo "== creating DMG: $DMG_OUT =="
hdiutil create -volname "BAT" -srcfolder "$STAGE" -ov -format UDZO "$DMG_OUT"

if [[ "$SIGNED" == "1" ]]; then
  echo "== codesign DMG with '$IDENTITY' =="
  # $DMG_EXTRA word-splitting is intentional (empty, or --timestamp for Developer ID).
  codesign --force $DMG_EXTRA --sign "$IDENTITY" "$DMG_OUT"
  codesign --verify "$DMG_OUT" && echo "DMG codesign: OK"
fi

# Notarization (opt-in): BAT_NOTARY_PROFILE names a keychain profile from
# `xcrun notarytool store-credentials`. Submits the signed DMG, waits, and
# staples the ticket so Gatekeeper accepts it offline on any Mac. Without
# it a Developer-ID-signed DMG still stops on first launch (right-click →
# Open works). Requires a Developer ID signature above (SIGNED=1).
if [[ -n "${BAT_NOTARY_PROFILE:-}" ]]; then
  if [[ "$SIGNED" != "1" ]]; then
    echo "ERROR: BAT_NOTARY_PROFILE set but the DMG is unsigned — refusing to notarize" >&2; exit 1
  fi
  echo "== notarytool submit (profile $BAT_NOTARY_PROFILE) =="
  xcrun notarytool submit "$DMG_OUT" --keychain-profile "$BAT_NOTARY_PROFILE" --wait
  echo "== stapling ticket =="
  xcrun stapler staple "$DMG_OUT"
  xcrun stapler validate "$DMG_OUT" && echo "notarization: OK"
fi

echo "== hdiutil verify =="
hdiutil verify "$DMG_OUT"

echo "== DMG =="
ls -lh "$DMG_OUT"
echo "DMG size: $(stat -f %z "$DMG_OUT") bytes"
echo "DMG SHA-256: $(shasum -a 256 "$DMG_OUT" | awk '{print $1}')"
if [[ "$SIGNED" != "1" ]]; then
  echo "WARNING: final DMG is UNSIGNED — Gatekeeper will block it on other machines" >&2
fi
echo "Done: $DMG_OUT"
