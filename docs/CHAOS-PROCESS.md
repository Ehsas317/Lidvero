# CHAOS-PROCESS -- Chaos Monkey 1 (process/state chaos, Mac-side)

- Date (UTC): 2026-12-12T15:41:35Z
- Binary: `/Users/apple/bat/.build/debug/BAT`
- Isolation: `BAT_DEFAULTS_SUITE=com.bat.chaos1 BAT_LOG_DIR=/tmp/bat-chaos1-logs` on every BAT invocation
- Pre-existing BAT processes at start: 0 (`pgrep -x BAT`)
- Real state mutated during run: no
- Real plist sha256 before/after: `6428bd541a6dbf8b8df525542ee88e5c944afcd252276211a71d0d8a2dd6505b` / `6428bd541a6dbf8b8df525542ee88e5c944afcd252276211a71d0d8a2dd6505b`
- Real events sha256 before/after: `e2fe71e689e7cfac0363855b29b03ca326ba5741df04bc42fbc01fb12f667312` / `e2fe71e689e7cfac0363855b29b03ca326ba5741df04bc42fbc01fb12f667312`
- Real pmset journal before/after: `absent` / `absent`
- Phone touched: **no** (no adb/Bluetooth; probes used invalid addresses only)

## Isolation gate

PASS. Chaos-env `status` output: `Phone added: (not enrolled);lid:      open;Protection hold: clear (registry — app must also be running);external: none;mode:     Chime only (test week);` Real plist/events/journal sha256 unchanged across the gate; `defaults read com.bat.chaos1 phoneAddress` empty (suite separate from real `com.bat.app`).

## Results

| Test | Verdict | Detail |
|---|---|---|
| T0 | PASS | env isolation holds: chaos status (not enrolled), chaos1 suite separate (no phoneAddress), real plist/events/journal hashes unchanged |
| T1 | FAIL | survivors=0 (want 1), loser exits: 27038:0 27039:133 27040:0, relaunch/status check failed; pgrep BAT=0 logs=/tmp/bat-chaos1-logs/script-logs/t1-gui*.log |
| T2 | PASS | kill -9 mid-probe (00:11:22:33:44:55) -> exit=137, process gone (no orphan), next status sane |
| T3 | PASS | selftest x20 rapid sequential: all exit 0 within 30s each |
| T4 | FAIL | parallel selftest (3 rounds x 5) exits: r1/28065:0 r1/28066:0 r1/28067:0 r1/28069:0 r1/28072:0 r2/28091:0 r2/28092:0 r2/28094:0 r2/28096:0 r2/28098:0 r3/28122:0 r3/28123:0 r3/28125:0 r3/28126:0 r3/28129:0; 1095 lines, 6 invalid; logs=/tmp/bat-chaos1-logs/script-logs/t4-r*-selftest-*.txt |
| T5 | FAIL | GUI signal handling problem; TERM:GUI-not-alive-at-start; INT:GUI-not-alive-at-start; logs=/tmp/bat-chaos1-logs/script-logs/t5-gui-*.log |
| T6 | FAIL | fuzz failures: noargs:exit=133(want still-running); status-extra:exit=0; help-extra:exit=0; ssid-10k:exit=0; unknown-10k:exit=2; unknown:exit=2; probe-empty:exit=1; probe-noaddr:exit=1; ssid:exit=0; status:exit=0; logs=/tmp/bat-chaos1-logs/script-logs/t6-*.txt |
| T7 | PASS | real com.bat.app plist + real events.jsonl + pmset journal hashes unchanged across entire run |

## Bugs / repro

BUG (GUI launch crash, deterministic): bare-binary GUI launch (BAT with no args; debug and release) exits 133 (SIGTRAP) within ~1s with empty stderr, every launch (T1: 0 of 3 spawns survive -- flock losers exit 0 'already running', spawn exits: 27038:0 27039:133 27040:0; T5 GUI-not-alive; T6 noargs exit=133). Crash report ~/Library/Logs/DiagnosticReports/BAT-*.ips: EXC_BREAKPOINT/SIGTRAP, faulting frame swift_unknownObjectRelease in Engine.isOnACPower() (Engine.swift:742; suspected over-release: takeRetainedValue() on IOPSGetPowerSourceDescription result, which is borrowed/unowned unlike the two Copy-rule calls) via Engine.start() Engine.swift:71 <- AppDelegate.applicationDidFinishLaunching main.swift:274. Repro: BAT_DEFAULTS_SUITE=com.bat.chaos1 BAT_LOG_DIR=/tmp/bat-chaos1-logs timeout 5 .build/debug/BAT; echo $? -> 133. CLI paths unaffected (selftest uses dryRun engines, skips Engine.start).
BUG (concurrent events.jsonl corruption, intermittent): parallel selftests (3 rounds x 5) exit 0 but chaos events.jsonl has invalid JSON line(s): 1095 lines, 6 invalid; first invalid line: \`4823-B74C-5DBC2FD546B0"}\`. Cause: EventLog.log uses a per-process NSLock + FileHandle seekToEnd/write (not O_APPEND), so concurrent processes overwrite each other's line heads (splice). Repro: repeated rounds of 5x parallel BAT selftest under BAT_LOG_DIR, then python3 json.loads per line. Fix direction: O_APPEND single-write per line and/or inter-process flock.


## How to run

`swift build` once, then `scripts/chaos-process.sh` (optional override: `BAT_BIN=<path>`). Trap cleanup kills only spawned PIDs, `defaults delete com.bat.chaos1`, and removes `/tmp/bat-chaos1-logs`.
