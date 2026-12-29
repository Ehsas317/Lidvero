# Lidvero — Menu Bar UI (Figma)

Figma file: **Lidvero — Menu Bar UI**
File key: `REDACTED-FIGMA-FILE-KEY`
URL: https://www.figma.com/design/REDACTED-FIGMA-FILE-KEY

All frames are editable auto-layout nodes (no flattened screenshots). This doc is the
implementation contract: each Figma frame below maps to a literal AppKit element in
`Sources/Sentinel/UI.swift` (read-only reference at design time; line refs are to the
version current when this was designed — a concurrent editor had `UI.swift` open).

## Screen inventory

| #   | Figma frame (node id)            | Size    | Maps to                                                            |
| --- | -------------------------------- | ------- | ------------------------------------------------------------------ |
| 1   | `1 · Dashboard Popover` (`3:43`) | 360×440 | `DashboardViewController` (`NSPopover` content, `UI.swift:42,159`) |
| 2   | `2 · Settings Window` (`3:89`)   | 560×700 | `SettingsWindowController` (`UI.swift:376`)                        |
| 3   | `3 · Log Window` (`3:178`)       | 620×460 | `LogWindowController` (`UI.swift:693`)                             |

Settings is 700 tall, not the ~640 target: at 640 the Telegram fields and footer were
clipped (verified by screenshot). 700 fits with the footer visible; if 640 is a hard
requirement, the AppKit window needs a scroll view (the current code window is a fixed
470×910, `UI.swift:407`).

Local components (main-component row at canvas y≈780, below the screens):
`Button` (`3:29`), `Button/Accent` (`3:31`), `Button/Small` (`4:31`), `Field` (`3:33`),
`PopupField` (`3:35`), `Toggle/On` (`3:39`), `Toggle/Off` (`3:41`).
Variable collection: `Lidvero / macOS` (`VariableCollectionId:3:2`).

## Tokens used

### Colors (collection `Lidvero / macOS`, bound to fills/text/strokes — no raw hex in frames)

| Token                                        | Hex       | Use                                                          |
| -------------------------------------------- | --------- | ------------------------------------------------------------ |
| `color/bg/window`                            | `#ECECEC` | Settings/Log window background (≈ `NSWindow` light material) |
| `color/bg/popover`                           | `#F5F5F5` | Dashboard popover background                                 |
| `color/bg/control`                           | `#FFFFFF` | Buttons, fields, segmented-selected cell, log text area      |
| `color/bg/segmented`                         | `#E3E3E6` | Segmented-control track (unselected cells)                   |
| `color/bg/warning`                           | `#FFF1DE` | Screen-lock warning row tint                                 |
| `color/text/primary`                         | `#1D1D1F` | `labelColor`                                                 |
| `color/text/secondary`                       | `#6E6E73` | `secondaryLabelColor` (row keys, captions)                   |
| `color/text/tertiary`                        | `#86868B` | Tertiary captions (pair-first hint, conditional-fields note) |
| `color/text/onAccent`, `color/text/onStatus` | `#FFFFFF` | Text on accent / status pill                                 |
| `color/accent`                               | `#0071E3` | The one accent (Save button only)                            |
| `color/status/green`                         | `#34C759` | `systemGreen` — ARMED pill, toggles on                       |
| `color/status/orange`                        | `#FF9500` | `systemOrange` — WARNING pill, screen-lock warning text      |
| `color/status/red`                           | `#FF3B30` | `systemRed` — ALARMING pill, error label                     |
| `color/status/gray`                          | `#8E8E93` | `systemGray` — NOT ARMED pill, toggles off                   |
| `color/border`                               | `#C7C7CC` | 1px strokes on windows/controls                              |
| `color/separator`                            | `#DCDCDE` | `NSBox` separators                                           |

Status colors are used only for state (pill, toggles, warning/error text) — never decoration.

### Type

- Family in Figma: **Inter** (Regular / Medium / Semi Bold / Bold). SF Pro is listed in
  Figma but fails to load: _"The font 'SF Pro Regular' could not be loaded because the
  Apple font license agreement has not been accepted"_ (Apple EULA gate — same gate that
  blocks the macOS 26 kit). Inter is a Figma-only stand-in; AppKit implementation uses
  `.systemFont(...)` (SF) at the same sizes/weights. Do not ship Inter metrics to AppKit.
