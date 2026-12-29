# Lidvero post-fix recovery architecture — design only (no code)

Status: **design for implementation after the in-flight Engine/LidSleep/Alarm
edits land.** This document changes no behaviour. It specifies the post-fix
architecture for Claude-review P0-1…P0-4 + Q3 (`docs/claude-review.txt`).

Scope rule: settled decisions in the review brief are not reopened (one macOS
app, selector-12 primary, page-known-address BT, UNKNOWN ≠ absent, lid-open
does not cancel WARNING/ALARMING _when the lock is confirmed_, brief
lid-closed wakefulness). Every deviation below is labelled fallback, recovery
path, or an explicit owner decision.

| Claude item                                                                               | § here                          |
| ----------------------------------------------------------------------------------------- | ------------------------------- |
| P0-1 idle sleep cuts off episode                                                          | §1 assertion, §4 deadlines      |
| P0-2 power change undoes lid-closed wake                                                  | §4 wake/power reapply rule      |
| P0-3 failed lock strands alarm                                                            | §3 lock confirmation + fallback |
| P0-4 crash relaunch, lid closed                                                           | §2 journal + launch reconcile   |
| Q3 single cleanup, release-verify, lid latch, episode IDs, ContinuousClock, unlock backup | §4, §5, §6                      |

---

## 0. Coordination snapshot and re-grep gates (read first)

Two agents are concurrently editing `Engine.swift` / `LidSleep.swift` /
`Alarm.swift`. This design is written against **interfaces/symbols**, not line
numbers. Line references below are as-read at design time and will drift.

Snapshot at design time (`git status --short` in `/Users/apple/sentinel`):
`Alarm.swift`, `Detector.swift`, `Engine.swift`, `Settings.swift`,
`main.swift` modified (plus docs/build files); `LidSleep.swift` clean at that
instant. Treat that as stale immediately.

**Gate G0 — before starting any stage, and again before merging it:**

```sh
git status --short && git diff --stat
grep -n "func enterWarning\|func enterAlarmingOrChimeEnd\|func finishTo\|func handleWake\|func handleLidOpened\|func handleUnlock\|func runCheck\|func sendNotification\|func applyOutcome\|func beginEpisode\|func checkScreenLock\|func reapplyHoldIfNeeded\|func powerSourceChanged" Sources/Sentinel/Engine.swift
grep -n "func setLidSleep\|func applyHold\|func releaseHold\|func lockScreenNow\|func sleepNow\|func clamshellCausesSleep\|func lidClosed\|func isScreenLocked\|IdleAssertion" Sources/Sentinel/LidSleep.swift
grep -n "func startSiren\|func stopSiren\|func saveAudioState\|func restoreAudioState\|SavedAudio" Sources/Sentinel/Alarm.swift
grep -n "struct Payload\|static func enqueue\|static func flush\|static func send" Sources/Sentinel/Notify.swift
```

If any symbol was renamed/moved by the in-flight agents, update the signature
tables in §7 in the same PR — do not improvise new names. Freeze these names
before Stage 2: `episodeID`, `acquireIdleAssertion(reason:)`,
`forceReleaseIdleAssertions()`, `isScreenLocked() -> Bool?`,
`AlarmPlayer.SavedAudioState`, `snapshotAudioState()`,
`restoreAudioState(_:)`, `cleanup(episodeID:reason:destination:)`,
`EpisodeJournalStore`.

**Current interfaces relied on (as-read):**

- `Engine` (`@MainActor final class`): `state: EngineState`
  (`.idle/.checking/.warning/.alarming/.recovering`, `didSet → changed()`),
  `generation: Int`, `warningWork/alarmWork/watchdogWork/sleepRetryWork:
DispatchWorkItem?`, `batteryTimer/reapplyTimer`, `lid = LidController()`,
  `alarm = AlarmPlayer()`, `dryRun`. Key methods: `start()`,
  `handleWake()`, `handleLidClosed()`, `handleLidOpened()`,
  `handleUnlock()`, `runCheck(trigger:)`, `applyOutcome(_:checkID:trigger:)`,
  `sendNotification(checkID:kind:enableSiren:generation:)`,
  `enterWarning(checkID:)`, `enterAlarmingOrChimeEnd(checkID:)`,
  `finishToSleep(reason:)`, `finishToIdle(reason:)`,
  `checkScreenLockImmediateSetting()`, `reapplyHoldIfNeeded()`,
  `powerSourceChanged()`, `shutdown()`.
- `LidController`: selector-12 via `setLidSleep(disabled:)`,
  `applyHold() -> Bool` (read-back via `clamshellCausesSleep()`),
  `releaseHold()`, `lidClosed()`, `hasExternalDisplay()`,
  `lockScreenNow()` = `Shell.runAsync pmset displaysleepnow`,
  `sleepNow()` = `Shell.runAsync pmset sleepnow`. **Both `Bool` returns mean
  "pmset process launched", not "locked"/"asleep"** — central to §3/§5.
- `AlarmPlayer`: private `savedDevice/savedVolume/savedMuted`,
  `saveAudioState()` (called only inside `startSiren()`),
  `restoreAudioState()` (private), `stopSiren(restore:)` restores **only if
  `isSirenOn`** (degraded siren ⇒ audio never restored — fixed in §2/§5).
- `Notifier.Payload { title, body }`, queue persisted as
  `[Payload]` JSON in `UserDefaults` key `pendingNotify`,
  `enqueue` appends unconditionally, `flush` sends all in parallel and
  `removeOne` matches by full-value equality.
- `EventLog` JSONL at `~/Library/Logs/Lidvero/events.jsonl`, dir `0o700`, file
  `0o600`; `EventLog.log(checkID:event:fields:)`; `recentLines(limit:)`
  exists (used by selftest assertions).
- `CLI.runSelftest()` in `main.swift`: `Engine(dryRun: true)` +
  `FakeDetector`, `warningSeconds/alarmSeconds = 1` in test settings.
  New simulated tests (§8) extend this; hardware-only checks stay `SKIP`
  prints until someone runs them.

Known current-code defects this design absorbs (verify at G0, may already be
fixed in-flight): wake-in-CHECKING mints a **new** UUID instead of reusing
the episode ID; `handleWake` WARNING branch only logs; `reapplyHoldIfNeeded`
is a no-op during active episodes (so power changes mid-episode do nothing);
`finishToSleep` failure path sets `.idle` while the lid is still closed
(strand/retrigger risk, Q3 latch in §5); `audioForced` is never set;
`screenLockImmediate` parsing is `output.lowercased().contains("immediate")`.

---

## 1. `PreventUserIdleSystemSleep` assertion lifecycle (P0-1)

**Invariant:** during CHECKING, WARNING and ALARMING the Mac cannot idle-sleep
(selector-12 already covers clamshell sleep; it does **not** cover idle
sleep). Outside an episode no Lidvero assertion exists, so normal idle sleep
timing is untouched. Display sleep is allowed — `displaysleepnow` at CHECKING
entry already sleeps the display, and audio/BT need only a wakeful system.

### API (all in `LidSleep.swift` / `LidController`, next to selector-12)

`LidSleep.swift` already imports `IOKit.pwr_mgt`, which provides the assertion
APIs. No new entitlement, no root.

