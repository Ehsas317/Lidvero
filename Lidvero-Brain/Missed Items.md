# Missed Items (explicit backlog)

Refreshed 2026-12-12 against HEAD `9d37d23` + working tree at refresh (recording wave uncommitted; tree was changing concurrently — re-grep before coding).

## P0 theft-safety

- [ ] Gate A full run + Gate B + chime-only week on owner M1 Pro + S24 (preliminary Gate A only — see Hardware Gates; nothing substitutes). Gate B still needs: lid-closed 5 min on AC **and** battery, plug/unplug matrix, loudness measured at 1 m, asleep ≤10 s after release. Chime-only week needs ≥50 real closures + 10 deliberate absent trials, UNKNOWN ≤2%. Blocks any siren ship claim (siren remains NO-SHIP).
- [ ] Progressive retry pacing + transient-UNKNOWN retry + grace log-only instrumentation (retry spacing still fixed 2.5 s in Detector — `interAttemptSleepSeconds`).
- [ ] Detector watchdog budget alignment: `watchdogSeconds` formula still excludes the confirm page / name-fallback headroom (P1-6 residue) — bound detector/confirm-page work on hardware.
- [ ] Detector cancellation wiring (Engine shouldContinue) — detector side done, Engine still passes nil.

## In-flight (uncommitted — do NOT call done)

- [ ] Recording/control wave: `AudioRecorder.swift` untracked; custom-siren + loud-siren changes in `Alarm.swift`, Telegram remote-control scaffolding (`RemoteCommand`, credential guards) in `Notify.swift`, recording/siren UI in `UI.swift` — all uncommitted at refresh. Design + settings keys landed (`e09ad0f`, `9d37d23`, below); implementation not committed, and `Engine.swift` has no `AudioRecorder`/`RemoteCommand` wiring yet (grep at refresh). Blocks DMG rebuild and any recording/remote-control claim.
- [ ] Innovation3 ChatGPT doc: `docs/INNOVATION3-CHATGPT.md` now exists but is **untracked** (written, not committed at refresh).
- [ ] Wave A selftests: present only in the uncommitted `main.swift` working tree at refresh — not landed/verified as committed tests. Blocks soak confidence (see also P1 item).

## P1 reliability

- [ ] Multi-notify implementation (ntfy+SMTP+Telegram simultaneously; single-enum dispatch today). Design exists: `docs/MULTI-NOTIFY-DESIGN.md`. Blocks honest per-channel delivery/redundancy claims.
- [ ] WaveA selftests — see In-flight above (dirty-tree only at refresh).
- [ ] Alarm snapshot/restore: journal `savedAudio` is written nil and AlarmPlayer exposes no restore-by-value API yet.
- [ ] CheckOutcome enum + NotifyOutcome enum (type-design #5/#6) — CheckOutcome is a struct today, NotifyOutcome absent.
- [ ] Alarm-ended notification hardening, monthly test-due badge, FileVault/Find My health rows.
- [ ] Onboarding implementation (spec exists; no UI flow yet).
- [ ] Health decay: time-decayed health text / "phone last seen" in status item.
- [ ] Stable signing cert creation (owner-pending) + locked-launch partition gate — `build.sh` support done (`2e32a5d`); `security find-identity` showed 0 valid codesigning identities at refresh, so the cert itself is **not** done. Blocks stable TCC/Keychain grants and locked-session launch evidence.

## Owner / deferred

- [ ] Revoke old `ehsassethi_bot` token in BotFather (owner action).
- [ ] DMG rebuild — `dist/Lidvero.dmg` (2026-12-12 20:59) is **STALE**: predates Wave A (`c033392`, 21:16) and the recording work; packaging script done `d2c7132`. Rebuild after recording wave lands.
- [ ] Screen-lock API probe in a real locked GUI session: `CGSessionCopyCurrentDictionary()` (`LidSleep.swift isScreenLocked()`) returned nil in the agent session at refresh, so Lidvero falls back to the lock-unconfirmed path (lid-open cancels WARNING; lock-confirm code landed `c033392`). Blocks trusting lock confirmation.
- [ ] SSID snapshot feature: probe only (`lidvero ssid` in `main.swift`, committed `720b887`); production snapshot into journal/notify pending.
- [ ] Windows W0 Bluetooth presence-probe spike (GO/NO-GO first; mapping doc done `bdb92c9`) — needs a Windows machine.
- pmset disablesleep fallback (build only if Gate B fails).
- SMAppService.agent single-mechanism migration.
- i18n (decouple enum display titles + Optional<Date> first if ever).

## Done (moved here 2026-12-12, with commit refs)

- [x] Idle-sleep assertion during episodes (PreventUserIdleSystemSleep) — `c033392`
- [x] Episode recovery journal (persist state/checkID/deadline/audio) + launch reconcile — `c033392`
- [x] Lock confirmation fallback: lid-open cancels WARNING when screen-lock unconfirmed — `c033392`
- [x] Unified `cleanup(episodeID:)` — `c033392`
- [x] Notify dedupe by episode ID + exponential backoff — `b616fd3` (episodeID/kind live `ed1745a`)
- [x] Notify queue salvage of individually-valid entries (chaos B1) — `b616fd3`
- [x] Stable signing support in `build.sh` — `2e32a5d` (cert creation remains above)
- [x] ntfy topic → Keychain + entropy guidance — `b616fd3`, `25b892d`
- [x] Single-instance flock hardening (per-user dir/AppSupport, O_NOFOLLOW, fstat trust) — `c99341d`, `47c4578`
- [x] Telegram bot notify channel + battery/power/startup alerts — `720b887` (LIVE on S24, owner-reported 2026-12-12: bot `bat_alerts_374228_bot`, token in macOS Keychain only, chat ID configured, live message received on the phone; battery-low/critical, unplug/plug and startup alerts in `Engine.swift`. Bot name/live receipt are owner-reported, not in repo. Multi-notify remains above)
- [x] Windows port signal mapping doc — `bdb92c9` (W0 spike remains above)
- [x] GUI crash fix — `c033392` (Wave A commit title; found by process chaos, below)
- [x] Chaos config suite 9/9 PASS — `689b647`; notify fuzz 40/40 PASS — `e3c71c6`
- [x] Process-chaos bugs fixed: `events.jsonl` log splicing (`66b5026`, O_APPEND atomic write) and GUI crash (`c033392`)
- [x] ntfy topic secure field + entropy validation + Generate button — `25b892d`
- [x] Rename stage 2 complete: Sentinel → Lidvero — `a525e71`
- [x] Apple-feel motion pass + R3 hardening (DEBUG-only env overrides, token-safe error strings, flock under Application Support) — `47c4578`
- [x] Docs landed: incident recording + Telegram remote control + custom siren design — `e09ad0f`; recording settings keys (`recordingEnabled`/`recordingMinutes`/`customSirenPath`) — `9d37d23` (implementation remains In-flight above)
