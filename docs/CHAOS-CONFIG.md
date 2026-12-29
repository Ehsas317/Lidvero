# CHAOS-CONFIG — config/data corruption results (Chaos Monkey 2)

Harness: `scripts/chaos-config.sh` · Binary: `.build/release/Lidvero` (`swift build -c release`)
Script exit code: **0 — 9 passed, 0 failed**. No bugs found; nothing in `Sources/` was modified.

## Isolation (env override only)

`$HOME` does **not** isolate on this macOS (27.2.1): cfprefsd serves `com.lidvero.app` by
domain regardless of client `$HOME`, and `NSHomeDirectory()` ignores `$HOME` (both
verified empirically in preflight). All runs therefore use the landed overrides:

- `LIDVERO_DEFAULTS_SUITE=com.lidvero.chaos2` — suite redirect; legacy migration skipped when set.
- `LIDVERO_LOG_DIR=/tmp/lidvero-chaos2-logs` — EventLog writes `$LIDVERO_LOG_DIR/events.jsonl`, dir auto-created.

Seeding touched only the `com.lidvero.chaos2` domain (`defaults write com.lidvero.chaos2 …`).
Real-suite integrity: SHA-256 of sorted `defaults read com.lidvero.app` dump before/after —
identical (`5f64abed…c79d`); real `events.jsonl` size+mtime also unchanged.
Cleanup: `defaults delete com.lidvero.chaos2` + logdir removed (verified post-run).

## Results

| Test                       | Verdict | Evidence / oracle                                                                                                                                                                                                       |
| -------------------------- | ------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| T0 isolation gate          | PASS    | chaos2 `status` → `(not enrolled)`, rc=0; real hash unchanged, else harness aborts                                                                                                                                      |
| T1 corrupt `pendingNotify` | PASS    | Garbage bytes (`-data` hex incl. NUL/0xFF) seeded; `selftest` rc=0, no crash; `pendingNotifyCorrupt` key present in chaos2 suite (queue quarantined + removed by `Notifier.queuedPayloadsLocked`)                       |
| T2 corrupt `events.jsonl`  | PASS    | Invalid JSON lines + 6 MB junk tail appended; `status`+`selftest` survive; rotation at 5 MB fired — current log 34 lines, 0 invalid; backup `events.jsonl.1` retains 35-line valid head (rotation doesn't corrupt head) |
| T3 out-of-range settings   | PASS    | `retries=999, warningSeconds=-50, alarmSeconds=99999, batteryFloor=500, smtpPort=0, idleGuardMinutes=9999` → `status`+`selftest` rc=0 within timeout (`BATSettings` getters clamp on read)                              |
| T4 invalid enum strings    | PASS    | `notifyMethod=BOGUS-METHOD-XYZ`, `alarmMode=BOGUS-MODE-XYZ` → status prints `mode: Chime only (test week)` fallback, selftest rc=0                                                                                      |
| T5 address fuzz            | PASS    | `probe` ×6 (`""`, `ZZZ`, `::::`, 10k×`A`, unicode, embedded newline) all exit fast rc=1, no crash/hang (10 s timeout never hit); `enroll` ×3 garbage → `RESULT: rejected`, rc=1, nothing saved                          |
| T6 read-only log dir       | PASS    | `chmod 500 $LIDVERO_LOG_DIR` → `status`+`selftest` rc=0 (log failures swallowed / existing-file append still works); perms restored                                                                                         |
| T7 missing log dir         | PASS    | `rm -rf $LIDVERO_LOG_DIR` → recreated with `events.jsonl` on next run (selftest logging hits `createDirectory` in `EventLog.fileURL`)                                                                                       |
| FINAL real-state gate      | PASS    | Real `com.lidvero.app` hash + real `events.jsonl` stat unchanged; chaos2 domain + logdir cleaned                                                                                                                            |

## Bugs / notes (no fixes applied)

- **No failures found.** One observability nuance, not a bug: the `notifyMethod`
  fallback (`?? .none`) is not directly CLI-visible — `status` prints only
  `alarmMode`. T4 proves `alarmMode` fallback by output; `notifyMethod` fallback
  is proven by survival + code path, not by a printed value.
- T1 nuance: selftest re-enqueues a valid payload after quarantine, so
  `pendingNotify` exists again afterwards — the `pendingNotifyCorrupt` key is
  the correct assertion, which is what the harness checks.
- T5 scope: only invalid-format addresses were used (no real device paging, per
  constraints). Valid-format-but-absent addresses would enter the 20-page probe
  loop and be killed by the 10 s timeout — not exercised here.
- Not exercised: GUI app path under the overrides (only CLI `status`/`selftest`/
  `probe`/`enroll`), and Keychain-backed send paths (SMTP password / Telegram
  token) — untouched by design (no `security` writes; app reads only).
