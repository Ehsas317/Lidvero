# Lidvero — TDD test plan for the remaining hardening work

Scope: logic hardening in Engine / Detector / Notify / LidSleep / Settings, plus the
UI must-fixes. Target: **80%+ line coverage on the state machine (`Engine.swift`)
and detector classification (`Detector.swift` `classify` / `checkOnce` /
`checkWithRetries`)**, measured per-file (see §7). Everything else is covered by
targeted tests or the manual hardware checklist (§8); UI-framework and IOKit/AV
glue are explicitly _not_ in the 80% denominator.

Inputs this plan is built from (read-only):

- `Sources/Sentinel/main.swift` — `CLI.run` dispatch and the `runSelftest()` harness (lines 124–250).
- `docs/Lidvero-design.md` — spec §5 (state machine), §10 (test scenarios), §11 (open decisions).
- Current production seams in `Engine.swift`, `Detector.swift`, `Notify.swift`, `LidSleep.swift`, `Settings.swift`, `Alarm.swift`, `UI.swift`.

> The parent review's C2–C8 IDs are not recorded anywhere in this repo (no matches
> for them in-tree). §6 therefore orders the work by **bug class**; the implementer
> fills in the C-ID column from the review list at kickoff and tags each test name
> with it, e.g. `expect("C4 watchdog hangs → UNKNOWN", …)`. Classes below are derived
> from spec §10 and the hardening already visible in the working tree.

---

## 1. Test runner: what actually works on this machine (CLT-only, no Xcode)

Empirically verified on this host (Apple Swift 6.4.2, CLT at
`/Library/Developer/CommandLineTools`), with throwaway probe packages:

| Approach                                                | Result                                                                                                                                                                                                                                                                                                   |
| ------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| XCTest (`import XCTest`, `.testTarget`, `swift test`)   | **Fails**: `error: unable to resolve module dependency: 'XCTest'`. CLT ships no XCTest framework/module for SwiftPM.                                                                                                                                                                                     |
| Swift Testing (`import Testing`, `@Test`, `swift test`) | **Fails**: `external macro implementation type 'TestingMacros.TestDeclarationMacro' could not be found … plugin for module 'TestingMacros' not found`. The `Testing` framework is present, but its macro plugin is not wired into the CLT frontend (only `libSwiftMacros.dylib##SwiftMacros` is loaded). |
| **Existing `selftest` subcommand in the app binary**    | **Works.** `swift build` + `.build/debug/Sentinel selftest`, exit code 0/1. This is the runner.                                                                                                                                                                                                          |

Consequences, all decisions in this plan follow from them:

1. **All automated tests go into `runSelftest()`.** No `Tests/` target, no
   `Package.swift` change. A test target that cannot compile adds only noise and a
   broken `swift test` on this machine.
2. **No test-framework refactor** (no splitting out a `SentinelCore` library target
   "so tests can import it"). It would not unlock XCTest/Swift Testing under CLT,
   and the fakes/tests live in the same module as production code today anyway
   (`FakeDetector` is in `Detector.swift`, `SlowFake` in `main.swift`).
3. "Needs XCTest" in §3 means _needs Xcode_ — deferred until/unless Xcode is
   installed. On CLT those items are either (a) reduced to pure-model tests in
   `selftest`, or (b) put on the manual checklist (§8). XCUITest items have no CLT
   equivalent at all.
4. Coverage is measured with `llvm-cov` on an instrumented `selftest` run (§7),
   not via `swift test --enable-code-coverage` (unavailable without a test target).

### 1.1 The existing harness (what we keep)

`CLI.run` dispatches `selftest` → semaphore + `Task { @MainActor in runSelftest() }`,
exit code from the failure count. Inside `runSelftest()`:

- `expect(_ name:, _ cond:, _ detail:)` prints `PASS`/`FAIL  <name> — <detail>`,
  increments `failures`. **Keep this exactly**; add typed helpers on top (§1.2).
- `outcome(_ r:)` builds a `CheckOutcome` (found → rssi −50).
- `makeEngine(_ script:)` builds `Engine(detector: FakeDetector(script), dryRun: true)`
  with `warningSeconds = 1, alarmSeconds = 1, retries = 1`, a canned address,
  `notifyMethod = .none`. **Keep the shape**; extend the factory (§4).
- `poll(_:until:timeout:)` busy-polls real time at 50 ms up to 5 s. Test 2 already
  shows the stronger pattern: record a _state history_ and assert WARNING was
  observed, not just inferred from the final state. Generalise that (§1.2).
- 7 tests exist today (FOUND→idle, NOT_FOUND→WARNING→idle, UNKNOWN stays UNKNOWN,
  unlock-in-warning, lid-reopen-in-check cancels, notify-failure queues, unlock-in-check
  cancels) plus 5 `SKIP` lines: battery-floor, watchdog hang, external display,
  muted/headphones, killed-mid-check.
- Final line: `SELFTEST: all simulated checks passed` or `SELFTEST: N FAILED`,
  exit 0/1. CI/acceptance keys off the exit code (§9).

Known harness defects the plan must fix first (Phase 0, §6):

- **Writes to real `UserDefaults.standard`.** `SentinelSettings` is backed by
  `.standard`, and test 6 reads/writes the real `Notifier` queue
  (`Notifier.queuedCount`). Every new settings/notify test needs suite isolation (§2.6/§2.8).
- **`dryRun` makes ALARMING unreachable.** `enterAlarmingOrChimeEnd` treats
  `dryRun` like chime-only, so no test can ever observe `.alarming`, the alarm
  limit, or the battery floor. Splitting `dryRun` into injected fakes (§2) is the
  enabling change; `dryRun` then only gates real IOKit/sleep side effects.
- **Real-time waits.** Warning/alarm are shrunk to 1 s and the watchdog minimum
  (30 s) + battery tick (5 s) + sleep retry (5 s) are untestable. `FakeClock` (§2.4)
  removes all of them; total selftest wall time must stay ≤ 30 s (§9).
- **Writes the real event log** (`~/Library/Logs/Sentinel/events.jsonl`) during
  tests. Add capture-to-memory (§2.7).

### 1.2 Harness upgrades (assertion style — fits the existing harness)

Add alongside `expect`, same module, `runSelftest` only:

```swift
func expectEq<T: Equatable>(_ name: String, _ actual: T, _ expected: T) {
    expect(name, actual == expected, "got \(actual), want \(expected)")
}
func expectState(_ e: Engine, _ name: String, _ want: EngineState) {
    expectEq(name, e.state, want)
}
// subsequence check over a polled state history (generalises today's test 2):
func historyContains(_ h: [EngineState], _ sub: [EngineState]) -> Bool { … }
```

- **Section filter:** `selftest [engine|detector|notify|lidsleep|settings|ui]`
  (default `all`). `CLI.run` passes `args[1]` through. Per-section failure counts
  in the summary; exit code stays global. This is what makes TDD red/green loops
  per phase (§6) fast.
- **History polling helper:** `func pollHistory(_ e:upTo:_:) async -> [EngineState]`
  capturing distinct consecutive states (the test-2 loop, lifted out). Requires
  one production tweak: `Engine.state` gets `didSet { changed() }` so
  `onChange`-based recording also works; polling remains the fallback that does
  not depend on it. Assert exact sequences, e.g. `[.checking, .warning, .alarming]`.
- **Async discipline:** tests stay sequential `await`s inside the one
  `@MainActor runSelftest()`. Detector completions arrive on a background queue,
  so `poll`/`pollHistory` (≥5 s deadlines) are still used _only_ to observe
  async completion — never to time-out logic. Logic timing is `FakeClock.advance`.
  No `Thread.sleep` assertions; `GatedDetector` (§2.1) replaces `SlowFake` sleeps.
- **Isolation prologue per test:** fresh `UserDefaults` suite (§2.6), empty
  notify queue in that suite, `EventLog` capture installed, spy/fake instances
  fresh. Pattern: `let env = TestEnv()` factory returning
  `(engine, fakeLid, spyAlarm, clock, power, suite)` wired together (§4).

