# Lidvero / Sentinel — Test Matrix & Missing Simulated Tests

Spec: `docs/Lidvero-design.md` §10 (lines 132–149). Harness under analysis:
`sentinel selftest` → `CLI.runSelftest()` in `Sources/Sentinel/main.swift:127-250`,
which drives `Engine` with `FakeDetector` (`Detector.swift:117-149`) in `dryRun` mode.
CI runs this harness on `macos-latest` (`.github/workflows/build.yml`, "Selftest" step),
so every simulated test specified below must be hardware-independent and must not
depend on the developer's persisted settings, displays, battery, or audio devices.

**Snapshot.** Read 2026-12-12 ~20:08–20:15 local, HEAD `bf46e7b` plus uncommitted
fixer edits to `Engine.swift` / `main.swift` / `UI.swift` (mtimes 20:08 / 20:08 / 20:11),
plus semantically neutral fixer edits to `LidSleep.swift` (20:12) and `Notify.swift`
(20:13) re-verified against §§2–4 before writing.
Two fixer agents were editing `Sources/` concurrently; line numbers below are a
snapshot — re-grep the named symbol before editing. This document describes tests to
be added to `runSelftest()`; it changes no source.

---

## 1. Taxonomy and reading rules

Every §10 scenario and every reviewer-identified gap gets exactly one primary status:

| Status                  | Meaning                                                                                                                                                                                                                                              |
| ----------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `covered-simulated`     | `runSelftest()` today asserts **every clause** of the expected behaviour using `FakeDetector`, with no hardware touched.                                                                                                                             |
| `covered-hardware-only` | No simulated assertion exists (or none is possible for that clause), but a concrete manual/hardware procedure exists: `probe` Gate A (20 trials) / Gate B (60 s lid test), `enroll` (5 trials), or the LaunchAgent in `Resources/com.lidvero.app.plist`. |
| `missing`               | Neither fully simulated nor covered by a defined hardware procedure.                                                                                                                                                                                 |

A status may carry `(partial …)` when part of the expected behaviour is asserted but
a clause is not. Partial coverage is **not** counted as covered. §4 specifies a test
(`T-xx`) for every missing or partial item that can be simulated; §5 specifies the
manual protocol for items that cannot.

### 1.1 What the current harness actually does

`makeEngine()` (`main.swift:135-143`) pins: `dryRun=true`, `warningSeconds=1`,
`alarmSeconds=1`, `retries=1`, `phoneAddress=AA:BB:CC:DD:EE:FF`,
`notifyMethodRaw=none`. It does **not** pin `alarmModeRaw`, `unknownSirens`, or
`checkOnLidOpen` — those are read from the real `UserDefaults.standard`
(`Settings.swift:18,27-29`). `outcome()` (`main.swift:133`) fabricates
`attempts=1, elapsed=0.05, detail="fake"`, RSSI −50 iff FOUND.

Nine `expect`s in seven tests, then five hard-coded `SKIP` lines (`main.swift:235-239`):

| #    | Test (`main.swift`)                                                                     | Asserts today                                           |
| ---- | --------------------------------------------------------------------------------------- | ------------------------------------------------------- |
| 1    | FOUND → idle + RSSI recorded (153–157)                                                  | polls `.idle`; `lastRSSI != "—"`                        |
| 2    | NOT_FOUND → WARNING observed in 20 ms history, ends idle (159–174)                      | `history.contains(.warning)`, `lastResult == NOT_FOUND` |
| 3    | UNKNOWN → idle, stays UNKNOWN (176–179)                                                 | polls `.idle`, `lastResult == UNKNOWN`                  |
| 4    | Unlock during WARNING cancels (181–186)                                                 | `state == .idle` immediately after `handleUnlock()`     |
| 5    | Lid reopen during CHECKING cancels, late result ignored (188–204)                       | after 1.2 s: `.idle`, `lastResult == "—"`               |
| 6    | SMTP-config-invalid notify failure queued, NOT_FOUND kept (206–223)                     | `queuedCount` increases within 3 s                      |
| 7    | Unlock during CHECKING cancels, late result ignored (225–233)                           | idle immediately + after 1.2 s, `lastResult == "—"`     |
| SKIP | Battery floor / watchdog / external display / muted-headphones / kill-restart (235–239) | printed only; `failures` unaffected, exit 0             |

### 1.2 Structural facts that drive most of the matrix

1. **ALARMING is unreachable in `dryRun`.** `Engine.enterAlarmingOrChimeEnd`
   (`Engine.swift:356`) takes the suppressed path when `alarmMode == .chimeOnly || dryRun`,
   logging `alarm_suppressed_chime_only` instead of `siren_started`. No selftest
   therefore ever exercises the siren state, the alarm-limit timer (`Engine.swift:367-377`),
   the battery timer (`Engine.swift:378-388`), or unlock-during-siren.
2. **`dryRun` "sleep" is a proxy.** `finishToSleep` in dryRun sets `.recovering` then
   immediately `.idle` and never calls `lid.sleepNow()` (`Engine.swift:399`). Tests
   asserting `.idle` prove the transition, not an actual sleep.
3. **No test reads the event log.** `EventLog` (`Settings.swift:98-149`) appends JSON
   lines to `~/Library/Logs/Sentinel/events.jsonl`; selftest never inspects it. All
   "expected log events" in §4 therefore presuppose the capture hook in seam S6.
4. **Harness pollution (pre-existing).** `makeEngine` writes the pinned values into the
   real `UserDefaults.standard` (they persist after the run), `Engine` logs to the real
   log file, and test 6 enqueues a payload into the real notification queue
   (`Notifier.queueKey = pendingNotify`, `Notify.swift:14`) that is never flushed by
   the suite. T-00 (§4.1) fixes the settings part; seams S5/S6 fix the rest.
5. **Docked false-pass risk.** `handleLidClosed` checks the _real_
   `lid.hasExternalDisplay()` even in dryRun (`Engine.swift:198`); on a docked Mac
   test 1 would log `skipped_docked` and still pass its `.idle` poll. Seam S4 removes this.

---

## 2. Coverage matrix

### 2.1 Spec §10 scenarios (`Lidvero-design.md:136-149`)

| ID     | §10 scenario → Expected                                                           | Status                                           | Evidence                                                                                                                                                                                                                    | Gap / unverified clause                                                                                                                                                                                                                                                                                            |
| ------ | --------------------------------------------------------------------------------- | ------------------------------------------------ | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| S10-01 | Phone beside Mac, locked or unlocked, BT settings closed → FOUND, sleeps          | `covered-simulated` (partial)                    | Test 1 (`main.swift:154-157`); Gate A locked trials (`main.swift:52-55`)                                                                                                                                                    | `lastResult == FOUND` never asserted; no "warning never entered" history check; "sleeps" is the dryRun proxy (§1.2.2); locked/unlocked clause is Gate-A-only (fake detector cannot model screen state)                                                                                                             |
| S10-02 | Phone out of range or BT off → WARNING, then siren and notification               | `missing` (partial simulated + partial hardware) | Test 2 asserts WARNING entry only; Gate A "out of range / BT off" conditions (§9, `Lidvero-design.md:120`) are manual 20-trial counts                                                                                           | Siren clause unreachable in dryRun (§1.2.1); notification clause unasserted (`notifyMethod=none` in `makeEngine`). → T-03, T-FAILSAFE                                                                                                                                                                              |
| S10-03 | Mac BT off or permission denied → UNKNOWN, no siren                               | `covered-simulated` (partial)                    | Test 3 (`main.swift:177-179`) injects `.unknown` outcome                                                                                                                                                                    | Proves Engine handling only. "No siren" not actually proven: no history check that WARNING/ALARMING never occurred, and `unknownSirens` is unpinned (§1.1). The Mac-BT-off→UNKNOWN mapping itself lives in `BluetoothPageDetector.checkOnce` (`Detector.swift:50-54`) — hardware-coupled, see G6. → T-00, T-UNKPOL |
| S10-04 | Unlock during warning or siren → Silent, audio restored                           | `missing` (partial simulated)                    | Test 4 covers WARNING half (state only)                                                                                                                                                                                     | Siren half impossible in dryRun; "audio restored" is CoreAudio device state (`Alarm.swift:137-161`) — Engine-level stop/restore _call_ is simulatable with a spy (T-UNLOCK), actual device restoration is hardware-only (§5.3). Test 4 also never asserts the warning timer was cancelled. → T-UNLOCK, T-00        |
| S10-05 | Lid reopened during check → Cancelled                                             | `covered-simulated`                              | Test 5 (`main.swift:188-204`); generation guard `Engine.swift:210-217,284`                                                                                                                                                  | Minor: watchdog cancellation unasserted (fires ≥30 s out, beyond the 1.2 s wait). Acceptable; optional log assertion via S6.                                                                                                                                                                                       |
| S10-06 | External display connected → Skipped                                              | `missing`                                        | Code exists: `Engine.swift:198-204` (`skipped_docked`), `LidSleep.swift:79-85`. Selftest only prints SKIP (`main.swift:237`)                                                                                                | No simulated test (real CG query, §1.2.5) and no written hardware procedure. → T-DISPLAY case A, §5.2                                                                                                                                                                                                              |
| S10-07 | Display unplugged with lid closed → Check runs                                    | `missing`                                        | Code exists: `LidSleep.swift:168-173` → `Engine.swift:67` → `handleLidClosed`                                                                                                                                               | Same as S10-06. Engine routing is simulatable with seam S4; the CG callback itself is hardware-only. → T-DISPLAY case B, §5.2                                                                                                                                                                                      |
| S10-08 | Notification service unavailable → Siren unaffected, send queued                  | `missing` (partial simulated)                    | Test 6 (`main.swift:206-223`) proves queue increment under an SMTP-guard failure (`Notify.swift:136-139`, fails before Keychain/network)                                                                                    | Core clause "siren unaffected" unproven: dryRun never sirens, and the poll accepts `.warning \|\| .idle` ambiguously (`main.swift:213`). Queue is the real `UserDefaults` queue (§1.2.4). → T-FAILSAFE                                                                                                             |
| S10-09 | Muted, or headphones plugged in → Siren on built-in speakers                      | `covered-hardware-only` (partial)                | Gate B lid test plays sound lid-closed (`main.swift:82-86`); routing code `Alarm.swift:152-161`                                                                                                                             | Gate B uses `afplay Sosumi`, not the siren loop, and never tests muted/headphone switching. No written muted/headphone steps exist. → §5.3 adds them; Engine-level `startSiren/stopSiren` calls are covered by T-03/T-UNLOCK spy                                                                                   |
| S10-10 | Scan interrupted by forced sleep → UNKNOWN                                        | `missing`                                        | Code exists: `handleWake` CHECKING branch (`Engine.swift:165-180`)                                                                                                                                                          | `handleWake` is `private` and only reachable via `NSWorkspace.didWakeNotification` in non-dryRun `start()` (`Engine.swift:76-78,154`); never called by selftest; no hardware procedure. → T-WAKE                                                                                                                   |
| S10-11 | App killed mid-check; Mac or Sentinel restarted → Recovers to correct armed state | `covered-hardware-only` (partial)                | LaunchAgent `KeepAlive{SuccessfulExit=false}` + `ThrottleInterval=10` (`Resources/com.lidvero.app.plist:11-17`); stale-hold reset + closed-lid evaluation in `Engine.start` (`Engine.swift:57-103`); SKIP line `main.swift:239` | Process death cannot be simulated in-process. The restart _state logic_ is simulatable once extracted (T-RELAUNCH); the kill/relaunch cycle itself needs the manual protocol (§5.4). No written kill-mid-check steps exist today.                                                                                  |
| S10-12 | Lid closed while you are 5 m away → FOUND (documents the limit)                   | `covered-hardware-only`                          | Gate A "next room" recorded, not pass/fail (`Lidvero-design.md:121`); `probe` 20-trial mode                                                                                                                                     | Distance is meaningless to `FakeDetector` (scripted FOUND ≡ S10-01). Correctly hardware-only; keep the recorded-not-gated status.                                                                                                                                                                                  |