- Ramp: window/app title 15 semibold (dashboard) / 13 semibold (window titles, section
  headings); body rows 12 regular, values 12 medium; captions 11 regular; pill 11 bold;
  log lines 11.5 monospace (Inter in Figma; AppKit: `NSFont.monospacedSystemFont(ofSize: 11.5)`,
  `UI.swift:705`). Line height ≈ 1.35× size.

### Spacing / radii (variables in the same collection)

- `space/4/8/12/16/20` (FLOAT, GAP scope). Screens use 16–20px outer padding,
  6–10px item spacing, 8px between toggle rows' label and control.
- `radius/window` 10, `radius/card` 8, `radius/control` 6, `radius/pill` 10.
- No gradients, no shadows/glow, no emoji anywhere.

## Design decisions

1. **Native-first, literal controls.** Every Figma control is the visual twin of an
   AppKit control (`NSButton` rounded bezel, `NSSwitch`, `NSTextField`, `NSPopUpButton`,
   `NSTextView` in `NSScrollView`) so implementation is transcription, not reinterpretation.
2. **Design-system search done first** (`search_design_system` + `get_libraries`):
   Simple Design System `Button` and macOS 26 `Push Button`/`Switch`/`Pop-Up Button` exist,
   but the Apple kits are EULA-gated in this account and the Simple kit is web-styled.
   Per the task fallback, clean local components + local variables were built instead.
   macOS 26 kit assets must not be used until the Apple EULA is accepted in Figma UI.
3. **One accent (`#0071E3`), status colors only for state.** "Sound alarm" is a neutral
   button on purpose — red is reserved for ALARMING/error state, not for a button label.
4. **Dashboard shows the armed/protected state** (green ARMED pill, "Protected — siren on",
   toggle on) as the single static example; all other states are the existing
   `refresh()` branches (`UI.swift:298–332`), unchanged.
5. **Settings notification section shows the Telegram conditional set** (segmented
   selection = Telegram bot) plus a caption naming the hidden ntfy/Email groups, because
   one static frame cannot show three mutually exclusive field sets.
6. **Example values are illustrative** (82%, 14:02:11, `AA:BB:…`, chat ID `123456789`,
   "Siren after warning") — real values come from `Engine`/`Settings` at runtime.

## Frame → AppKit mapping (literal translation)

### 1 · Dashboard Popover → `DashboardViewController.loadView()` / `refresh()` (`UI.swift:196–333`)