---

## 2. Test doubles and the seams they require

Principle: **one protocol extraction per hard-coded dependency, defaulted to the
real implementation**, so production call sites and `swift build` are unchanged
in behaviour. No doubles for things already pure (`classify`, clamps, parsers) —
test those directly.

| #    | Double                                               | Seam to add (defaults = today's code)                                                                                                                                                                       | Fake API used by tests                                                                                                    |
| ---- | ---------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------- |
| 2.1  | Fake detectors (variants of existing `FakeDetector`) | none needed — `PhoneDetector` already injected                                                                                                                                                              | see below                                                                                                                 |
| 2.2  | `FakeLidController`                                  | `protocol LidControlling`; `Engine.init(detector:lid:…)`news                                                                                                                                                | settable `closed`, `externalDisplay`, `causesSleep`; recorded `calls: [String]`; `simulateLidClosed()` etc.               |
| 2.3  | `SpyAlarm`                                           | `protocol AlarmPlaying`; `AlarmPlayer` conforms                                                                                                                                                             | `events: [String]` (`chime`, `startSiren`, `stopSiren(restore:)`), `isSirenOn`                                            |
| 2.4  | `FakeClock`                                          | `protocol Scheduler` replacing the 4 `asyncAfter` sites + battery/reapply timers in `Engine`                                                                                                                | `advance(by:)`, fires due work in deadline order, cascades                                                                |
| 2.5  | `FakePower`                                          | `protocol PowerProviding` replacing static `batteryPercent()`/`isOnACPower()`                                                                                                                               | `var percent: Int?`, `var onAC: Bool`                                                                                     |
| 2.6  | Suite-isolated settings                              | `SentinelSettings(defaults: UserDefaults = .standard)` (stored `let`, same keys)                                                                                                                            | `UserDefaults(suiteName: "com.sentinel.selftest.<n>")`, `removePersistentDomain` cleanup                                  |
| 2.7  | `EventLog` capture                                   | `static var captureSink: (([String: Any]) -> Void)?` — when set, emit there **instead of** writing the file                                                                                                 | `capturedEvents: [String]` (event names in order), `capturedRows` for field asserts                                       |
| 2.8  | Scripted SMTP / fake ntfy transport                  | `protocol SMTPTransport` (`send`/`receive`/`cancel`) adapted over `NWConnection`; session-injected `URLSession` (or pure request builder) in `Notifier`; `protocol PasswordProviding` for the Keychain read | `FakeSMTPTransport(replies: [Data], failAt:)` records sent bytes; `FakeURLProtocol` records request, scripts status/error |
| 2.9  | `FakePageTransport`                                  | `protocol PageTransport` (`page`, `hostPowered`, `isConnected`, `rssi`) injected into `BluetoothPageDetector` (default = `IOBluetoothDevice` wrapper)                                                       | scripted `(code, elapsed)` per page call; records address/slots                                                           |
| 2.10 | `FakeKeychainStore`, fake login toggle               | `protocol KeychainStoring` beside `Keychain`; `SettingsWindowController.save` takes `setLogin: (Bool) throws -> Void = { try SMAppService… }`                                                               | dict-backed store + `readCount`/`writeCount`; throwing stub                                                               |

### 2.1 Fake detector variants (all `PhoneDetector`, `NSLock`-guarded like `FakeDetector`)

Keep `FakeDetector` (script queue `init([CheckOutcome])`, `calls` counter,
empty-script default `.found/-50`) — existing tests depend on it. Add, in the
selftest section of `main.swift` (not new files; see §10):

- **`RecordingDetector`** — wraps any `PhoneDetector`; appends
  `(address, timeoutSlots, allowAlreadyConnected)` per request to a thread-safe
  `requests` log. This is how enroll/test-page "must use real pages"
  (`allowAlreadyConnected == false` on _every_ request) gets asserted.
- **`GatedDetector`** — generalises today's `SlowFake`: `checkOnce` blocks on a
  semaphore until `release(_ outcome:)` is called. Deterministic
  cancel-then-late-result tests with zero timing races:
  start check → cancel (unlock/lid-open) → `release(.found)` → assert ignored.
  Second instance behaviour: each call waits for the _next_ release.
- **`HangingDetector`** — blocks on a semaphore that is never signalled during
  the test (released in teardown so the queue thread can exit). For watchdog
  tests: the engine must recover to UNKNOWN without the detector ever returning.
- **`SequenceDetector`** — `init(_ handler: @escaping (_ attempt: Int, _ allowAlreadyConnected: Bool) -> CheckOutcome)`;
  attempt counter is per-`checkWithRetries` invocation. For retry/enroll semantics:
  "found on attempt 3", "unknown on attempt 1 stops retries".

### 2.2 Fake lid (`FakeLidController`)

`Engine` currently owns `private let lid = LidController()`; most lid reads are
additionally hidden behind `!dryRun`, which is why docked-skip, sleep-failure
retry and finish-to-idle-sleeps are untestable today. Extract:

```swift
protocol LidControlling: AnyObject {
    var onLidClosed: (() -> Void)? { get set }
    var onLidOpened: (() -> Void)? { get set }
    var onExternalDisplayRemovedWhileClosed: (() -> Void)? { get set }
    func lidClosed() -> Bool
    func clamshellCausesSleep() -> Bool
    var hasExternalDisplay: Bool { get }          // computed in the real one
    var isArmed: Bool { get }
    @discardableResult func applyHold() -> Bool
    func releaseHold()
    func setLidSleep(disabled: Bool) -> kern_return_t
    @discardableResult func lockScreenNow() -> Bool
    @discardableResult func sleepNow() -> Bool
    func startObserving(); func stopObserving()
}
```

`LidController` conforms unchanged (it already has every member; note
`hasExternalDisplay` is a method there — the protocol uses a property, real
class adds a computed forwarding property or the protocol keeps the method
form. Pick the method form to minimise the diff: `func hasExternalDisplay() -> Bool`;
`FakeLid` uses a settable backing var).

`Engine.init(detector:lid:alarm:scheduler:power:)` — all defaulted, so
`Engine()` in `AppDelegate` is untouched. `dryRun` is retained only to suppress
_real_ sleep/lock side effects in the app path; tests pass fakes and
`dryRun: false` semantics via the fakes (spy `sleepNow` instead of sleeping).

`FakeLidController` API:

```swift
var closed = false
var externalDisplay = false
var causesSleep = true
var holdApplied = false
var sleepNowResult = true
private(set) var calls: [String] = []   // "applyHold","releaseHold","sleepNow","lockScreenNow","setLidSleep(true)"
func simulateLidClosed() { closed = true; onLidClosed?() }
func simulateLidOpened() { closed = false; onLidOpened?() }
func simulateDisplayRemovedWhileClosed() { onExternalDisplayRemovedWhileClosed?() }
```

`isArmed` mirrors the real invariant (`holdApplied && !causesSleep`) so
`refreshArmed()` paths behave identically. Tests mostly call
`engine.handleLidClosed()` etc. directly (already internal), using the fake for
the branches that _read_ the lid (`hasExternalDisplay`, `lidClosed()` in
finish/retry paths).