```swift
// LidController additions
var assertionsEnabled: Bool = true            // Engine(dryRun:) sets false; refcount still counted
private(set) var idleAssertionRefCount: Int = 0
var idleAssertionHeld: Bool { idleAssertionID != nil }
private var idleAssertionID: IOPMAssertionID?

@discardableResult
func acquireIdleAssertion(reason: String) -> Bool
// refcount += 1. If enabled && idleAssertionID == nil, create once:
//   var id: IOPMAssertionID = 0
//   IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleSystemSleep,
//       IOPMAssertionLevel(kIOPMAssertionLevelOn), reason as CFString, &id)
// Returns false only if creation failed (refcount still incremented so
// release stays symmetric; failure is logged by caller-visible event).

func releaseIdleAssertion()
// refcount = max(0, refcount - 1); at 0: IOPMAssertionRelease(id), id = nil.
// No-op at 0 (underflow-safe). Idempotent by construction.

func forceReleaseIdleAssertions()
// Releases the IOPM assertion if held and zeroes the refcount.
// Used by §5 cleanup and Engine.shutdown() as the belt-and-braces release.

@discardableResult
func reacquireIdleAssertionAfterWake(reason: String) -> Bool
// force-release, then create a fresh assertion with refcount = 1.
// Wake/power paths (§4) call this: never trust that an assertion created
// before a sleep still exists after it.
```

Reason string: `"Lidvero episode \(episodeID) \(state)"` — visible in
`pmset -g assertions`, carries no phone address or secrets.

### Lifecycle contract (Engine is the sole acquirer)

1. **Acquire exactly once per episode**, as the first side-effect of episode
   begin (Stage 2 adds `beginEpisode`, §7), _before_ `lockScreenNow()` and
   before the BT page starts. No acquire in `start()`, `armNow()`, or the
   idle `applyHold()` path — that is what keeps idle sleep intact outside
   episodes.
2. `enterWarning` / `enterAlarmingOrChimeEnd` / wake-resume do **not**
   re-acquire (refcount stays 1); they may call `reacquire…AfterWake` only on
   the wake/power paths in §4.
3. **Release only from §5 `cleanup(episodeID:…)`** via
   `forceReleaseIdleAssertions()`, plus `Engine.shutdown()` (graceful quit;
   the kernel also releases assertions at process death, so a `kill -9`
   cannot leak one — verify in §8).
4. Log `idle_assertion_acquired/released/refreshed` with `refCount` before
   and after, at every transition. A refcount ≠ 0 observed in IDLE is a bug
   alarm in tests, not a silent state.

`dryRun` handling: with `assertionsEnabled = false` the refcount logic runs
but no IOPM call is made, so `lidvero selftest` exercises acquire/release balance
without touching system power settings.

### Test

- _Selftest:_ construct `LidController` (enabled): acquire ×2 ⇒ one held ID,
  `refCount == 2`; release ×2 ⇒ `idleAssertionHeld == false`; third release
  is a no-op. Dry-run Engine: after every terminal path `refCount == 0`.
- _Hardware (the P0-1 test):_ set battery idle-sleep to 1 minute
  (`pmset -b sleep 1`, operator action, restore after). Phone absent, lid
  close, full 3-minute siren: siren audible throughout, `pmset -g log` shows
  **no** `Entering Sleep` between `check_started` and `siren_limit_reached`;
  `pmset -g assertions` shows Lidvero's `PreventUserIdleSystemSleep` during the
  episode and not after. Control: lid open, no episode, wait 70 s ⇒ Mac
  idle-sleeps normally. Kill `-9` mid-siren ⇒ assertion gone after death.

---

## 2. Episode recovery journal (P0-4, P1-7)

**Invariant:** every launch reconciles the persisted episode, lid, lock,
clamshell flag and saved audio before doing anything else. Process death is
not a terminal state; only §5 `cleanup` is.

### Schema — new file `Sources/Sentinel/EpisodeJournal.swift`

```swift
struct EpisodeJournal: Codable, Equatable {
    var version: Int = 1
    var episodeID: String            // == the checkID value used in EventLog ("check" field)
    var state: String                // "CHECKING" | "WARNING" | "ALARMING" only — never IDLE/RECOVERING
    var trigger: String              // "lid_close" | "lid_open" | "launch_reconcile" | …
    var startedWall: Date
    var deadlineWall: Date?          // WARNING/ALARMING cap deadline (CHECKING: watchdog deadline)
    var durationSeconds: Double?     // nominal cap, for clamping after relaunch (§4)
    var deadlineContinuousSeconds: UInt64? // mach_continuous_time() at deadline set (diagnostic/cross-check)
    var lockConfirmed: Bool?         // nil = unknown/unconfirmed; set at WARNING entry (§3)
    var lockFallbackArmed: Bool      // lid-open cancels this episode (§3)
    var savedAudio: AlarmPlayer.SavedAudioState?
    var lidClosedAtStart: Bool
}
```

Deliberately **excluded**: phone address, BT details, credentials, settings
snapshot. Recovery re-reads live settings; the journal carries episode
identity only.

```swift
// in Alarm.swift (same module, no import needed)
struct SavedAudioState: Codable, Equatable {
    var deviceID: UInt32             // AudioDeviceID
    var deviceName: String           // diagnostic only (restore fallback, §8 open Q)
    var volume: Float                // kAudioDevicePropertyVolumeScalar
    var muted: Bool
}
```

```swift
enum EpisodeJournalStore {
    static var fileURLOverride: URL? // test-only; must be nil in the app
    static var fileURL: URL          // ~/Library/Logs/Lidvero/episode.json (override wins)
    static func write(_ journal: EpisodeJournal) -> Bool   // atomic + fsync, below
    static func read() -> EpisodeJournal?                  // nil if absent/corrupt (corrupt ⇒ quarantine)
    static func clear(episodeID: String) -> Bool           // delete only if on-disk ID matches
    static func quarantineCorruptFile()                    // rename to episode.json.corrupt-<ts>
}
```

### Location, permissions, atomicity

