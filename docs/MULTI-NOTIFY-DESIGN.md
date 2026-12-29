# MULTI-NOTIFY-DESIGN — simultaneous alert channels (Telegram + ntfy + Email)

Status: **design only, no code changed**. Written against the post-Telegram snapshot
(Telegram sender in `Notify.swift`, `telegramChatID`/`Keychain.telegramToken()` in
`Settings.swift`, Telegram fields in `UI.swift`, `Engine.notifyNow` heartbeat present).
Five agents were editing concurrently, so **function names below are the authoritative
anchors; line numbers are a snapshot** — re-grep `notifyMethod` / `notifyPopup` /
`Notifier.` before editing each stage.

Goal: owner can enable any subset of {ntfy, Email (Gmail SMTP), Telegram} at once.
One channel outage / dead phone app must not lose a theft alert. Siren behaviour is
out of scope and must not change: notification stays fire-and-forget, never blocks
a state transition (existing invariant in `Engine.sendNotification`).

---

## 0. Current state (verified in source)

| Piece                                | Today                                                                                                                                                                                                                                                               |
| ------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `NotifyMethod` (`Settings.swift:11`) | `enum: String, CaseIterable` — `.none/.ntfy/.smtp/.telegram`, rawValues are display strings (`"Telegram bot"`, …). Kept **unchanged** by this design.                                                                                                               |
| Storage                              | `notifyMethodRaw: String` ↔ UserDefaults key `"notifyMethod"`; derived `notifyMethod: NotifyMethod`.                                                                                                                                                                |
| Send                                 | `Notifier.send(settings:payload:completion:(Bool,String)->Void)` switches on the single method; `.none` → `(true, "not configured")` (vacuous success, **not** queued). Per-channel: `sendNtfy` (10 s), `sendTelegram` (10 s), `sendSMTP` (15 s hard timeout).      |
| Queue                                | key `"pendingNotify"` = JSON `[Payload{title,body}]`. `enqueue(_:)` appends. `flush` re-sends every payload via the _current single_ method, `removeOne` on success only. Corrupt decode → quarantine to `"pendingNotifyCorrupt"` + drop.                           |
| Flush callers                        | `Engine.start()`, `Engine.handleWake()` only. No periodic flush exists today (60 s timers are hold/idle, not flush) — but §3 makes flush safe to call at any frequency anyway.                                                                                      |
| Send call sites (`Engine`)           | `sendNotification(...)` (notFound/unknown/panic/watchdog/wake), `notifyNow(title:body:)` (startup heartbeat), siren-ended block in `finishToSleep`, `sendTestNotification`. All: `if !ok { Notifier.enqueue(payload) }`.                                            |
| Guards                               | `start()`: siren + `.none` → log `notify_not_configured`. `sendTestNotification`: `.none` → fail fast. Dashboard: `.none` → "Off".                                                                                                                                  |
| UI                                   | `notifyPopup` (`NSPopUpButton`, allCases), `notifyChanged()` shows exactly one channel's fields + one guidance text, `loadValues` selects by `notifyMethodRaw`, `save()` writes `notifyMethodRaw` and gates Telegram chatID/token on `s.notifyMethod == .telegram`. |
| Selftests (`main.swift`)             | `makeEngine` sets `notifyMethodRaw = .none`; test 6 sets `.smtp` with blank user/to to force failure → expects queue growth.                                                                                                                                        |

---

## 1. Storage — persisted set, migration on read, copy-not-delete

### Decision

- New UserDefaults key **`"notifyMethods"`**, accessed via `notifyMethodsRaw` (mirrors the existing `notifyMethodRaw` property naming).
- Format: **comma-joined `NotifyMethod.rawValue`s in canonical `allCases` order** (`.ntfy, .smtp, .telegram`; `.none` never stored in the set), e.g. `"ntfy web push,Telegram bot"`. Empty set is stored as the **empty string `""`** (see trap below).
- `NotifyMethod` enum itself does not change. **Freeze the rawValues**: they are now persisted in two places (settings + queued payloads). Add a comment above the enum: `// rawValues are persisted (notifyMethod/s) — never rename`. (No current rawValue contains a comma; selftest 10 asserts this invariant. A future comma-containing display string would break parsing — that is the accepted cost of reusing rawValues vs. inventing a token mapping.)

