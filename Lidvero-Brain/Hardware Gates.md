# Hardware Gates

Owner-only steps (M1 Pro + S24). Scripts: `scripts/gate-run.sh`, `docs/MANUAL-QA.md`.

## Gate A — detection

20-60 trials per condition: phone beside/locked, locked+idle 30min+, pocket/bag, next room (record), out of range, BT off.
Pass: ≥19/20 (Claude: 60/60) in first three; 0/20 out-of-range/BT-off; usual time <5s.
Disconnect audio/HFP first — already-connected counts FOUND and ruins trials.

## Gate B — sleep hold

Battery, no external display: close lid 5 min on AC and on battery, log every second 60s+, sound checks, loudness at 1 m. Repeat AC↔battery plug/unplug matrix while closed.
Pass: no gaps, audible siren, sleeps ≤10s after release. `AppleClamshellCausesSleep==false` is a hint, NOT proof.

## Chime-only week

≥50 real closures + 10 deliberate absent trials. Fail on false NOT_FOUND, missed closure, no terminal log, unexplained sleep, awake-after-release, unrestored audio. UNKNOWN ≤2% explained. Cross-count vs `pmset -g log`.

## Evidence so far (2026-12-12)

Preliminary only — Gate A is **not passed**, and Gate B / the chime-only week have not run. Do not read the numbers below as a gate pass.

- S24 enrolled: `A0:1B:9E:4C:6C:7B`.
- Gate A preliminary, beside-real: **5/5 timed pages FOUND, median 2.43s** (evidence: `~/gateA-beside-20261212-210750.txt`). The other 15 lines in that file are `FOUND (already connected)` and are **invalid trials**, not passes — the probe leaves an ACL connection up, so trailing trials can report "already connected"; they must be excluded.
- Gate A preliminary, BT-off: **0/20 FOUND** (evidence: `~/gateA-btoff-20261212-210952.txt`) — meets the 0/20 bar for that one condition in this run; Gate A overall is **not passed**.
- Caveats: screen-off/locked condition **NOT confirmed** (beside-real was not a verified screen-off run); already-connected/ACL contamination above (disconnect audio/HFP first); USB tether interference caveat applies to the preliminary runs (owner-reported).
- Not yet evidence: locked+idle 30min+, pocket/bag, next room, and full out-of-range counts at the pass bars above; Gate B; chime-only week.
