# External Reviews

Full transcripts: `docs/chatgpt-review.txt`, `docs/claude-review.txt`.

## ChatGPT verdict
Keep architecture. P0s: hardware-validate sleep hold; two-stage absence decision; crash-recovery journal + single-instance; explicit health indicator (never claim ARMED unverified); notify dedupe/backoff. Release gate: 100 clean lid-close cycles + fault injection.

## Claude verdict
"I wouldn't arm the siren yet." Four defeaters: idle sleep cutting episodes, power changes undoing wake, unverified lock stranding alarm, crash with lid closed.
Fix order: lock-confirm + recovery journal → idle assertion → Gate B with power changes → soak week.
Gates: Gate A 60 trials (60/60 FOUND, ≥20 after 30-min idle); Gate B 10×5min AC+battery at 1-min idle sleep; chime week ≥50 closures + 10 deliberate absent, UNKNOWN ≤2%.

## Expert consensus
Both reviewers + GitHub/Reddit research converge: trigger must be discrete (lid), sensor noisy (BT) only confirms; never siren on one miss; deterrence in seconds beats recovery; FileVault/Find My remain recovery layer.
