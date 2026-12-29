#!/bin/bash
# Package Lidvero.app into a compressed, read-only DMG (drag-to-install).
# NOTE: arm64-only — this DMG is built on/for this arm64 Mac (binary from ./build.sh); not universal/Intel.
# Default: rebuild from current sources via ./build.sh (never silently package
# a stale Lidvero.app), verify the app binary matches .build/release/Lidvero, sign
# app+DMG when a codesigning identity resolves, else warn LOUDLY (unsigned).
# Usage:
#   ./scripts/make-dmg.sh
#   SKIP_BUILD=1 ./scripts/make-dmg.sh          # reuse existing Lidvero.app; freshness stamp required (fails closed unless LIDVERO_ALLOW_UNVERIFIED_APP=1)
#   LIDVERO_DMG_OUT=dist/Lidvero.dmg ./scripts/make-dmg.sh
set -euo pipefail
cd "$(dirname "$0")/.."

# Same toolchain default as build.sh (./build.sh also does this; needed here
# for xcrun stapler when preserving an already-stapled app).
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

# arm64-only pipeline (audit L2): refuse host-arch surprises.
[[ "$(uname -m)" == "arm64" ]] || { echo "error: this DMG pipeline is arm64-only (uname -m = $(uname -m))" >&2; exit 1; }

DMG_OUT="${LIDVERO_DMG_OUT:-dist/Lidvero.dmg}"

if [[ "${SKIP_BUILD:-0}" != "1" ]]; then
  ./build.sh
else
  echo "SKIP_BUILD=1: reusing existing Lidvero.app (explicit opt-out of rebuild)"
fi

[[ -d Lidvero.app ]] || { echo "error: Lidvero.app not found (run ./build.sh first)" >&2; exit 1; }

# Resolve signing identity with the same semantics as build.sh: default local
# identity, explicit LIDVERO_SIGN_IDENTITY hard-fails when missing, otherwise the
# DMG is produced UNSIGNED (the app inside is only ad-hoc signed by build.sh).
IDENTITY="${LIDVERO_SIGN_IDENTITY:-Lidvero Local Signing}"
# Pre-rename fallback, same as build.sh (keeps existing grants stable).
if [[ -z "${LIDVERO_SIGN_IDENTITY:-}" ]] && ! security find-identity -p codesigning 2>/dev/null | grep -q "$IDENTITY" \
   && security find-identity -p codesigning 2>/dev/null | grep -q "Lidvero Local Signing"; then
  IDENTITY="Lidvero Local Signing"
fi
SIGN_EXTRA=""; DMG_EXTRA=""
case "$IDENTITY" in
  "Developer ID Application:"*) SIGN_EXTRA="--options runtime --timestamp"; DMG_EXTRA="--timestamp" ;;
esac
SIGNED=0
if security find-identity -p codesigning 2>/dev/null | grep -q "$IDENTITY"; then
  SIGNED=1
elif [[ -n "${LIDVERO_SIGN_IDENTITY:-}" ]]; then
  echo "ERROR: LIDVERO_SIGN_IDENTITY='$IDENTITY' not found in keychain; refusing to package" >&2; exit 1
fi

mkdir -p "$(dirname "$DMG_OUT")"

STAGE="$(mktemp -d "${TMPDIR:-/tmp}/lidvero-dmg.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT

# Verify Lidvero.app was assembled from the current .build/release/Lidvero. codesign
# rewrites the executable (bundle signing also changes load commands/CD), so a
# raw post-sign hash can never match; build.sh stamps the pre-sign SHA-256 in
# .build/lidvero-built.sha256 instead. Compare that stamp with the current
# .build/release/Lidvero hash and print both sizes/timestamps/hashes; the strict
# codesign verify below then proves the app was not altered after signing.
# Refuse a stale mismatch.
echo "== verify packaged binary matches .build/release/Lidvero =="
if [[ -f .build/release/Lidvero && -f .build/lidvero-built.sha256 ]]; then
  BUILT_HASH="$(awk '{print $1}' .build/lidvero-built.sha256)"
  SRC_HASH="$(shasum -a 256 .build/release/Lidvero | awk '{print $1}')"
  echo ".build/release/Lidvero         size=$(stat -f %z .build/release/Lidvero) mtime=$(stat -f %Sm -t '%Y-%m-%d %H:%M:%S' .build/release/Lidvero) sha256=$SRC_HASH"
  echo "Lidvero.app/Contents/MacOS/Lidvero size=$(stat -f %z Lidvero.app/Contents/MacOS/Lidvero) mtime=$(stat -f %Sm -t '%Y-%m-%d %H:%M:%S' Lidvero.app/Contents/MacOS/Lidvero) pre-sign-sha256(stamp)=$BUILT_HASH"
  [[ "$SRC_HASH" == "$BUILT_HASH" ]] || { echo "error: Lidvero.app was not assembled from current .build/release/Lidvero (stale artifact?) — refusing to package; rerun without SKIP_BUILD=1" >&2; exit 1; }
  echo "binary match: OK"