For `LidSleep.swift` internals, minimal closure injection into the real class
(defaults wrap today's IOKit calls) makes the pure logic testable without a
second implementation:

- `init(setSleep: @escaping (Bool) -> kern_return_t = <selector 12>, causesSleep: @escaping () -> Bool = <registry read>)`
  → tests L1/L2 with scripted return codes.
- Extract `static func shouldFireLidCallback(previous: Bool?, new: Bool) -> Bool`
  and `static func hasExternal(_ displays: [(builtin: Bool)]) -> Bool` /
  `static func shouldSurfaceDisplayRemoval(lidClosed:hasExternal:) -> Bool`
  as pure statics; the CG/IOKit callers become one-liners over them (L3–L5).

### 2.3 Fake alarm (`SpyAlarm`)

`Engine` owns `private let alarm = AlarmPlayer()`. Extract
`protocol AlarmPlaying { var isSirenOn: Bool { get }; func playChime(); func startSiren(); func stopSiren(restore: Bool) }`
(default-arg caveat: declare `stopSiren(restore:)` without the default in the
protocol; `AlarmPlayer` keeps its public `stopSiren(restore: Bool = true)`
plus a witness). `SpyAlarm` records `events` in order and toggles `isSirenOn`
on start/stop. Bonus: today `applyOutcome(.unknown)` and `handleWake` call
`alarm.playChime()` _unguarded_, so `selftest` plays real chimes — with the spy
injected, tests are silent. Real `AVAudioPlayer`/CoreAudio HAL behaviour
(force built-in speakers, save/restore, 0.5 s re-apply) stays manual (§8).

### 2.4 Fake clock / scheduler (`FakeClock`)

`Engine` timing sites to route through one seam: warning end, alarm limit,
watchdog, sleep-retry (4× `DispatchQueue.main.asyncAfter` + `DispatchWorkItem`),
battery poll (5 s repeating `Timer`), hold re-apply (60 s repeating `Timer`).

```swift
protocol CancellableWork { func cancel() }
protocol Scheduler {
    var now: Date { get }
    func schedule(after delay: TimeInterval, _ work: @escaping () -> Void) -> CancellableWork
    func scheduleRepeating(every interval: TimeInterval, _ work: @escaping () -> Void) -> CancellableWork
}
```

- `DispatchScheduler` (production): wraps `DispatchWorkItem`/`Timer`, preserving
  today's cancellation semantics (`warningWork?.cancel()` etc. become handle cancels).
- `FakeClock` (tests): `now` starts at a fixed epoch; `advance(by:)` repeatedly
  fires the earliest due item (ties: insertion order), setting `now` to its
  deadline first, so cascades work (warning fires → schedules alarm-limit →
  same `advance` can reach it). Repeating items reschedule from their deadline.
  `pendingCount` asserts timers were cancelled (e.g. unlock cancels alarm-limit:
  `advance(3600)` afterwards produces no events).
- This makes spec-real values testable: `warningSeconds = 10`, watchdog at
  `max(30, retries × timeout + 10)`, battery tick at 5 s — no 1 s shrink hacks,
  no 30 s waits (retires two `SKIP` lines: watchdog, battery-floor).

### 2.5 Fake power (`FakePower`)

`Engine.batteryPercent()` / `isOnACPower()` are statics over IOKit PS. Inject
`protocol PowerProviding { func batteryPercent() -> Int?; func isOnACPower() -> Bool }`
with `SystemPower` wrapping the statics. Fake: `var percent: Int?`, `var onAC: Bool`.
Needed for battery-floor-while-alarming (E12) and battery-floor-idle-sleep (E13).

### 2.6 Settings isolation

`SentinelSettings`: change `private var d: UserDefaults { .standard }` to a
stored `private let d: UserDefaults` with `init(defaults: UserDefaults = .standard)`.
Every existing call site compiles unchanged; tests construct suite-backed
instances and `makeEngine` gains a `suite` parameter. The selftest prologue
creates `UserDefaults(suiteName: "com.sentinel.selftest")!`, calls
`removePersistentDomain(forName:)` before and after the run, and **no test may
touch `.standard`** (audit: today's test 6 `Notifier.queuedCount` and
`makeEngine` writes are exactly what this fixes).

### 2.7 Event-log capture

Add `EventLog.captureSink: (([String: Any]) -> Void)?`. When non-nil,
`log(...)` calls the sink and returns (no file I/O). Tests install a recorder
and assert event sequences: `["check_started", "check_result", "warning_started", "siren_started", …]`
and specific fields (`result`, `reason`). This is a stronger assertion than
state polling alone and is how "siren limit reached", "sleep retry failed",
"skipped_docked" etc. get verified. Production behaviour is unchanged when the
sink is nil (default).

### 2.8 Scripted SMTP server / fake transports (Notify)

A real loopback SMTP _server_ is deliberately **not** used: `sendSMTP` hard-guards
production traffic to `smtp.gmail.com:465` over implicit TLS, so a localhost
plaintext `NWListener` fake cannot be reached without weakening the guard with a
test-only exception. Instead, seam the transport:

```swift
protocol SMTPTransport: AnyObject {
    func send(_ data: Data, completion: @escaping (Error?) -> Void)
    func receive(completion: @escaping (_ data: Data?, _ isComplete: Bool, _ error: Error?) -> Void)
    func cancel()
}
```

- `NWTransport` adapter wraps the existing `NWConnection` (`.ready` → session start,
  `.failed` → `finish(false, …)`), keeping today's 15 s timeout + exactly-once
  `finish` guard in `Notifier`.
- `SMTPSession` takes `transport: SMTPTransport` instead of `NWConnection`;
  the dialogue logic (stages, `consumeCompleteReply`, dot-stuffing) is untouched.
- `Notifier` gains one internal overload
  `sendSMTP(settings:password:makeTransport:completion:)`; the public
  `send(settings:payload:completion:)` forwards with real Keychain + `NWTransport`.
  Tests pass `FakePassword()` and `{ FakeSMTPTransport(...) }`, and assert the
  factory/`password()` were **not** touched on guard failures (N1–N3).
- `FakeSMTPTransport`: init with `replies: [Data]` (one chunk delivered per
  `receive` call, then `isComplete: true`), optional send/receive `Error`;
  records `sent: [Data]`, `cancelled: Bool`. Chunking is the point: split
  (`"25"`, `"0 OK\r\n"`), coalesced (`"250 OK\r\n235 …\r\n"` covering two
  stages), and multiline (`"250-…\r\n250 done\r\n"`) replies are scripted by
  choosing chunk boundaries.

For ntfy, prefer the smaller seam: extract a pure builder
`static func makeNtfyRequest(settings:payload:) -> Result<URLRequest, String>`
plus `static func ntfySucceeded(error:statusCode:) -> Bool`, and let
`sendNtfy` use them with `URLSession.shared`. Only if integration through
`Notifier.send` is wanted, add `session: URLSession = .shared` parameter and a
`FakeURLProtocol: URLProtocol` (records the request, replies scripted
status/error). Builder+mapper tests cover ≥90% of ntfy logic either way.

Queue isolation: `Notifier`'s queue reads `UserDefaults.standard` directly in
`queuedPayloadsLocked`/`persistLocked`. Thread a `defaults` parameter
(default `.standard`) through `enqueue`/`flush`/`queuedCount`, or — smaller —
a `static var queueDefaults: UserDefaults = .standard` the harness sets to the
suite for the run and restores after. Prefer the parameter; it makes parallel
suites possible later. Either way the §2.6 suite is the queue's home in tests.

Keychain: `protocol PasswordProviding { func password() -> String? }` (default:
`Keychain.password()`); `FakePassword(value: String?, readCount:)`. For
`Settings.swift` writes, `protocol KeychainStoring { @discardableResult func setPassword(_:) -> Bool; func password() -> String? }`
with dict-backed `FakeKeychainStore` (plus `failWrites` flag). The real Keychain
is never touched by `selftest`; one manual check (§8) verifies the real item.

### 2.9 Fake page transport (Detector)

`BluetoothPageDetector.checkOnce` touches `IOBluetoothDevice`,
`IOBluetoothHostController` directly. Minimal seam:

```swift
protocol PageTransport {
    var hostPowered: Bool { get }
    func isConnected(_ address: String) -> Bool
    func rssi(_ address: String) -> Int?
    func page(_ address: String, timeoutSlots: UInt16) -> IOReturn
}
```

Default `IOBluetoothPageTransport` wraps today's calls verbatim
(`openConnection(…, authenticationRequired: false)`, `closeConnection()` on
success, `rawRSSI()` coercion). `BluetoothPageDetector.init(transport:retrySleep:)`
with `retrySleep: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }`
so retry tests run at 0 s instead of 2.5 s per gap. `FakePageTransport`:
scripted `[IOReturn]` per page call, `hostPowered` flag, `connected` set,
`rssiByAddress`, and a `pageCalls` log. `classify(...)` itself is already pure
and static — D1 needs no seam at all and goes first (§6).

### 2.10 UI seams (must-fixes that are pure logic)

Extract render/apply logic from view controllers into testable statics/structs
(no widget changes):

- `DashboardModel.make(state:armed:lidClosedNow:phoneAddress:lastResult:lastRSSI:lastCheckAt:lastAlarmAt:notifyMethod:notifyStatus:alarmMode:) -> (statusText, pillText, pillIsAlert, shieldFilled, rows: [String:String], hintHidden)`
  used by `DashboardViewController.refresh()`; test the model (U1–U5).
- `static func visibleNotifyFields(_ method: NotifyMethod) -> Set<String>` +
  guidance string, used by `notifyChanged()` (U6).
- `static func applySettings(...)` / keep `save()` thin: read fields → pure
  mapping → `SentinelSettings` writes + fakeable
  `keychain: KeychainStoring`, `setLogin: (Bool) throws -> Void`, and an
  `onSaved` closure replacing the direct `engine.armNow()` call (U7).
- `static func testResultString(_ outcome: CheckOutcome) -> String` for the
  `"\(human) — \(detail) (\(elapsed)s)"` format shared by dashboard + menu (U8).

Engine `enroll()` also calls `Shell.output("/usr/sbin/sysadminctl", …)` inline and
`Thread.sleep(1)` between trials: extract
`static func screenLockIsImmediate(_ output: String) -> Bool` (pure) and inject
`shellOutput`/`retrySleep` closures defaulting to today's behaviour (S8, E20).

---

## 3. selftest vs XCTest split

| Bucket                                                                                                                                                             | Runner                            | Items                                                                                                                               |
| ------------------------------------------------------------------------------------------------------------------------------------------------------------------ | --------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------- |
| State machine, detector classification + retries, notify guards/SMTP dialogue/queue, settings clamps, lid pure logic, shell parser, UI render-model + save mapping | **`selftest` (now)**              | Everything in §5 with IDs E/D/N/L/S/A/U. This is ~95% of the plan.                                                                  |
| Popover/window interaction (right-click menu, first responder, key-equivalent Save, Log scroll), accessibility traversal, snapshot rendering                       | XCTest/XCUITest — **needs Xcode** | Deferred until Xcode exists. Interim: manual checklist (§8) — click-through script is short.                                        |
| Coverage reporting in Xcode, Instruments hangs/leaks                                                                                                               | Xcode tools                       | Interim: `llvm-cov` (§7).                                                                                                           |
| Real Bluetooth pages, lid sleep hold, siren audibility/output routing, LaunchAgent restart, Keychain real item, `SMAppService` registration                        | **Manual hardware** (§8)          | Gates A/B already defined in spec §9; `probe`/`enroll`/`status` CLIs cover detection/sleep. No automation under CLT can substitute. |

Rule of thumb applied throughout: if it needs a _window server event_ or _real
hardware_, it is not faked — it is either reduced to its pure decision logic
(tested in `selftest`) or manual. Faking `NSWindow`/`AVAudioPlayer` internals
would test the fake, not the product.

---

## 4. Test factory (`TestEnv`)

One factory replacing today's `makeEngine`, so every test gets identical wiring:

```swift
struct TestEnv {
    let suite: UserDefaults
    let clock = FakeClock()
    let lid = FakeLidController()
    let alarm = SpyAlarm()
    let power = FakePower()
    let engine: Engine
    let detector: ScriptedDetector          // FakeDetector, keep name
    init(script: [CheckOutcome] = [], configure: (inout SentinelSettings) -> Void = { _ in }) {
        suite = UserDefaults(suiteName: "com.sentinel.selftest")!   // cleared by harness prologue
        var s = SentinelSettings(defaults: suite)
        s.warningSeconds = 10; s.alarmSeconds = 180; s.retries = 3
        s.pageTimeoutSeconds = 5
        s.phoneAddress = "AA:BB:CC:DD:EE:FF"
        s.notifyMethodRaw = NotifyMethod.none.rawValue
        s.alarmModeRaw = AlarmMode.siren.rawValue   // tests opt into chime-only explicitly
        configure(&s)
        engine = Engine(detector: ..., lid: lid, alarm: alarm, scheduler: clock, power: power, dryRun: false)
        engine.settings = s
    }
}
```

Note the deliberate changes vs today's `makeEngine`: spec-real durations
(FakeClock makes them free), siren mode default (so ALARMING is reachable;
chime-only tests set `.chimeOnly` explicitly), suite-backed settings, and
`dryRun: false` with fakes (so lid/alarm branches actually execute).
`EventLog.captureSink` is installed once by the harness prologue, not per-test.

---

## 5. Test catalogue

Naming: `expect("<id> <slug>", …)` with stable IDs `E#`, `D#`, `N#`, `L#`, `S#`, `A#`, `U#`.
IDs are referenced by the spec §10 traceability matrix (§5.8) and the ordering table (§6).
Existing 7 tests keep their names and become E1/E2/E3/E4(part)/E5(part)/E18/E4(part) anchors.

### 5.1 Engine / state machine (target: every §5 transition + §10 row)

| ID  | Test                                                                                 | Asserts (state / history, spy, events, clock)                                                                                                                                                                                                                                                                                                                                                                          |
| --- | ------------------------------------------------------------------------------------ | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| E1  | FOUND beside Mac → sleep path                                                        | history `[.checking, .recovering]` (non-dryRun fake path) then idle; `lastResult=FOUND`, RSSI recorded; spy alarm: no chime/siren; `FakeLid.sleepNow` called iff lid closed, not when open; covers §10 row 1                                                                                                                                                                                                           |
| E2  | NOT_FOUND → WARNING → ALARMING (siren mode)                                          | WARNING _observed_ in history; chime event once; notify attempted once (`kind=not_found`); `clock.advance(9)` still WARNING, `advance(1)` → ALARMING, `startSiren` exactly once. Variant E2b chime-only mode: after warning, `alarm_suppressed_chime_only` event, `startSiren` never, ends sleeping                                                                                                                    |
| E3  | UNKNOWN never sirens by default                                                      | history reaches idle without WARNING; chime once; notify `kind=unknown`, siren disabled in payload. Variant E3b: `unknownSirens=true` + siren mode → WARNING → ALARMING                                                                                                                                                                                                                                                |
| E4  | Unlock cancels in CHECKING, WARNING, ALARMING                                        | each: state idle immediately, generation bumped (late `GatedDetector` result ignored, `lastResult` unchanged), `stopSiren` called iff ALARMING, `clock.advance(3600)` afterwards fires nothing (`pendingCount == 0` for that check), `lastAlarmAt` stamped only from WARNING/ALARMING                                                                                                                                  |
| E5  | Lid reopen semantics per state                                                       | CHECKING → cancels (existing test 5). WARNING → does **not** cancel: reopen, `advance(warning)` → still ALARMING. ALARMING → does not cancel                                                                                                                                                                                                                                                                           |
| E6  | Double lid-close during CHECKING ignored                                             | second `handleLidClosed()` (and display-removal equivalent) does not bump generation: gated detector released afterwards is still applied; `detector.calls == 1`                                                                                                                                                                                                                                                       |
| E7  | External display connected → skip entirely                                           | `lid.externalDisplay = true`; `handleLidClosed()` → detector `calls == 0`, state idle, `releaseHold` recorded, event `skipped_docked`. _Retires SKIP "External display connected"_                                                                                                                                                                                                                                     |
| E8  | Display removed while lid closed                                                     | idle + closed + no external → check runs. While CHECKING → same ignore rule as E6. While WARNING/ALARMING → no double-check (state guard)                                                                                                                                                                                                                                                                              |
| E9  | Check-on-lid-open policy                                                             | off: `handleLidOpened()` in idle → no detector call, hold re-applied. on: check runs with trigger `lid_open`; FOUND with lid open → idle, **no** `sleepNow`                                                                                                                                                                                                                                                            |
| E10 | Watchdog on hung page                                                                | `HangingDetector`, retries 5 × timeout 10 s → deadline 60 s: `advance(59)` still CHECKING, `advance(1)` → UNKNOWN (`lastResult`, chime, notify `unknown`, event `check_watchdog_timeout`), finishes sleeping; late detector release ignored. Floor case: retries 1 × 1 s → 30 s deadline. _Retires SKIP watchdog_                                                                                                      |
| E11 | Alarm time limit                                                                     | ALARMING, `advance(alarmSeconds − 1)` still alarming; `advance(1)` → `stopSiren`, event `siren_limit_reached`, sleeping                                                                                                                                                                                                                                                                                                |
| E12 | Battery floor stops siren                                                            | alarming, `power.percent = floor − 1`, `onAC = false` → next 5 s tick: siren stops, event `siren_battery_floor`. Boundaries: `percent == floor` keeps alarming (strict `<`); `onAC = true` below floor keeps alarming. _Retires SKIP battery-floor_                                                                                                                                                                    |
| E13 | Battery-floor idle sleep                                                             | idle, lid closed, percent below floor, on battery → `powerSourceChanged()`: `releaseHold` + `sleepNow`, event `battery_floor_sleep`. On AC → no-op                                                                                                                                                                                                                                                                     |
| E14 | Wake interruptions                                                                   | CHECKING → UNKNOWN path (chime, notify `unknown`, siren iff policy E3b, else sleep; event `check_interrupted_by_wake`) — covers §10 "interrupted by forced sleep". WARNING on wake → kept (no state change). ALARMING on wake → siren kept, `startSiren` re-called only if spy `isSirenOn == false`. Idle+lid open+no external → hold re-applied. Requires `handleWake` visibility: drop `private` (same-module tests) |
| E15 | Sleep failure does not strand RECOVERING                                             | `FakeLid.sleepNowResult = false` → state falls back to idle (not stuck `.recovering`), event `sleep_failed`, exactly one retry scheduled; `advance(5)` with lid now open or external → retry no-ops (no second `sleepNow`); retry fails again → `sleep_retry_failed`, and `advance(600)` more ⇒ total `sleepNow` calls stays 2 (no loop)                                                                               |
| E16 | Finish-to-idle with lid shut sleeps                                                  | unlock-in-check with `lid.closed = true` → `releaseHold` + `sleepNow`, no linger. Lid open → `applyHold`, no `sleepNow`                                                                                                                                                                                                                                                                                                |
| E17 | Stale generation across sequential checks                                            | check A gated → unlock → lid close again (check B) → release A (`.found`) then B (`.notFound`): only B applied; `lastResult` from B; A produces no events after its cancellation                                                                                                                                                                                                                                       |
| E18 | Notify failure never blocks transitions (migrates today's test 6 to suite isolation) | NOT_FOUND with notify completion gated: WARNING entered _before_ notify completes; on failure → payload enqueued (`queuedCount` 0→1 in suite), status `failed: … (queued)`; on success → no enqueue. Stale completion (after unlock, gen bumped) does not overwrite `notifyStatus` but still enqueues on failure                                                                                                       |
| E19 | Enroll acceptance                                                                    | `SequenceDetector`: 4 found + 1 notFound → accepted, `settings.phoneAddress` saved (suite), all 5 requests `allowAlreadyConnected == false`, slots == `pageTimeoutSlots`. 3 found → rejected, address unchanged. (Uses injected 0 s retry sleep; if the sleep seam lags, this test costs ≤10 s real time — run it in the `engine` section only)                                                                        |
| E20 | Test-page action                                                                     | `testPageNow` completion receives the scripted outcome verbatim; recording wrapper shows `allowAlreadyConnected == false`                                                                                                                                                                                                                                                                                              |
| E21 | Not-enrolled check (characterisation)                                                | empty `phoneAddress` still runs a check with `address == ""` recorded. Documents current behaviour; if product wants "skip check when not enrolled", this test flips then — flagged, not silently fixed here                                                                                                                                                                                                           |

### 5.2 Detector classification & retries (the 80% core)

All with `FakePageTransport` (§2.9) and 0 s retry sleep. Static-table tests use
`expectEq` per row so a regression names the exact code.

| ID  | Test                                         | Cases                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                         |
| --- | -------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| D1  | `classify` table (pure, no seam)             | `kIOReturnTimeout`, `kIOReturnNotResponding`, `kIOReturnNotFound` → `.notFound`. Each of `NotPermitted, NotPrivileged, NoDevice, Offline, NotReady, NotAttached, NoPower, DeviceError, Aborted, Busy, ExclusiveAccess, Unsupported, InternalError, IOError, NoResources, NoMemory, BadArgument` → `.unknown` (one row each). `kIOReturnSuccess` and an arbitrary unknown code (`0xDEAD`) → `.unknown` (default branch). `kIOReturnError` boundary at slots 8000 (expected 5.0 s): elapsed 4.50 → `.notFound`, 4.49 → `.unknown`, 0 → `.unknown`; at slots 1600 (1.0 s): 0.90 → `.notFound`, 0.89 → `.unknown` |
| D2  | `checkWithRetries` policy                    | notFound ×3, retries 3 → 3 page calls, `attempts == 3`, result `.notFound`. unknown on attempt 1 → 1 call (no retry of a dead controller). found on attempt 2 → `attempts == 2`, stops. `retries = 0` → clamped, exactly 1 call. Sleep seam invoked only between attempts (count == attempts−1)                                                                                                                                                                                                                                                                                                               |
| D3  | `checkOnce` guards (fake transport)          | bad address (`""`, `"garbage"`) → `.unknown`, `attempts == 1`, elapsed 0, detail contains address, zero page calls. `hostPowered == false` → `.unknown`, zero page calls. already-connected + `allow == true` → `.found` with transport RSSI, zero page calls, connection left alone. already-connected + `allow == false` → page **is** called (enrollment regression). page success + connected → `.found`, RSSI read, close recorded. page success + not connected → `.found`, `rssi == nil`. page failure (timeout code) → `.notFound`, detail `page failed (code …)`                                     |
| D4  | Fake-detector self-tests (guard the harness) | FIFO script order; empty script → default `.found/−50`; `calls` counts; `FakeDetector.checkWithRetries` stops on found/unknown and stamps `attempts`. If D4 fails, no other result is trustworthy                                                                                                                                                                                                                                                                                                                                                                                                             |

Coverage note: D1's `kIOReturnError` rows pin the `elapsed >= expected × 0.9`
threshold against `timeoutSlots × 0.000625` — the single most likely place for a
"permission error misread as absent" (or inverse) regression.

### 5.3 Notify (guards, SMTP dialogue, queue)

Settings are always suite-backed (§2.6); password via `FakePassword` (§2.8).
SMTP tests drive `SMTPSession` through `FakeSMTPTransport`.

| ID  | Test                                                      | Asserts                                                                                                                                                                                                                                                                                                                                                                                                                                                                 |
| --- | --------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| N1  | SMTP destination guard runs first                         | host ≠ `smtp.gmail.com` → `(false, "SMTP refused…")`; port ≠ 465 → refused. In both: transport factory invoked 0 times **and** `FakePassword.readCount == 0` (guard precedes Keychain)                                                                                                                                                                                                                                                                                  |
| N2  | Address-field validation                                  | user/recipient each: `""`, `"a b@x"`, `"a\r\nBcc: x"`, `"a<b>@x"`, control-char (`\u{01}`) → refused, transport untouched. Valid `"a+tag@gmail.com"` passes the guard (failure, if any, is at a named SMTP stage, proving guard passage)                                                                                                                                                                                                                                |
| N3  | Missing app password                                      | `FakePassword(nil)` and `("")` → `(false, "…not in Keychain")`, transport untouched                                                                                                                                                                                                                                                                                                                                                                                     |
| N4  | ntfy request builder + status mapping (pure)              | non-localhost `http://` → error; `https://` ok; `http://localhost:8080` ok. Topic `"a/b c?d"` encodes to `a%2Fb%20c%3Fd`. `Title` header: CR/LF/control stripped. Body bytes == payload body UTF-8; `Priority: high`, `Tags: warning`. Mapping: 200/204/299 → true; 199/300/404/500 → false; transport error → false; missing response → false                                                                                                                          |
| N5  | SMTP happy-path transcript                                | replies `[220, 250(multiline), 235, 250, 250, 354, 250, 221]` → completion `(true, "SMTP sent")` exactly once; concatenated sent bytes equal the expected transcript, including `AUTH PLAIN <base64(0x00 user 0x00 pass)>`, `MAIL FROM: <user>`, `RCPT TO: <to>`, dot-stuffed body line (`.line` → `..line`), terminator `\r\n.\r\n`, final `QUIT`. Assert the plaintext password occurs nowhere in sent bytes outside the token                                        |
| N6  | SMTP stage failures                                       | wrong code injected at each stage (greeting 554, EHLO 500, AUTH 535, MAIL 503, RCPT 550, DATA 503, end-of-DATA 554, QUIT 500) → `finish(false, "SMTP <stage>: expected <n>, got <code>")`, transport `cancelled == true`, completion exactly once, and no later stage's command was sent                                                                                                                                                                                |
| N7  | Reply framing robustness                                  | split chunk (`"25"` then `"0 OK\r\n"`) → one reply; coalesced chunk (`"250 OK\r\n235 …\r\n"`) → next stage consumes leftover without an extra `receive`; multiline (`250-…` ×2 then `250 done`) → single code 250; EOF (`isComplete`) mid-reply → `(false, "…connection closed")`; receive error → `(false, "SMTP <stage> receive: …")`; send error → `(false, "SMTP <stage> send: …")`                                                                                 |
| N8  | Queue persistence & per-payload removal                   | enqueue 3 in suite → `queuedCount == 3`; fresh reader over same suite (simulated restart) sees 3. `flush` all-success → empty. `flush` with 1 of 3 failing → only successes removed, failure remains. Duplicate payloads enqueued twice, one success → exactly 1 remains (first-match removal). `flush` with method `.none` → queue untouched, completion `(true, "queue empty")` per current semantics (characterised). Completion fires exactly once on mixed results |
| N9  | `stripCRLF` / header sanitisation (pure, via N4 + direct) | CR, LF, C0 controls and DEL removed; ordinary text untouched. (Covers the header-injection class behind N2.)                                                                                                                                                                                                                                                                                                                                                            |

### 5.4 LidSleep pure logic

| ID  | Test                                     | Asserts                                                                                                                                                                                                                                                                                                                           |
| --- | ---------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| L1  | `applyHold` verification                 | scripted `setSleep(true) → KERN_SUCCESS` and `causesSleep == false` → returns true, `isArmed == true`. Selector succeeds but `causesSleep` still true → returns false, `isArmed == false` (hold attempted but not armed — characterises today's semantics). Selector fails → false, not armed, `setSleep` called once with `true` |
| L2  | `releaseHold` unconditional + idempotent | after failed apply, `releaseHold()` still calls `setSleep(false)`; double release → two `false` calls, `holdActive == false`, no error path                                                                                                                                                                                       |
| L3  | Clamshell debounce decision              | `shouldFireLidCallback`: `(nil, true)` fires; `(true, true)` / `(false, false)` don't; `(true, false)` fires. Engine-level via `FakeClock`: closed→open→closed inside 0.3 s windows coalesces to a single final callback                                                                                                          |
| L4  | External-display pure predicate          | `[]` → false; `[builtin]` → false; `[builtin, external]` → true; `[external]` → true. (CG enumeration itself: manual, §8)                                                                                                                                                                                                         |
| L5  | Display-removal surfacing predicate      | `(closed, hasExternal)` rows: `(true,false)` → surface; `(true,true)`, `(false,*)` → don't. The `@convention(c)` callback wiring stays manual (§8)                                                                                                                                                                                |

### 5.5 Settings (suite-backed, §2.6)

| ID  | Test                           | Asserts                                                                                                                                                                                                                                                                       |
| --- | ------------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| S1  | Fresh-suite defaults           | retries 3, pageTimeout 5, warning 10, alarm 180, batteryFloor 10, smtpPort 465, host `smtp.gmail.com`, alarmMode `.chimeOnly`, notifyMethod `.none`, `unknownSirens/checkOnLidOpen == false`, phone `""`                                                                      |
| S2  | Clamp on write **and** read    | per numeric field: set below min → min; above max → max (retries 1…5, timeout 1…10, warning 0…300, alarm 0…3600, battery 0…100, smtpPort 1…65535). Raw-write bypass via `suite.set(99, forKey:"retries")` then read → 5 (getter clamps, not just setter)                      |
| S3  | Page-timeout slot math         | 1 s → 1600, 5 s → 8000, 10 s → 16000 slots (0.625 ms/unit, spec §3); setter clamp feeds it (set 99 s → reads 10 s → 16000)                                                                                                                                                    |
| S4  | Enum raw fallbacks             | `alarmModeRaw = "garbage"` → `.chimeOnly`; `notifyMethodRaw = "garbage"` → `.none`; valid raw values round-trip                                                                                                                                                               |
| S5  | Persistence & isolation        | set values → new `SentinelSettings(defaults: sameSuite)` reads them back (relaunch simulation). Different suite → defaults (proves no `.standard` leakage)                                                                                                                    |
| S6  | Phone address round-trip       | set `AA:BB…` → read back; set `""` → read `""`                                                                                                                                                                                                                                |
| S7  | Keychain store contract (fake) | set → get returns value; overwrite → latest wins (update-in-place, old secret survives until write succeeds — fake asserts call order `update` then `add` only on not-found); empty store → `password() == nil`. Real Keychain untouched (manual §8)                          |
| S8  | Screen-lock parser (pure)      | via extracted `screenLockIsImmediate(_:)`: `"…immediate…"` → true; `"IMMEDIATE"` → true (lowercased before contains); `"after 5 minutes"` → false; `""` → false; `"not immediate"` → true (documents current substring semantics — flag for product if exact-match is wanted) |

### 5.6 Alarm (spy-level only; HAL is manual)

| ID  | Test                                                  | Asserts                                                                                                                                                                                                                                                                                                                                                                                |
| --- | ----------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| A1  | Engine→alarm call discipline                          | every Engine scenario above asserts the spy log: FOUND → `[]`; NOT_FOUND → `[chime]` then `[startSiren]` at warning end (siren mode); UNKNOWN → `[chime]` only; unlock — alarm → `[stopSiren]` appended, `isSirenOn == false`; alarm-limit/battery/watchdog finishes → `stopSiren` appended exactly once even though `finishToSleep` now always calls it (idempotence at engine level) |
| A2  | Siren WAV generator (stretch, only if extracted pure) | `makeSirenWAV()` bytes: `RIFF`/`WAVEfmt ` headers, 16-bit mono 22050 Hz, data length == 2 s × 22050 × 2. Skip if extraction isn't otherwise needed — audibility itself is manual (§8)                                                                                                                                                                                                  |

### 5.7 UI must-fixes (pure model now; widgets manual/Xcode later, §3)

No AppKit views are instantiated by these tests; they target the extracted
model/mapping functions (§2.10). Current inline logic in `UI.swift`
(`humanResult`, `statusTintColor`, dashboard `refresh()`, `notifyChanged()`,
`save()`, test-page/enroll formatting) is the specification.

| ID  | Test                                             | Asserts                                                                                                                                                                                                                                                                                                                                                                                                                    |
| --- | ------------------------------------------------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| U1  | Result wording                                   | `FOUND→"Phone found"`, `NOT_FOUND→"Phone not found"`, `UNKNOWN→"Couldn't check"`, passthrough for `"—"` and any other raw string                                                                                                                                                                                                                                                                                           |
| U2  | Status tint                                      | alarming → red; warning → orange; idle + not-armed-or-not-enrolled **and lid open** → orange; idle + not-armed **and lid closed** → nil (characterises current `&& !lidClosedNow` — flag for UX review); armed+enrolled idle → nil                                                                                                                                                                                         |
| U3  | Dashboard priority (status line + pill + shield) | alarming > warning > not-enrolled > not-armed > chime-only > siren-mode strings; pill `ALARMING/WARNING/ARMED/NOT ARMED`; shield filled iff armed; hint hidden iff enrolled; phone row red iff not enrolled                                                                                                                                                                                                                |
| U4  | Row formatting                                   | RSSI `"-50"` → `"-50 dBm"`, `"—"` → `"—"`, `"abc"` → `"abc"`; lastAlarm `"never"` → `"—"`; notify row `"Off"` iff method `.none` else status passthrough; mode row == raw alarm-mode string                                                                                                                                                                                                                                |
| U5  | Menu-bar accessibility label priority            | alarming > warning > not-enrolled > not-armed > armed-and-watching (not-enrolled beats not-armed)                                                                                                                                                                                                                                                                                                                          |
| U6  | Settings field visibility                        | per method: `.none` → server/topic/user/to/host/port/password all hidden, guidance `""`; `.ntfy` → server+topic only, guidance mentions subscribing; `.smtp` → user/to/host/port/password only, guidance mentions app password                                                                                                                                                                                             |
| U7  | Save mapping                                     | empty numeric fields → `intValue 0` → settings clamps (retries 1, timeout 1, warning 0, alarm 0, battery 0 — characterised silent clamp); password `""` → keychain `writeCount == 0`; password `"x"` → exactly one write; empty address field → stored address unchanged (cannot clear — characterised); login toggle throws (fake) → save aborts: window-close callback not fired, `armNow` spy 0 calls, error string set |
| U8  | Test-page / enroll strings + busy state          | result format `"<human> — <detail> (<elapsed 1dp>s)"` for found/notFound/unknown; enroll completion strings `accepted (n/5)` / `rejected (n/5 — need ≥4; …)` driven by E19 counts. Button enable/disable during paging is widget state → manual (§8)                                                                                                                                                                       |

### 5.8 Spec §10 traceability

| §10 scenario                                           | Tests                                                                          | Runner                                     |
| ------------------------------------------------------ | ------------------------------------------------------------------------------ | ------------------------------------------ |
| Phone beside Mac, locked or unlocked                   | E1 (+ Gate A manual for real radio)                                            | selftest + manual                          |
| Out of range / BT off → WARNING → siren + notification | E2, D1–D3, N5                                                                  | selftest                                   |
| Mac BT off / permission denied → UNKNOWN, no siren     | D3 (host-off row), E3                                                          | selftest                                   |
| Unlock during warning or siren                         | E4 (both states), E5                                                           | selftest                                   |
| Lid reopened during check                              | E5, E6                                                                         | selftest                                   |
| External display connected → skipped                   | E7, L4                                                                         | selftest (retires SKIP)                    |
| Display unplugged with lid closed → check runs         | E8, L5                                                                         | selftest                                   |
| Notification unavailable → siren unaffected, queued    | E18, N8                                                                        | selftest                                   |
| Muted / headphones → siren on built-in speakers        | —                                                                              | **manual** (HAL; §8)                       |
| Scan interrupted by forced sleep → UNKNOWN             | E14 (wake-in-checking), E10 analogue                                           | selftest                                   |
| App killed mid-check; restart → correct armed state    | N8 (queue survives), S5 (settings survive) for data; process/lid-hold recovery | selftest (data) + **manual** (process, §8) |
| Lid closed 5 m away → FOUND (documents limit)          | — (Gate A "next room" recording)                                               | manual (`probe`, spec §9)                  |

Remaining `SKIP` lines after this plan: muted/headphones and killed-mid-check
process recovery only — both genuinely hardware/process-bound.

---

## 6. Ordering: tests-first, by bug class

Hard rule for every phase: **write the §5 test, run it red against the current
tree, then make the smallest production change that turns it green, then run
the full `selftest`.** Where a test needs a seam (§2), the seam lands with a
behaviour-preserving default _in the same commit_ as the failing test (the red
step is a compile failure or an assertion failure against a stubbed seam — never
a skipped test). One phase = one green `selftest` commit. Do not batch phases.

| Phase | Bug class (→ parent C-ID at kickoff)                                                                                                      | Tests first                                                        | Production change they justify                                                                                                                                                                                                                           | Why this order                                                                                                                                                                           |
| ----- | ----------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 0     | Harness integrity (no product behaviour change)                                                                                           | D4 (fake self-tests), existing 7 re-run green before/after         | §2 seams with real defaults: suite injection, `EventLog.captureSink`, `Scheduler`/`FakeClock`, `LidControlling`/`AlarmPlaying`/`PowerProviding` protocols, `state didSet → changed()`, drop `private` on `handleWake`, `TestEnv` factory, section filter | Every later phase depends on isolation + fake clock + spies. Zero behaviour change ⇒ existing 7 staying green proves it                                                                  |
| 1     | **Misclassification** — UNKNOWN reported as absent, or absent reported as UNKNOWN (worst class: false siren or missed theft)              | D1 (pure table — no seam needed, can even precede Phase 0), D2, D3 | `classify` fixes if any row fails; `PageTransport` seam; retry-sleep injection                                                                                                                                                                           | Pure/static first: cheap, high-value, and D1 likely passes or finds the bug immediately. Detector truth underpins every Engine test above it                                             |
| 2     | **Stale-result & cancellation races** — late BT result applied after unlock/reopen; double lid-close resets generation                    | E4, E5, E6, E17 (needs `GatedDetector` from §2.1, `FakeClock`)     | generation-guard fixes in `runCheck` completion / cancel paths                                                                                                                                                                                           | Races are the hardest to regress-test later; gated doubles make them deterministic now                                                                                                   |
| 3     | **Hang without watchdog** — page never returns, Mac stays awake in a bag                                                                  | E10 (+ E11 alarm limit, same clock seam)                           | watchdog deadline derivation `max(30, retries×timeout+10)`, UNKNOWN-on-timeout path                                                                                                                                                                      | Needs FakeClock (Phase 0) + HangingDetector; converts a `SKIP` to automated                                                                                                              |
| 4     | **Notification blocks or loses the alarm path** — transition waits on SMTP; queue wiped before send                                       | E18, N1–N9                                                         | fire-and-forget `sendNotification` (generation-guarded status), remove-on-success-only queue, SMTP guard/validation fixes                                                                                                                                | Builds on suite isolation (Phase 0) and S-phase settings (do S1–S6 first inside this phase if not already landed). Security guards (N1/N2) are quick wins — land them early in the phase |
| 5     | **Sleep-hold leaks & stranded states** — RECOVERING forever, idle-with-lid-shut awake, docked false-alarm, battery drain in bag           | E7, E8, E15, E16, E12, E13, E9, L1–L5                              | `finishToSleep` stop-siren/timer teardown + sleep-retry-once, `finishToIdle` lid-shut sleep, docked skip, battery-floor paths, lid pure-logic extractions                                                                                                | Needs FakeLid + FakePower + FakeClock; several of these fixes already exist in the working tree — the tests are regression-locks: run red-check (§9) by stashing the fix hunk per test   |
| 6     | **Settings corruption** — unclamped values break watchdog math (`retries × timeout`), bad enum raw values, `.standard` pollution          | S1–S8                                                              | getter-side clamping, enum fallbacks, suite injection (Phase 0)                                                                                                                                                                                          | Mostly already correct — tests characterise and lock. Cheap; can run parallel with Phase 4 after Phase 0                                                                                 |
| 7     | **UI must-fixes** — wrong armed/alarming affordance, silent save clamps, password overwrite, enroll bypass via already-connected shortcut | U1–U8, E19, E20, E21, A1, A2                                       | render-model extraction, save-mapping extraction with fakeable keychain/login, `allowAlreadyConnected:false` in enroll/test-page, screen-lock parser extraction                                                                                          | Last because it consumes the stabilised Engine/Settings APIs; pure-model tests avoid any XCUITest dependency                                                                             |
| 8     | Manual conversion (§8)                                                                                                                    | —                                                                  | retire 3 of 5 `SKIP` lines (E7/E10/E12 land them); update §10 table in Lidvero-design.md only after manual pass                                                                                                                                              | Bookkeeping, after everything below is green                                                                                                                                             |

Estimated test counts: Engine 21, Detector 4 groups (~30 `expectEq` rows in D1
alone), Notify 9, LidSleep 5, Settings 8, Alarm 2, UI 8 — **≈66 named tests**
plus D1's per-code rows. State-machine + classification coverage target is met
by construction (every §5 transition and every `classify` branch has a row);
§7 verifies the number.

---

## 7. Coverage target & measurement (no XCTest needed)

Denominator: `Engine.swift` and `Detector.swift` executable lines, **excluding**
the `FakeDetector` test double embedded in `Detector.swift`, the
`BluetoothPageDetector` IOKit transport body (covered manually via Gate A),
and `main.swift` CLI/probe code. Target: **≥80% lines in each file** under that
definition; `classify` itself should be 100% (D1 is exhaustive over current codes).

Phase-0 spike (≤15 min, time-boxed): try instrumented build + `llvm-cov`
(present via `xcrun` on this host):

```sh
swift build -Xswiftc -enable-code-coverage   # spike: confirm profdata is emitted
LLVM_PROFILE_FILE=/tmp/lidvero-%m.profraw .build/debug/Sentinel selftest
xcrun llvm-profdata merge -sparse /tmp/lidvero-*.profraw -o /tmp/lidvero.profdata
xcrun llvm-cov report .build/debug/Sentinel -instr-profile=/tmp/lidvero.profdata \
    -object .build/debug/Sentinel | grep -E "Engine.swift|Detector.swift"
xcrun llvm-cov show .build/debug/Sentinel -instr-profile=/tmp/lidvero.profdata \
    Sources/Sentinel/Engine.swift | less   # uncovered lines → new tests or explicit exclusion note
```

Fallback if the instrumented build yields no profdata (known risk under CLT):
manual tally — `Engine.swift` + `Detector.swift` are ~670 lines combined;
tick each executable line against the §5 test that exercises it in the PR
description, and report the percentage with the excluded-lines list. Do not
spend more than the time-box making the tooling work; the test catalogue is
the deliverable, coverage is the check.

---

## 8. Manual hardware checklist (unchanged gates, tightened)

Automated `selftest` never touches real Bluetooth/lid/audio — by design
(spec §10: "simulated, separately from hardware tests"). Keep, and do not
delete `SKIP` text for:

1. **Gate A** (`sentinel probe <addr>` 20×, spec §9): beside/locked/idle-30m ≥19/20;
   out-of-range & BT-off 0/20; log next-room RSSI (documents the §10 "5 m FOUND" limit).
2. **Gate B** (`probe <addr> lid`, 60 s, battery, no external display): no awk gaps,
   chime audible; repeat unplug/replug mid-test (selector-12 re-apply).
3. **Siren audibility/routing**: muted Mac, headphones plugged in → siren only on
   built-in speakers, restored device/volume/mute afterwards (the remaining manual
   `SKIP`; verify `AlarmPlayer` save/restore by ear + `system_profiler SPAudioDataType` before/after).
4. **Kill/restart recovery**: close lid (check in flight) → `kill -9` app →
   relaunch/`launchctl` respawn: hold released (no stuck awake), `status` shows sane
   armed/lid, queued notification (N8) flushes on wake.
5. **Real Keychain + login item**: Settings → set app password (once) → quit/relaunch
   → placeholder shows "saved — leave blank to keep", blank-save keeps it working
   (one real ntfy/SMTP delivery each); Launch-at-login registers/unregisters.
6. **Widget pass** (until Xcode/XCUITest exists): popover open/right-click menu,
   Settings show/hide by method, Test-page button disables then re-enables,
   enroll button disables during 5 pages, VoiceOver labels spot-check (U5 strings).

Run order: static-or-manual items 3–6 once per release candidate; gates 1–2
once per hardware/OS change.

---

## 9. Acceptance commands

```sh
# Build (no warnings introduced by new seams/tests)
swift build 2>&1 | tail -5

# Full suite — must exit 0 and print the success line (§10 items are selftest-backed)
.build/debug/Sentinel selftest; echo "exit=$?"

# Per-section loops during TDD (Phase gates)
for s in engine detector notify lidsleep settings ui; do
  .build/debug/Sentinel selftest $s >/dev/null 2>&1 && echo "$s OK" || echo "$s FAIL"
done

# Wall-clock budget (FakeClock should keep this well under the 30 s ceiling)
time .build/debug/Sentinel selftest

# Red-check discipline (per critical fix): the new test must FAIL on the
# pre-fix tree and pass after. Stash ONLY the production hunk under test:
git stash push -- Sources/Sentinel/Engine.swift   # example
.build/debug/Sentinel selftest engine; echo "exit=$? (expect 1, naming the new test)"
git stash pop
.build/debug/Sentinel selftest engine; echo "exit=$? (expect 0)"

# Release app still builds (deploy/install only at the very end)
./build.sh
```

Acceptance for "Lidvero remaining work done":

- `selftest` (all sections) green, exit 0, wall time ≤ 30 s, from a clean
  `~/Library/Preferences` state (suite isolation means `.standard` is untouched —
  spot-check: `defaults read com.sentinel.app` shows no selftest keys written by the run).
- Engine + Detector line coverage ≥80% by §7 measurement, with excluded lines listed.
- Every §5.8 row is either selftest-backed (test ID cited) or on the §8 manual
  list with a dated pass. The two surviving manual SKIPs (muted/headphones,
  kill-mid-check) have checklist entries 3–4 executed at least once.
- Red-check demonstrated for each Phase 1–5 critical class (test fails with the
  fix stashed, passes with it applied) — record output in the PR/commit body.

---

## 10. Placement & non-goals

- **Placement:** all new doubles and tests live in the `selftest` section of
  `Sources/Sentinel/main.swift` next to the existing harness (fakes that mirror
  production types — `FakeDetector` — stay in their production file as today).
  Only revisit extraction into `Sources/Sentinel/SelfTestDoubles.swift` if
  `main.swift` passes ~1500 lines; not before. Production seams (§2) are the
  only other touched files, one protocol/closure at a time, each defaulted to
  today's behaviour.
- **Non-goals:** no `Tests/` target or `Package.swift` change (broken under CLT,
  §1); no behaviour changes smuggled into test commits (characterise with
  `expectEq` + a flag comment, fix in the phase commit); no real-socket SMTP
  server, real Keychain writes, real audio, or real IOKit calls from `selftest`;
  no weakening of the `smtp.gmail.com:465` guard or https-only ntfy rule to make
  fakes easier; no new dependencies.
- **Known characterisations to flag, not fix silently:** E21 (check runs with no
  enrolled phone), U2 (not-armed tint suppressed when lid closed), U7 (empty
  numeric fields silently clamp; address field cannot clear enrollment), S8
  (screen-lock check is substring-contains). Each gets its test now and a
  product decision later.
