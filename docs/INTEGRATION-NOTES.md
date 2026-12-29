# Lidvero integration queue (from subagent audits + external reviews)

Living list — items land in the integration pass after in-flight fixers
(engine hardening, UI must-fix) complete. Check off with evidence.

## External reviews

- [ ] ChatGPT review persisted (docs/chatgpt-review.txt) — P0s: hardware-validate
      sleep hold; two-stage absence (fail → grace → confirm page → NOT_FOUND);
      crash-recovery journal + single-instance lock; protection-health indicator
      (never claim ARMED unverified); event-ID notify dedup + backoff;
      release gate = 100 clean lid-close cycles + fault injection.
- [ ] Claude review (pending ego round) — systems/edge-case focus.

## Persistence (docs-lookup verdict)

- [ ] Single mechanism: SMAppService.agent(plistName:) bundled plist
      (Contents/Library/LaunchAgents/com.lidvero.app.plist, BundleProgram
      Contents/MacOS/Lidvero, KeepAlive{SuccessfulExit,Crashed}, Throttle 10).
      Delete manual ~/Library/LaunchAgents install + SMAppService.mainApp toggle.
- [ ] Toggle writes: status-guarded idempotent register/unregister
      (AlreadyRegistered/JobNotFound = success); requiresApproval → alert +
      openSystemSettingsLoginItems(); toggle-off = unregister (terminates) — label honestly.
- [ ] Single-instance guard in main (exit 0 in second instance).
- [ ] sysadminctl parse: exact `screenLock delay is immediate`, tri-state unknown.
- [ ] build.sh: bootout label fix (com.lidvero.app, not com.sentinel.app), rm legacy plist.

## Power (perf audit)

- [ ] Delete UI 0.5s poll → Engine.changed() on transitions; gate dashboard refresh on popover shown; cache shield images.
- [ ] Lid poll: only if notification registration failed (else delete; optionally 5s).
- [ ] Alarm reapply: resolve built-in device once, cache ID; read-back verify.
- [ ] refreshArmed changed() only on flip; timer tolerance / drop redundant reapply.
- [ ] EventLog: cached fileURL/formatter + long-lived handle (or serial queue).
- [ ] Detector: cancellation between attempts (shouldContinue closure); serial detector queue.

## False-alarm intelligence (design agent)

1. Attempt-level logging + history confidence ("Last 10 checks: 9 FOUND") — display only.
2. Pre-siren confirm page at end of WARNING (FOUND cancels; UNKNOWN never upgrades).
3. Progressive pacing [2.5,5,8,8] gaps + timeout scale [0.6,1,1.6]; watchdog += gaps+margin; one transient-UNKNOWN retry.
4. Test-notification button + ntfy >7d reminder + unreachable-phone nag (Dashboard hint).
5. RSSI band labels (display only, never gate); test-page 3-page median.
6. Adaptive retries + recent-FOUND grace: LOG-ONLY in trial week; enforce only on data.

## Accessibility (a11y audit P0/P1)

- [ ] NSAccessibility announcement on warning/alarming/test/enroll/save-fail transitions.
- [ ] Dashboard Arm/Disarm button (keyboard/VoiceOver reachable; right-click-only today).
- [ ] Status text .labelColor (orange/red text fails AA); pill.drawsBackground=true.
- [ ] Larger-Text: preferredFont + multiline/fittingSize, Settings in scroll view (coordinate geometry pass).
- [ ] errorLabel actually populated + announced; Log initialFirstResponder + AX label.
- [ ] Guard label assignments (no churn); headings trait; Esc=Cancel; empty-log exists ✓.

## Type design (ranked refactors)

1. Settings clampedInt helper preserving absent-vs-0 guard (0 is legitimate); UI save() validates non-empty numerics before setters.
2. Watchdog = retries*timeout + (retries-1)*2.5 + margin; single UNKNOWN-siren policy helper (watchdog/wake/outcome).
3. FakeDetector empty-script → .unknown (never silent .found).
4. Engine hygiene: detector let (init-injected), Trigger enum used, shutdown invalidates timers + removes observer tokens.
5. CheckOutcome enum with associated values (found/notFound/unknown(reason)) + compat shims.
6. NotifyOutcome enum (.sent/.notConfigured/.failed(retryable)) replacing (Bool,String).
7. PhoneDetector retry loop → protocol extension; delete default-true overloads (explicit allowAlreadyConnected:).
8. Settings injectable UserDefaults (stop selftest polluting real prefs); freeze SMTP host/port constants in UI.
9. BluetoothAddress + PageTimeout value types.
10. Engine decomposition (inject Lid/Alarm/clock, drop dryRun) — defer, phased.

## UX copy (must-fix summary)

- Lidvero everywhere user-facing (kill Sentinel strings; stage-2 rename) — one vocabulary:
  Protection on/off, Siren on/chime only.
- Plain words: "Phone answered / Phone didn't answer / Couldn't check the phone";
  "Add your phone" not enrollment; "Test phone connection" not Test page;
  numeric labels without "Page"; RSSI → "Bluetooth signal" or remove from dashboard.
- Validation strings for empty address/topic/email before Save.

## i18n verdict: leave alone

- Only cheap step: decouple AlarmMode/NotifyMethod displayTitle from stable id;
  "never" sentinel → Optional<Date>. Do when touching Settings/UI anyway.

## CI/release gaps

- [ ] Unify executable name Lidvero (build.sh cp target, LaunchAgent, CFBundleExecutable).
- [ ] Version stamping in build.sh (PlistBuddy from git tag/SHA); plutil -lint both plists.
- [ ] Atomic install (stage to temp + swap; bootout com.lidvero.app; rm legacy plist).
- [ ] Signing: stable identity when available; notarization only if distributing.

## Stage-2 rename

- See docs/RENAME-STAGE2.md (copy-don't-delete migration; blanket sed THEN legacy literals;
  mv ~/sentinel → ~/lidvero last; re-grep is a hard gate).