else
  echo "error: cannot verify Lidvero.app freshness (.build/release/Lidvero and/or .build/lidvero-built.sha256 stamp missing) — refusing to package an unverified app. Rebuild without SKIP_BUILD=1, or set LIDVERO_ALLOW_UNVERIFIED_APP=1 to override explicitly." >&2
  [[ "${LIDVERO_ALLOW_UNVERIFIED_APP:-0}" == "1" ]] || exit 1
  echo "WARNING: packaging UNVERIFIED app (LIDVERO_ALLOW_UNVERIFIED_APP=1)" >&2
fi

# DMG contents are exactly: Lidvero.app + Applications symlink.
cp -R Lidvero.app "$STAGE/Lidvero.app"
# Post-sign identity check (audit H1): on the unsigned path nothing re-signs
# the staged copy, so its CDHash must equal build.sh's stamp — a substituted
# binary inside Lidvero.app is caught here. (Signed path re-signs below.)
if [[ "$SIGNED" != "1" && -f .build/lidvero-cdhash.txt ]]; then
  STAMPED_CD="$(tr -d '[:space:]' < .build/lidvero-cdhash.txt)"
  STAGED_CD="$(codesign -dvv "$STAGE/Lidvero.app" 2>/dev/null | awk '/^CDHash=/{print $2}')"
  if [[ -n "$STAMPED_CD" && "$STAGED_CD" != "$STAMPED_CD" ]]; then
    echo "error: staged Lidvero.app CDHash ($STAGED_CD) != build stamp ($STAMPED_CD) — refusing to package substituted binary" >&2; exit 1
  fi
  echo "CDHash match: OK"
fi
ln -s /Applications "$STAGE/Applications"

if [[ "$SIGNED" == "1" ]]; then
  # Sign the staged app with the resolved identity unless it already carries a
  # valid staple (re-signing would invalidate the notarization ticket).
  if xcrun stapler validate -q "$STAGE/Lidvero.app" 2>/dev/null; then
    echo "app: already stapled — preserving signature/ticket"
  else
    echo "== codesign app with '$IDENTITY' =="
    # $SIGN_EXTRA word-splitting is intentional (empty, or the two flags above).
    codesign --force $SIGN_EXTRA --sign "$IDENTITY" --identifier com.lidvero.app "$STAGE/Lidvero.app"
  fi
else
  echo "WARNING: UNSIGNED DMG — no codesigning identity '$IDENTITY' found (see README signing setup). The app inside is only ad-hoc signed, so Gatekeeper WILL block it on other Macs. Packaging anyway." >&2
fi

echo "== codesign verify (staged app) =="
codesign --verify --strict "$STAGE/Lidvero.app"
echo "codesign: OK"

# Detach any stale mount of this volume first (audit L3).
for vol in /Volumes/Lidvero* /Volumes/Lidvero*; do
  [[ -d "$vol" ]] || continue
  hdiutil detach "$vol" -quiet 2>/dev/null || true
done

echo "== creating DMG: $DMG_OUT =="
hdiutil create -volname "Lidvero" -srcfolder "$STAGE" -ov -format UDZO "$DMG_OUT"

if [[ "$SIGNED" == "1" ]]; then
  echo "== codesign DMG with '$IDENTITY' =="
  # $DMG_EXTRA word-splitting is intentional (empty, or --timestamp for Developer ID).
  codesign --force $DMG_EXTRA --sign "$IDENTITY" "$DMG_OUT"
  codesign --verify "$DMG_OUT" && echo "DMG codesign: OK"
fi

# Notarization (opt-in): LIDVERO_NOTARY_PROFILE names a keychain profile from
# `xcrun notarytool store-credentials`. Submits the signed DMG, waits, and
# staples the ticket so Gatekeeper accepts it offline on any Mac. Without
# it a Developer-ID-signed DMG still stops on first launch (right-click →
# Open works). Requires a Developer ID signature above (SIGNED=1).
if [[ -n "${LIDVERO_NOTARY_PROFILE:-}" ]]; then
  if [[ "$SIGNED" != "1" ]]; then
    echo "ERROR: LIDVERO_NOTARY_PROFILE set but the DMG is unsigned — refusing to notarize" >&2; exit 1
  fi
  echo "== notarytool submit (profile $LIDVERO_NOTARY_PROFILE) =="
  xcrun notarytool submit "$DMG_OUT" --keychain-profile "$LIDVERO_NOTARY_PROFILE" --wait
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