### API added to `SentinelSettings` (`Settings.swift`, next to `notifyMethodRaw`)

```swift
var notifyMethodsRaw: String { get set }          // normalized joined rawValues, "" = empty set
var notifyMethods: [NotifyMethod] { get }         // parsed, deduped, canonical order, excludes .none
var hasAnyNotifyMethod: Bool { get }              // !notifyMethods.isEmpty — single guard used everywhere
var notifyMethod: NotifyMethod { get }            // COMPAT SHIM, redefined: notifyMethods.first ?? .none
private static func parseNotifyMethods(_ raw: String) -> [NotifyMethod]
```

`notifyMethodRaw` is **kept** (one release) as the downgrade/mirror shim; mark it `// compat shim — do not set directly; use notifyMethodsRaw`.

### Getter = migration-on-read (no write, no flag key)

```
get notifyMethodsRaw:
  if store.object(forKey: "notifyMethods") != nil  -> stored string ("" means explicitly empty)
  else if legacy = string(forKey: "notifyMethod"), legacy != "None" -> legacy   // pre-multi install
  else -> ""
```

Parsing (`parseNotifyMethods`): split on `,`, trim whitespace, `NotifyMethod(rawValue:)` compact-map (unknown/garbage dropped), drop `.none`, dedupe, sort by `allCases` index. `"None"`, `""`, `"bogus,,"` → `[]`. `"Telegram bot, ntfy web push"` → `[.ntfy, .telegram]`.

### Setter = dual-write (downgrade safety)

Setting `notifyMethodsRaw` normalizes (parse → canonical join) and writes **both**:

- `"notifyMethods"` = joined set, or `""` if empty;
- `"notifyMethod"` = first enabled `.rawValue`, or `"None"` if empty.

⚠️ **Empty-set trap (must implement as written):** never `removeObject(forKey:"notifyMethods")` for "none". If the key were absent, the getter falls back to legacy `"notifyMethod"`, resurrecting a channel the user just turned off. Explicit `""` is the only correct empty representation.

Fallback-in-getter means no eager migration pass and no new `__lidveroMigrated*` flag. Materialization happens naturally on next save. Also add `"notifyMethods"` to the copy-if-absent key list in `migrateIfNeeded()` (stage-2 suite migration, `Settings.swift:31`) — one token, future-proof; legacy suite won't have it.

Downgrade behaviour: an older binary reads legacy `"notifyMethod"` = first canonical enabled channel and works single-channel. Queue downgrade is covered in §3 (flat optional fields are ignored by old `[Payload]` decode). Nothing is ever deleted by migration (matches the stage-2 copy-not-delete precedent).

⚠️ Footgun to document in code: after the multi key exists, setting legacy `notifyMethodRaw` alone has no effect on `notifyMethods` (multi key wins). Stage 3 updates every in-tree setter (UI save, selftests); the legacy setter remains only for downgrade compat + selftest 10's migration proof.

---

## 2. API — fan out in parallel, `ok = ANY succeeded`

### Decision: completion `ok` means "delivered on ≥1 channel"

For a theft alert, redundancy is the point: owner reached on _one_ device = delivered. Requiring ALL would make one permanently-dead channel (revoked Gmail app password, Gmail outage) mark every alert failed → re-queue → duplicate-spam the healthy Telegram every flush, forever. Majority/quorum is meaningless at N=2. **ANY is the semantic for every caller including Test** (single semantics, no special case); partial failure is surfaced in the message string + log instead of the bool (see below — this is the accepted tradeoff: a test that "passes" with 1/3 channels must be read via its per-channel text, which the dashboard/announcement shows verbatim).

