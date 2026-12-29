# CHAOS-PROCESS -- Chaos Monkey 1 (process/state chaos, Mac-side)

- Date (UTC): 2026-12-12T17:57:13Z
- Errata (2026-12-13): quoted `status` output below predates the
  `sleepDisabled:`/`pmset rule:` lines; treat it as historical, not golden.
- Binary: `/Users/apple/lidvero/.build-chaos/debug/Lidvero`
- Isolation: `LIDVERO_DEFAULTS_SUITE=com.lidvero.chaos1 LIDVERO_LOG_DIR=/tmp/lidvero-chaos1-logs` on every Lidvero invocation
- Pre-existing Lidvero processes at start: 0 (`pgrep -x Lidvero`)
- Real state mutated during run: no
- Real com.lidvero.app defaults-export sha256 before/after: `afba1239eb21054426c37458c303038cc41af496abe8ff033257990b83ad91e3` / `afba1239eb21054426c37458c303038cc41af496abe8ff033257990b83ad91e3`
- Real plist sha256 before/after: `060d4e274df4cda15bee55722266839d41dfdf009414d3ab503126443f3f00a6` / `060d4e274df4cda15bee55722266839d41dfdf009414d3ab503126443f3f00a6`
- Real events sha256 before/after: `7bec073d10015d8c40c805201a304def4d5c377b857017136eca830d6ce3ab63` / `a49519e05b098b6815285ae209a9ab9fefe394bedc84b6b1574b0e2acbb216c5`
- Real events guard: real events.jsonl grew by 1231 bytes of non-chaos appends (owner Lidvero running; prefix intact, no selftest/notify_queue markers)
- Real pmset journal before/after: `absent` / `absent`
- Phone touched: **no** (no adb/Bluetooth; probes used invalid addresses only)

## Isolation gate

PASS. Sentinel probe: seeded chaos1 phoneAddress DE:AD:BE:EF:00:01 and chaos-env `status` printed it (binary honors LIDVERO_DEFAULTS_SUITE). Chaos-env `status` output: `Phone added: (not enrolled);lid:      open;Protection hold: clear (registry — app must also be running);external: none;mode:     Chime only (test week);` Real defaults-export/plist/events/journal sha256 unchanged across the gate (suite export before/after: `afba1239eb21054426c37458c303038cc41af496abe8ff033257990b83ad91e3` / `afba1239eb21054426c37458c303038cc41af496abe8ff033257990b83ad91e3`); `defaults read com.lidvero.chaos1 phoneAddress` empty (suite separate from real `com.lidvero.app`).

## Results

| Test | Verdict | Detail |
|---|---|---|
| T0 | PASS | env isolation holds: sentinel probe honored LIDVERO_DEFAULTS_SUITE, chaos status (not enrolled), chaos1 suite separate (no phoneAddress), real suite-export/plist/events/journal hashes unchanged |
| T1 | PASS | 3 rapid GUI spawns -> 1 survivor (kill-9'd), losers exited: 78404:0 78405:0 ; relaunch alive, status sane; pgrep Lidvero=1 |
| T2 | PASS | kill -9 mid-probe (00:11:22:33:44:55) -> exit=137, process gone (no orphan), next status sane |
| T3 | PASS | selftest x20 rapid sequential: all exit 0 within 30s each |
| T4 | PASS | 3 rounds x 5 parallel selftests: no timeouts/signal-deaths (exits: r1/79109:1 r1/79110:1 r1/79111:1 r1/79112:0 r1/79113:0 r2/79144:1 r2/79145:0 r2/79146:0 r2/79147:1 r2/79148:1 r3/79170:1 r3/79171:1 r3/79172:0 r3/79173:1 r3/79174:1); chaos events.jsonl JSONL valid this run: 5643 lines, 0 invalid; 10/15 exited 1 on expect failures — shared forced-selftest-domain artifact (see Bugs), not log corruption |
| T5 | PASS | SIGTERM prompt-exit, lock freed (relaunch alive); SIGINT per AppKit default (prompt or ignored), TERM-after-INT prompt — see detail; TERM:exit=143; relaunch-after-TERM:alive; INT:ignored(AppKit-default,still-alive); TERM-after-INT:exit=143; relaunch-after-INT:alive; |
| T6 | PASS | fuzz args: no signal deaths, no hangs; noargs:still-running(GUI,no-crash); status-extra:exit=0; help-extra:exit=0; ssid-10k:exit=0; unknown-10k:exit=2; unknown:exit=2; probe-empty:exit=1; probe-noaddr:exit=1; ssid:exit=0; status:exit=0; |
| T7 | PASS | real com.lidvero.app defaults-export sha256 unchanged before=afba1239eb21054426c37458c303038cc41af496abe8ff033257990b83ad91e3 after=afba1239eb21054426c37458c303038cc41af496abe8ff033257990b83ad91e3; real plist + pmset journal hashes unchanged; real events.jsonl grew by 1231 bytes of non-chaos appends (owner Lidvero running; prefix intact, no selftest/notify_queue markers) |

## Bugs / repro

NOTE (concurrent-selftest artifact, Sources): 10/15 parallel selftests exited 1 with expect failures (e.g. 'Flush retries only the failed channel — retried=[]') while chaos events.jsonl stayed valid (5643 lines, 0 invalid). Cause: selftest() forces ONE shared domain (com.lidvero.app.selftest, wiped on start) for every process, so concurrent selftests wipe/steal each other's notify queue; sequential selftest x20 passes. Not events corruption. Fix direction (Sources): per-process forced domain (pid/UUID suffix) or drop wipe-on-start (unique episodeIDs already isolate sequential runs). Repro: 5x parallel env LIDVERO_DEFAULTS_SUITE=com.lidvero.chaos1 LIDVERO_LOG_DIR=/tmp/lidvero-chaos1-logs Lidvero selftest.


## How to run

`swift build --scratch-path /Users/apple/lidvero/.build-chaos` once (DEBUG; a stale binary fails T0), then `scripts/chaos-process.sh` (optional overrides: `LIDVERO_BIN=<debug path>`, `LIDVERO_SCRATCH_PATH=<dir>`). Trap cleanup kills only spawned PIDs, `defaults delete com.lidvero.chaos1`, and removes `/tmp/lidvero-chaos1-logs`.