**Tally: 3 covered-simulated (2 partial, 1 full), 3 covered-hardware-only, 6 missing.**

### 2.2 Reviewer-identified gaps

| ID  | Gap                                                              | Status                                            | Evidence                                                                                                                                                                                                                                                                                                                        | Gap / unverified clause                                                                                                                                                                                                                                                                                                                                                                                                                                                                |
| --- | ---------------------------------------------------------------- | ------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| G1  | Battery floor stops siren (spec §5, `Lidvero-design.md:86`)          | `missing`                                         | Code: ALARMING battery timer `Engine.swift:378-388` (`siren_battery_floor` when `pct < floor && !AC`); idle-lid-closed branch `Engine.swift:141-146` (`battery_floor_sleep`). SKIP `main.swift:235` mislabels it "(§10)" — §10 has no battery row                                                                               | Unreachable in dryRun (§1.2.1); `batteryPercent()`/`isOnACPower()` are static IOPS reads (`Engine.swift:493-509`) with no seam. → T-BATT-A (alarming), T-BATT-B (idle)                                                                                                                                                                                                                                                                                                                 |
| G2  | Watchdog UNKNOWN on hung page (spec §4, `Lidvero-design.md:67`)      | `missing`                                         | Code: `Engine.swift:259-275`, deadline `max(30, retries*pageTimeoutSeconds + 10)`; SKIP `main.swift:236` ("would stall the suite")                                                                                                                                                                                              | 30 s floor makes it untestable as-is; no seam. Late detector return after watchdog must also stay ignored. → T-WATCH                                                                                                                                                                                                                                                                                                                                                                   |
| G3  | Unlock during CHECKING                                           | `covered-simulated`                               | Test 7 (`main.swift:225-233`); `Engine.swift:228-234`                                                                                                                                                                                                                                                                           | Complete as written (immediate idle + late result ignored). Log-event assertion (`check_cancelled_unlock`) pending S6 — optional.                                                                                                                                                                                                                                                                                                                                                      |
| G4  | Notify-phase cancel: unlock while notification send is in flight | `missing`                                         | `Engine.sendNotification` completion (`Engine.swift:325-340`): generation guard protects `notifyStatus` (line 334) but `Notifier.enqueue` on failure is **unguarded** (line 337)                                                                                                                                                | A failure completing after unlock enqueues a stale "Mac may be unattended" mail that flushes on next wake — spurious alarm mail after the owner already cancelled. No test (test 4 uses `notifyMethod=none`, synchronous success). → T-NOTIFY-CANCEL (pins required behaviour; fails today)                                                                                                                                                                                            |
| G5  | Power-source reapply (spec §4, `Lidvero-design.md:62`)               | `missing`                                         | Code: `powerSourceChanged()` → `reapplyHoldIfNeeded()` (`Engine.swift:79-87,121,137-152`)                                                                                                                                                                                                                                       | IOKit-backed `LidController` reads with no seam; also `applyHold()` at line 150 lacks the `!dryRun` guard its siblings have (lines 143, 200, 221, 448, 452) — a dryRun `powerSourceChanged()` call would touch the real clamshell hold. → T-POWER                                                                                                                                                                                                                                      |
| G6  | Detector IOReturn code classification                            | `missing`                                         | Pure function exists: `BluetoothPageDetector.classify(code:elapsed:timeoutSlots:)` (`Detector.swift:78-94`). Pre-checks at `Detector.swift:45-60`                                                                                                                                                                               | `classify` is static and pure — testable **today with no seam** (T-CLASSIFY). The `checkOnce` pre-checks (bad address, Mac BT off, already-connected) construct real `IOBluetoothDevice`/`IOBluetoothHostController` objects → hardware-only via Gate A/`enroll`. Real-detector retry wrapper (`Detector.swift:96-113`, 2.5 s sleep between NOT_FOUND attempts) cannot be scripted (final class) → T-RETRY covers the `FakeDetector` mirror only; wrapper divergence risk noted there. |
| G7  | SMTP reply-code handling                                         | `missing`                                         | Stage expectations hard-coded in `SMTPSession` (`Notify.swift:187-227`): greeting 220, EHLO 250, AUTH 235, MAIL 250, RCPT 250, DATA 354, end-of-DATA 250, QUIT 221; mismatch → `finish(false, "SMTP <stage>: expected <n>, got <code>")` (`Notify.swift:242,253`); reply parser `consumeCompleteReply` (`Notify.swift:263-282`) | `SMTPSession` is `private` and coupled to `NWConnection`; `sendSMTP` hard-guards `smtp.gmail.com:465` + Keychain before connecting (`Notify.swift:132-142`), so even a loopback fake server cannot reach the dialogue. Parser is pure once extracted. → T-SMTP                                                                                                                                                                                                                         |
| G8  | Notification queue persistence                                   | `missing` (partial simulated)                     | Queue: serial `DispatchQueue` + JSON in `UserDefaults.standard` (`Notify.swift:31-81`); `flush` removes each payload only after its own success (`Notify.swift:42-58`); test 6 asserts count delta only                                                                                                                         | No persistence-across-restart, partial-flush, corrupt-data, or `notifyMethod=none` flush test; uses the real defaults (§1.2.4). → T-QUEUE                                                                                                                                                                                                                                                                                                                                              |
| G9  | Single-instance guard                                            | `missing` — **feature absent, not just untested** | No mechanism anywhere in `Sources/` (no lockfile, no `NSRunningApplication` check); `AppDelegate.applicationDidFinishLaunching` unconditionally creates+starts an Engine (`main.swift:258-262`)                                                                                                                                 | Two instances = duplicated observers/timers, selector-12 hold released by one instance disarming the other, duplicate notification flushes. Test presupposes the feature. → T-SINGLE (feature + unit + process protocol §5.5)                                                                                                                                                                                                                                                          |
| G10 | Closed-lid relaunch evaluation                                   | `missing` (partial manual via S10-11)             | `Engine.start` lines 90–102: lid-closed+external → `skipped_docked`; lid-closed alone → `runCheck(trigger:"lid_close")`; lid-open → `applyHold`                                                                                                                                                                                 | Untestable as-is: `start()` early-returns on `dryRun` (line 56) and reads real lid/display state. → T-RELAUNCH (+ manual §5.4)                                                                                                                                                                                                                                                                                                                                                         |

### 2.3 Additional gaps found while tracing (not in the reviewer's list)

