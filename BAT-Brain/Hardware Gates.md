# Hardware Gates

Owner-only steps (M1 Pro + S24). Scripts: `scripts/gate-run.sh`, `docs/MANUAL-QA.md`.

## Gate A — detection
20-60 trials per condition: phone beside/locked, locked+idle 30min+, pocket/bag, next room (record), out of range, BT off.
Pass: ≥19/20 (Claude: 60/60) in first three; 0/20 out-of-range/BT-off; usual time <5s.
Disconnect audio/HFP first — already-connected counts FOUND and ruins trials.

## Gate B — sleep hold
Battery, no external display: close lid, log every second 60s+, sound checks. Repeat AC↔battery plug/unplug while closed.
Pass: no gaps, audible siren, sleeps ≤10s after release. `AppleClamshellCausesSleep==false` is a hint, NOT proof.

## Chime-only week
≥50 real closures + deliberate absent trials. Fail on false NOT_FOUND, missed closure, no terminal log, unexplained sleep, awake-after-release, unrestored audio. UNKNOWN ≤2% explained. Cross-count vs `pmset -g log`.
