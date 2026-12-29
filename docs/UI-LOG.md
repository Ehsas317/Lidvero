# Lidvero — Log Window + State Card (`UILog.swift`)

The readable diagnostic surface for the JSONL event log. Per the redesign
brief (§1, §6 #1), the dashboard popover drops raw RSSI counts, check counts
and last-alarm time — **they live here now**, as a calm newest-first list
instead of the old plain `NSTextView` dump of raw JSON (`LogWindowController`
in `UI.swift`, which also had no accessible name). This file is new and
self-contained; nothing existing was edited. Integration is a 3-line change
listed at the end.

Read-only on the log file: this surface never truncates, rotates or deletes
it (`EventLog` in `Settings.swift` owns writing/rotation). No network, no
third-party deps, pure AppKit, macOS 13.

## Public API

```swift
@MainActor final class LogPanelWindowController: NSWindowController {
    init(engine: Engine, logURL: URL)                       // normally EventLog.fileURL
    static func make(engine: Engine, logURL: URL) -> LogPanelWindowController
    func present()      // refresh + show + minimal Motion fade-in (instant under Reduce Motion)
    func refresh()      // header/cards from Engine now; file re-read on a background queue

    // Introspection (internal getters; used by the harness/tests)
    var rows: [LogEventRow]            // chronological, capped at last 500 valid
    var visibleRows: [LogEventRow]     // filtered, newest first — what the table shows
    var totalValidEvents: Int          // valid events in the loaded chunk, before the cap
    var malformedLineCount: Int
    var fileMissing: Bool
    var selectedCategory: LogEventCategory?
    var isShowingEmptyState: Bool
    let eventsTableView: NSTableView
    let logURL: URL

    static func emptyLogView() -> NSView                                   // "no events yet"
    static func emptyState(title:message:symbolName:) -> NSView            // delegates to Interaction.emptyStateView
}

final class StateCardView: NSView {
    init(title: String, value: String, caption: String? = nil,
         symbolName: String? = nil, tint: NSColor? = nil)   // SF Symbol + tint optional
    func update(title: String, value: String, caption: String? = nil)
    func update(value: String, caption: String? = nil)
}

enum LogEventCategory: CaseIterable { case checks, alerts, siren, recording, system }  // .title each
struct LogEventRow { timeText, accessibilityTime, event, category, plainText, detailText, rawLine }
enum LogEventMapper { static func describe(event:fields:) -> (category, plainText); static func rssiBand(_:) }
enum LogParser { static func readTail(url:) -> Result; static func parse(lines:) -> Result }  // pure, bg-safe
```

Engine surface used (all already public, `Engine.swift:19-33`): `state`,
`armed`, `snoozed`, `lastResult`, `lastRSSI`, `lastCheckAt`, `lastAlarmAt`,
`notifyStatus`, `recentSummary`. No Engine methods were invented or needed.

## Layout

```
+------------------------------------------------------------------+
| [pill] Protection on · Last check … · Last alarm … · Alerts: …   |  header (summary truncates)
| [Last check card][Signal card][Last alarm card][Alerts card]     |  StateCardView ×4, fillEqually
| [All|Checks|Alerts|Siren|Recording|System]                       |  NSSegmentedControl filter
| 09:41:33  Phone found — signal -62 dBm (okay)                    |  NSTableView, newest first
|           check_result · attempts=2, detail=…, result=FOUND …   |  detail = secondary caption line
| ---------------------------------------------------------------- |
| ~/Library/Logs/Lidvero/events.jsonl  19 events    [Refresh][Reveal…][Copy]
+------------------------------------------------------------------+
```

- **Header pill**: `UITheme.statusPill(text:state:)`; text from
  `A11y.statusPillAccessibility(state:armed:)`, overridden to
  `UICopy.Dashboard.pillSnoozed` while snoozed+idle. One-line summary beside
  it (protection, last check+result, last alarm, alert status).
- **Cards** (`StateCardView`, `UITheme.styleGroupedView`): Last check
  (value `lastCheckAt`, caption plain result word), Signal (value
  `UICopy.Dashboard.signalValue`, caption band word), Last alarm, Phone
  alerts (value `notifyStatus`, caption `recentSummary` — the check counts
  the dashboard dropped). Tint colours the symbol only.
- **Rows**: `NSTableView` (Time | Event), view-based cells reused by
  identifier. Time uses `NSFont.monospacedDigitSystemFont`. Plain sentence =
  `UITheme.valueFont`; technical detail (`event · key=value, …`, ts/check/
  episodeID omitted as noise) = caption tertiary, also the cell tooltip.
  Row height is computed from the wrapped plain + detail text; no cache
  (only visible rows are measured). VoiceOver label per row/cell:
  `"<localized date+time>. <plain>. <detail>"`.
- **Footer**: log path (truncating-middle, tooltip = full path),
  counts line, Refresh, **Reveal in Finder**
  (`NSWorkspace.activateFileViewerSelecting`, parent folder if the file is
  missing — read-only), **Copy** (verbatim raw JSONL lines of the rows
  currently shown, chronological, to `NSPasteboard`).
- **Empty states**: no rows → table hidden, centred empty view shown:
  `emptyLogView()` for a missing/empty log, per-category message when a
  filter matches nothing. Delegates to `Interaction.emptyStateView`
  (`UIInteraction.swift` exists; kept behind my own static wrappers so the
  call sites above don't change if it moves).
- **Motion**: `Motion.fadeIn` on the content view in `present()` only;
  a no-op instant swap under Reduce Motion. No pulse, no looping animation.

## Event → plain-language mapping

Source of truth: every `EventLog.log(event:)` call site (`Engine.swift`,
`Notify.swift`, `Alarm.swift`, `AudioRecorder.swift`, `Settings.swift` —
118 distinct names at time of writing). UNKNOWN results are never worded
"not found"/"missing"/"gone" (Lidvero-design §2). Unknown names render as the
raw name in System. RSSI bands (heuristic, no shipped thresholds exist yet —
dashboard must adopt the same numbers, brief §8 Q4): `≥ -55 strong`,
`≥ -70 okay`, else `weak`; raw dBm stays in the detail column.

| Category  | Events (plain sentence in code)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                              |
| --------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Checks    | `check_started` (trigger), `check_result` (FOUND→"Phone found", NOT_FOUND→"Phone didn't answer", UNKNOWN→"Couldn't check", + signal band), `phone_found`, `confirm_found`, `confirm_not_found` (UNKNOWN-aware), `check_watchdog_timeout`, `check_cancelled_lid_opened`, `check_cancelled_unlock`, `check_interrupted_by_wake`, `deadline_recheck`, `skipped_snoozed`, `skipped_docked`, `skipped_docked_recovered`                                                                                                                                                                                                                                                                                                                                                                                                                                                                           |
| Alerts    | `notify_attempt` (kind), `notify_test` (ok/msg), `notify_not_configured`, `notify_dropped`, `notify_dropped_disabled`, `notify_dedupe_merge`, `notify_dedupe_skip`, `notify_enqueue_no_pending`, `notify_queue_trimmed` (dropped/kept), `notify_queue_decode_failed`, `notify_queue_salvaged`, `battery_low_notified` (%), `remote_command` (command + accepted/rejected)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                    |
| Siren     | `warning_started`, `panic_started`, `siren_started` (s), `siren_limit_reached`, `siren_battery_floor` (%), `siren_degraded`, `siren_degraded_layer`, `siren_failed`, `siren_output_verified` (volume), `chime_failed`, `custom_siren_rejected`, `alarm_cancelled_unlock`, `alarm_suppressed_chime_only`, `lock_unconfirmed_at_warning`                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                       |
| Recording | `recording_sent` (= `UICopy.Notifications.recordingSent`), `recording_send_failed`, `recording_failed` (reason), `record_code_minted` (valid s), `record_code_locked` (attempts), `record_code_retained`                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                     |
| System    | `started` (armed), `snoozed` (minutes), `snooze_cleared`, `disarmed_snoozed`, `lid_opened`, `lid_opened_during_episode_ignored`, `lid_close_ignored_latched`, `woke`, `wake`, `idle`, `idle_guard_triggered`, `power`, `battery_floor_sleep`, `recovering_sleep`, `sleep_failed`, `sleep_retry_failed`, `screenlock_not_immediate`, `episode_cancelled_lid_open_lock_unconfirmed`; plus prefix families: `episode_journal_*`, `episode_recovered_*`, `episode_hold*`/`hold_not_released*`, `idle_assertion_*`, `cleanup_*`, `woke_*`, `lock_fallback_disarmed`, `screen_lock_api_available`, `clamshellCausesSleepAtLaunch`, `launch_reconcile`, `pmset_hold_*`, `release_hold_failed`, `audio_*`, `keychain_*`, `ntfy_topic_migration_failed`, `shell_*`, `wall_deadline_clamped`, `sleep_observed_after_release`, `sleep_verify_unavailable`, `lid_notify_failed`, `lid_state_read_failed` |

## Malformed lines + large files

- Parse: `JSONSerialization` per line (same as `EventLog.checkResults`).
  A line that is not JSON, or JSON without a non-empty string `event`, is
  **counted and skipped** — never crashes, never shown as a fake row. A torn
  final line from a crash mid-append costs exactly one skipped line. Footer
  says so: `"<n> events · <m> lines couldn't be read"`.
- Reading: background `DispatchQueue` (utility QoS), tail-read via
  `FileHandle`: seek to `max(0, size − 2 MiB)` then read to end. (Seeking
  must rewind after `seekToEnd` — from EOF `readToEnd` returns nothing; the
  harness caught this.) A generation counter drops stale results if
  `refresh()` is called again mid-read. Result hops to main for rendering.
- Cap: last **500** valid events rendered; footer: `"Showing last 500 of N
events"`. `EventLog` rotates at 5 MB, so the 2 MiB tail normally covers
  the whole current file; if the file was externally grown past that, the
  first (partial) line of the tail is malformed-counted. Missing file →
  empty result + "No log file yet" + empty state.
- Unparseable `ts`: falls back to the `HH:mm:ss` slice of the raw string
  (or the raw string / "—"); never crashes. Displayed times are local.

## Accessibility

- Table gets the accessible name the old window lacked: label **"Event
  log"** + help text (`A11y.label`). Window title is `UICopy.LogWindow.title`.
- Each row's three subviews carry one spoken label:
  `"<date time>. <plain sentence>. <technical detail>"`.
- Filter segmented control labelled "Filter events by type"; path and count
  labels carry full text (path is visually truncated); Copy button help
  explains it copies raw lines; `StateCardView` is a `.staticText` element
  labelled `"Title, value, caption"`.
- Explicit focus order: filter → table → Refresh → Reveal → Copy
  (`nextKeyView` chain; window `initialFirstResponder` = filter).
- Colours are `UITheme` semantic colours only (light/dark/high-contrast
  safe); state is never colour alone (pill words, card values, band words).

## Integration (exact changes for the `UI.swift` owner — not made here)

1. `UI.swift:118`: `private var logWindow: LogWindowController?` →
   `private var logWindow: LogPanelWindowController?`
2. `UI.swift:244-248` `openLog()`:
   `logWindow = LogPanelWindowController.make(engine: engine, logURL: EventLog.fileURL)`
   and `logWindow?.present()` instead of `logWindow?.showWindow(nil)`
   (the existing `NSApp.activate` line can stay or go — `present()` activates).
3. Delete the old `LogWindowController` class at the end of `UI.swift`
   (was lines 1159–1184).
4. Optional: in `engine.onChange` wiring, `logWindow?.refresh()` while the
   window is visible, so the header/cards stay live.

Also flagged (not mine to fix): `EventLog.recentLines` (`Settings.swift:334`)
seeks to EOF and only rewinds when the file exceeds the tail size, so for
smaller files `readToEnd()` starts at EOF and returns no lines. Verify
before fixing — `checkResults`/`recentSummary` depend on it.

## Copy deviations (for the `UICopy` owner)

Used from `UICopy`: `LogWindow.title`, `LogWindow.emptyText`,
`EmptyStates.noEventsYet/lastCheckNotYet`, `Dashboard.row{LastCheck,Signal,
LastAlarm,Notification}`, `Dashboard.signalValue/pillSnoozed/lastAlarmNone`,
`TestResults.*`, `Notifications.recordingSent`. `UICopy` has no per-event or
log-chrome strings, so the following plain literals live in `UILog.swift`
pending catalogue entries: segment titles (All/Checks/Alerts/Siren/
Recording/System), column titles (Time/Event), "Reveal in Finder", "Copy",
"Refresh", "Event log", "Filter events by type", the counts/footer sentences,
"No alarm yet"/"Most recent siren", the one empty-state sentence ("Events
will appear here after the first phone check."), and every mapper sentence.

## Known limits

- Snoozed pill: text is `SNOOZED` but `UITheme.statusPill` tints from
  `EngineState` only (idle = green) — the word carries the meaning; a grey
  snoozed tint needs a `UITheme`/`DisplayState` change by that owner.
- `Interaction.emptyStateView` exposes its title as a static-text label but
  not its message (no accessibility label set) — VoiceOver users may hear
  only the title in empty states. Flagged for the interaction owner.
- RSSI band thresholds are a documented heuristic (see above); revisit with
  real-world `lastRSSI` samples.
- Live-tail: the window reloads on `present()`/Refresh (and `onChange` if
  wired per above); it does not watch the file continuously.

## Verification

- `swift build --scratch-path .build-uilog`: **zero diagnostics from
  `UILog.swift`**. Build overall fails on a parallel agent's in-flight
  `Engine.swift` (`value of type 'Engine' has no member
'uploadIncidentRecording'`, Engine.swift:899) — reported, not fixed here.
- Throwaway harness (`/tmp/uilog-harness/`, not in repo; real
  `UITheme`/`UICopy`/`UIAccessibility`/`UIMotion`/`UIInteraction` +
  `UILog.swift`, stub `Engine` mirroring the verified public surface):
  21-line temp JSONL (19 valid incl. 1 unknown event + 2 malformed) →
  19 rows rendered newest-first, malformed count 2, categories
  Alerts/Checks/Recording/Siren/System all present, segmented filter
  All→Alerts (3 rows, all alerts)→All (19), table a11y label `"Event log"`,
  `present()` shows the window, empty file → empty state shown,
  `StateCardView` labels `"Last check, 09:41:33, Phone found"` →
  `"Last check, —"` after update. (Harness first run caught the EOF-seek
  bug above; fixed and re-verified.)