| ID  | Gap                                                                                   | Status                  | Note                                                                                                                 |
| --- | ------------------------------------------------------------------------------------- | ----------------------- | -------------------------------------------------------------------------------------------------------------------- |
| X1  | Alarm-limit exit (`siren_limit_reached`, `Engine.swift:368-377`)                      | `missing`               | Never exercised (§1.2.1). Vehicle test T-03; also the precondition for G1/G4-siren-half assertions.                  |
| X2  | Lid reopen during WARNING/ALARMING must **not** cancel (spec §5, `Lidvero-design.md:89`)  | `missing`               | Code: `Engine.swift:219-220` guard. Cheap to simulate. → T-LIDOPEN                                                   |
| X3  | `unknownSirens=true` policy path (UNKNOWN → WARNING → siren, spec §11.3)              | `missing`               | `Engine.swift:176-177,314-315`. Unpinned in harness. → T-UNKPOL                                                      |
| X4  | Wake during WARNING/ALARMING keeps state (`woke_warning_kept` / `woke_alarming_kept`) | `missing`               | `Engine.swift:158-164`. → T-WAKE cases B/C                                                                           |
| X5  | Duplicate lid-close during CHECKING is a no-op and must not bump generation           | `missing`               | `Engine.swift:197` guard; display-removal callback routes here (`Engine.swift:67`). → T-LIDOPEN case C               |
| X6  | Settings pinning / suite pollution                                                    | `missing` (harness bug) | §1.1, §1.2.4. On a developer machine with siren mode persisted, tests 2–3 change meaning while still passing. → T-00 |

---

## 3. Seam prerequisites (minimal, must land before the §4 tests that cite them)

Each seam is the smallest change that makes the cited tests deterministic. Names are
proposed; the implementer may adapt names but must preserve the stated semantics.

| Seam                                    | Change                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                        | Unblocks                                                                                     |
| --------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------- |
| S1 — Alarm spy                          | Introduce `protocol AlarmPlaying { var isSirenOn: Bool { get }; func playChime(); func startSiren(); func stopSiren(restore: Bool) }`; `AlarmPlayer` conforms; `Engine.alarm` becomes the protocol with an injected instance. Add `SpyAlarm` (test-only, records `chimeCount`, `startCount`, `stopCount`, `lastStopRestore`, `isSirenOn`). Injected spy replaces the real player even when `dryRun == false` is not required — engine tests always inject the spy. Remove `\|\| dryRun` from `Engine.swift:356` **only** for the spy path: i.e. suppressed iff `alarmMode == .chimeOnly \|\| (dryRun && alarm is not SpyAlarm)`, or simpler: `dryRun` engines in selftest always get the spy and the condition becomes chimeOnly-only (real-app behaviour unchanged since real app never sets dryRun).                        | T-03, T-UNLOCK, T-BATT-A, T-LIDOPEN, T-UNKPOL, T-FAILSAFE, S10-02/04/08 siren clauses        |
| S2 — Battery providers + poll interval  | `Engine.batteryProvider: () -> Int? = { Self.batteryPercent() }`, `Engine.acPowerProvider: () -> Bool = { Self.isOnACPower() }`, `Engine.batteryPollSeconds: TimeInterval = 5`. Replace the three static call sites (`Engine.swift:141,382` and timer line 379) with the providers/interval. Defaults preserve production behaviour exactly.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                  | T-BATT-A, T-BATT-B, T-POWER case P6                                                          |
| S3 — Watchdog override                  | `Engine.watchdogSecondsOverride: Double? = nil`; deadline = override ?? `max(30.0, …)` at `Engine.swift:260`.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                 | T-WATCH                                                                                      |
| S4 — Lid/display overrides + spy counts | On `Engine`: `lidClosedOverride: Bool?`, `externalDisplayOverride: Bool?`, `isArmedOverride: (() -> Bool)?`, and hold/sleep call counters via overridable closures `applyHoldOverride: (() -> Bool)?`, `releaseHoldOverride: (() -> Void)?`, `sleepNowOverride: (() -> Bool)?`. Every `lid.hasExternalDisplay()` / `lid.lidClosed()` / `lid.isArmed` / `lid.applyHold()` / `lid.releaseHold()` / `lid.sleepNow()` call site in `Engine.swift` (lines 60, 69, 91, 101–102, 138, 144, 149–150, 156, 184, 198, 200, 221, 255, 400–405, 412–414, 431–440, 448–452) consults the override first. Overrides must be checked before the real `LidController` so dryRun tests never touch IOKit. **Also fix:** add `!dryRun` guard to the unguarded `applyHold()` at `Engine.swift:150` (see G5) — T-POWER asserts the spy-only path. | T-DISPLAY, T-POWER, T-BATT-B, T-RELAUNCH, T-WAKE, S10-06/07                                  |
| S5 — Notifier test seams                | (a) `Notifier.queueDefaults: UserDefaults = .standard` replacing the three direct uses (`Notify.swift:72,77,78`); tests assign a fresh `UserDefaults(suiteName: "com.sentinel.selftest.<uuid>")!`. (b) `Notifier.sendOverride: ((SentinelSettings, Payload, @escaping (Bool, String) -> Void) -> Void)?` consulted first in `send()` (`Notify.swift:18`); tests script/gate completions and capture payloads. Production default `nil` = current behaviour.                                                                                                                                                                                                                                                                                                                                                                   | T-QUEUE, T-NOTIFY-CANCEL, T-FAILSAFE, T-UNKPOL payload assert, T-WATCH optional queue assert |
| S6 — EventLog capture                   | `EventLog.captureHook: (([String: Any]) -> Void)?` invoked inside `log()` (`Settings.swift:108`) after the row is built, before/independent of file write. Selftest installs a hook appending `(event, checkID)` pairs to an array; each test records `mark = captured.count` at start and asserts on `captured[mark...]`. File writing is unchanged (one extra closure call).                                                                                                                                                                                                                                                                                                                                                                                                                                                | Every "expected log events" assertion in §4                                                  |
| S7 — Initial-evaluation extraction      | Extract `Engine.swift:88-103` (refreshArmed → `started` log → lid-closed/external branch → lid-open applyHold) into `func evaluateInitialState()` called by `start()`; callable directly in dryRun tests with S4 overrides. `start()` keeps its observers/timers around it.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                   | T-RELAUNCH                                                                                   |
| S8 — SMTP parser extraction             | Move `consumeCompleteReply` (`Notify.swift:263-282`) to a pure `static func consumeCompleteReply(from buffer: inout Data) -> Int?` (drop the lock; `SMTPSession` wraps it with its existing lock and passes `&self.buffer`). No behaviour change. Stage-expectation formatting (`"SMTP <stage>: expected <n>, got <code>"`) stays in `readReply`.                                                                                                                                                                                                                                                                                                                                                                                                                                                                             | T-SMTP (parser half; session half needs no network once parser cases pass — see T-SMTP note) |
| S9 — `handleWake` visibility            | Change `private func handleWake()` (`Engine.swift:154`) to internal. One word.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                | T-WAKE                                                                                       |

Non-seam prerequisite: **T-00** (§4.1) — pin settings and add the cheap assertions.
Do T-00 first; it needs no production change.

---

## 4. Missing simulated-test specifications

Conventions for every spec below (implementer: do not re-litigate these):

- Build engines via the existing `makeEngine` pattern, then apply the per-test
  settings pins listed. Always pin `alarmModeRaw`, `unknownSirens`, `checkOnLidOpen`
  explicitly (T-00).
- Record state history with the 20 ms recorder from test 2 (`main.swift:164-172`)
  whenever an assertion says "history contains / never contains".
- Record `let mark = captured.count` (S6) before triggering; assert the **ordered
  subsequence** of events since `mark`. `checkID` values are internal UUIDs — assert
  events carry the _same_ checkID within a check by grouping, never a literal UUID.
- Spy counts are Engine-level calls only (internal `AlarmPlayer` self-calls, e.g.
  `startSiren` calling `stopSiren(restore:false)` at `Alarm.swift:45`, are invisible
  to the spy and must not be asserted).
- Timers: `warningSeconds`/`alarmSeconds` are whole seconds (`Settings.swift:23-24`
  clamps 0…300 / 0…3600); tests use 1–2 s values and poll with timeouts ≥5 s, i.e.
  worst-case added suite time per test ≈ its poll timeout only on failure.
- Each test prints exactly one `PASS`/`FAIL` line via the existing `expect` helper
  (`main.swift:129-132`), named as given in **Expected `expect` name**.

### 4.1 T-00 — Harness hardening + cheap assertion upgrades (no seam; do first)

Closes X6; strengthens S10-01/03/04-warning-half. Fails today on a correctly
configured developer machine only in the sense that assertions are absent — after
T-00, tests 1–4 must pass on any settings state.

Setup changes in `makeEngine` (`main.swift:135-143`):

1. After existing pins add: `s.alarmModeRaw = AlarmMode.chimeOnly.rawValue`,
   `s.unknownSirens = false`, `s.checkOnLidOpen = false`.
2. Snapshot-and-restore: before the first `makeEngine`, copy the current values of
   every key the suite mutates — `phoneAddress`, `retries`, `pageTimeout`,
   `warningSeconds`, `alarmSeconds`, `batteryFloor`, `alarmMode`, `unknownSirens`,
   `checkOnLidOpen`, `notifyMethod`, `smtpUser`, `smtpTo` (key names per
   `Settings.swift:20-37`) — into a `[String: Any?]`; restore all of them (remove key
   when previously absent) immediately before the final summary print
   (`main.swift:240`). `SentinelSettings` exposes only typed accessors, so snapshot
   via raw `UserDefaults.standard` key reads/writes in `runSelftest` itself.

