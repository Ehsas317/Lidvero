# Tasks

## Done (2026-12-12 feature pack, selftest green)

- [x] Settings/Notify: suite `com.bat.app` + legacy migration, Keychain legacy fallback, Shell fixes, queue quarantine
- [x] Detector: multi-address, name-request fallback, cancellation hook, FakeDetector empty→UNKNOWN
- [x] Engine: snooze/panic/test-notify, confirm-page, power-disconnect + idle guards, recent-summary history, didSet changed()
- [x] Alarm/Lid: verify-or-fail siren, cached device, WAV size/atomic, poll fallback-only, release read-back
- [x] UI: poll removed, Arm/Sound-alarm/Snooze/Test-notify row, announcements, screen-lock status, Keychain error surface, SMAppService idempotent
- [x] main/Package: selftest deadlock fix, single-instance flock, SwiftUI→CoreGraphics linker
- [x] Build: installer ordering, version stamp, plist lint, BAT.icns wired, pmset fallback sudoers step (`Resources/bat.sudoers`)
- [x] Insomnia study implemented as fallback-only hybrid in LidSleep.swift
- [x] Integration build: `swift build` complete, `selftest` all PASS (verified 2026-12-12)
- [x] Docs: RECOVERY-DESIGN, EXTERNAL-SYNTHESIS, INNOVATION-GROK, ROADMAP/MANUAL-QA Claude gates

## In flight

- [ ] Innovation consult: Claude+ChatGPT agent (ego-browser) — docs/INNOVATION-CLAUDE-CHATGPT.md pending
- [ ] Red-team audit on muse-ember-1.1-free#max — docs/REDTEAM-AUDIT.md pending (first run returned empty, re-dispatched)
- [ ] Telegram bot notify channel (Settings/Notify/UI agents in flight 2026-12-12)
- [ ] Recording + control wave: opt-in default-off incident recording (Telegram `sendAudio`) + armed-only, chat-whitelisted Telegram remote control — in flight 2026-12-12

## Next (owner-approved blanket: change anything)

- [ ] Recovery journal + PreventUserIdleSystemSleep assertion + lock-confirm fallback code (per RECOVERY-DESIGN §1-7)
- [ ] Security deltas: flock per-user tempdir+O_NOFOLLOW, ntfy topic→Keychain+entropy, stable signing identity in build.sh
- [ ] Grok Top-5 quick wins: time-decayed health text in status item, pre-confirm burst toggle (chime-week gated)
- [ ] Stage-2 rename (`~/bat`, Sources/BAT, BAT binary) per docs/RENAME-STAGE2.md
- [ ] `./build.sh install`, verify LaunchAgent + menu-bar app
- [ ] Owner Gate A/B + chime-only week; only then enable siren