### New/changed signatures (`Notify.swift`; per-channel `sendNtfy/sendSMTP/sendTelegram` untouched)

```swift
struct ChannelOutcome: Equatable { var method: NotifyMethod; var ok: Bool; var message: String }

static func send(settings: SentinelSettings, payload: Payload,
                 completion: @escaping (Bool, String) -> Void)            // UNCHANGED signature; compat wrapper
static func sendDetailed(settings: SentinelSettings, payload: Payload,
                         completion: @escaping ([ChannelOutcome]) -> Void) // NEW core entry (all enabled)
static func summaryString(_ outcomes: [ChannelOutcome]) -> String          // NEW, shared aggregator (internal)
static func fanOut(settings: SentinelSettings, payload: Payload, methods: [NotifyMethod],
                   sender: @escaping Sender,
                   completion: @escaping ([ChannelOutcome]) -> Void)       // NEW internal core + test seam
typealias Sender = (NotifyMethod, Payload, @escaping (Bool, String) -> Void) -> Void   // nested in Notifier
```

- `sendDetailed` = `fanOut(..., methods: settings.notifyMethods, sender: realSender)` where `realSender` is the existing switch moved verbatim into a closure. Concurrent Telegram work is not touched.
- `fanOut`: `DispatchGroup` + indexed outcome slots under a lock, so `outcomes` order == `methods` order regardless of completion order. Channels run **in parallel** (wall-clock ≈ max 15 s SMTP timeout, not the 35 s sequential sum). Empty `methods` → `completion([])` immediately.
- `send` wrapper: if `notifyMethods.isEmpty` → `(true, "not configured")` (**exact legacy `.none` behaviour — Engine must not start queueing alerts when no method is configured**); else `sendDetailed` → `(anyOk, summaryString(outcomes))`. Kept so `Engine` compiles unchanged through Stage 2; Stage 3 migrates callers to `sendDetailed`.
- Exactly-once: existing per-channel paths already complete once (SMTP has a `finish` guard; URLSession tasks fire once); group-leave per channel preserves it. No new guard needed.

### Aggregated status string (`summaryString`, also feeds `Engine.notifyStatus`)

Short names (display only): `ntfy→"ntfy"`, `smtp→"Email"`, `telegram→"Telegram"`.

- 0 outcomes: `"not configured"`
- 1 outcome: that channel's `message` **verbatim** (byte-compatible with today's logs/UI for single-channel users: `"SMTP sent"`, `"ntfy HTTP 200"`, …)
- N>1 all ok: `"sent: ntfy, Email, Telegram"`
- N>1 partial: `"sent via Telegram, ntfy; failed: Email (SMTP timeout)"` — failed messages truncated to 80 chars in the summary.
- N>1 all fail: `"failed: Email (…); Telegram (…)"` (each ≤80 chars)

**Secrets rule:** the summary is built _only_ from `ChannelOutcome.message` strings. Never interpolate token, SMTP password, ntfy topic, URLs, or payload body into outcomes/summary/logs. Today's channel messages already honour this (Telegram errors surface `error_code`/description, stripped CRLF; token lives only in the request URL) — aggregation must not regress it. The one pre-existing grey area — `URLSession` `error.localizedDescription` in ntfy/Telegram senders — is unchanged by this design, not worsened.

---

## 3. Queue — per-payload, per-channel pending set with backoff

### Schema: add optional fields to `Payload` itself (no wrapper type, no new key)

```swift
struct Payload: Codable, Equatable {
    var title: String
    var body: String
    var pendingMethods: [String]? = nil        // rawValues still owed delivery; nil = legacy
    var attemptsByMethod: [String: Int]? = nil // rawValue -> failed flush attempts
    var nextRetryAt: Double? = nil             // timeIntervalSinceReferenceDate; nil = due now
}
```

