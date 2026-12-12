# CHAOS-PROCESS -- Chaos Monkey 1 (process/state chaos, Mac-side)

- Date (UTC): 2026-12-12T15:30:49Z
- Binary: `/Users/apple/bat/.build/release/BAT`
- Fake HOME: `/tmp/bat-chaos1-home` (created fresh, removed by trap on exit)
- Pre-existing BAT processes at start: 0 (`pgrep -x BAT`)
- Real state mutated during run: no
- Real plist sha256 before/after: `1e84b4e89ac553d45f5418d0d38e2dea1cb96ad77c9bd7936bbeee925de5b560` / `1e84b4e89ac553d45f5418d0d38e2dea1cb96ad77c9bd7936bbeee925de5b560`
- Real events sha256 before/after: `e2fe71e689e7cfac0363855b29b03ca326ba5741df04bc42fbc01fb12f667312` / `e2fe71e689e7cfac0363855b29b03ca326ba5741df04bc42fbc01fb12f667312`
- Phone touched: **no** (no adb/Bluetooth; probes used invalid addresses only)

## Isolation gate

FAIL: fake-HOME status did NOT show '(not enrolled)' (real suite leaked through cfprefsd); Fake-HOME status output was: `Phone added: AA:BB:CC:DD:EE:FF;lid:      open;Protection hold: clear (registry — app must also be running);external: none;mode:     Chime only (test week);` Root cause on this macOS: `NSHomeDirectory()` and cfprefsd suite defaults resolve via the passwd home, ignoring $HOME (verified: HOME=/tmp/bat-chaos1-home swift -e prints NSHomeDirectory=/Users/apple and reads the real suite). EventLog path ($HOME/Library/Logs/BAT via FileManager libraryDirectory) likewise resolves to the real home. No passwordless sudo for a test-user workaround.

## Results

| Test | Verdict | Detail |
|---|---|---|
| T0 | FAIL | ISOLATION DOES NOT HOLD -> T1-T6 skipped (running them would write real settings/logs). Problems: fake-HOME status did NOT show '(not enrolled)' (real suite leaked through cfprefsd);  |
| T1 | SKIP | not run: isolation gate T0 failed (would touch real settings) |
| T2 | SKIP | not run: isolation gate T0 failed |
| T3 | SKIP | not run: isolation gate T0 failed (selftest writes real suite/logs under fake HOME) |
| T4 | SKIP | not run: isolation gate T0 failed (fake-HOME events.jsonl would be the real log) |
| T5 | SKIP | not run: isolation gate T0 failed (GUI Engine writes real suite/logs) |
| T6 | SKIP | not run: isolation gate T0 failed (status/ssid under fake HOME still read real suite; no-args case spawns GUI) |

## Bugs / repro

BUG (isolation, blocks chaos suite): with `HOME=/tmp/bat-chaos1-home`, `BAT status` prints the REAL enrolled phone from suite `com.bat.app` instead of `(not enrolled)`, and the fake HOME stays empty. Repro: (1) enrol/selftest once under real HOME so suite `com.bat.app` holds phoneAddress (selftest writes AA:BB:CC:DD:EE:FF, WARNING=1 etc.); (2) `mkdir -p /tmp/bat-chaos1-home && HOME=/tmp/bat-chaos1-home .build/release/BAT status` -> expected `(not enrolled)`, actual `Phone added: AA:BB:CC:DD:EE:FF`. Consequence: `selftest`/GUI under fake HOME would mutate the REAL suite and append to REAL ~/Library/Logs/BAT/events.jsonl. Fix direction (not applied, Sources untouched): honor an explicit env override (e.g. BAT_HOME / BAT_SUITE) for UserDefaults suite + EventLog dir, or document running under a dedicated macOS test user. Tests T1-T6 below are implemented but gated off until then.

## How to run

`scripts/chaos-process.sh` (optional override: `BAT_BIN=<path>`). Script spawns nothing unless the isolation gate passes; trap cleanup kills only its own PIDs and removes the fake HOME.