| Figma frame                                        | AppKit element                                                                                                                                                              | Notes / current code ref                                                                                                                                                      |
| -------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Root `1 · Dashboard Popover`                       | Popover content view, 360×440                                                                                                                                               | Current code: 340×440 (`UI.swift:197`). Widen to 360 per design.                                                                                                              |
| `Header/TitleGroup/ShieldStatusIcon`               | `shieldIcon: NSImageView`                                                                                                                                                   | `shield.fill` when armed / `shield` when not (`UI.swift:324–329`), tinted by `statusTintColor(for:)`; Figma shows armed+check variant.                                        |
| `TitleGroup/AppName` "Lidvero"                         | `NSTextField(labelWithString: "Lidvero")` 15 semibold                                                                                                                           | `UI.swift:208–210`                                                                                                                                                            |
| `Header/StatusPill`                                | `pill: NSTextField` (bezeled, centered, 11 bold)                                                                                                                            | Text/background set in `refresh()`: ALARMING/`systemRed`, WARNING/`systemOrange`, ARMED/`systemGreen`, NOT ARMED/`systemGray` (`UI.swift:314–323`). Figma pill = ARMED/green. |
| `StatusLine`                                       | `statusLabel` 12 medium                                                                                                                                                     | Priority string + tint at `UI.swift:299–313`. Figma example: "Protected — siren on" (`secondaryLabelColor`).                                                                  |
| Separator under StatusLine                         | `sep(_:)` `NSBox` separator                                                                                                                                                 | `UI.swift:199–203`                                                                                                                                                            |
| `Row/Phone` (key/value)                            | `labels["phone"]` value field; red when not enrolled                                                                                                                        | `UI.swift:236,287–288`                                                                                                                                                        |
| `Row/Lid`                                          | `labels["lid"]`                                                                                                                                                             | `UI.swift:286` ("closed"/"open")                                                                                                                                              |
| `Row/Battery`                                      | **NEW** `labels["battery"]` — no such label exists yet                                                                                                                      | Source exists (`Engine.batteryPercent()`, floor in `Settings.batteryFloorPercent`); add a row + `setLabel("battery", …)` in `refresh()`. See discrepancies.                   |
| `Row/Last check`                                   | `labels["lastCheck"]`                                                                                                                                                       | `UI.swift:289`                                                                                                                                                                |
| `ResultLabel` "Found — 0.4s · RSSI -58 dBm"        | `resultLabel` 11 secondary                                                                                                                                                  | `UI.swift:248–251,296–297`; also carries the two extra current rows' data (Result, RSSI `UI.swift:290–292`) — see discrepancies.                                              |
| (absent in Figma) setup hint                       | `hintLabel` 11 secondary, hidden when enrolled                                                                                                                              | `UI.swift:243–246,330`. Keep in code under ResultLabel; Figma's armed example correctly omits it.                                                                             |
| `Buttons/Primary` → Test page                      | `testButton` → `#selector(testPage)`                                                                                                                                        | `UI.swift:260,335`                                                                                                                                                            |
| `Buttons/Primary` → Settings…                      | `NSButton` → `#selector(openSettings)`                                                                                                                                      | `UI.swift:261,368` (currently an unnamed `_ = button(...)`)                                                                                                                   |
| `Buttons/Primary` → Log…                           | `NSButton` → `#selector(openLog)`                                                                                                                                           | `UI.swift:262,369`                                                                                                                                                            |
| `Buttons/Primary` → Quit                           | `NSButton` → `#selector(quit)`                                                                                                                                              | `UI.swift:263,370`                                                                                                                                                            |
| `Buttons/Secondary/ArmToggle` (Toggle/On + "Arm")  | **CHANGED CONTROL**: `armButton` is today an `NSButton` whose title flips ("Turn protection on/off", "Snoozed — tap to arm", `UI.swift:331–332`, action `toggleArm` `:349`) | Figma spec is a switch (`NSSwitch`) + static "Arm" label. Implement as `NSSwitch` bound to armed/snoozed state, or keep the button — decide before coding; do not ship both.  |
| `Buttons/Secondary` → Sound alarm (`Button/Small`) | `panicButton` → `#selector(panic)`                                                                                                                                          | `UI.swift:266,353`; 11pt in code (`:269`) matches `Button/Small`.                                                                                                             |
| `Buttons/Secondary` → Snooze                       | `snoozeButton` → `#selector(snooze)`                                                                                                                                        | `UI.swift:267,354` (`engine.snooze(minutes: 60)`)                                                                                                                             |
| `Buttons/Secondary` → Test notify                  | `testNotifyButton` → `#selector(testNotify)`                                                                                                                                | `UI.swift:268,355`                                                                                                                                                            |

### 2 · Settings Window → `SettingsWindowController.buildView()` (`UI.swift:439–516`)

Window `560×700`, title "Lidvero Settings" (`UI.swift:409`; current size 470×910).