Why this shape:

- **Backward compatible both ways.** Synthesized `Decodable` maps missing optional keys to `nil` → legacy `[Payload]` JSON decodes with all-nil extras. Synthesized `Codable` omits nils → fresh failures encode byte-identical to today. An _old_ binary decoding _new_ data ignores unknown keys. Same UserDefaults key `"pendingNotify"` throughout — dual-decode is unnecessary, and the corrupt-quarantine path (`pendingNotifyCorrupt`) is preserved verbatim (`queuedPayloadsLocked` keeps its name/behaviour; it now just returns richer payloads).
- `pendingMethods` stores the same comma-free rawValues as §1 (consistency; unknown values filtered at flush).

### Enqueue (new signature; old 1-arg kept as overload so Stage 2 lands before Engine)

```swift
static func enqueue(_ payload: Payload, pendingMethods: [NotifyMethod])  // NEW (Engine Stage 3)
static func enqueue(_ payload: Payload)                                   // KEPT overload: appends as-is (pending nil)
```

New enqueue: copy payload → set `pendingMethods` (canonical, deduped, `.none`-free; empty input = no-op, caller bug), `attemptsByMethod ?? [:]`, `nextRetryAt = nil`. **Merge-dedupe:** if an item with same `title+body` is already queued, union its pending set and keep its earlier `nextRetryAt`/attempts (never reset backoff — that would re-enable spam). **Cap 50 items:** drop oldest + log `notify_queue_overflow` (today unbounded; 3 lines).

### Flush rework (`flush(settings:completion:)` signature unchanged; `removeOne` deleted)

Internal seam for tests: `flush(settings:sender:completion:)` with the public one delegating with the real sender.

1. Snapshot under queue lock. Empty → `(true, "queue empty")` (legacy).
2. `enabled = settings.notifyMethods`; empty → `(false, "N queued (no method configured)")` (legacy), touch nothing.
3. Resolve each item's owed set: `pendingMethods == nil` (legacy) → `enabled` (maximal retry; may deliver to a channel enabled after queueing — accepted, alerts are important and short-lived); else parsed `pendingMethods ∩ enabled`. Channels the user **disabled since queueing are dropped from pending** (current settings are source of truth) and counted/logged (`notify_dropped_disabled`). Resolved-empty → item removed in the apply pass.
4. Due check: `nextRetryAt == nil || ≤ now`. Non-due items are skipped untouched — this is the anti-spam core: even a hypothetical 60 s flush loop cannot re-send a backed-off item, and succeeded channels are already out of `pending`, so **Telegram is never re-spammed because SMTP is dead**.
5. Due items: `fanOut` per item over its resolved set (items in parallel via group, as today; channels parallel within item).
6. Single apply pass under queue lock (replaces per-item `removeOne`): successes leave `pending`; each attempted channel's `attemptsByMethod` increments on failure; pending channels reaching **5 attempts are exhausted → dropped + log `notify_dropped`**; if pending empties → item removed; else `pendingMethods = remaining`, `nextRetryAt = now + backoff(max attempts among remaining)`.
7. Persist once. Completion: `ok = false` iff some due item still has a non-exhausted pending enabled channel; message e.g. `"sent"`, `"1 sent, 1 partial, 2 queued"`.

Backoff: `delay(n) = min(3600, 60 × 2^(n−1))` after the n-th failed flush attempt (60/120/240/480 s, then exhausted at 5). Per-channel _attempt counts_ + one item-level `nextRetryAt` (max over pending) — per-channel retry timestamps were rejected for v1 (extra dict + per-channel due logic; pending-set shrinkage already gives per-channel cadence). No failure classification (permanent vs transient): senders return only `(Bool,String)`, changing that churns concurrent Telegram/SMTP code; backoff + 5-cap bounds both cases. No age cap in v1 (attempt cap + queue cap bound growth; an age cap can silently drop an alert whose first retry lands after a long sleep — rejected).

