# Decisions

## Spec §2 fixed requirements
One macOS app; no Android app; Bluetooth only for check/enroll; real lid state; local siren + phone notification + event log; UNKNOWN ≠ absent; no accounts/analytics/location/camera/mic; never keep lid-closed Mac awake longer than needed.

## Owner defaults (§11)
- Check on lid open: OFF (toggle exists).
- Re-check 60s after FOUND: SKIPPED.
- UNKNOWN policy: chime only (toggle exists).
- Alarm mode: chime-only first (one-week trial), then siren.

## Design choices
- Detection: Classic page by known address (no discovery). RSSI informational only, never gates.
- Sleep hold: undocumented selector 12 primary; `pmset disablesleep` fallback NOT implemented (proposal only).
- UI: AppKit not SwiftUI (CLT lacks SwiftUI macro plugin).
- Persistence: LaunchAgent KeepAlive{SuccessfulExit:false, Crashed:true} + SMAppService.mainApp toggle (idempotent) + single-instance flock. SMAppService.agent migration deferred.
- Rename: Sentinel→Lidvero stage 1 done (bundle/LaunchAgent/docs); stage 2 pending (dir, Sources/Lidvero, target/binary, strings) — see `docs/RENAME-STAGE2.md`.

## Verified facts
- Bluetooth addresses with colons, hyphens, or bare hex all parse via `IOBluetoothDevice(addressString:)` (tested 2026-12-12).
- Selector 12: kernel semantics support it; on-device Gate B on M1 Pro/macOS 27.2 still decisive.
