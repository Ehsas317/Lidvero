# Tasks

## In flight (file owners)
- [ ] Settings/Notify: suite migration, Keychain legacy fallback, Shell fixes, queue integrity
- [ ] Detector: multi-address + name-request fallback (done), cancellation wiring pending Engine
- [ ] Engine: snooze/panic/test-notify/history/confirm-page/power-trigger/idle-guard, didSet changed()
- [ ] Alarm/Lid: verify-or-fail audio, cached device, transport detection, WAV validation, poll fallback-only, release read-back
- [ ] UI: poll removal, Arm/Panic/Snooze/Test-notify buttons, announcements, screen-lock status, Keychain error surface
- [ ] main/Package: selftest deadlock fix, single-instance flock, linker cleanup
- [ ] Build/docs: installer ordering, version stamp, plist lint, README/design accuracy

## Then, sequentially
- [ ] Integration build + selftest green evidence
- [ ] Stage-2 rename (~/bat, Sources/BAT, BAT binary) per `docs/RENAME-STAGE2.md`
- [ ] `./build.sh install`, verify LaunchAgent + menu-bar app
- [ ] Recovery journal + idle assertion implementation (per RECOVERY-DESIGN)
- [ ] Owner Gate A/B + chime-only week
- [ ] Push to BAT repo, tag v1.0 after soak