Assertion upgrades to existing tests (fake scripts unchanged):

- **Test 1:** capture history (20 ms recorder); add
  `expect("FOUND records result, never warns", e1.lastResult == "FOUND" && !history.contains(.warning))`.
  Keep existing RSSI expect.
- **Test 3:** capture history; add
  `expect("UNKNOWN never warns (default policy)", !history.contains(.warning) && e3.lastResult == "UNKNOWN")`.
- **Test 4:** after the immediate `.idle` expect, sleep 1.5 s (> `warningSeconds=1`)
  and add `expect("Unlock cancels warning timer", e4.state == .idle)`.
  (Log-level proof `alarm_suppressed_chime_only` absent arrives with S6; optional then.)

Expected log events: none asserted by T-00 itself (pre-S6).

### 4.2 T-CLASSIFY — Detector IOReturn classification table (G6; no seam)

Subject: `BluetoothPageDetector.classify(code:elapsed:timeoutSlots:)` (`Detector.swift:78-94`).
Pure static function; call it directly. Use `timeoutSlots = 8000` (5 s page:
8000 × 0.625 ms) unless stated. One `expect` per row group; name:
`"Detector classify table"`. Fails today: no — this pins current behaviour; any
future row change must update this test deliberately.

| `code`                                                         | `elapsed`                         | Expected    |
| -------------------------------------------------------------- | --------------------------------- | ----------- |
| `kIOReturnTimeout`                                             | 5.0                               | `NOT_FOUND` |
| `kIOReturnNotResponding`                                       | 5.0                               | `NOT_FOUND` |
| `kIOReturnNotFound`                                            | 5.0                               | `NOT_FOUND` |
| `kIOReturnNotPermitted`                                        | 0.01                              | `UNKNOWN`   |
| `kIOReturnNotPrivileged`                                       | 0.01                              | `UNKNOWN`   |
| `kIOReturnNoDevice`                                            | 0.01                              | `UNKNOWN`   |
| `kIOReturnOffline`                                             | 0.01                              | `UNKNOWN`   |
| `kIOReturnNotReady`                                            | 0.01                              | `UNKNOWN`   |
| `kIOReturnNotAttached`                                         | 0.01                              | `UNKNOWN`   |
| `kIOReturnNoPower`                                             | 0.01                              | `UNKNOWN`   |
| `kIOReturnDeviceError`                                         | 0.01                              | `UNKNOWN`   |
| `kIOReturnAborted`                                             | 0.01                              | `UNKNOWN`   |
| `kIOReturnBusy`                                                | 0.01                              | `UNKNOWN`   |
| `kIOReturnExclusiveAccess`                                     | 0.01                              | `UNKNOWN`   |
| `kIOReturnUnsupported`                                         | 0.01                              | `UNKNOWN`   |
| `kIOReturnInternalError`                                       | 0.01                              | `UNKNOWN`   |
| `kIOReturnIOError`                                             | 0.01                              | `UNKNOWN`   |
| `kIOReturnNoResources`                                         | 0.01                              | `UNKNOWN`   |
| `kIOReturnNoMemory`                                            | 0.01                              | `UNKNOWN`   |
| `kIOReturnBadArgument`                                         | 0.01                              | `UNKNOWN`   |
| `kIOReturnError`                                               | 4.49 (below 0.9 × 5.0)            | `UNKNOWN`   |
| `kIOReturnError`                                               | 4.50 (at threshold; rule is `>=`) | `NOT_FOUND` |
| `kIOReturnError`                                               | 0.0                               | `UNKNOWN`   |
| `kIOReturnError`, `timeoutSlots=1600` (1 s page)               | 0.89                              | `UNKNOWN`   |
| `kIOReturnError`, `timeoutSlots=1600`                          | 0.90                              | `NOT_FOUND` |
| `kIOReturnSuccess` (default branch; unreachable in production) | 5.0                               | `UNKNOWN`   |
| `IOReturn(9999)` (arbitrary unlisted code)                     | 5.0                               | `UNKNOWN`   |

Note for implementer: `IOReturn` codes above are the exact enumerable cases in
`Detector.swift:80-87`; if a code is renamed by the OS SDK the compile error, not a
silent pass, is the desired failure.

### 4.3 T-RETRY — Retry-wrapper semantics, FakeDetector mirror (G6 remainder)

Subject: `FakeDetector.checkWithRetries` (`Detector.swift:133-148`). Pins the mirror;
the real `BluetoothPageDetector.checkWithRetries` (`Detector.swift:96-113`) shares the
stop conditions (break on FOUND; break on UNKNOWN; else retry) but additionally sleeps
2.5 s between NOT_FOUND attempts (`Detector.swift:106`) — that sleep and the real
wrapper remain hardware-coupled (final class, concrete `checkOnce`); record this
divergence in the test comment. Script via `outcome(.notFound)` etc.; read
`detector.calls`. `expect` name: `"FakeDetector retry semantics"`.

| Script         | `retries` | Expected outcome                                                                   | `attempts` | `calls`                                                                                                         |
| -------------- | --------- | ---------------------------------------------------------------------------------- | ---------- | --------------------------------------------------------------------------------------------------------------- |
| `[NF, NF, F]`  | 3         | FOUND                                                                              | 3          | 3                                                                                                               |
| `[NF, F]`      | 3         | FOUND                                                                              | 2          | 2 (third script slot never needed; prefix unused)                                                               |
| `[U, F]`       | 3         | UNKNOWN                                                                            | 1          | 1 (UNKNOWN stops retries)                                                                                       |
| `[F]`          | 3         | FOUND                                                                              | 1          | 1                                                                                                               |
| `[NF, NF, NF]` | 2         | NOT_FOUND                                                                          | 2          | 2                                                                                                               |
| `[NF]`         | 5         | FOUND via empty-script default (`Detector.swift:128-129`)                          | 2          | 2 — **quirk pin:** exhausted scripts return FOUND; comment this in the test so future fake users script exactly |
| `[NF, F]`      | 0         | NOT_FOUND (`max(1, retries)` clamp: exactly one attempt, first scripted item wins) | 1          | 1                                                                                                               |

### 4.4 T-03 — ALARMING entry and alarm-limit exit (X1; vehicle for S10-02 siren clause)

Seams: S1 (spy), S6 (logs). Setup pins: `alarmMode=siren`, `warningSeconds=1`,
`alarmSeconds=2`, `batteryFloorPercent=0`, `retries=1`, `notifyMethod=none`,
`unknownSirens=false`. Fake script: `[NOT_FOUND]`.
Steps: `handleLidClosed()`; 20 ms history recorder until `.idle` (timeout 6 s).
Assertions (`expect` name `"NOT_FOUND reaches ALARMING, limit stops siren"`):

- history contains `.warning` then `.alarming` in that order; final state `.idle`;
  `lastResult == "NOT_FOUND"`; spy `startCount == 1`, `isSirenOn == false` at end;
  spy `stopCount == 2` (one in the limit work item `Engine.swift:371`, one in
  `finishToSleep` `Engine.swift:395` — pin documents both call sites).
  Expected log events since mark, in order (same checkID throughout):
  `check_started{trigger:"lid_close"}` → `check_result{result:NOT_FOUND}` →
  `notify_attempt{kind:"not_found"}` → `warning_started{seconds:1}` →
  `siren_started{seconds:2}` → `siren_limit_reached` → `recovering_sleep{reason:"alarm_limit"}`.
  Note `notify_attempt` precedes `warning_started` (send is fired before
  `enterWarning`, `Engine.swift:307-308`) — assert that order, it is load-bearing for
  "notify as soon as NOT_FOUND" (spec §6).
  Fails today: ALARMING unreachable in dryRun (§1.2.1) — this test is the S1 acceptance test.

### 4.5 T-UNLOCK — Unlock during ALARMING (S10-04 siren half, X1)

Seams: S1, S6. Pins: as T-03 but `alarmSeconds=2`, `warningSeconds=1`.
Script: `[NOT_FOUND]`. Steps: `handleLidClosed()`; poll until `.alarming` (≤5 s);
snapshot `stop0 = spy.stopCount`; `handleUnlock()`.
Assertions (`expect` name `"Unlock during siren silences and cancels timers"`):

- immediately: `state == .idle`, `spy.stopCount == stop0 + 1`, `spy.lastStopRestore == true`
  (Engine calls `stopSiren()` default-arg restore, `Engine.swift:238`; `Alarm.swift:66-71`),
  `spy.isSirenOn == false`.
- sleep 3 s (> remaining alarm limit): still `.idle`; `spy.stopCount` unchanged;
  no `siren_limit_reached` event since mark after the unlock point.
  Expected log events: … `siren_started` → `alarm_cancelled_unlock` → `idle{reason:"unlocked"}`,
  and **no** `siren_limit_reached`, **no** `siren_battery_floor` in the whole slice.
  Audio _device_ restoration itself is §5.3 (hardware), not asserted here.

### 4.6 T-LIDOPEN — Lid reopen must not cancel WARNING/ALARMING; duplicate close is a no-op (X2, X5)

Seams: S1 (case B), S6. Three cases, three `expect`s.