Fresh-send failures (Engine) start at `attempts = 0`; only flush failures increment. So a channel gets 1 immediate try + 5 flush retries across wake/start events.

`queuedCount` keeps meaning "number of items" (selftest 6 + `finishToSleep` status depend on it). New diagnostic `queuedChannelCount` (sum of pending counts) optional for status text — include only if used; otherwise skip.

---

## 4. UI — checkboxes replace popup

`NSPopUpButton` is single-select by platform; multi-select needs checkboxes (menu-checkmark popup and stepper both rejected: extra click / meaningless for a set).

### `SettingsWindowController` changes

- Delete `notifyPopup` property; add `ntfyToggle`, `smtpToggle`, `telegramToggle: NSButton` (`checkboxWithTitle:target:action:`, same pattern as `unknownToggle`). Horizontal row in the popup's exact slot (zero vertical change): label `"Alert me by"` + toggles `ntfy` / `Email` / `Telegram` at x=25/150/275; accessibility labels use full method names (`"ntfy web push"`, …). **None = all unchecked** (hint text carries this; no "None" checkbox).
- `notifyChanged()` (selector name kept): each field group visible iff its toggle is on — independent `isHidden` per group including `telegramTokenLabel/Field`, `telegramChatIDLabel/Field`. Guidance = concatenation (`"\n"`-joined) of the enabled channels' existing guidance strings; none enabled → `"No phone alerts — chime/siren on this Mac only."` Guidance frame height 44 may clip 2–3 lines: bump to ~58, shift following fields, window height 762→~776 (both `NSWindow` contentRect and `buildView` frame). **Visual screenshot check is a stage gate** (§7).
- `loadValues()`: `toggle.state = s.notifyMethods.contains(.x) ? .on : .off` for each (migration-transparent via §1 getter).
- `save()`: build canonical array from toggles (`.ntfy,.smtp,.telegram` order) → `s.notifyMethodsRaw = methods.map(\.rawValue).joined(separator: ",")`. **Two existing single-method gates must change** or config is silently dropped when Telegram isn't the (shim) first method:
  - `if s.notifyMethod == .telegram { s.telegramChatID = … }` → `if s.notifyMethods.contains(.telegram)`
  - token persist guard `s.notifyMethod == .telegram && !token.isEmpty` → `s.notifyMethods.contains(.telegram) && …`
  - SMTP app-password persist is currently unconditional-if-nonempty — keep as-is.
  - All other per-channel field values (ntfy topic/server, SMTP user/to/host/port, chat ID) continue to save unconditionally regardless of enabled state — pre-configuration of a disabled channel is a feature (redundancy setup). No new save-time validation: send-time guards already report blank/missing channel config per channel.
- Dashboard `refresh()`: `"Notification"` label condition `notifyMethod == .none` → `notifyMethods.isEmpty` (or `!hasAnyNotifyMethod`). No new dashboard chrome; `notifyStatus` already carries the per-channel summary.
- **Test notify** ("Test notify" button): wiring unchanged. It now fans out to all enabled channels; the result label + announcement show `summaryString` verbatim, which is the per-channel report (`sent via …; failed: …`). No new UI in v1.

---

## 5. Engine changes

All in `Engine.swift`; no signature changes except one new private helper.