- Path: `~/Library/Logs/Lidvero/episode.json` — same directory `EventLog`
  already creates (`0o700` dir, `0o600` file). Not `UserDefaults` (the notify
  queue's store is not fsynced/atomic and is suite-migrated), not `/tmp`.
  The store creates the directory explicitly rather than relying on
  `EventLog.fileURL`'s side effect.
- Write: encode JSON → write `episode.json.tmp` in the **same** directory →
  `FileHandle.synchronize()` (fsync) → close → `rename(2)` over
  `episode.json` → fsync the directory fd. A torn write can only leave a
  stale `.tmp`, never a torn `episode.json`.
- Writes happen **only on `@MainActor`** (Engine confinement — no lock
  needed in-process; the existing single-instance `flock` in `main.swift`
  excludes a second process). Each write is logged as
  `episode_journal_written` with `state` + `episodeID` (not the contents).
- `clear(episodeID:)` deletes the file only if the on-disk `episodeID`
  matches; a mismatch means a newer episode owns the file — log
  `episode_journal_clear_skipped` and leave it.

### When written / cleared (Engine, Stage 2)

| Moment                                                   | Write                                                                                                                                                                                                                                                                                                                                                                                     |
| -------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| CHECKING entry (`beginEpisode`, §7)                      | `state=CHECKING`, trigger, `startedWall`, `lidClosedAtStart`, `savedAudio` = **read-only snapshot** `alarm.snapshotAudioState()` (no audio mutated yet — this is the pre-episode baseline, so a relaunched process can never snapshot "max volume" as the original), watchdog `deadlineWall`                                                                                              |
| WARNING entry (`enterWarning`)                           | `state=WARNING`, `deadlineWall`/durations, `lockConfirmed` + `lockFallbackArmed` from the §3 WARNING-entry recheck                                                                                                                                                                                                                                                                        |
| ALARMING entry (`enterAlarmingOrChimeEnd`)               | `state=ALARMING`, alarm-cap `deadlineWall`, `savedAudio` re-snapshotted if the CHECKING snapshot was nil. **Ordering is fixed:** snapshot → journal write (fsync) → `alarm.startSiren(adopting:)`. A crash between force-volume and journal-write is then impossible; a crash after write but before force leaves the siren unrestored-but-unforced, which reconcile handles idempotently |
| Terminal (§5 cleanup, after audio restore, before sleep) | `clear(episodeID:)`                                                                                                                                                                                                                                                                                                                                                                       |

`RECOVERING`/`IDLE` are never journalled. A journal containing them (future
version aside) is treated as corrupt (below).

### Corruption handling (`read()`)

Decode failure, `version ≠ 1`, empty `episodeID`, unknown `state` raw value,
or unparseable deadline ⇒

1. log `episode_journal_corrupt` (byte count only — no contents),
2. `quarantineCorruptFile()` (keep at most one quarantine file),
3. return `nil` — reconcile proceeds as "no journal" (§2 table, last rows)
   **but logs `audio_restore_skipped_no_saved`** if the physical audio state
   looks forced. Corruption never sirens, never crashes, never blocks launch.
4. A leftover `episode.json.tmp` at launch is deleted silently (its rename
   never committed, so the previous `episode.json` is authoritative).

### Launch reconcile (Engine.start(), Stage 2; lock inputs arrive Stage 3)

Order inside `start()` — physical safety before any episode logic:

0. `_ = lid.setLidSleep(disabled: false)` (existing first line, kept), but
   first log `clamshellCausesSleepAtLaunch` — this answers P0-4's "does the
   selector-12 bit survive process death?" on every launch. Any assertion
   from the dead process is already gone (kernel releases at death).
1. Read journal (`EpisodeJournalStore.read()`, corruption rules above).
2. Read physical state: `lidClosedNow`, `hasExternalDisplay()`,
   `clamshellCausesSleep()`, `isScreenLocked()` (§3; nil until Stage 3 —
   treat as unconfirmed), battery/AC.
3. Precedence: **external display now ⇒ docked wins over every resume
   branch** — restore `savedAudio` if present, `clear(episodeID:)`, log
   `skipped_docked_recovered`, apply no hold, start no check.
4. Dispatch on the table below (`reconcilePersistedEpisodeAtLaunch()`).
   Only if there is no journal does the existing launch behaviour run
   unchanged (lid closed ⇒ one fresh `runCheck("lid_close")`; lid open ⇒
   `applyHold()`).

| Journal        | Lid / lock now                                                            | Remaining (§4 clamp) | Action                                                                                                                                                                                                                                                                                                                                                                                                                                                                               |
| -------------- | ------------------------------------------------------------------------- | -------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| CHECKING       | any                                                                       | —                    | **UNKNOWN path, terminal.** Log `episode_recovered_checking_unknown`. Chime once, notify `kind=unknown` with the _same_ `episodeID` (dedupe §6), no new BT page (the crashed page result is unknowable; a fresh page would mint a second episode for one closure). Then `cleanup(.sleep)` if lid closed, else `cleanup(.idle)`. **Does not escalate to WARNING even if `unknownSirens` is set** — a crash is an app fault, not evidence of absence. Explicit owner decision, see §8. |
| WARNING        | unlocked (`false`)                                                        | any                  | Owner returned while dead: restore audio if present, `cleanup(.idle, reason: recovered_unlocked)`. No chime, no new notification (already sent at NOT_FOUND).                                                                                                                                                                                                                                                                                                                        |
| WARNING        | locked (`true`) **or** unconfirmed (`nil`)                                | `> 0`                | Resume WARNING: `state=.warning`, **original** `deadlineWall` unchanged, schedule work for remaining (§4), reapply holds (`reapplyEpisodeHolds`) if lid closed. `nil` also sets `lockFallbackArmed=true` + journal rewrite. Lid-open-now does not cancel here (locked case = settled rule; unconfirmed case ⇒ lid-open subsequently cancels via §3).                                                                                                                                 |
| WARNING        | locked/unconfirmed                                                        | `≤ 0`                | Deadline expired while dead: pass through the normal WARNING-expiry logic (`enterAlarmingOrChimeEnd` path, Stage 4 name per §7) with a fresh ALARMING deadline if siren mode — do not restart WARNING.                                                                                                                                                                                                                                                                               |
| ALARMING       | unlocked (`false`)                                                        | any                  | Restore `savedAudio` first, `cleanup(.idle, reason: recovered_unlocked)`.                                                                                                                                                                                                                                                                                                                                                                                                            |
| ALARMING       | locked/unconfirmed, no fallback-cancel (lid closed, or lid open + locked) | `> 0`                | **Resume siren to the original wall deadline.** `alarm.startSiren(adopting: journal.savedAudio)` (§2 ordering note: adopt-and-force, no restore-then-force blip), assertion + selector-12 reapplied with read-back if lid closed, cap work scheduled for remaining. Journal rewritten `state=ALARMING` (same deadline).                                                                                                                                                              |
| ALARMING       | lid open + unconfirmed (fallback armed)                                   | any                  | Fallback cancel: restore `savedAudio` first, `cleanup(.idle, reason: recovered_lid_open_lock_unconfirmed)`.                                                                                                                                                                                                                                                                                                                                                                          |
| ALARMING       | any                                                                       | `≤ 0`                | Cap expired while dead: **no siren.** Restore audio first, `cleanup(.sleep)` (lid closed) / `.idle`, log `episode_recovered_alarm_expired`. The wall deadline includes dead time — the cap is never extended by downtime.                                                                                                                                                                                                                                                            |
| none / corrupt | lid closed, no ext display                                                | —                    | Existing behaviour: fresh `runCheck(trigger: "lid_close")`.                                                                                                                                                                                                                                                                                                                                                                                                                          |
| none / corrupt | lid open                                                                  | —                    | Existing behaviour: `applyHold()`.                                                                                                                                                                                                                                                                                                                                                                                                                                                   |

Stale-journal guard: if `startedWall` is older than
`duration + watchdog + 600 s` grace (app not relaunched for a long time),
remaining computes to `≤ 0` and the terminal branches fire anyway; log
`episode_journal_stale` with the age so the anomaly is visible.

### Test

- _Selftest_ (`EpisodeJournalStore.fileURLOverride` → temp dir): round-trip
  write/read/clear; clear with wrong ID leaves file; corrupt bytes ⇒ `read()`
  nil + quarantine file exists + `.tmp` leftover removed. Pre-seeded dry-run
  Engine per table row: CHECKING⇒idle + `episode_recovered_checking_unknown`
  in `EventLog.recentLines`, WARNING remaining>0⇒`.warning`, ALARMING
  remaining>0⇒`.alarming` (dry-run siren suppressed, assert via log +
  deadline fields), expired ALARMING⇒idle, unlocked WARNING⇒idle.
- _Hardware (P0-4 test):_ `kill -9` in CHECKING (during page), WARNING, and
  ALARMING (≥5 s in), ×3 each, LaunchAgent relaunch each time. Record
  `AppleClamshellCausesSleep` before kill and after relaunch (answers the
  survival question). ALARMING resume ends within ±2 s of the original wall
  deadline; audio device/volume/mute exactly as before the episode;
  CHECKING recovery logs exactly one `check_started` for the `episodeID`.

---

## 3. Lock confirmation and the lid-open fallback (P0-3)

**Invariant:** WARNING is entered with a confirmed lock, _or_ — when lock
cannot be confirmed — lid-open cancels this episode. Normal behaviour
(confirmed lock) is unchanged: lid-open alone never cancels WARNING/ALARMING,
only unlock does. The fallback exists solely for the broken-precondition
case where no unlock event will ever arrive.

### Concrete macOS API — `LidController.isScreenLocked()`

Primary (public Quartz session dictionary; `LidSleep.swift` already imports
CoreGraphics — add `import ApplicationServices` only if the SDK in use
requires it for `CGSession.h`, compile-gated at Stage 1):

```swift
func isScreenLocked() -> Bool?
// CGSessionCopyCurrentDictionary() as NSDictionary?
//   ["CGSSessionScreenIsLocked"] as? Bool     // kCGSessionScreenIsLocked
// nil dictionary or missing key ⇒ nil (API unavailable in this session context)
```

Return type is a **tri-state by design**: `true` locked, `false` unlocked,
`nil` unknown. Callers must treat `nil` exactly like unconfirmed — never as
locked. The private SkyLight (`SLS*`/`CGSModule`) route is explicitly
**rejected as primary**: undocumented, session/connection plumbing, and
brittle across the same OS updates that threaten selector-12. If the §8
hardware probe shows the dict is always `nil` from the LaunchAgent session
on macOS 27.2, the design still works: every episode runs fallback-armed
(lid-open cancels), which is safe-degrading, and the probe result is logged
per launch (`screen_lock_api_available` true/false) so the degradation is
visible, not silent.

Backup event source (already wired): `com.apple.screenIsLocked` /
`com.apple.screenIsUnlocked` DistributedNotifications. The unlock observer
exists today; add a lock observer only to update the in-memory
`episodeLockConfirmed` fast (the §3 poll below is authoritative; the
notification is a latency optimisation, per Q3 "back up the notification
with a session-state check").

### Arm-time precondition check (existing, hardened)

`Engine.checkScreenLockImmediateSetting()` (sysadminctl `-screenLock status`)
already runs at `start()` and logs `screenlock_not_immediate` but arms
anyway (settled §11 surface-only policy — **not changed here**). Stage 3
only: (a) extract the parse into a pure
`static func lockSettingIsImmediate(sysadminctlOutput: String) -> Bool`
(fixture-testable; the current `contains("immediate")` is fragile), (b) also
call it from `armNow()`, (c) expose the result as `screenLockImmediate`
(already a published property) so UI can show "lock not immediate — lid-open
will cancel if lock unconfirmed". If the owner later wants a hard gate, that
is a policy change outside P0-3.

### Flow

1. CHECKING entry: existing `lockScreenNow()` unchanged (its `Bool` means
   "pmset launched"). Then start the episode poll (§4/§5 timer list):
   every 0.5 s for the first 3 s of the episode, read `isScreenLocked()`;
   store `episodeLockConfirmed: Bool?`. This absorbs pmset-process launch
   lag + screensaver-begin lag without blocking the BT page.
2. **WARNING entry (authoritative recheck):** one synchronous
   `isScreenLocked()` read on `@MainActor` (cheap dict copy; no `await`
   between read and journal write — MainActor serialises it against
   lid/unlock handlers).
   - `true` ⇒ `lockConfirmed=true`, `lockFallbackArmed=false`.
   - `false`/`nil` ⇒ `lockConfirmed=false/nil`, **`lockFallbackArmed=true`**,
     journal written with both fields + log `lock_unconfirmed_at_warning`.
3. If a later poll confirms the lock during WARNING **and no lid-open has
   been processed yet**, disarm the fallback (`lockFallbackArmed=false`,
   journal rewrite, log `lock_fallback_disarmed`). The race window is
   documented, not hidden: if the owner opens the lid in the ~seconds
   before confirmation lands, the episode cancels — acceptable, that is the
   fallback doing its job.
4. **Unlock backup (Q3):** once `episodeLockConfirmed == true` has been
   observed, a subsequent poll reading `false` synthesises
   `handleUnlock()` (same path as the notification). While never-confirmed,
   the transition check is disabled (cannot distinguish unlocked from
   never-locked) and the fallback covers the owner instead.

### Precise change list (§3)

| File                          | Function                                              | Change                                                                          |
| ----------------------------- | ----------------------------------------------------- | ------------------------------------------------------------------------------- |
| `LidSleep.swift`              | `LidController.isScreenLocked()`                      | **new** (above). `lockScreenNow()` signature/semantics unchanged.               |
| `Engine.swift`                | `checkScreenLockImmediateSetting()`                   | extract pure parse; also call from `armNow()`                                   |
| `Engine.swift`                | `runCheck(trigger:)`                                  | after `lockScreenNow()`: start lock poll (Stage 3)                              |
| `Engine.swift`                | `enterWarning(checkID:)` → `enterWarning(episodeID:)` | synchronous recheck; set `lockFallbackArmed`; journal write carries both fields |
| `Engine.swift`                | `handleLidOpened()`                                   | new branch (below)                                                              |
| `Engine.swift`                | `handleWake()` WARNING branch                         | lock recheck per §4 rule                                                        |
| `Engine.swift`                | episode poll (§4)                                     | lock-transition ⇒ synthesise `handleUnlock()`                                   |
| `Alarm.swift`, `Notify.swift` | —                                                     | no change for §3                                                                |

`handleLidOpened()` new logic (replaces the flat "WARNING/ALARMING: ignore"):

```swift
// in .warning / .alarming:
if lockFallbackArmed {
    // broken precondition: no unlock event will ever arrive for this episode
    log("episode_cancelled_lid_open_lock_unconfirmed")
    cleanup(episodeID: id, reason: "lid_open_lock_unconfirmed", destination: .idle)
} else {
    log("lid_opened_during_episode_ignored")   // settled behaviour, confirmed lock
}
```

This preserves the settled rule for the confirmed case (almost certainly a
thief opening the lid on a locked Mac — siren must continue) and changes
behaviour **only** for episodes where P0-3 applies.

### Test

- _Selftest_ (needs the injectable provider in §7 —
  `Engine.lockStateProvider: () -> Bool?`, default `{ lid.isScreenLocked() }`):
  provider=`true` ⇒ lid-open in WARNING does **not** cancel;
  provider=`nil`/`false` at WARNING entry ⇒ lid-open in WARNING cancels to
  idle; same pair in ALARMING; poll confirms after WARNING entry ⇒ fallback
  disarmed, lid-open then ignored; locked→unlocked poll transition ⇒
  synthesised unlock cancels. Pure-parse fixtures for
  `lockSettingIsImmediate` (immediate / 5-minute / empty / garbage output).
- _Hardware (P0-3 test):_ set "Require password" delay to 5 minutes, close
  lid: display sleeps but session stays unlocked ⇒ WARNING entry logs
  unconfirmed, lid-open cancels (no siren on an open, unlocked desktop).
  Restore immediate: lid-open in WARNING does **not** cancel, siren proceeds
  until unlock. Probe on this Mac/OS: `isScreenLocked()` true within 3 s of
  `displaysleepnow`, false after unlock — if the dict is nil in the agent
  session, record it (§8) and ship fallback-armed-by-default knowingly.

---

## 4. Deadlines: `ContinuousClock` caps, wake/power rules (P0-2, Q2/Q3)

**Invariant:** after any wake, power-source, or display event during an
episode, holds are reapplied + read back and the episode resumes against the
**original** deadline. Sleeping time counts against WARNING and ALARMING
caps (a suspending `DispatchQueue.asyncAfter(.now() + …)` timer silently
donates the sleep duration to the siren — that is the bug).

### Mechanism

Keep the existing `DispatchWorkItem` triggers (they are good wake-up
hints), but make a stored continuous deadline authoritative:

```swift
private var episodeDeadlineContinuous: ContinuousClock.Instant?
private var episodeDeadlineWall: Date?
private var episodeDurationSeconds: Double?

private func setEpisodeDeadline(duration: Duration)   // sets all three + journal fields
private func remainingContinuous() -> Duration?       // deadline - ContinuousClock.now (can be ≤ 0)
private func effectiveRemaining() -> Duration?        // §2 reconcile: clamp(wallDeadline-now, 0, duration)
```

`ContinuousClock` is `mach_continuous_time`-based: it keeps counting across
system sleep, unlike `DispatchTime.now()`. At WARNING/ALARMING entry:
`setEpisodeDeadline(.seconds(settings.warningSeconds/alarmSeconds))`, then
schedule the work item for that duration as today. When a work item fires it
must **re-check before acting** (early fire, spurious wake, reschedule race):

```swift
guard let r = remainingContinuous(), r <= .zero else {
    if let r { scheduleDeadlineWork(after: r, episodeID: id, generation: gen) } // reschedule, log deadline_recheck
    return
}
// deadline genuinely reached ⇒ transition (state + episodeID + generation guards)
```

Cross-relaunch authority is the **wall** deadline (a `ContinuousClock.Instant`
is boot-scoped and not faithfully persistable); in-process wake authority is
the continuous instant. `deadlineContinuousSeconds` in the journal is a
diagnostic cross-check only. Clamp on reconcile:
`remaining = min(max(deadlineWall - now, 0), duration)` — a wall clock moved
backwards can never extend a siren beyond its cap, one moved forwards expires
it immediately. Both anomalies are logged (`wall_deadline_clamped`).

Watchdog: unchanged in this design (wake-in-CHECKING ⇒ UNKNOWN already bounds
it); applying the same re-check pattern is a Stage-4 optional, not required.

### `handleWake()` — rewritten per state

Common first steps for CHECKING/WARNING/ALARMING:
`reapplyEpisodeHolds(episodeID:event: "wake")` — selector-12 read-back
(`applyHold()` if `clamshellCausesSleep()` came back true) and
`lid.reacquireIdleAssertionAfterWake(reason:)` (§1). Log the read-back values;
a failed reapply is logged, never silently swallowed.

| State at wake   | Rule                                                                                                                                                                                                                                                                                                                                                                                    |
| --------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| CHECKING        | Existing rule, tightened: UNKNOWN (never absent), generation bump cancels late page callbacks, **reuse the current `episodeID`** (delete the fresh-UUID mint), notify `kind=unknown`. Policy branch unchanged in-process: `unknownSirens` ⇒ WARNING, else cleanup-to-sleep. Incidental fix to fold in: don't double-chime when entering WARNING (the pre-chime + `enterWarning` chime). |
| WARNING         | **Recheck lock, then remaining time** (Claude Q2 row): ① `isScreenLocked()` — `false` ⇒ owner returned during sleep ⇒ `cleanup(.idle, reason: woke_unlocked)`; `true` ⇒ continue; `nil` ⇒ `lockFallbackArmed = true` (+journal rewrite). ② `remainingContinuous() ≤ 0` ⇒ fire WARNING expiry now; else reschedule work for remaining. Replaces today's log-only branch.                 |
| ALARMING        | Reapply holds; if `!alarm.isSirenOn` restart siren (existing); `remaining ≤ 0` ⇒ stop siren + `cleanup(.sleep, reason: alarm_limit)`; else reschedule cap work for remaining. Siren total wall time ≤ cap + ε regardless of intervening sleep.                                                                                                                                          |
| IDLE/RECOVERING | Existing, plus latch (§5): if `awaitingLidOpenAfterEpisode` and lid still closed, stay `.recovering`, reapply nothing, log `woke_still_closed_latched`.                                                                                                                                                                                                                                 |

### `powerSourceChanged()` during an episode (P0-2)

Today `reapplyHoldIfNeeded()` early-returns unless IDLE, so a mid-episode
AC/battery change does nothing — exactly the reported selector-12
invalidation window. New routing:

- Episode active (CHECKING/WARNING/ALARMING):
  `reapplyEpisodeHolds(episodeID:event: "power")` (read-back + reapply
  selector-12, refresh assertion, log `clamshellFlagAfterPowerEvent`), then
  the same remaining-time recheck as wake (a plug-in can force a brief sleep
  the user cannot block — that forced sleep is a documented hardware limit,
  but the deadline must survive it). WARNING additionally gets the lock
  recheck if the event included a sleep/wake cycle; a pure AC↔battery flip
  without sleep needs holds-only.
- No episode: existing `reapplyHoldIfNeeded()` behaviour unchanged.

`reapplyEpisodeHolds` is also the helper behind `handleWake` and §2 resume —
one place that owns "holds still true?", called from three events.

### Test

- _Selftest:_ WARNING `remaining ≤ 0` at synthetic wake (pre-seeded short
  duration + `handleWake()` with provider locked) ⇒ expiry fires instead of
  resuming; WARNING wake + provider unlocked ⇒ idle; WARNING wake + provider
  nil ⇒ fallback armed; ALARMING wake past deadline (dry-run) ⇒ terminal.
  Timing tolerances stay loose (±0.5 s on 1 s test durations, as today).
- _Hardware:_ forced `pmset sleepnow` during WARNING (remaining preserved,
  not restarted) and during ALARMING (siren resumes on wake; total elapsed
  wall ≤ cap + 2 s; `pmset -g log` shows the sleep inside the episode
  window). P0-2 matrix: plug/unplug at 2 s, 15 s, and mid-siren, ×10 each —
  log shows read-back `clamshellCausesSleep == false` after each event, no
  stranded awake-in-bag after terminal cleanup.

---

## 5. Single idempotent `cleanup(episodeID:)` (Q3)

**Invariant:** one function owns every exit from an episode. Timers cancelled,
assertion released, audio restored, selector-12 released, journal cleared,
sleep verified — in that order, every time, safe to call twice, safe to call
late with a stale ID.

### Signature and guards

```swift
private enum CleanupDestination { case sleep, idle }
private func cleanup(episodeID: String, reason: String, destination: CleanupDestination)
```

- **Stale-ID guard:** `episodeID != self.episodeID` ⇒ log
  `cleanup_stale_episode`, return. (Late async completions from a dead
  episode can never tear down a live one.)
- **Tombstone:** `lastTerminatedEpisodeID: String?` set at first cleanup;
  a second call with the same ID logs `cleanup_already_done` and returns.
  Episodes are strictly sequential (latch below), so one tombstone suffices.
- **No early returns inside the sequence:** each step is best-effort,
  failure-logged, and the sequence continues. Audio restore failing must not
  skip assertion release.
- `generation += 1` first (invalidates late page/watchdog callbacks), then
  cancel `warningWork`, `alarmWork`, `watchdogWork`, `sleepRetryWork`,
  `sleepVerifyWork`; invalidate `batteryTimer` and `episodePollTimer`.
  `reapplyTimer` (global 60 s) is **not** episode-scoped and stays.

### Steps, in order

1. Guards (above) + generation bump + cancel/invalidate episode timers.
2. **Audio:** `alarm.stopSirenAndRestore(episodeSavedAudio)` (§7) — stops
   player + reapply timer and restores the journal snapshot **regardless of
   `isSirenOn`** (fixes the degraded-siren restore hole). For
   CHECKING/WARNING episodes (nothing forced) this is a no-op restore of
   already-original values, harmless and idempotent.
3. **Assertion:** `lid.forceReleaseIdleAssertions()`; log refcount before.
4. **Selector-12:** `lid.releaseHold()`; read back
   `clamshellCausesSleep()` and log it (`true` expected — if still `false`,
   something else/powerd holds it; log `hold_not_released_after_cleanup`,
   do not loop retrying).
5. **Journal:** `EpisodeJournalStore.clear(episodeID:)` — after audio
   restore (a crash between 2 and 5 just re-restores idempotently at
   relaunch), before sleep (a slept process must not resurrect the episode
   on wake).
6. **Latch + state:** `awaitingLidOpenAfterEpisode = true`;
   `self.episodeID = nil`; `state = .recovering`.
7. **Destination:**
   - `.sleep` (lid closed, no external display — caller-asserted, re-checked
     here): `lid.sleepNow()`, then arm the sleep-verification hook (below).
   - `.idle`: `state = .idle`; if lid open and no external display,
     `applyHold()` (existing `finishToIdle` behaviour). If the lid is in
     fact closed, log and fall through to the `.sleep` branch instead.

### Sleep verification (Gate B hook)

`sleepNow()`'s `Bool` only means pmset launched — Q3 explicitly refuses to
assume the Mac re-evaluates the lid after release. Design (best-effort
diagnostic, never blocks or delays the episode):

```swift
private var sleepVerifyWork: DispatchWorkItem?
// in cleanup(.sleep), after sleepNow():
//   record cleanupWallTime; schedule once at +10 s:
//     if process still running && state == .recovering && lid still closed:
//        off-main: Shell.output("/usr/bin/pmset", ["-g", "log"]), scan for a
//        sleep entry at/after cleanupWallTime  ⇒ log sleep_observed_after_release
//        none found ⇒ log sleep_not_observed_after_release, retry sleepNow()
//        once; second failure ⇒ log sleep_retry_failed, stay .recovering
//        (the 60 s reapplyTimer battery path remains the backstop).
// Any failure to run/read pmset ⇒ log sleep_verify_unavailable. Never fatal.
```

This absorbs today's `sleepRetryWork` (retry-once logic moves here, single
copy) and removes the current set-`.idle`-on-sleep-failure strand: failure
leaves `.recovering` + latch, not a fresh IDLE that could re-trigger a check
with the lid still closed. `pmset -g log` readability/cost from the agent
process is a §8 hardware unknown — the hook degrades to logging, which is
all Gate B needs.

### Lid latch (Q3: one episode per physical closure)

`awaitingLidOpenAfterEpisode` is set by every cleanup, cleared only in
`handleLidOpened()` **after** the CHECKING-cancel branch. `handleLidClosed()`
guard becomes
`state == .idle && episodeID == nil && !awaitingLidOpenAfterEpisode`
(log `lid_close_ignored_latched` when the latch blocks). Without this, the
Q3 strand applies: terminal sleep fails or a spurious wake lands in IDLE
with the lid still shut, and the next poll/reapply cycle starts a brand-new
episode (new siren) for the same closure. Also closes the RECOVERING hole:
close→open→close during RECOVERING is compared against the latch on entering
IDLE, not lost.

### Caller migration (stage 4 replaces both finishers)

| Current call site                            | Becomes                                                                                                                                                                  |
| -------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `applyOutcome` FOUND                         | `cleanup(id, "found", .sleep)`                                                                                                                                           |
| `applyOutcome` NOT_FOUND→`enterWarning`      | unchanged (episode continues)                                                                                                                                            |
| `applyOutcome` UNKNOWN terminal              | `cleanup(id, "unknown", .sleep)`                                                                                                                                         |
| watchdog timeout                             | notify, then `cleanup(id, "watchdog", .sleep)`                                                                                                                           |
| `enterAlarmingOrChimeEnd` chime-only end     | `cleanup(id, "chime_only_end", .sleep)`                                                                                                                                  |
| alarm cap / battery floor (×2 sites)         | `cleanup(id, "alarm_limit"/"battery_floor", .sleep)`                                                                                                                     |
| `handleWake` CHECKING                        | `cleanup(id, "wake_interrupted", .sleep)` or WARNING per policy                                                                                                          |
| `handleUnlock` CHECKING and WARNING/ALARMING | `cleanup(id, "unlocked", .idle)` (one path, replaces two hand-rolled cancels)                                                                                            |
| `handleLidOpened` CHECKING                   | `cleanup(id, "lid_reopened_during_check", .idle)`                                                                                                                        |
| `handleLidOpened` fallback (§3)              | `cleanup(id, "lid_open_lock_unconfirmed", .idle)`                                                                                                                        |
| §2 reconcile terminal branches               | `cleanup(id, "recovered_…", .sleep/.idle)`                                                                                                                               |
| `shutdown()`                                 | **not** cleanup: stop siren+restore audio, `forceReleaseIdleAssertions()`, `releaseHold()`, cancel timers — journal deliberately retained so next launch reconciles (§2) |

`finishToSleep`/`finishToIdle` are deleted once the G0 re-grep shows zero
callers. Non-episode releases (idle battery-floor sleep in
`reapplyHoldIfNeeded`, docked skip) keep direct `lid.releaseHold()` — they
have no episode to clean up.

### Test

- _Selftest:_ double-cleanup same ID (unlock in WARNING, then fire the
  captured late work) ⇒ still idle, journal absent, refcount 0; stale-ID
  cleanup during a live episode ⇒ episode untouched; latch: FOUND-terminal
  with lid closed, `handleLidClosed()` ⇒ no new check (`lastResult`
  unchanged), `handleLidOpened()` ⇒ latch clears, next close checks;
  journal file absent after every terminal path.
- _Hardware:_ Gate B release clause — after cleanup the Mac sleeps within
  10 s, `sleep_observed_after_release` logged, no `sleep_not_observed`;
  `pmset -g assertions` empty of Lidvero after terminal.

---

## 6. Episode-ID dedupe for notifications (spec for `Notify.swift`)

Consumer-side spec only in this design; implementation is Stage 6 and touches
`Notify.swift` + the one payload-construction site in Engine. **Invariant:**
one episode produces at most one queued notification, across crashes,
wake-recovery, and relaunch-recovery (Claude P2: persist, dedupe by episode
ID, stamp event time).

### Payload changes

```swift
struct Payload: Codable, Equatable {
    var episodeID: String?        // NEW — queue-dedupe key
    var kind: String?             // NEW — "not_found" | "unknown"
    var queuedAt: Date?           // NEW — event time (not retry time)
    var attemptCount: Int = 0     // NEW — failed-send count
    var nextRetryAfter: Date?     // NEW — backoff gate for flush
    var title: String             // unchanged
    var body: String              // unchanged (SMTP/ntfy bodies keep episodeID text)
}
```

**Backward decode is the trap:** synthesized `Decodable` does not fall back
to property defaults for missing keys, so legacy queued payloads (only
`title`/`body`) would fail to decode and `queuedPayloadsLocked()` would drop
the whole queue. Stage 6 must ship a custom `init(from:)` using
`decodeIfPresent` with defaults, and a selftest fixture with legacy JSON.

### Queue semantics

```swift
static func enqueue(_ payload: Payload)
// under existing queue.sync: if payload.episodeID != nil &&
// queued.contains(where: { $0.episodeID == payload.episodeID })
//   ⇒ log notify_enqueue_deduped, return (idempotent re-enqueue from §2/§4 recovery)
// else append + persist. Legacy nil-episodeID payloads: append (never dedupe by body).

static func flush(settings:completion:)
// skip payloads with nextRetryAfter > now (they stay queued);
// on failure: attemptCount += 1, nextRetryAfter = now + backoffDelay(attemptCount),
//   persisted via update-by-episodeID (NOT removeOne-by-equality — equality now
//   includes attemptCount and would miss);
// on success: remove by episodeID if present, else firstIndex(of: snapshot).
// The pre-send snapshot captured per payload in the flush loop is the fallback key.

static func backoffDelay(attempt: Int) -> TimeInterval
// pure: 1→30 s, 2→120 s, 3→600 s, ≥4→1800 s (cap). Unit-tested directly.

static var queuedCount: Int       // unchanged
```

Engine side: `sendNotification(episodeID:kind:enableSiren:generation:)`
constructs `Payload(episodeID:kind:queuedAt: Date(), attemptCount: 0, …)`;
body text keeps the episode ID (replace the current baked-in check string).
All §2/§4 recovery notifications pass the **journal's** `episodeID`, which is
what makes cross-process dedupe work: a pre-crash failed send sits in
`pendingNotify` under that ID, and the recovered enqueue is a no-op.

Residual duplicate window (documented, accepted): if the original send
_succeeded_ but the process died before journal clear, recovery re-sends
once — at-most-once across a crash boundary would need a post-send journal
marker (`notifiedKinds` written on completion; itself crash-losable). Not a
P0; revisit only if duplicate pushes are observed in the soak week.

### Test

- _Selftest:_ enqueue same `episodeID` twice ⇒ `queuedCount` grows by one;
  legacy fixture JSON decodes with defaults; `backoffDelay` table;
  failure-path flush (existing test-6 pattern: SMTP settings with empty
  user) increments `attemptCount` and sets future `nextRetryAfter`; flush
  with future `nextRetryAfter` leaves the payload queued.
- _Hardware:_ ntfy (or SMTP) configured, network down during an absent
  trial ⇒ one push after reconnect, none duplicated after a kill-9 +
  relaunch mid-episode, retry spacing visibly backing off in the log.

---

## 7. Staged implementation order and signature index

Order respects the concurrent editors: low-level, disjoint-file APIs first;
Engine behaviour changes after the in-flight Engine diff lands; the
cleanup consolidation **last** (it touches every exit path). Each stage must
build + pass `lidvero selftest` before the next starts. Claude's suggested fix
order (P0-3/P0-4, then assertion, then Gate B) is preserved in effect:
assertion _wiring_ lands with the journal (Stage 2); the assertion _API_
lands earlier (Stage 1) because nothing depends on in-flight Engine work.

| Stage                                                 | Depends on                             | Contents                                                                                                                                                                                                                                                                                                                                                                                                                                                                 | Gate before next                                                                                                     |
| ----------------------------------------------------- | -------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | -------------------------------------------------------------------------------------------------------------------- |
| **0. Freeze**                                         | in-flight agents done editing the file | G0 re-grep (§0); reconcile this doc's tables with reality; freeze names                                                                                                                                                                                                                                                                                                                                                                                                  | sign-off in PR                                                                                                       |
| **1. Leaf APIs**                                      | Stage 0                                | `LidSleep`: idle-assertion API (§1) + `isScreenLocked()` (§3) + `assertionsEnabled`. `Alarm`: `SavedAudioState`, `snapshotAudioState()`, public `restoreAudioState(_:)`, `startSiren(adopting:)` (default `nil` keeps callers compiling), `stopSirenAndRestore(_:)`, fix `stopSiren` degraded-restore                                                                                                                                                                    | selftest: refcount unit, audio snapshot/restore round-trip on real HAL (read-only snapshot + restore-to-same-values) |
| **2. Journal + episode identity (P0-4, P0-1 wiring)** | Stage 1                                | New `EpisodeJournalStore`; `beginEpisode` mints `episodeID` in `runCheck`, acquires assertion, snapshots audio, writes CHECKING journal; WARNING/ALARMING journal writes (deadlines recorded, timers still `asyncAfter`); `reconcilePersistedEpisodeAtLaunch()` wired into `start()` per §2 (lock reads return nil until Stage 3 — table's locked branches exercised by selftest injection); delete wake-new-UUID. `checkID` param names stay; values become `episodeID` | selftest §2 rows; hardware kill-9 smoke (one per state)                                                              |
| **3. Lock confirmation (P0-3)**                       | Stage 2                                | `lockStateProvider` seam; CHECKING poll; WARNING-entry recheck + `lockFallbackArmed`; `handleLidOpened` fallback branch; unlock-transition synthesis; pure sysadminctl parse + `armNow()` call; `com.apple.screenIsLocked` observer (optional fast path)                                                                                                                                                                                                                 | selftest §3; hardware 5-minute-delay test + session-dict probe                                                       |
| **4. Deadlines (P0-2)**                               | Stage 2 (3 independent)                | `setEpisodeDeadline/remainingContinuous/effectiveRemaining`; work-item re-check + reschedule; `handleWake` WARNING/ALARMING rules; `reapplyEpisodeHolds` from wake + `powerSourceChanged`                                                                                                                                                                                                                                                                                | selftest §4; hardware forced-sleep + plug/unplug matrix                                                              |
| **5. Single cleanup (Q3)**                            | Stages 2–4 interfaces stable           | `cleanup(episodeID:reason:destination:)`; migrate §5 caller table; latch; sleep-verify hook; delete `finishToSleep`/`finishToIdle`                                                                                                                                                                                                                                                                                                                                       | selftest §5; Gate B                                                                                                  |
| **6. Notify dedupe**                                  | Stage 2 (`episodeID`)                  | §6 payload + custom decode + enqueue/flush semantics; Engine payload construction                                                                                                                                                                                                                                                                                                                                                                                        | selftest §6; hardware offline-queue test                                                                             |

Stages 4 and 6 may run in parallel (disjoint files except Engine's
`sendNotification` signature, frozen at Stage 2). Stage 5 must not start
while any agent still holds uncommitted Engine changes.

### Consolidated signature index (the contract implementers code against)

```swift
// LidSleep.swift — LidController
@discardableResult func acquireIdleAssertion(reason: String) -> Bool
func releaseIdleAssertion()
func forceReleaseIdleAssertions()
@discardableResult func reacquireIdleAssertionAfterWake(reason: String) -> Bool
var idleAssertionRefCount: Int { get }        // private(set)
var idleAssertionHeld: Bool { get }
var assertionsEnabled: Bool                   // default true
func isScreenLocked() -> Bool?
// unchanged: setLidSleep(disabled:), applyHold(), releaseHold(),
// clamshellCausesSleep(), lidClosed(), hasExternalDisplay(),
// lockScreenNow(), sleepNow()

// Alarm.swift — AlarmPlayer
struct SavedAudioState: Codable, Equatable { deviceID: UInt32; deviceName: String; volume: Float; muted: Bool }
func snapshotAudioState() -> SavedAudioState?
func restoreAudioState(_ saved: SavedAudioState)          // becomes internal/public (was private, no-arg)
func startSiren(adopting saved: SavedAudioState? = nil)
func stopSiren(restore: Bool = true)                       // semantics fix: restore whenever saved state exists
func stopSirenAndRestore(_ saved: SavedAudioState?)

// EpisodeJournal.swift (new)
struct EpisodeJournal: Codable, Equatable { /* §2 schema */ }
enum EpisodeJournalStore {
    static var fileURLOverride: URL?
    static var fileURL: URL { get }
    static func write(_ journal: EpisodeJournal) -> Bool
    static func read() -> EpisodeJournal?
    static func clear(episodeID: String) -> Bool
    static func quarantineCorruptFile()
}

// Engine.swift (@MainActor)
private func beginEpisode(trigger: String) -> String       // mints episodeID; assertion; audio snapshot; CHECKING journal
private func writeJournal()                                // builds EpisodeJournal from episode* fields
private func reconcilePersistedEpisodeAtLaunch()
private enum CleanupDestination { case sleep, idle }
private func cleanup(episodeID: String, reason: String, destination: CleanupDestination)
private func reapplyEpisodeHolds(episodeID: String, event: String)
private func setEpisodeDeadline(duration: Duration)
private func remainingContinuous() -> Duration?
private func effectiveRemaining() -> Duration?
private func scheduleDeadlineWork(after: Duration, episodeID: String, generation: Int) // §4; may split per-timer if in-flight code prefers
func enterWarning(episodeID: String)                       // renamed param (was checkID:)
func enterAlarmingOrChimeEnd(episodeID: String)            // renamed param
private func sendNotification(episodeID: String, kind: String, enableSiren: Bool, generation: Int)
private func applyOutcome(_ outcome: CheckOutcome, episodeID: String, trigger: String)
static func lockSettingIsImmediate(sysadminctlOutput: String) -> Bool   // extracted pure parse

private var episodeID: String?
private var lastTerminatedEpisodeID: String?
private var awaitingLidOpenAfterEpisode = false
private var lockFallbackArmed = false
private var episodeLockConfirmed: Bool?
private var episodeSavedAudio: AlarmPlayer.SavedAudioState?
private var episodeDeadlineContinuous: ContinuousClock.Instant?
private var episodeDeadlineWall: Date?
private var episodeDurationSeconds: Double?
private var episodePollTimer: Timer?
private var sleepVerifyWork: DispatchWorkItem?
var lockStateProvider: () -> Bool?                         // injectable; default { lid.isScreenLocked() }

// Notify.swift (Stage 6)
struct Payload { var episodeID: String?; var kind: String?; var queuedAt: Date?
                 var attemptCount: Int; var nextRetryAfter: Date?; var title: String; var body: String }
static func enqueue(_ payload: Payload)                    // dedupe semantics
static func flush(settings: SentinelSettings, completion: ((Bool, String) -> Void)?)  // backoff-aware
static func backoffDelay(attempt: Int) -> TimeInterval
```

Toolchain note: `ContinuousClock` needs Swift ≥5.7 (CLT on this machine —
compile-gate at Stage 4; fallback is storing `mach_continuous_time()` UInt64
in-process with identical semantics). `EventLog.log(checkID:…)` keeps its
parameter name through all stages (value = `episodeID`) to avoid churn in
`Settings.swift`; renaming it is cosmetic and out of scope.

---

## 8. Test matrix, open hardware questions, out of scope

### Per-item test summary

| Item         | Selftest (`lidvero selftest`, dry-run/fakes)                                                                                                | Hardware (manual, this Mac)                                                                                                                   |
| ------------ | --------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------- |
| §1 assertion | refcount balance; dry-run terminal refcount 0                                                                                           | 1-min battery idle sleep + full 3-min siren, no sleep gap in `pmset -g log`; idle sleep intact outside episodes; assertion gone after kill -9 |
| §2 journal   | round-trip, clear-by-ID, corrupt⇒quarantine, every reconcile row via pre-seeded journal + injected lock provider                        | kill -9 ×3 per state + relaunch; clamshell flag before/after; siren resumes to original deadline ±2 s; audio exactly restored                 |
| §3 lock      | provider-driven fallback both directions (WARNING+ALARMING), disarm-on-confirm, unlock-transition synthesis, sysadminctl parse fixtures | 5-min password delay ⇒ lid-open cancels; immediate ⇒ does not; session-dict probe (true ≤3 s after `displaysleepnow`)                         |
| §4 deadlines | wake-past-deadline fires; wake unlock/lock/nil branches                                                                                 | forced sleep in WARNING/ALARMING (cap includes sleep); plug/unplug at 2 s/15 s/mid-siren ×10 with hold read-back                              |
| §5 cleanup   | idempotent + stale-ID + latch sequences; journal absent after terminals                                                                 | Gate B: asleep ≤10 s after release, `sleep_observed_after_release`, assertions empty                                                          |
| §6 notify    | dedupe count, legacy decode fixture, backoff table, attempt increment                                                                   | offline absent trial ⇒ exactly one push on reconnect; no duplicate after kill/relaunch                                                        |

Any state-machine change restarts the one-week chime-only soak (review Q5) —
Stages 2–5 each restart it; do not start the soak until Stage 6 lands.

### Open hardware questions (answer during Stages 1–4 gates, log evidence)

1. Does `CGSessionCopyCurrentDictionary()` return a usable dict from the
   LaunchAgent session on macOS 27.2/M1 Pro? (If nil: fallback-armed by
   default; consider the probe subcommand `lidvero probe lock` printing state
   transitions for 30 s.) — _Blocks nothing; changes only which §3 branch
   is hot._
2. Does the selector-12 bit survive process death, and do IOPM assertions
   survive system sleep / AC↔battery flips? (Design assumes "maybe not"
   everywhere: read-back at launch/wake/power + `reacquire…AfterWake`.)
3. Is `pmset -g log` readable and cheap enough from the agent process for
   the §5 verify hook? (Hook is best-effort; `sleep_verify_unavailable` is
   an acceptable steady state, but Gate B still needs a human `pmset -g log`
   check per run.)
4. Does restoring audio by persisted `AudioDeviceID` misbehave if that
   device vanished (undocked)? Spec: if `deviceID` no longer exists, log
   `audio_restore_device_gone` and apply volume/mute to the current default
   output's built-in speaker only — never switch default to a guessed
   device. (Alarm in-flight agent: re-grep at G0; if already handled,
   delete this note.)
5. Owner decisions embedded above, confirm at Stage 0: recovered-CHECKING
   never escalates to siren (§2); recovered WARNING with lid open + lock
   confirmed resumes toward siren (§2); sysadminctl check stays
   surface-only (§3).

### Out of scope (explicitly not this design)

P1-5 Detector page-timeout/queue issues, P1-6 `disablesleep` fallback
hardening, P2 selector-12 OS-update self-test, AirPlay/virtual-display
docked detection, SMAppService migration. §5's verify hook and §2's
read-backs produce the logs those later fixes will consume, but do not
attempt them here.
