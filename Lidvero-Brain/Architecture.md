# Architecture

Single SwiftPM executable, 8 source files (pre-rename `Sources/Sentinel/` → stage-2 `Sources/Lidvero/`):

| File | Owns |
|---|---|
| `LidSleep.swift` | IOPMrootDomain clamshell events + poll fallback, selector-12 hold, external-display docked skip, display-reconfig, lock/sleep actions |
| `Detector.swift` | Bluetooth Classic page by address, result classification, retries, multi-address, name-request fallback |
| `Engine.swift` | @MainActor state machine, generation-guarded checks, watchdog, warning/alarm, snooze/panic/idle-guard/power triggers |
| `Alarm.swift` | two-tone WAV siren, CoreAudio built-in forcing + verify/restore |
| `Notify.swift` | ntfy web push + Gmail SMTP (implicit TLS 465, Keychain app password), persisted queue |
| `Settings.swift` | UserDefaults suite `com.lidvero.app` (+ legacy migration), Keychain, JSONL EventLog, Shell |
| `UI.swift` | AppKit NSStatusItem popover dashboard, Settings window, Log window |
| `main.swift` | CLI (probe/enroll/selftest/status) + GUI bootstrap, single-instance flock |

## Key invariants
- Selector-12 hold reset unconditionally at launch (kernel state survives process death).
- Hold re-applied on wake, power change, lid open, timer; released + `pmset sleepnow` after checks.
- Notifications are fire-and-forget: never block WARNING/siren.
- Siren audio state saved before forcing; restore verified.