| Figma frame                                             | AppKit element                                                                                                                                                        | Notes / current code ref                                                                                                                                                                                                                                                          |
| ------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `TitleBar` (traffic dots + WindowTitle)                 | Native `NSWindow` title bar (`.titled, .closable`)                                                                                                                    | Dots are Figma window chrome only — do not draw in AppKit. `UI.swift:407–409`                                                                                                                                                                                                     |
| `ScreenLockWarningRow`                                  | **RELOCATED**: today this text is `statusLabel` on the dashboard when `!engine.screenLockImmediate` (`UI.swift:305–306`), `systemOrange`                              | Task places it in Settings. Either duplicate as a settings warning row bound to the same condition, or keep dashboard-only and delete the Figma row. Not both silently.                                                                                                           |
| `Protection` heading                                    | `label("Protection", bold: true)` 13 semibold                                                                                                                         | `UI.swift:457`                                                                                                                                                                                                                                                                    |
| `FieldRow/Alarm mode` (PopupField)                      | `modePopup: NSPopUpButton`, items `AlarmMode.allCases.map(\.rawValue)`                                                                                                | `UI.swift:459–460`. Real cases: "Chime only (test week)" / "Siren enabled" (`Settings.swift:6–8`) — Figma text is illustrative.                                                                                                                                                   |
| `ToggleRow/Siren also on UNKNOWN` (off) + caption       | `unknownToggle` checkbox → `settings.unknownSirens`                                                                                                                   | `UI.swift:461,525,621`. Figma switch replaces the checkbox; caption = existing long checkbox title split in two.                                                                                                                                                                  |
| `ToggleRow/Confirm before siren` (on)                   | **NEW control** → `settings.confirmBeforeSiren` (default true, `Settings.swift:65`; consumed `Engine.swift:516`)                                                      | No checkbox exists in `buildView()` yet.                                                                                                                                                                                                                                          |
| `ToggleRow/Check on lid open` (on)                      | `openToggle` → `settings.checkOnLidOpen`                                                                                                                              | `UI.swift:463,526,622`                                                                                                                                                                                                                                                            |
| `ToggleRow/Check on power disconnect` (on)              | **NEW control** → `settings.checkOnPowerDisconnect` (default true, `Settings.swift:66`; consumed `Engine.swift:154`)                                                  | No checkbox exists in `buildView()` yet.                                                                                                                                                                                                                                          |
| `FieldRow/Idle guard` (PopupField "After 5 min idle")   | **NEW control** → `settings.idleGuardMinutes` (Int 0–60, `Settings.swift:64`; consumed `Engine.swift:243–248`)                                                        | Figma popup is illustrative; implement as field/stepper or popup of minute presets.                                                                                                                                                                                               |
| `FieldRow/Snooze duration` (PopupField "60 min")        | **NO BACKING SETTING** — snooze is an action, `engine.snooze(minutes: 60)` hardcoded (`UI.swift:354`), `settings.snoozedUntil` is runtime state (`Settings.swift:62`) | Only build this row if the concurrent editor adds a `snoozeMinutes` setting; otherwise drop the row.                                                                                                                                                                              |
| `Phone` heading                                         | **NEW heading** (current code has "Phone enrollment", `UI.swift:447`)                                                                                                 | Rename or keep "Phone enrollment" — pick one.                                                                                                                                                                                                                                     |
| `FieldRow/Bluetooth address`                            | `addressField: NSTextField`, placeholder "Bluetooth address (aa-bb-cc-dd-ee-ff)"                                                                                      | `UI.swift:448`. Figma shows the enrolled value format `AA:BB:…`.                                                                                                                                                                                                                  |
| (right of address field, in code) Enroll                | `enrollButton` "Enroll phone" + `enrollLabel` status                                                                                                                  | `UI.swift:450–452,581`. **Figma omission**: the task's Phone section lists only address/retries/timeouts, so no Enroll button was drawn. Implementation must keep `enrollButton` beside `addressField` (and enroll applies immediately, other settings on Save — `UI.swift:454`). |
| `pairCaption`                                           | `label("Pair first: Settings → About phone → Status information.", small: true)`                                                                                      | `UI.swift:453`                                                                                                                                                                                                                                                                    |
| `FieldRow/Page retries (1–5)`                           | `retriesField` (int formatter) → `settings.retries` 1–5                                                                                                               | `UI.swift:472,609`                                                                                                                                                                                                                                                                |
| `FieldRow/Page timeout`                                 | `timeoutField` → `settings.pageTimeoutSeconds` 1–10                                                                                                                   | `UI.swift:473,610`                                                                                                                                                                                                                                                                |
| `Notification method` heading + `NotifyMethodSegmented` | `notifyPopup: NSPopUpButton`, items `NotifyMethod.allCases` (None/ntfy/Telegram/Email)                                                                                | `UI.swift:479–483`; handler `notifyChanged()` (`:560`) shows/hides conditional fields. Figma segmented control is clearer than the popup — if implemented as segmented (`NSSegmentedControl`), keep the same items/order/action.                                                  |
| `NotifyGuidance`                                        | `guidanceLabel` (wrapping, 11 secondary)                                                                                                                              | Text set per-method in `notifyChanged()` (`UI.swift:570–578`); Figma shows the Telegram string.                                                                                                                                                                                   |
| `FieldRow/Telegram bot token`                           | `telegramTokenField: NSSecureTextField` + `telegramTokenLabel`                                                                                                        | `UI.swift:498–502,649–656` (Keychain; placeholder swaps to "saved in Keychain" `:546–550`)                                                                                                                                                                                        |
| `FieldRow/Telegram chat ID`                             | `telegramChatIDField` → `settings.telegramChatID`                                                                                                                     | `UI.swift:503–504,627`                                                                                                                                                                                                                                                            |
| `ConditionalNote`                                       | (documentation only)                                                                                                                                                  | Hidden groups in code when unselected: ntfy → `ntfyServerField`, `ntfyTopicField` (`UI.swift:488–489`); Email → `smtpUserField`, `smtpToField`, `smtpHostField`, `smtpPortField` (465), `passwordField` (`:490–497`). All start `isHidden = true` unless selected (`:565–569`).   |
| `Footer/ErrorLabel`                                     | `errorLabel` (wrapping, 11, `systemRed`)                                                                                                                              | `UI.swift:506–508,600,669`                                                                                                                                                                                                                                                        |
| `Footer/FooterButtons` → Cancel                         | `cancel` → `#selector(cancel)` (closes window)                                                                                                                        | `UI.swift:510–511,595`                                                                                                                                                                                                                                                            |
| `Footer/FooterButtons` → Save (`Button/Accent`)         | `save` (keyEquivalent Return) → `#selector(save)`                                                                                                                     | `UI.swift:512–514,606`                                                                                                                                                                                                                                                            |