- **Case A (WARNING):** pins `alarmMode=siren`, `warningSeconds=60`, `alarmSeconds=60`,
  `notifyMethod=none`. Script `[NOT_FOUND]`. `handleLidClosed()`; poll `.warning`;
  `handleLidOpened()`; assert `state == .warning`. Cleanup `handleUnlock()` → `.idle`.
  `expect` name `"Lid reopen does not cancel warning"`.
  Events: no `idle`, no `alarm_cancelled_unlock` between `warning_started` and cleanup.
- **Case B (ALARMING):** pins `warningSeconds=1`, `alarmSeconds=60`. Script `[NOT_FOUND]`.
  Poll `.alarming`; `handleLidOpened()`; assert `state == .alarming && spy.isSirenOn`.
  Cleanup `handleUnlock()`. Name: `"Lid reopen does not cancel siren"`.
- **Case C (duplicate close during CHECKING):** pins defaults (chimeOnly fine),
  script `[FOUND]` but detector = switchable slow fake (sleep 0.8 s then FOUND, as
  `SlowFake` `main.swift:189-197`, but counting calls). `handleLidClosed()`; sleep
  0.3 s; `handleLidClosed()` again. Assert after 1.2 s: detector `calls == 1`,
  `lastResult == "FOUND"`, state `.idle` — i.e. the duplicate neither restarted the
  check nor bumped generation (`Engine.swift:197`). Name:
  `"Duplicate lid-close during check ignored"`.

### 4.7 T-BATT-A — Battery floor during ALARMING (G1, primary path)

Seams: S1, S2 (`batteryPollSeconds=0.2`), S6. Pins: `alarmMode=siren`,
`warningSeconds=1`, `alarmSeconds=60`, `batteryFloorPercent=10`, `notifyMethod=none`.
Provider: mutable `var fakePct: Int? = 50`, `var fakeAC = false` captured by the
provider closures. Script: `[NOT_FOUND]`. Steps: `handleLidClosed()`; poll `.alarming`.
Assertions (`expect` name `"Battery floor stops siren (boundary + AC exemption)"`), in order:

1. `fakePct = 10` (== floor, rule is strict `<`, `Engine.swift:382`): sleep 0.8 s
   (≥4 polls); assert still `.alarming`, spy stops unchanged, no `siren_battery_floor`.
2. `fakeAC = true; fakePct = 9`: sleep 0.8 s; assert still `.alarming` (below floor
   but AC exemption applies).
3. `fakeAC = false` (`fakePct` still 9): poll `.idle` ≤3 s; assert
   `lastResult == "NOT_FOUND"`.
   Events: … `siren_started{seconds:60}` → `siren_battery_floor{percent:9}` →
   `recovering_sleep{reason:"battery_floor"}`; and no `siren_limit_reached` in slice
   (wait a further 1 s after idle to prove the limit work item was cancelled by
   `finishToSleep`, `Engine.swift:396`).
   Fails today: dryRun never reaches ALARMING; providers don't exist (S1+S2 acceptance).

### 4.8 T-BATT-B — Battery floor while idle with lid closed (G1, secondary path)

Seams: S2, S4 (`lidClosedOverride=true`, `externalDisplayOverride=false`,
`releaseHoldOverride` counting), S6. Pins: `batteryFloorPercent=10`, notify none.
Engine is fresh/idle; do **not** call `handleLidClosed` (that would start a check).
Call `powerSourceChanged()` (`Engine.swift:121`) directly; it enters the first
branch of `reapplyHoldIfNeeded` (`Engine.swift:138-148`).
Cases (`expect` name `"Idle closed-lid battery floor sleeps, boundary respected"`):

- `fakePct=10, fakeAC=false` → no `battery_floor_sleep` event, state `.idle`.
- `fakePct=9, fakeAC=true` → no event.
- `fakePct=9, fakeAC=false` → exactly one `battery_floor_sleep{percent:9, floor:10}`;
  in dryRun `releaseHoldOverride` count stays 0 (guard `Engine.swift:143` pins
  no-real-hold-touch); state still `.idle`.
  Teardown: clear overrides.

### 4.9 T-WATCH — Watchdog timeout during hung page → UNKNOWN (G2)

Seams: S3 (`watchdogSecondsOverride=0.5`), S4 not needed, S1 (spy chime count), S6.
Pins: `retries=1`, `pageTimeoutSeconds=5` (formula would give 30 s; override wins),
`alarmMode=chimeOnly`, `unknownSirens=false`, `notifyMethod=none`.
Fake: switchable `HungFake` — `checkWithRetries` sleeps 3 s (past the 0.5 s watchdog,
well inside the 5 s poll), records `returnedAt`, then returns FOUND/RSSI −40.
Mode flag lets the same engine run a normal check afterwards.
Steps: `handleLidClosed()`; poll `.idle` ≤3 s. Assertions
(`expect` name `"Watchdog timeout yields UNKNOWN, late result ignored"`):

- at idle: `lastResult == "UNKNOWN"`, `lastRSSI == "—"`, spy `chimeCount == 1`,
  spy `startCount == 0`, fake `calls == 1`.
- sleep until `returnedAt + 0.5 s`: state still `.idle`, `lastResult` still
  `"UNKNOWN"` (late FOUND must not overwrite — generation/state guard
  `Engine.swift:284`).
- recovery: flip fake to immediate FOUND script; `handleLidClosed()`; poll `.idle`;
  assert `lastResult == "FOUND"` (engine not wedged after watchdog).
  Expected log events since first mark, exact sequence (same checkID):
  `check_started{trigger:"lid_close"}` → `check_watchdog_timeout` →
  `notify_attempt{kind:"unknown"}` → `recovering_sleep{reason:"watchdog"}`.
  Explicitly assert **absence** of `check_result` and `phone_found` for that checkID
  (watchdog path never calls `applyOutcome`, `Engine.swift:264-271`).
  Fails today: 30 s minimum deadline (S3 acceptance).

### 4.10 T-UNKPOL — UNKNOWN siren policy both ways (X3; hardens test 3 / S10-03)

Seams: S1, S5(b) payload capture, S6. Script `[UNKNOWN]` per engine.

- **Off (default):** pins `unknownSirens=false`, `alarmMode=siren`. History recorder.
  `expect` name `"UNKNOWN policy off: chime, no warning"` —
  history never contains `.warning`/`.alarming`; spy `chimeCount==1`, `startCount==0`;
  events: `check_result{result:UNKNOWN}` → `notify_attempt{kind:"unknown"}` →
  `recovering_sleep{reason:"unknown"}`.
- **On:** pins `unknownSirens=true`, `alarmMode=siren`, `warningSeconds=1`,
  `alarmSeconds=1`, `notifyMethod=smtp` with `sendOverride` capturing payloads and
  completing `(true,"fake")`. History contains `.warning` then `.alarming`.
  `expect` name `"UNKNOWN policy on: warning and siren"` —
  exactly 1 captured payload, `payload.body` contains `"UNKNOWN, not absent"`
  (body template `Engine.swift:328`); events contain `warning_started` and
  `siren_started` with that checkID.
  Fails today: siren path unreachable in dryRun (S1 acceptance); payload capture needs S5.

### 4.11 T-NOTIFY-CANCEL — Unlock while notification in flight (G4)

Seams: S5(b) gated override, S5(a) isolated queue defaults, S6.
Pins: `alarmMode=chimeOnly` (irrelevant, warning phase is the arena),
`warningSeconds=60` (window to unlock), `notifyMethod=smtp`, `smtpUser/smtpTo` valid-
looking (override short-circuits before SMTP guards), `retries=1`.
Override: stores the completion in `pending: ((Bool,String)->Void)?` without calling
it; counts calls. Script: `[NOT_FOUND]`.
Steps: baseline `q0 = Notifier.queuedCount` (isolated suite); `handleLidClosed()`;
poll `.warning` (notify already attempted: `notify_attempt` logged, completion pending);
`handleUnlock()` → assert `.idle` immediately.

- **Failure-late release:** call `pending!(false, "fake failure")`; sleep 0.5 s.
  Assertions (`expect` name `"Late notify failure after unlock does not enqueue"`):
  `Notifier.queuedCount == q0`, state `.idle`, `notifyStatus` unchanged from its
  pre-release value (snapshot it after unlock).
- **Success-late release (fresh engine, same setup):** `pending!(true, "fake")`;
  sleep 0.5 s. Assertions (`expect` name `"Late notify success after unlock is inert"`):
  `queuedCount == q0`, state `.idle`, `notifyStatus` unchanged.
  Expected log events (both cases): `check_started` → `check_result{NOT_FOUND}` →
  `notify_attempt{not_found}` → `warning_started` → `alarm_cancelled_unlock` →
  `idle{reason:"unlocked"}`; **no second** `notify_attempt`, no `warning_started` after unlock.
  Required production fix (test is written against it, fails today on case 1):
  in the completion at `Engine.swift:331-339`, move the enqueue inside the generation
  guard — `guard self.generation == gen else { return }` before both the status write
  and `Notifier.enqueue(payload)`. Rationale to record in the fix commit: unlock is the
  owner cancelling the incident (§5); a queued stale mail flushes later as a false
  alarm. If the owner instead wants queue-anyway semantics, that is a deliberate
  policy change — flip this test's expectation and say so in the commit, do not just
  make it pass.

### 4.12 T-FAILSAFE — Notify failure must not block siren (S10-08 core clause)