| Site                                                                            | Change                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                          |
| ------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `start()` warning                                                               | `settings.notifyMethod == .none` → `!settings.hasAnyNotifyMethod`. Log event/text unchanged.                                                                                                                                                                                                                                                                                                                                                                                                                                                    |
| `start()` heartbeat body                                                        | `"Notify: \(settings.notifyMethod.rawValue)"` → enabled set joined (`"None"` if empty). `notifyNow` then fans out automatically.                                                                                                                                                                                                                                                                                                                                                                                                                |
| `sendNotification(...)`, `notifyNow(...)`, siren-ended block in `finishToSleep` | `Notifier.send` → `Notifier.sendDetailed`; completion applies outcomes via new helper (below). Generation gating of _status_ unchanged; **enqueue is no longer generation-gated at the siren-ended site** (matches `sendNotification`'s existing behaviour — an alert must not be lost because a newer check started).                                                                                                                                                                                                                          |
| `sendTestNotification`                                                          | Guard → `guard settings.hasAnyNotifyMethod`. Use `sendDetailed`; completion `(okAny, summary)` — **signature unchanged**. `notifyStatus`: all-ok → `"sent"`, partial → `"partial: \(summary)"`, none → `"failed: \(summary)"`. `lastNotifyTestAt` set **only when all enabled channels succeed** (its purpose is "every channel verified"; today it's write-only, so no reader breaks). Log `notify_test` fields: keep `ok` (=okAny, compat) + `msg`, add `ok_all`. Test failures are **not** queued (unchanged — test payload never enqueues). |
| `flush` completions in `start()`/`handleWake()`                                 | Unchanged (Bool,String) passthrough; redefined `ok`/message from §3 flow into `notifyStatus` text only — no logic branches on it.                                                                                                                                                                                                                                                                                                                                                                                                               |
| `finishToSleep` line `queuedCount > 0`                                          | Unchanged.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                      |

New helper (deduplicates the three fire-and-forget sites):

```swift
private func recordNotify(_ outcomes: [Notifier.ChannelOutcome], payload: Notifier.Payload, generation gen: Int)
```

Behaviour: `summary = Notifier.summaryString(outcomes)`; if `generation == gen` set `notifyStatus` (all-ok `"sent"` / partial `"partial: …"` / none `"failed: … (queued)"`); enqueue **only failed channels**: `Notifier.enqueue(payload, pendingMethods: outcomes.filter{!$0.ok}.map(\.method))` (skip call when list empty); log `notify_result` with `ok_any`, `ok_all`, `summary`. Empty outcomes (no method configured between guard and send — defensive): status `"not configured"`, no enqueue (preserves legacy `.none` drop, §2).

Selftest-relevant note: with ANY semantics, `sendNotification`'s `notifyStatus` for a partial failure reads `partial: …` — test 6's assertions (`lastResult`, queue growth) are unaffected.

---

## 6. Exact per-file change list

**`Settings.swift`** (Stage 1)

1. Comment above `NotifyMethod`: rawValues persisted, never rename.
2. Add `notifyMethodsRaw` (get: multi-key → legacy fallback → `""`; set: normalize + dual-write both keys, `""` for empty), `notifyMethods`, `hasAnyNotifyMethod`, `parseNotifyMethods`. Redefine `notifyMethod` as `notifyMethods.first ?? .none`. Keep `notifyMethodRaw` keyed seam, add deprecation comment.
3. `migrateIfNeeded()` key list: add `"notifyMethods"`.

**`Notify.swift`** (Stage 2)

1. `Payload`: add `pendingMethods`, `attemptsByMethod`, `nextRetryAt` (all optional, default nil). No other Payload change.
2. Add `ChannelOutcome`, `Sender` typealias, `fanOut`, `sendDetailed`, `summaryString`, `shortName`. Rewrite `send` as the §2 wrapper. Move existing switch into `realSender` closure; `sendNtfy/sendTelegram/sendSMTP/SMTPSession` byte-untouched.
3. `enqueue(_:pendingMethods:)` (merge-dedupe, cap 50); keep `enqueue(_:)` overload. Delete `removeOne`; rework `flush` per §3 (+ internal `flush(settings:sender:completion:)` seam, `maxAttemptsPerChannel = 5`, backoff helper).

**`Engine.swift`** (Stage 3)

1. `start()`: guard → `hasAnyNotifyMethod`; heartbeat Notify text → joined enabled set.
2. `recordNotify` helper; convert `sendNotification`, `notifyNow`, siren-ended block.
3. `sendTestNotification`: guard + `sendDetailed` + partial-aware status + `lastNotifyTestAt` on all-ok + `ok_all` log field.

**`UI.swift`** (Stage 3, parallel with Engine — disjoint files)

1. Replace `notifyPopup` with 3 toggles (slot/labels above; window height bump + screenshot gate).
2. `notifyChanged()`: independent visibility + joined guidance (+ none-enabled hint).
3. `loadValues()`: toggles from `notifyMethods`. `save()`: write `notifyMethodsRaw`; Telegram chatID/token gates → `contains(.telegram)`.
4. Dashboard `refresh()`: `notifyMethods.isEmpty` condition.

**`main.swift`** (Stage 4)

1. `makeEngine`: `s.notifyMethodRaw = .none…` → `s.notifyMethodsRaw = ""`.
2. Test 6: `s6.notifyMethodRaw = .smtp…` → `s6.notifyMethodsRaw = NotifyMethod.smtp.rawValue` (assertions unchanged).
3. `status()` CLI: add one `notify:` line listing enabled methods (cheap owner visibility).
4. New tests 8–10 (§8).

---

## 7. Landing order (each stage builds green on its own)

Prerequisite: Telegram agents' work merged and building (`swift build` + existing selftest green) — this design already assumes their sender/settings/UI fields. Re-grep anchors at implementation time.

| Stage         | Files                                 | Why this order / gate                                                                                                                                                                                                                       |
| ------------- | ------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 1 Storage     | `Settings.swift`                      | Zero behaviour change (shim preserves `notifyMethod`). Gate: build + selftest (existing tests exercise shim).                                                                                                                               |
| 2 Notify core | `Notify.swift`                        | `send` wrapper + `enqueue(_:)` overload keep Engine/UI compiling untouched. Gate: build + selftest; manually verify single-channel summaries byte-identical.                                                                                |
| 3 Callers     | `Engine.swift`, `UI.swift` (parallel) | Adopts `sendDetailed`/`notifyMethods`. Gate: build + selftest + Settings-window screenshot (checkbox row, guidance height, Telegram/SMTP/ntfy field visibility in all 8 combinations spot-checked) + manual Test notify per single channel. |
| 4 Tests       | `main.swift`                          | New tests need Stage 2 seams. Gate: full selftest green.                                                                                                                                                                                    |

Rollback at any stage: revert that stage's files. After Stage 1, an old binary still works via dual-written legacy key; after Stage 2, old binary decodes queue ignoring new optional fields (loses per-channel pending, no crash/corruption — see §3).

---

## 8. Selftest additions (`main.swift`, `runSelftest`, after test 7)

Seam: tests are in-module, so they can call internal `Notifier.fanOut(...)` / `flush(settings:sender:completion:)` with a fake `Sender` — no network/Keychain. Fake (local class, `NSLock`-guarded counters, mirroring `SlowFake` precedent):

```swift
final class FakeSender { var calls: [NotifyMethod:Int] = [:]; var script: [NotifyMethod: Bool]
  func send(_ m: NotifyMethod, _ p: Notifier.Payload, _ done: @escaping (Bool,String)->Void) { /* count; done(script[m]!, "<m> fake") */ } }
```

Use `withCheckedContinuation` around fanOut/flush completions (runSelftest is `@MainActor async`).

- **Test 8 — fan-out partial failure.** Settings: `notifyMethodsRaw = "ntfy web push,Email (Gmail SMTP)"`. Fake: ntfy ok (`"ntfy HTTP 200"`), smtp fail (`"SMTP timeout"`). Assert: outcomes = `[ntfy ok, smtp fail]` in canonical order; `summaryString` contains `"sent via ntfy"` and `"failed: Email (SMTP timeout)"`; `Notifier.send` wrapper reports `ok == true` (ANY) with same summary.
- **Test 9 — queue per-channel pending + dedupe/backoff.** Enqueue payload with `pendingMethods: [.ntfy, .smtp]` (snapshot `queuedCount` first). Flush with fake (ntfy ok, smtp fail): decode stored `pendingNotify` via `SentinelSettings.store` → assert one item, `pendingMethods == ["Email (Gmail SMTP)"]`, `attemptsByMethod[smtp] == 1`, `nextRetryAt != nil`. Flush again immediately: assert fake call counts **unchanged** (backoff dedupe — the "don't spam healthy channel / don't hammer dead SMTP" proof). Clear `nextRetryAt` in stored JSON (test-only mutation), flush with smtp ok: assert queue empty.
- **Test 10 — storage migration/compat.** (Uses real suite like existing tests; save + restore prior values.)
  1. Remove `"notifyMethods"` key, set legacy `notifyMethodRaw = "Telegram bot"` → fresh `SentinelSettings().notifyMethods == [.telegram]`, `notifyMethod == .telegram`.
  2. Set `notifyMethodsRaw = "Telegram bot, ntfy web push"` → `notifyMethods == [.ntfy, .telegram]` (canonical order), legacy mirror `notifyMethodRaw == "ntfy web push"`.
  3. Set `notifyMethodsRaw = "bogus,,None"` → `notifyMethods == []`, `hasAnyNotifyMethod == false`, `notifyMethod == .none`; and `Notifier.send` on empty settings → `(true, "not configured")` (no fake needed; guard fires first).
  4. Assert no `NotifyMethod` rawValue contains `","`.
     Cleanup: reset `notifyMethodsRaw = ""`; leave queue as found (test 9 drains its item; test 6's pre-existing queued item behaviour is unchanged).

All three must clean up after themselves (suite is shared): test 9 ends with empty queue for its item; test 10 restores empty methods.

---

## 9. Risks, rejected alternatives, open questions

- **ANY vs ALL (chosen ANY):** risk is a broken backup channel going unnoticed when the primary works — mitigated by per-channel summary in `notifyStatus`, `notify_result` log, and Test-notify text. If owner later wants strictness, `ok_all` is already logged; flipping `send` wrapper is a one-line change _except_ Engine enqueue would then re-queue whole payloads (needs the `recordNotify` subset logic regardless — which Stage 3 adds anyway).
- **Parallel fan-out** does not worsen the pre-existing "sleep may interrupt an in-flight send" window (`finishToSleep` sends then immediately releases hold/sleeps — unchanged behaviour, bounded by the 15 s SMTP timeout instead of summing channels).
- **RawValue-as-storage** fragility (§1): renaming a display string or adding a comma silently breaks stored sets/queues. Accepted for minimal diff; parser drops unknowns rather than crashing, and test 10 guards the comma invariant. Token-mapping alternative rejected for v1 (more code, today rawValues are comma-free).
- **Whole-payload queue removal (simpler variant) rejected:** with ANY semantics it would drop the failed SMTP leg permanently once Telegram succeeds — defeating per-channel redundancy the owner asked for. Per-channel pending (§3) is the point of the design.
- **Open question for owner:** 5 flush attempts ≈ minutes-to-days depending on wake frequency (flush triggers are start/wake only). If a periodic flush is ever added, the §3 backoff already makes it safe; attempt cap may then deserve revisiting (e.g. 10). Not a v1 blocker.
- **Not in scope:** per-channel "test this one" buttons; failure classification/permanent-error fast-drop; age-based expiry; dashboard per-channel indicators. Each is a small follow-up _after_ this lands, none should block it.

### Invariants checklist for implementers

1. Siren/state transitions never await notification. 2. Secrets/topic/password never enter outcomes, summaries, or logs. 3. Legacy queue JSON decodes; corrupt JSON quarantines exactly as today. 4. Empty method set ⇒ `send` = `(true,"not configured")`, nothing queued. 5. Succeeded channels never re-sent for the same queued item. 6. Legacy key never deleted; empty set stored as `""`, never key-removed.