**Current-code Settings fields absent from the Figma frame** (in `buildView()` today —
dropping the Figma frame in verbatim would delete them; confirm with the concurrent editor):
`warningField` "Warning chime before siren, seconds" (`UI.swift:474`),
`alarmField` "Max siren duration, seconds" (`:475`), `batteryField` "Stop siren below
battery, %" (`:476`), `loginToggle` "Launch at login" (`:465`, `SMAppService` `:631–645`).
Recommendation: add Warning/Max siren/Battery under a "Timing" group and Launch-at-login
as a Protection toggle row, growing the window or adding a scroll view.

### 3 · Log Window → `LogWindowController` (`UI.swift:693–718`)

| Figma frame                   | AppKit element                                                                                                                                       | Notes                                                                                         |
| ----------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------- |
| Root `3 · Log Window` 620×460 | `NSWindow` "Lidvero — Event Log", `.titled/.closable/.resizable`                                                                                         | Current code size 680×440 (`UI.swift:696–698`). Keep 680×440 or adopt 620×460 — same content. |
| `TitleBar` + Refresh button   | Title bar is native (dots = Figma chrome only). **Refresh button is NEW/proposed** — code refreshes only in `showWindow`/`init` (`UI.swift:710,713`) | Add `NSButton` → `refresh()` or drop from Figma.                                              |
| `EventList` (white card)      | `NSScrollView` (both scrollers) hosting non-editable selectable `textView`                                                                           | `UI.swift:701–708`                                                                            |
| `LogLine` ×7                  | `textView.string` = `EventLog.recentLines(limit: 400).reversed()` joined by `\n`; font `monospacedSystemFont(11.5)`                                  | `UI.swift:705,714–716`. Newest first, empty state `"(no events yet)"`.                        |
| `LogFooter`                   | (Figma caption only)                                                                                                                                 | Documents the 400-line/newest-first behavior; not a code element.                             |

## Discrepancies to resolve before implementation (task spec vs current UI.swift)

1. **Dashboard rows**: Figma (per task) = Phone / Lid / **Battery** / Last check.
   Code = State / Lid / Phone, Last check / Result / RSSI, Last alarm / Notification / Mode
   (`UI.swift:236–240`). Battery has a data source but no label. Either add Battery and
   keep the other six rows (+window grows past 440), or adopt Figma's four rows and drop
   State/RSSI/Last alarm/Notification/Mode display. Decide explicitly — this design
   implements the task's four rows.
2. **Arm control**: Figma = `NSSwitch`; code = title-flipping `NSButton`
   (`UI.swift:331`). The switch loses the "Snoozed — tap to arm" affordance; if a switch
   is used, surface snoozed state via the pill/status line instead.
3. **Settings gaps both ways**: Figma adds Confirm-before-siren, Power-disconnect,
   Idle guard (settings exist, controls don't), Snooze duration (no setting exists),
   and the screen-lock warning row (exists only on the dashboard). Code has Warning
   seconds, Max siren, Battery floor, Launch-at-login, and the Enroll button, which
   Figma omits. Resolve with the concurrent `UI.swift` editor before transcribing.
4. **Sizes**: dashboard 340→360 wide; settings 470×910→560×700; log 680×440→620×460.
5. **SF Pro unavailable in Figma** (Apple EULA) — Inter stand-in only; never transcribe
   Inter into AppKit.
6. **macOS 26 / Apple Figma kits EULA-gated** in this account — not used; local
   components above are the reusable set until the EULA is accepted.

## Verification

Built with `use_figma` (135 nodes in the build call, +46 in the fix pass), then
screenshot-checked each screen: dashboard row 2 initially clipped "Test notify"
(fixed with `Button/Small` 11pt, matching the code's 11pt second-row buttons) and
settings initially overflowed 640px (fixed at 700px, spacing 7, toggles 44×26).
Final screenshots show all three screens fully visible, no clipped text.