Seams: S1, S5(a) isolated queue (so no real-defaults pollution, fixing §1.2.4),
S6. Pins: `alarmMode=siren`, `warningSeconds=1`, `alarmSeconds=2`,
`notifyMethod=smtp`, `smtpUser=""` (guard failure at `Notify.swift:136-139`, exactly
as today's test 6 — deterministic, no network/Keychain).
Script: `[NOT_FOUND]`. Steps: `handleLidClosed()`; history recorder to `.idle` (≤6 s);
poll `queuedCount == q0+1` ≤3 s.
Assertions (`expect` name `"Notify failure: siren still runs, payload queued"`):
history contains `.warning` then `.alarming`; spy `startCount==1`;
`lastResult == "NOT_FOUND"`; queue grew by exactly 1.
Events: `notify_attempt{not_found}` **before** `warning_started` (parallel
fire-and-forget, `Engine.swift:307-308`); `siren_started` present despite the
failure completing at an arbitrary point in the window.
This supersedes today's test 6 assertions; replace test 6 with T-FAILSAFE rather
than running both against the real queue.

### 4.13 T-POWER — Power-source reapply decision table (G5)

Seams: S2 (`fakeAC` irrelevant here except P6), S4 (lid-closed/external/isArmed
overrides + `applyHold`/`releaseHold` counters), S6. Base pins: `batteryFloorPercent=10`,
`fakePct=80` (above floor everywhere except P6), notify none. Each case: fresh engine
(or reset counters + state), set overrides, call `powerSourceChanged()`, assert.
`expect` names per case below; events assert **absence** of `battery_floor_sleep`
except P6 (the success path of `reapplyHoldIfNeeded` logs nothing, `Engine.swift:149-152`).

| Case | Setup                                                                                                     | Expected                                                                                                                                                                                  |
| ---- | --------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| P1   | state `.idle`, lid open, no external, `isArmed=false` (override flips true when `applyHoldOverride` runs) | `applyHold` count 1; `engine.armed == true` after                                                                                                                                         |
| P2   | `.idle`, lid open, no external, `isArmed=true`                                                            | `applyHold` count 0 (pins current idempotence guard, line 150)                                                                                                                            |
| P3   | `.checking` (slow fake in flight), lid open                                                               | count 0 (guard line 149)                                                                                                                                                                  |
| P4   | `.warning` (NOT_FOUND, `warningSeconds=60`), lid open                                                     | count 0; state still `.warning`; cleanup unlock                                                                                                                                           |
| P5   | `.idle`, lid closed, `fakePct=80`                                                                         | count 0, no event (early-return branch, pct ≥ floor)                                                                                                                                      |
| P6   | `.idle`, lid closed, `fakePct=9`, `fakeAC=false`                                                          | `battery_floor_sleep{percent:9,floor:10}` ×1, count 0 — same assertion as T-BATT-B case 3; implement once, reference from both (do not duplicate code: T-POWER P6 may simply be T-BATT-B) |
| P7   | `.idle`, lid open, external=true, `isArmed=false`                                                         | count 0 (guard line 149)                                                                                                                                                                  |

Fails today: no seams; additionally P1 would call the real `lid.applyHold()` in
dryRun (unguarded line 150) — land the S4 `!dryRun`/override fix with this test and
assert the real hold is untouched (spy count is the only count).
Note the 60 s `reapplyTimer` (`Engine.swift:85-87`) is not exercised; the IOPS
run-loop source (`Engine.swift:81-84`) is hardware (§5.6). This test covers the
decision function both feed into.

### 4.14 T-DISPLAY — External-display skip and unplug routing (S10-06, S10-07)

Seams: S4 (`externalDisplayOverride`, detector call counting via `FakeDetector.calls`),
S6. Pins: defaults + `alarmMode=chimeOnly`, notify none. (Engine-level only; the
CG callback in `LidSleep.swift:79-85,168-173` is §5.2.)

- **Case A (connected → skipped):** `externalDisplayOverride=true`;
  `handleLidClosed()`; sleep 0.5 s. Assert `state == .idle`, `detector.calls == 0`,
  `lastResult == "—"`. Events: exactly `skipped_docked` since mark (no
  `check_started`). `expect` name `"External display: check skipped"`.
- **Case B (unplug while closed → check runs):** fresh engine,
  `lidClosedOverride=true`, `externalDisplayOverride=true` → `handleLidClosed()`
  (skipped, as A; `lidClosedNow` is now true, detector calls 0). Flip
  `externalDisplayOverride=false`; script was `[FOUND]` from the start;
  call `handleLidClosed()` again (this is the exact call the display-removal
  callback makes, `Engine.swift:67`). Poll `.idle` ≤3 s. Assert
  `detector.calls == 1`, `lastResult == "FOUND"`. Events since mark:
  `skipped_docked`, then `check_started{trigger:"lid_close"}` → `check_result` →
  `phone_found` → `recovering_sleep{reason:"found"}`.
  `expect` name `"Display unplugged lid-closed: check runs"`.
  Fails today: real CG query (§1.2.5) — on the CI runner (no external display) case A
  cannot be expressed and case B's first half is vacuous.

### 4.15 T-WAKE — Wake interruptions (S10-10, X4)

Seams: S9 (internal `handleWake`), S4 (`lidClosedOverride`), S1, S6.

- **Case A (CHECKING interrupted → UNKNOWN):** pins `unknownSirens=false`,
  `alarmMode=chimeOnly`, notify none. Detector: slow fake (3 s, then FOUND).
  `handleLidClosed()`; poll `.checking`; call `handleWake()`.
  Assert immediately: state `.idle` (dryRun finish), `lastResult == "UNKNOWN"`,
  `lastRSSI == "—"`, spy `chimeCount == 1`. Sleep past fake return (+0.5 s):
  `lastResult` still `"UNKNOWN"` (generation bump, `Engine.swift:167`).
  Events: `check_started` → `check_interrupted_by_wake` → `notify_attempt{unknown}`
  → `recovering_sleep{reason:"wake_interrupted"}`; no `check_result`.
  `expect` name `"Wake during check becomes UNKNOWN"`.
- **Case B (WARNING kept):** NOT_FOUND, `warningSeconds=60`; poll `.warning`;
  `handleWake()`; assert state `.warning`; event `woke_warning_kept`; cleanup unlock.
  Name: `"Wake during warning keeps warning"`.
- **Case C (ALARMING kept):** siren pins as T-03, `alarmSeconds=60`; poll `.alarming`,
  snapshot spy `startCount`; `handleWake()`; assert state `.alarming`,
  `spy.isSirenOn`, `startCount` unchanged (already on → no restart,
  `Engine.swift:161`); event `woke_alarming_kept`; cleanup unlock.
  Name: `"Wake during siren keeps siren"`.
  Fails today: `handleWake` private + real lid read at `Engine.swift:156`.

### 4.16 T-RELAUNCH — Closed-lid restart evaluation (G10; simulated half of S10-11)

Seams: S7 (`evaluateInitialState()`), S4 (lidClosed/external overrides,
applyHold/releaseHold counters — including the unconditional stale-hold clear at
`Engine.swift:60`, which in the extraction must remain in `start()` _before_
`evaluateInitialState()`; assert its counter in case R1 via the start path or move
the clear into the extracted function — implementer's choice, but the test must
prove clear-before-evaluate ordering by counter timestamps/sequence numbers the spy
records), S6 log hook counts detector calls via `FakeDetector.calls`.
Pins: `alarmMode=chimeOnly`, notify none, `retries=1`.

| Case | Overrides + script                                                   | Steps                                       | Assertions                                                                                                                                                                                                                                                                  |
| ---- | -------------------------------------------------------------------- | ------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| R1   | `lidClosed=true, external=false`, script `[FOUND]`                   | `evaluateInitialState()`; poll `.idle` ≤3 s | `detector.calls==1`; spy sequence: `releaseHold` (stale clear) recorded **before** first `check_started`; events: `started{lidClosed:true}` → `check_started{trigger:"lid_close"}` → `check_result{FOUND}` → `phone_found` → `recovering_sleep{found}`; `applyHold` count 0 |
| R2   | `lidClosed=true, external=true`, script `[FOUND]`                    | evaluate; sleep 0.5 s                       | `detector.calls==0`; state `.idle`; events: `started`, `skipped_docked`; `applyHold` 0                                                                                                                                                                                      |
| R3   | `lidClosed=false, external=false`, `isArmedOverride=false` initially | evaluate                                    | `applyHold` count 1; `detector.calls==0`; no `check_started` event                                                                                                                                                                                                          |
| R4   | `lidClosed=false, external=true`                                     | evaluate                                    | `applyHold` 0; `detector.calls==0`; state `.idle`                                                                                                                                                                                                                           |

`expect` names: `"Relaunch lid-closed runs one check"`, `"Relaunch docked skips check"`,
`"Relaunch lid-open arms hold"`, `"Relaunch lid-open docked stays disarmed"`.
Fails today: logic fused into `start()` behind the dryRun early-return (S7 acceptance).

### 4.17 T-SMTP — SMTP reply codes (G7)

Seams: S8 (pure parser extraction). Two halves; the parser half needs no network,
no Keychain, no port 465. `expect` names: `"SMTP reply parser"`,
`"SMTP stage expectations"`.

**Half 1 — parser** (`consume(from: inout Data) -> Int?`), fresh buffer per case.
Assert returned code **and** residual buffer bytes exactly:

| #   | Input (fed in chunks)                     | Expected                                                                                                                           |
| --- | ----------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------- |
| 1   | `"220 mail.example\r\n"`                  | `220`, buffer empty                                                                                                                |
| 2   | `"220-one\r\n"` then `"220 two\r\n"`      | after chunk 1: `nil`, buffer unchanged; after chunk 2: `220`, empty (multiline continuation `250-` rule, `Notify.swift:275`)       |
| 3   | `"2"`, then `"50 ok\r\n"`                 | `nil`, then `250`, empty (split mid-code)                                                                                          |
| 4   | `"250 ok\r\n235 later\r\n"` (one chunk)   | first call `250`, residual exactly `"235 later\r\n"`; second call `235`, empty (coalesced; leftover preserved, `Notify.swift:278`) |
| 5   | `"221\r\n"`                               | `221`, empty (bare code, separator defaults to space, line 274)                                                                    |
| 6   | `"250-\r\n"` alone                        | `nil`, buffer unchanged (continuation with no final line)                                                                          |
| 7   | `"XYZ hello\r\n"`                         | `nil`, buffer unchanged (non-numeric prefix → wait; session layer converts EOF/timeout to failure)                                 |
| 8   | `"2\r\n"`                                 | `nil`, buffer unchanged (shorter than 3 chars)                                                                                     |
| 9   | `"250 ok\r\n"` then `"garbage"` (no CRLF) | `250` empty-residual after first; second call `nil` (unterminated tail retained)                                                   |

**Half 2 — stage expectations.** The expected-code/format logic is currently inline
in `readReply` (`Notify.swift:239-259`, failure string lines 242/253). To test it
without a connection, extract the pure decision the implementer already needs for
S8's sibling: `static func smtpStageFailure(stage: String, expected: Int, got: Int) -> String?`
returning `nil` on match else `"SMTP <stage>: expected <expected>, got <got>"`.
Assert this exact table (got = one-off wrong code per stage):

| Stage (`SMTPSession`) | Expected code | Wrong `got` in test | Expected failure string                   |
| --------------------- | ------------- | ------------------- | ----------------------------------------- |
| `greeting` (line 187) | 220           | 554                 | `SMTP greeting: expected 220, got 554`    |
| `EHLO` (191)          | 250           | 500                 | `SMTP EHLO: expected 250, got 500`        |
| `AUTH` (197)          | 235           | 535                 | `SMTP AUTH: expected 235, got 535`        |
| `MAIL` (202)          | 250           | 553                 | `SMTP MAIL: expected 250, got 553`        |
| `RCPT` (207)          | 250           | 550                 | `SMTP RCPT: expected 250, got 550`        |
| `DATA` (212)          | 354           | 503                 | `SMTP DATA: expected 354, got 503`        |
| `end of DATA` (220)   | 250           | 554                 | `SMTP end of DATA: expected 250, got 554` |
| `QUIT` (225)          | 221           | 500                 | `SMTP QUIT: expected 221, got 500`        |

Plus match cases: each stage with `got == expected` → `nil`.
**Known-risk pin (owner decision, do not silently "fix"):** a QUIT mismatch fails the
whole send (`Notify.swift:223-227`), so an already-accepted message is queued by the
Engine and re-sent on flush → duplicate mail. T-SMTP pins current behaviour; if the
owner prefers QUIT-lenient semantics (finish `true` regardless of QUIT reply), change
the QUIT row expectation and the session together, in one commit, with the duplicate-
delivery rationale recorded.
Out of scope for simulated tests: real `NWConnection` dialogue, TLS, and the
Keychain/host guards (`Notify.swift:132-142`) — §5.6 loopback/manual note.
Fails today: parser/stage logic is private and connection-coupled (S8 acceptance).

### 4.18 T-QUEUE — Queue persistence and flush semantics (G8)

Seams: S5(a) isolated `queueDefaults`, S5(b) `sendOverride` (scripted per-payload).
Setup (once per test run): assign fresh suite
`UserDefaults(suiteName: "com.sentinel.selftest.queue.\(UUID().uuidString)")!`,
remove its persistent domain; restore `.standard` at the end. Payloads:
`A = Payload(title:"t", body:"A-body")`, `B = Payload(title:"t", body:"B-body")`.
Flush completions are async (`Notify.swift:55-58`, main queue) — poll with timeout
and a semaphore/continuation; do not sleep-and-hope. `expect` names per case.

| Case                      | Steps                                                                                                                                                           | Assertions                                                                                                                                            |
| ------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------- |
| Q1 enqueue+persist        | `enqueue(A); enqueue(B)`                                                                                                                                        | `queuedCount==2`; raw `queueDefaults.data(forKey:"pendingNotify")` decodes (JSONDecoder `[Payload]`) to `[A, B]` in order                             |
| Q2 restart                | reassign `queueDefaults = UserDefaults(suiteName: sameSuite)!` (fresh instance, same suite — simulates process restart for persistence purposes); `queuedCount` | `2`, decoded equals `[A,B]`                                                                                                                           |
| Q3 flush all-success      | override completes `(true,"ok")` for every payload; `flush(settings: smtpSettings)`                                                                             | completion `(true, "2/2 sent")` per format at `Notify.swift:57`; `queuedCount==0`; `data(forKey:)==nil` (key removed, `Notify.swift:77`)              |
| Q4 flush partial          | re-enqueue A,B; override succeeds only for A (`payload == A`); flush                                                                                            | completion `(false, "1/2 sent")`; `queuedCount==1`; remaining decoded == `[B]` (per-payload removal, `removeOne` first-match `Notify.swift:61-69`)    |
| Q5 flush with method none | enqueue A; settings `notifyMethod=none`; flush with override counting calls                                                                                     | completion `(true, "queue empty")` (guard `Notify.swift:41` — pins the surprising keep-queue behaviour); override call count 0; `queuedCount` still 1 |
| Q6 corrupt data           | `queueDefaults.set(Data("garbage".utf8), forKey:"pendingNotify")`                                                                                               | `queuedCount==0` (decode-failure fallback `Notify.swift:73`); then `enqueue(C)` → count 1, decoded `[C]` (clean overwrite)                            |
| Q7 duplicate payloads     | `enqueue(A); enqueue(A)`; override always succeeds; flush                                                                                                       | completion `(true,"2/2 sent")`; count 0                                                                                                               |
| Q8 flush empty            | empty suite; flush (smtp settings)                                                                                                                              | completion `(true,"queue empty")`; override calls 0                                                                                                   |

Note: Q2 proves `UserDefaults` persistence, not process death; the true
kill-mid-flush case is §5.4 (the no-wipe-up-front design at `Notify.swift:42-43` is
what makes it safe, and Q4 is its in-process proxy).

### 4.19 T-SINGLE — Single-instance guard (G9; feature does not exist yet)

Prerequisite feature (implement first, test second): `enum SingleInstance` with
`static func acquire() -> Bool` / `static func releaseForTesting()` holding an
`flock(LOCK_EX|LOCK_NB)` fd on a lockfile under
`~/Library/Application Support/Lidvero/instance.lock` (create dir 0700) for process
lifetime. Wire it at the app entry only: in `AppDelegate.applicationDidFinishLaunching`
(`main.swift:258`) and/or before `app.run()` — **not** in the CLI branch
(`main.swift:266-269`), so `selftest`/`probe`/`enroll`/`status` are unaffected.
On refusal: log new event `duplicate_instance_refused` and terminate the new
instance (`NSApp.terminate(nil)` / `exit(0)` — must not call `Engine.shutdown()`
of the surviving instance, obviously, and must not touch the selector-12 hold).
Simulated unit test (same-process flock conflict works: separate open descriptions
conflict even in one process, flock(2)):
Setup: `releaseForTesting()` first (clean slate).

1. `acquire() == true`; `expect` name `"Single-instance: first acquire wins"`.
2. second `acquire() == false`; name `"Single-instance: second acquire refused"`;
   assert no `started` EventLog event was emitted by the refusal path (hook count of
   `started` unchanged — trivially true in unit context; the real proof is §5.5).
3. `releaseForTesting()`; `acquire() == true` again; name
   `"Single-instance: re-acquire after release"`. Teardown: release.
   Fails today: no such API (compile failure is the correct red state).
   Process-level verification: §5.5.

---

## 5. Hardware-only protocols (for clauses that cannot be simulated)

These are manual checklists with pass criteria and log greps. Log file:
`~/Library/Logs/Sentinel/events.jsonl` (JSON lines; `check` field = checkID).
Run `sentinel status` where noted. Record results against §9 Gate A/B criteria
(`Lidvero-design.md:120-124`) — this section does not change those thresholds.

### 5.1 Gate A/B (already defined; covers S10-01 locked clause, S10-02 conditions, S10-12)

`sentinel probe <addr> [name|lid]` (`main.swift:35-91`): 20 trials, phone beside /
locked+idle 30 min / pocket-bag / next room / out of range / BT off. Pass/fail per
`Lidvero-design.md:121` (next room recorded only → S10-12 evidence). Gate B `probe … lid`:
60 s awake log with no gaps + audible sound, repeated on AC/battery
(S10-09 partial evidence).

### 5.2 External display (S10-06, S10-07 hardware half)

1. Dock to external display, lid open: `sentinel status` shows `external: connected`.
   Close lid: Mac must **not** sleep and must **not** check — log gains
   `skipped_docked`, no `check_started` within 30 s. (S10-06)
2. With lid still closed, unplug the display: within ~5 s a check must run —
   `check_started{trigger:"lid_close"}` then `check_result` (FOUND iff phone pages).
   (S10-07)
3. Reconnect display, open lid, undock fully, close lid undocked: check runs
   (regression that skip is not sticky).

### 5.3 Muted / headphones siren routing (S10-09, S10-04 audio clause)

Chime-only week first (spec §9 step 4): with siren enabled for this test only,
headphones plugged in and system muted, lid closed on battery, phone BT off
(force NOT_FOUND): within warning+siren window the siren must be audible from the
**built-in speakers** (routing `Alarm.swift:152-161`, re-applied 0.5 s).
Pass criteria: audible built-in siren ≤1 s after `siren_started` log line; on unlock
(`alarm_cancelled_unlock`) siren stops and previous output device/volume/mute are
restored (check `system_profiler SPAudioDataType` / Control Centre before vs after);
repeat with headphones unplugged mid-siren (reapply timer must re-force built-in/max).

### 5.4 Kill / restart recovery (S10-11, G10 manual half)

1. Lid closed, phone absent: trigger WARNING. `kill -9` the app (`pkill -9 -f Lidvero`).
   LaunchAgent (`SuccessfulExit=false`, throttle 10 s) must relaunch it; log shows a
   new `started` and, lid still closed + no external display, a fresh
   `check_started{trigger:"lid_close"}` (T-RELAUNCH R1 in vivo). `sentinel status`
   afterwards: hold state consistent (ARMED only with lid open).
2. Repeat with `kill -9` **during CHECKING** (long page) — relaunched instance must
   not inherit a stale hold (`Engine.swift:60` clear) and must not stay awake in a
   bag: it checks once then sleeps (`recovering_sleep`).
3. Clean Quit from menu (successful exit) must **not** relaunch (plist semantics) —
   distinguishes crash recovery from user quit; hold released on quit.

### 5.5 Single-instance process test (G9 manual half)

After T-SINGLE lands: launch `Lidvero.app` twice (second launch e.g. via LaunchAgent
`RunAtLoad` while manually launched). Pass: exactly one Lidvero process survives
(`pgrep -fl Lidvero`), second exits promptly, log contains exactly one `started` per
real launch plus one `duplicate_instance_refused`, and the survivor still arms
(`sentinel status` sane, lid-close check still fires once — not twice).

### 5.6 SMTP end-to-end (G7 manual half)

With a real app-password in Keychain: NOT_FOUND lid-close on Wi-Fi → log shows
`notify_attempt` then (app status) `sent`; Gmail inbox receives one mail. Wrong app
password → `failed: SMTP AUTH: expected 235, got 535 (queued)` and exactly one
queued retry on next wake. Airplane-mode lid-close → queued (count in UI status),
delivered after wake+Wi-Fi with no duplicate (watch the QUIT-risk note in T-SMTP).

### 5.7 Power-source reapply in vivo (G5 manual half)

Lid open, armed (`sentinel status` ARMED): unplug/plug AC repeatedly — ARMED must
return/remain within seconds each time (IOPS source `Engine.swift:81-84`, not only
the 60 s timer). Close lid on battery mid-CHECKING and unplug: check still completes
or watchdog/UNKNOWN path fires; log must contain no gap > watchdog bound.

---

## 6. Prioritized implementation order

Rationale: unblock ALARMING first (three §10 rows + two reviewer gaps hang off it),
harvest zero-seam pure tests early, and land harness hygiene before adding volume.

| Priority | Work                                                                                                                 | Why first / risk                                                                                                                                                                                                                                                                                         |
| -------- | -------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| P0-1     | **T-00** harness hardening (pin settings, snapshot/restore, cheap history/result asserts in tests 1–4)               | Zero production risk; without it every later test can silently pass/fail on developer settings (X6) and CI/dev disagree.                                                                                                                                                                                 |
| P0-2     | **Seams S1 (SpyAlarm) + S6 (log hook)**                                                                              | Unblocks the largest cluster (T-03, T-UNLOCK, T-BATT-A, T-LIDOPEN-B, T-UNKPOL-on, T-FAILSAFE). Small, contained: one protocol, one closure. Risk: the `dryRun` condition change at `Engine.swift:356` — keep production (non-dryRun, real player) semantics byte-identical; spy only exists in selftest. |
| P0-3     | **Seams S2 + S3** (battery providers + poll interval; watchdog override)                                             | Ten-line changes; unlock G1/G2. No behaviour change at defaults.                                                                                                                                                                                                                                         |
| P0-4     | **Seam S5** (Notifier defaults + send override)                                                                      | Unlocks queue/notify-cancel/failsafe isolation and stops test pollution of the real queue (§1.2.4). Default-nil override = zero production change.                                                                                                                                                       |
| P1-1     | **T-CLASSIFY + T-RETRY** (pure, no seam)                                                                             | Cheapest certainty in the whole matrix; pins the UNKNOWN-vs-absent core safety property (spec §2) at the code-classification level. Do alongside P0.                                                                                                                                                     |
| P1-2     | **T-03 → T-UNLOCK → T-LIDOPEN** (vehicle + siren-cancel + no-cancel cases)                                           | Proves the siren state machine end-to-end; T-03 is the acceptance test for S1.                                                                                                                                                                                                                           |
| P1-3     | **T-BATT-A, T-WATCH, T-FAILSAFE, T-UNKPOL**                                                                          | The remaining Engine-path reviewer gaps; each is small once P0 seams land. T-WATCH also proves post-watchdog recovery.                                                                                                                                                                                   |
| P2-1     | **Seam S4 + T-DISPLAY + T-POWER + T-BATT-B**                                                                         | S4 touches many call sites in `Engine.swift` — do it as one careful pass with the call-site list in §3, including the line-150 `!dryRun` fix (G5). Slightly higher regression risk; hence after the spy-based tests prove the harness.                                                                   |
| P2-2     | **Seam S9 + T-WAKE; Seam S7 + T-RELAUNCH**                                                                           | One-word visibility change; then the `evaluateInitialState` extraction (mechanical move, covered by R1–R4).                                                                                                                                                                                              |
| P2-3     | **T-NOTIFY-CANCEL** (with its one-line generation-guard fix, §4.11)                                                  | Behaviour-changing fix — needs the explicit expectation decision recorded. Do after S5, before relying on queue behaviour in the field.                                                                                                                                                                  |
| P2-4     | **T-QUEUE (Q1–Q8)**                                                                                                  | Pure persistence logic once S5 lands; Q4 is the in-process proxy for kill-mid-flush safety.                                                                                                                                                                                                              |
| P3-1     | **Seam S8 + T-SMTP** (parser + stage table)                                                                          | Extraction is mechanical; the QUIT-duplicate decision (§4.17) is an owner call — pin current behaviour first, revisit deliberately.                                                                                                                                                                      |
| P3-2     | **Single-instance feature + T-SINGLE**                                                                               | Only item requiring net-new production behaviour (G9). Feature first, unit test, then §5.5 process protocol. Schedule after the test-only wins; nothing else depends on it.                                                                                                                              |
| P4       | **§5 hardware protocols** (display §5.2, audio §5.3, kill/restart §5.4, single-instance §5.5, SMTP §5.6, power §5.7) | Run on the target M1 Pro hardware per Gate A/B cadence; update this matrix's S10-06/07/09/11 rows to `covered-hardware-only` with dates/results once actually executed (today S10-09/11 rest on partial procedure existence, S10-06/07 on none).                                                         |

Skipped by design (recorded so nobody re-proposes them): simulating `dryRun` sleep
as a real `pmset sleepnow` (would sleep the CI/dev machine); loopback SMTP server
(blocked by the `smtp.gmail.com:465` guard, `Notify.swift:132` — parser-level tests
give the same coverage for far less machinery); process-death simulation in-process
for S10-11 (T-RELAUNCH + §5.4 split the logic from the lifecycle honestly);
`checkOnLidOpen` path (spec §11 owner decision, not §10).

---

## Appendix — Event names referenced

All from `Engine.swift` unless noted; `checkID` present where the log call passes it.

`started`, `skipped_docked`, `screenlock_not_immediate`, `notify_not_configured`,
`woke`, `woke_alarming_kept`, `woke_warning_kept`, `check_interrupted_by_wake`,
`battery_floor_sleep`, `check_started`, `check_watchdog_timeout`, `check_result`,
`phone_found`, `notify_attempt`, `warning_started`, `alarm_suppressed_chime_only`,
`siren_started`, `siren_limit_reached`, `siren_battery_floor`, `siren_failed`
(`Alarm.swift:56`), `alarm_cancelled_unlock`, `check_cancelled_lid_opened`,
`check_cancelled_unlock`, `recovering_sleep` (reasons: `found`, `unknown`,
`watchdog`, `wake_interrupted`, `chime_only_end`, `alarm_limit`, `battery_floor`),
`sleep_failed`, `sleep_retry_failed`, `idle` (reasons: `unlocked`,
`lid_reopened_during_check`), `lid_opened`.
New event required by T-SINGLE: `duplicate_instance_refused` (does not exist yet).
