# Lidvero UI accessibility audit (WCAG 2.2 / macOS HIG)

Scope: the current AppKit UI in `Sources/Lidvero/UI.swift` (1,184 lines, read in
full), against `EngineState` (`Sources/Lidvero/Engine.swift:6-12`) and the raw
values in `Sources/Lidvero/Settings.swift:6-17`. Every claim below cites a line
in the current file. Where AppKit behaviour is inferred rather than stated
in code, the row says so.

Companion helper layer (new, not yet wired in): `Sources/Lidvero/UIAccessibility.swift`
(`A11y`). The top-10 fixes in §6 are written as exact integrator instructions
using those helpers; nothing in this audit edits existing files.

## 1. How to read the tables

- **Named (effective)** — VoiceOver gets a name, either from an explicit
  `setAccessibilityLabel` in code or from AppKit's default (a titled
  `NSButton`'s title becomes its accessibility label; verified by probe:
  `NSButton(title: "Test page").accessibilityLabel() == "Test page"`).
  The tables mark which of the two applies, because they are not equivalent:
  a placeholder-derived or title-only name carries no help/context.
  Note the opposite default: an `NSTextField`'s `placeholderString` does
  **not** become its label (probe: `accessibilityLabel() == nil`), which is
  why `field()` at `UI.swift:614` sets it explicitly.
- **Keyboard** — reachable in the window's key-view loop / first-responder
  chain from code in this file. macOS caveat, external to the code: Tab
  reaches buttons/checkboxes/popups only when Full Keyboard Access
  ("Use keyboard navigation to move focus between controls") is on in
  System Settings; text fields are always Tab-reachable. No code in
  `UI.swift` sets `nextKeyView` anywhere (grep: zero hits), so loop order
  is AppKit's automatic subview order — usually sensible here (views are
  added top-to-bottom), but guaranteed by nothing.
- **Hit ≥ 28pt** — both frame dimensions ≥ 28pt, the task/HIG bar. For
  orientation only: WCAG 2.2 SC 2.5.8 (AA) requires 24×24 CSS px, so
  24–27pt controls pass WCAG AA but fail the 28pt bar used here; 20pt
  checkboxes fail both.
- **Announced** — a VoiceOver announcement is posted for the resulting
  state change from code in this file (`Direct`), only via the shared
  `UIController.refresh()` edge detector (`Indirect`, `UI.swift:150-176`),
  or not at all (`—`).

## 2. Summary counts (53 interactive controls)

Interactive = status-item button (1) + context-menu items (6 enabled) +
dashboard buttons (8) + settings controls (37) + log text view (1).

| Measure                             | Count                           | Detail                                                                                                                                                                                                                                              |
| ----------------------------------- | ------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Effective accessible name           | **52 / 53**                     | The one exception is the log `NSTextView` (`UI.swift:1170-1172`): no label is ever set; the window title "Lidvero — Event Log" (`UI.swift:1164`) names the window, the text is content, not a name.                                                     |
| Explicit `setAccessibilityLabel`    | **26 / 53**                     | Status item (dynamic, `UI.swift:193`) + 25 of 37 settings controls (counted row by row in §3c). All 8 dashboard buttons and all 6 menu items rely on title-only defaults.                                                                           |
| Keyboard-reachable from code        | **46 / 53**                     | Unreachable by keyboard from this code: the status-item button and all 6 context-menu items (§5). Subject to the Full Keyboard Access caveat above.                                                                                                 |
| Hit target ≥ 28pt (code-verifiable) | **3 / 53**                      | Settings Cancel (`UI.swift:757`, h28), Save (`UI.swift:760`, h28), log text area (window-sized, `UI.swift:1167-1174`). 43 fail on height in code; 7 are system-sized and unset in code (status item `UI.swift:128`, menu items `UI.swift:208-224`). |
| Announcement call sites             | **16** `postAnnouncement` sites | `UI.swift:153, 154, 166, 168, 170, 172, 235, 508, 526, 961, 990, 1000, 1006, 1027, 1043, 1137` (definition `UI.swift:44-47`). Coverage is uneven: see "Announced" columns and §7.                                                                   |

What already works and must not be broken by the fixes:

- Status-item button has a dynamic spoken state, never colour alone:
  tint `UI.swift:182` plus label from `UI.swift:183-193`
  ("Lidvero, alarming" … "Lidvero, armed and watching").
- Dashboard value labels get composed labels "Key: value"
  (`UI.swift:279`, initial `UI.swift:334`).
- Arm/disarm/snooze/warning/alarming transitions are announced,
  edge-triggered (`UI.swift:150-176`).
- Reduce Motion is honoured (`UI.swift:80`, used `82-90, 383, 470, 483-489`).
- Words carry state in the dashboard: status text is `.labelColor` in
  every state (`UI.swift:423-425, 478`), pill text accompanies pill fill
  (`UI.swift:453-466`).

## 3. Control-by-control table

### 3a. Menu-bar status item and context menu (`UIController`, `UI.swift:111-250`)

| Control (line)                                                                  | Name                                                                                | Keyboard                                                                                                                                                                                                                      | Hit ≥28                                                                                  | Announced                                                                                     |
| ------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------- |
| Status-item button (`UI.swift:128-137`), title "Lidvero" (`:132`), tooltip (`:133`) | Explicit, dynamic: `setAccessibilityLabel(a11y)` `UI.swift:193`, strings `:183-192` | **No** — not in any key loop; opened by mouse (`sendAction(on: [.leftMouseDown, .rightMouseDown])` `:136`, branch `:200`). Keyboard access needs macOS Full Keyboard Access (Ctrl-F8 to the menu bar), nothing in code helps. | System height, unset in code (`UI.swift:128`); menu-bar height is <28pt by system design | Indirect: label changes are announced only when they coincide with the `:153-172` transitions |
| Menu: status line, disabled (`UI.swift:212`)                                    | Title is the name (AppKit menu default)                                             | n/a (disabled)                                                                                                                                                                                                                | System, unset                                                                            | — (informational text "Armed — watching" / "Not armed" `:211`)                                |
| Menu: "Enroll phone…" (`UI.swift:214`, only when not enrolled `:213`)           | Title only                                                                          | **No path**: menu itself is right-click-only (`UI.swift:200-203`), all items have `keyEquivalent: ""` (`:214-222`)                                                                                                            | System, unset                                                                            | — (opens Settings `UI.swift:239-243`)                                                         |
| Menu: "Turn protection on/off" (`UI.swift:216`)                                 | Title only                                                                          | No (above)                                                                                                                                                                                                                    | System, unset                                                                            | Indirect: `toggleArm` (`UI.swift:226`) → engine change → `:163-173`                           |
| Menu: "Test page" (`UI.swift:217`)                                              | Title only                                                                          | No (above)                                                                                                                                                                                                                    | System, unset                                                                            | Direct: result announced `UI.swift:235`                                                       |
| Menu: "Settings…" (`UI.swift:219`)                                              | Title only                                                                          | No (above)                                                                                                                                                                                                                    | System, unset                                                                            | —                                                                                             |
| Menu: "Log…" (`UI.swift:220`)                                                   | Title only                                                                          | No (above)                                                                                                                                                                                                                    | System, unset                                                                            | —                                                                                             |
| Menu: "Quit Lidvero" (`UI.swift:222`)                                               | Title only                                                                          | No (above)                                                                                                                                                                                                                    | System, unset                                                                            | —                                                                                             |

### 3b. Dashboard popover (`DashboardViewController`, `UI.swift:254-533`)

All eight buttons come from the local helper at `UI.swift:357-363`:
`bezelStyle = .rounded`, **height 26** (`:360`), no explicit accessibility
label/help, no `keyEquivalent`, no `focusRingType`. Effective name = title
(AppKit default). Widths are 54–116pt (pass), heights all fail 28pt.
Second-row buttons get an 11pt font (`UI.swift:373`).

| Control (creation line)                                                         | Name                                                                                        | Keyboard                                                         | Hit ≥28              | Announced                                                                                                                                                                          |
| ------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------- | ---------------------------------------------------------------- | -------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| "Test page" (`UI.swift:364`, stored `:266`)                                     | Title only                                                                                  | In popover key loop; **not** initial focus (see §5)              | 92×26 — height fails | Direct on completion (`UI.swift:508`); "paging…" start is visual only (`:499-501`)                                                                                                 |
| "Settings…" (`UI.swift:365`, discarded `_ =`)                                   | Title only                                                                                  | In key loop; no stored reference, so nothing can target it later | 84×26 — fails        | —                                                                                                                                                                                  |
| "Log…" (`UI.swift:366`, discarded)                                              | Title only                                                                                  | In key loop, unstored                                            | 64×26 — fails        | —                                                                                                                                                                                  |
| "Quit" (`UI.swift:367`, discarded)                                              | Title only                                                                                  | In key loop, unstored                                            | 54×26 — fails        | —                                                                                                                                                                                  |
| "Turn protection on/off" → armButton (`UI.swift:369`, title updated `:493-494`) | Title only, but title is rewritten on state change (`:494`) so the spoken name tracks state | **Initial first responder** on appear (`UI.swift:380`)           | 116×26 — fails       | Indirect (`:163-173` via `toggleArm` `:511-514` + engine `onChange` `:146`)                                                                                                        |
| "Sound alarm" → panicButton (`UI.swift:370`)                                    | Title only                                                                                  | In key loop                                                      | 66×26 — fails        | Indirect only: state → `.alarming` announced at `UI.swift:154`; there is **no siren-specific announcement** (siren starts at `Engine.swift:1519`, UI never hears that distinction) |
| "Snooze" (`UI.swift:371`)                                                       | Title only                                                                                  | In key loop                                                      | 54×26 — fails        | Indirect: snooze edge `UI.swift:166`                                                                                                                                               |
| "Test notify" (`UI.swift:372`)                                                  | Title only                                                                                  | In key loop                                                      | 64×26 — fails        | Direct on completion (`UI.swift:526`); start visual only (`:519`)                                                                                                                  |

Non-interactive dashboard elements (spoken content matters as much as
controls here):

| Element (line)                                                               | Accessibility state in current code                                                                                                                                                                    |
| ---------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Shield icon `NSImageView` (`UI.swift:304-308`)                               | Image description is the constant "Lidvero" for both symbols (`UI.swift:41-42`); fill/tint change (`:479-491`) never reaches VoiceOver. No label/role set on the view.                                     |
| Title "Lidvero" label (`UI.swift:309-312`)                                       | Static text only; duplicates the shield image's "Lidvero" in traversal.                                                                                                                                    |
| Status pill `NSTextField` (`UI.swift:313-321`, text `:466`, fill `:456-464`) | **No explicit label or role anywhere** (grep: no `setAccessibilityLabel` on `pill`). Text is present (good), fill colour also encodes state (secondary, acceptable). Height 20, font 11 bold (`:316`). |
| Status line (`UI.swift:322-325`, text `:452`)                                | No explicit label; `setText` (`:281-285`) only sets `stringValue`. Longest state strings are 34pt-high wrapping frames (`:324`) — VoiceOver reads the full string, sighted users may see truncation.   |
| Row key labels (`UI.swift:329-331`, secondary colour)                        | Separate static-text elements from their values; VoiceOver walks key then value as two stops. Values themselves are composed ("State: Watching", `:279`).                                              |
| Hint label (`UI.swift:347-350`)                                              | Plain wrapping text; hidden/shown at `:492`. No label.                                                                                                                                                 |
| Result label (`UI.swift:352-355`)                                            | `setText` only (`:420-421`); changes announced only for test-page/test-notify completions (`:508/:526`), not for `recentSummary` refreshes (`:421`).                                                   |
| Separators `NSBox` (`UI.swift:299-303`)                                      | Decorative; nothing hides them from accessibility traversal.                                                                                                                                           |

### 3c. Settings window (`SettingsWindowController`, `UI.swift:538-1154`)

Fields from `field()` (`UI.swift:611-617`) are height **24** (`:615`) and
get `setAccessibilityLabel(placeholder)` when the placeholder is non-empty
(`:614`). Checkboxes are height **20** (`:664-672, 685, 702-706, 743, 750`).
Popups are height **26** (`:652, 687`). Only Cancel/Save are 28
(`:757, 760`). Row order below is build/visual order; there is no explicit
key-view chain or accessibility order anywhere in the file.

| Control (line)                                                      | Name                                                                                                                                                               | Keyboard                                                                                                     | Hit ≥28        | Announced                                                                                                                                                                                                           |
| ------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------ | -------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Bluetooth address field (`UI.swift:641`, w290 h24)                  | Explicit via `field()` placeholder-as-label (`:614`)                                                                                                               | **Initial first responder** (`:606`, re-set `:865`). Return triggers Enroll, not Save (`target/action :642`) | 290×24 — fails | Enroll completion `Direct :961`; "paging 5×…" start visual only (`:956`)                                                                                                                                            |
| "Enroll phone" button (`:643-644`, 123×24)                          | Title only                                                                                                                                                         | In loop                                                                                                      | fails          | Direct `:961` (shared with field)                                                                                                                                                                                   |
| Alarm-mode popup (`:652-653`, 280×26)                               | Explicit "Alarm mode" (`:653`)                                                                                                                                     | In loop                                                                                                      | fails (h26)    | — (selection read at Save `:1052`)                                                                                                                                                                                  |
| "Choose…" siren button (`:659-660`, 84×24)                          | Title only                                                                                                                                                         | In loop                                                                                                      | fails          | —; choice shown only as `sirenValueLabel` text (`:850`)                                                                                                                                                             |
| "Use built-in" button (`:661-662`, 100×24)                          | Title only                                                                                                                                                         | In loop                                                                                                      | fails          | — (`:857` visual only)                                                                                                                                                                                              |
| "Siren also on UNKNOWN…" checkbox (`:663-664`, h20)                 | Title (long) = effective name                                                                                                                                      | In loop                                                                                                      | fails (h20)    | —                                                                                                                                                                                                                   |
| "Also check on lid open" (`:665-666`, h20)                          | Title                                                                                                                                                              | In loop                                                                                                      | fails          | —                                                                                                                                                                                                                   |
| "Launch at login" (`:667-668`, h20)                                 | Title                                                                                                                                                              | In loop                                                                                                      | fails          | Indirect-at-save only: approval/register problems join the `messages` bundle announced at `:1137` (`:1083, 1091`)                                                                                                   |
| "Confirm phone again before siren" (`:669-670`, h20)                | Title                                                                                                                                                              | In loop                                                                                                      | fails          | —                                                                                                                                                                                                                   |
| "Check when power is unplugged" (`:671-672`, h20)                   | Title                                                                                                                                                              | In loop                                                                                                      | fails          | —                                                                                                                                                                                                                   |
| Page retries field (`:678` via `numRow :673-677`, 70×24)            | Explicit title (`:675`)                                                                                                                                            | In loop                                                                                                      | fails          | **Silent failure**: `parseInt` (`:968-975`) sets `errorLabel` (`:971`) with no announcement and no focus move, unlike `:990-991`                                                                                    |
| Page timeout field (`:679`)                                         | Explicit (`:675`)                                                                                                                                                  | In loop                                                                                                      | fails          | Silent (same `parseInt` path)                                                                                                                                                                                       |
| Warning-chime field (`:680`)                                        | Explicit                                                                                                                                                           | In loop                                                                                                      | fails          | Silent                                                                                                                                                                                                              |
| Max-siren-duration field (`:681`)                                   | Explicit                                                                                                                                                           | In loop                                                                                                      | fails          | Silent                                                                                                                                                                                                              |
| Battery-floor field (`:682`)                                        | Explicit                                                                                                                                                           | In loop                                                                                                      | fails          | Silent                                                                                                                                                                                                              |
| Idle-guard field (`:683`)                                           | Explicit                                                                                                                                                           | In loop                                                                                                      | fails          | Silent                                                                                                                                                                                                              |
| Recording checkbox (`:684-685`, h20, long title)                    | Title                                                                                                                                                              | In loop                                                                                                      | fails          | — (recording start/stop itself is never announced anywhere in UI)                                                                                                                                                   |
| "Keep last" recording popup (`:687-689`, 160×26)                    | Explicit "Keep last" (`:689`)                                                                                                                                      | In loop                                                                                                      | fails (h26)    | —                                                                                                                                                                                                                   |
| Mic status label + "Request microphone access" (`:690-692`, 190×24) | Button: title only. Status label: plain text (`:829`)                                                                                                              | Button in loop; hidden+disabled when granted (`:830-831`)                                                    | fails          | —; permission outcome only rewrites the label (`:836-838`)                                                                                                                                                          |
| ntfy checkbox (`:701-702`, 110×20)                                  | Explicit `NotifyMethod.ntfy.rawValue` = "ntfy web push" (`Settings.swift:14`) — visible title "ntfy" is a prefix of the spoken name (label-in-name OK, WCAG 2.5.3) | In loop                                                                                                      | fails          | —; flipping it rewrites guidance text visually (`:877-896`) with no label update                                                                                                                                    |
| Email checkbox (`:703-704`)                                         | Explicit "Email (Gmail SMTP)" (`Settings.swift:15`)                                                                                                                | In loop                                                                                                      | fails          | — (same guidance issue)                                                                                                                                                                                             |
| Telegram checkbox (`:705-706`)                                      | Explicit "Telegram bot" (`Settings.swift:16`)                                                                                                                      | In loop                                                                                                      | fails          | — (same)                                                                                                                                                                                                            |
| ntfy server field (`:711`, h24)                                     | Explicit via placeholder (`:614`)                                                                                                                                  | In loop when ntfy on; hidden otherwise (`:872`)                                                              | fails          | —                                                                                                                                                                                                                   |
| ntfy topic secure field (`:712-715`, 332×24)                        | Explicit "ntfy topic" (`:714`)                                                                                                                                     | In loop when visible                                                                                         | fails          | Validation failures announced (`:1000, :1006`)                                                                                                                                                                      |
| "Generate" button (`:716-719`, 80×24)                               | Explicit "Generate random ntfy topic" (`:718`) — best-labelled button in the file                                                                                  | In loop when visible                                                                                         | fails          | Success: focus moves to topic field (`:949`), no announcement. `SecRandomCopyBytes` failure (`:941-944`): visual only, **silent**                                                                                   |
| Gmail sender field (`:720`)                                         | Explicit via placeholder                                                                                                                                           | In loop when SMTP on (`:873`)                                                                                | fails          | —                                                                                                                                                                                                                   |
| Notify recipient field (`:721`)                                     | Explicit via placeholder                                                                                                                                           | In loop when visible                                                                                         | fails          | —                                                                                                                                                                                                                   |
| SMTP host field (`:722`, w290)                                      | Explicit via placeholder                                                                                                                                           | In loop when visible                                                                                         | fails          | —                                                                                                                                                                                                                   |
| SMTP port field (`:723`, 70×24)                                     | Explicit "SMTP port" (`:723`), correctly overriding the placeholder-derived "465" from `field()` (`:614`)                                                          | In loop when visible                                                                                         | fails          | Silent via `parseInt` `:971` (range 1–65535 at `:986`)                                                                                                                                                              |
| App-password secure field (`:724-727`, h24)                         | Explicit "App password" (`:726`) — but **static**: placeholder changes to "saved — leave blank to keep" (`:807-811`) without the label changing                    | In loop when visible                                                                                         | fails          | Keychain failure announced in save bundle (`:1115-1117` → `:1137`)                                                                                                                                                  |
| Telegram bot-token secure field (`:729-732`)                        | Explicit "Telegram bot token" (`:731`), static vs placeholder saved-state text (`:813-817`)                                                                        | In loop when visible                                                                                         | fails          | Keychain failure announced (`:1118-1120` → `:1137`)                                                                                                                                                                 |
| Telegram chat-ID field (`:734`)                                     | Explicit via placeholder                                                                                                                                           | In loop when visible                                                                                         | fails          | —                                                                                                                                                                                                                   |
| "Check phone over Wi-Fi (ICMP)" (`:742-743`, h20)                   | Explicit, same as title (`:743`)                                                                                                                                   | In loop                                                                                                      | fails          | —                                                                                                                                                                                                                   |
| Phone-IPs field (`:745-747`)                                        | Explicit "Phone IP address(es)" (`:746`), overriding placeholder IP (`:614`). Controls enable/disable (`:900-904`)                                                 | In loop; disabled (skipped) when LAN probe off. Return only updates the hint (`:747 → :907`)                 | fails          | Hint text visual only (`:910-915`); saved-as-typed warning joins announced bundle at save (`:1017-1019, :1127-1137`)                                                                                                |
| "Check phone over USB (plugged in)" (`:749-750`, h20)               | Explicit (`:750`)                                                                                                                                                  | In loop                                                                                                      | fails          | —                                                                                                                                                                                                                   |
| "Cancel" button (`:756-757`, 80×28)                                 | Title only                                                                                                                                                         | In loop (last-ish in build order)                                                                            | **Passes**     | — (closes window `:966`)                                                                                                                                                                                            |
| "Save" button (`:758-760`, 80×28)                                   | Title only                                                                                                                                                         | Default button: `keyEquivalent = "\r"` (`:759`)                                                              | **Passes**     | **Partial**: clean success closes silently (`:1131-1132`, no announcement); partial failures announce (`:1135-1137`); most validation failures announce (`:990, 1000, 1006, 1027, 1043`) except `parseInt` (`:971`) |

Non-interactive settings text that VoiceOver users need but code leaves as
plain labels with no live labelling: `enrollLabel` (`UI.swift:645`, updates
`:956, :958`), `sirenValueLabel` (`:655-658`, updates `:850, :857`),
`micStatusLabel` (`:690, :829`), `guidanceLabel` (`:707-710`, updates
`:888, :895`), `lanIPHintLabel` (`:748, :912-914`), `errorLabel`
(`:752-754`), privacy text (`:694-696`), presence-checks text
(`:739-741`). All are readable as static text when navigated to; none
announce their changes (except enroll completion and the save-error paths
noted above).

### 3d. Log window (`LogWindowController`, `UI.swift:1159-1184`)

| Control (line)                                                               | Name                                                                      | Keyboard                                                                     | Hit ≥28                         | Announced                                                                                    |
| ---------------------------------------------------------------------------- | ------------------------------------------------------------------------- | ---------------------------------------------------------------------------- | ------------------------------- | -------------------------------------------------------------------------------------------- |
| Log `NSTextView` (`UI.swift:1170-1172`, mono 11.5, selectable, not editable) | **None** — no label set anywhere; window title (`:1164`) is the only name | Initial first responder (`:1175`); arrows/VO reading work on selectable text | Window-sized (`:1162`) — passes | —; content refresh on open (`:1179-1183`) is silent (acceptable: user navigates it manually) |

## 4. Colour and contrast notes

- **No custom text colours.** Every text colour in `UI.swift` is a macOS
  semantic colour: `.labelColor` (`:307, 412, 425, 478, 753`),
  `.secondaryLabelColor` (`:330, 348, 353, 627, 695, 708, 740`). Semantic
  colours track light/dark/high-contrast appearances, so text-on-window
  contrast is Apple's problem, already solved. (Grep for `NSColor(`:
  zero custom colours in the file.)
- **The one real risk is the pill.** Pill text is `.labelColor`
  (`UI.swift:478`) at 11pt bold (`:316`) on fills `.systemRed /
.systemOrange / .systemGray / .systemGreen` (`:456-464`). `.labelColor`
  flips black↔white with appearance while the system fills stay vivid in
  both, so black-on-orange/green (light) and white-on-red/orange (dark)
  are the pairs to measure on a real display — code alone cannot prove
  4.5:1 for 11pt text. Fix 10 (§6) gives the high-contrast escape hatch.
- **State is never colour-alone** (WCAG 1.4.1): status item `:182-193`,
  status line `:427-451`, pill text `:453-466`, shield shape
  filled-vs-outline (`:102-105, 479-482`) all pair words/shapes with tint.
  The shield icon's _spoken_ label is the exception (§3b).
- **Small secondary text** at 11pt (`:348, 353, 695, 708, 740`) is
  `.secondaryLabelColor` on the popover/window material — designed by
  Apple to pass on standard backgrounds, but the popover is translucent
  by default and nothing in code reads Reduce Transparency (grep: the
  only accessibility-display read in the file is Reduce Motion,
  `UI.swift:80`). With Reduce Transparency on, system popover materials
  go opaque automatically; the custom pill layer (`:318-320`) is already
  opaque. `A11y.isReducedTransparencyEnabled` / `isHighContrastEnabled`
  now exist for the theme owner to use (Fix 10).
- Focus-ring visibility interacts with contrast too: `.exterior` rings
  (Fix 2/3 via `A11y.focusRingFix`) draw outside the bezel against the
  window background, which is the visible case in every appearance.

## 5. Keyboard-only walkthroughs

### 5a. Dashboard popover — current vs should

Current (from code):

1. Mouse-click the status item → `popover.show(...)` (`UI.swift:205`),
   transient popover (`:145`).
2. First responder is **armButton** (`UI.swift:380`) — the first button
   of the _second_ visual row. A keyboard/VoiceOver user lands mid-panel;
   reaching "Test page" (needed to verify enrollment, cf. status text
   `UI.swift:440`) requires Shift-Tab backwards through Quit/Log/Settings.
3. Tab follows AppKit's automatic loop = subview addition order
   (`UI.swift:364-372`: Test, Settings, Log, Quit, arm, panic, snooze,
   test-notify) — the initial focus is the 5th stop in that order.
   Nothing sets `nextKeyView` (grep: zero), nothing sets VoiceOver order.
4. Return/Space on the focused button activates it (AppKit default for a
   focused `NSButton`); no button has a `keyEquivalent` (grep:
   `keyEquivalent` appears only as `""` in the menu `:214-222` and
   Save's `"\r"` `:759`), so there are no accelerators.
5. Escape / outside click closes the transient popover (system behaviour
   of `.transient`, `UI.swift:145`); no code handles Escape.
6. The status item and its context menu are unreachable without a mouse
   (§3a): right-click branch `UI.swift:200-203` is the only menu path.

Should: VoiceOver order top-to-bottom (pill → status → the nine
key/value rows → hint → result → the two button rows) via Fix 2;
Tab chain starting at the primary action (arm) as Fix 8 specifies, with
Test-page reachable in at most a few Tabs; focus ring visible at every
stop (Fix 2); status-item menu openable by keyboard (Fix 9).

### 5b. Settings window — current vs should

Current (from code):

1. Open → `window.initialFirstResponder = addressField`
   (`UI.swift:606`, again `:865`). Good: first field, top of form.
2. Tab: automatic loop in build order (`UI.swift:640-760`) which happens
   to be visual top-to-bottom (enroll → protection → numeric rows →
   recording → notify → presence → Cancel/Save), because the builder
   walks `y` downwards. Hidden notify fields are skipped while hidden
   (`isHidden` toggles `:872-876`); the disabled LAN-IP field is skipped
   while `lanProbeChanged` disables it (`:902`). The document is 1,378pt
   tall in a window with min height 520 (`:593-596`), so reaching lower
   sections needs scrolling — AppKit scrolls to the first responder on
   Tab (system behaviour, no code), but a VoiceOver user gets no
   announcement of section changes.
3. Return: in the address field it **Enrolls** (`:642`), in the LAN-IP
   field it only refreshes a hint (`:747`), in any other text field it
   reaches Save via the window key equivalent (`:759`, AppKit default —
   the field editor consumes Return only when the field has an action).
   On a focused button/checkbox, Return/Space activates/toggles.
4. Escape: **does nothing to close the window** — there is no Escape key
   equivalent anywhere (only Save's `"\r"`, `:759`). Escape in a text
   field cancels that edit (system). Closing without saving means
   Tabbing to Cancel (`:756`) or Cmd-W (system, closable window `:594`);
   Cmd-W discards edits with no confirmation anywhere in code.
5. Save failure focus: address/ntfy errors move focus to the offending
   field (`:991, :1001, :1007`); `parseInt` failures (`:971`) move
   nothing and announce nothing — the keyboard user presses Return on
   Save, hears nothing, and has no idea which of six numeric fields or
   the SMTP port is wrong.

Should: explicit Tab chain in visual order (Fix 8); Escape = Cancel
(Fix 9); signed failure path announces + focuses the field (Fix 1);
guidance text readable/announced on toggle (Fix 7); Return behaviour in
the address field (Enroll) is correct and should stay — it is the
field's documented action (`:642`), just keep Save reachable by Tab.

## 6. Top-10 fixes (exact integrator instructions)

All snippets use the new `A11y` helpers in
`Sources/Lidvero/UIAccessibility.swift`. Apply in `UI.swift` unless a file is
named. None of these change behaviour beyond accessibility.

**Fix 1 — Settings save must always speak (file `UI.swift`,
`SettingsWindowController`).**
In `save()`, before `window?.close()` (`UI.swift:1131-1132`):

```swift
A11y.announce("Settings saved.")
window?.close()
```

In `parseInt` (`UI.swift:968-975`), after line 971:

```swift
A11y.announce(errorLabel.stringValue)
window?.makeFirstResponder(f)
```

In `generateNtfyTopic()` (`UI.swift:941-944`), after line 942:

```swift
A11y.announce(errorLabel.stringValue)
```

**Fix 2 — Dashboard: stored buttons, hit targets, focus rings, VoiceOver
order (file `UI.swift`, `DashboardViewController.loadView`).**
Add stored properties next to `testButton` (`UI.swift:266-270`):
`settingsButton`, `logButton`, `quitButton`. In the `button()` helper
(`UI.swift:357-363`) add `A11y.hitTarget(b)` and `A11y.focusRingFix(b)`
before `return b`; store the three discarded buttons
(`UI.swift:365-367`: `_ = button(...)` → `settingsButton = button(...)`,
etc.). Before `refresh()` at `UI.swift:375`:

```swift
A11y.order([pill!, statusLabel!, labels["state"]!, labels["lid"]!,
            labels["phone"]!, labels["lastCheck"]!, labels["result"]!,
            labels["rssi"]!, labels["lastAlarm"]!, labels["notify"]!,
            labels["mode"]!, hintLabel!, resultLabel!, testButton!,
            settingsButton!, logButton!, quitButton!, armButton!,
            panicButton!, snoozeButton!, testNotifyButton!], in: view)
```

Warning: `A11y.order` _replaces_ the container's accessibility children,
so anything omitted drops out of VoiceOver traversal. The list above
deliberately omits the row key labels (`UI.swift:329-331`, already spoken
inside the composed value labels), the "Lidvero" title (`:309-312`, duplicates
the shield) and the separator boxes (`:299-303`) — all intentional
removals, nothing else may be dropped.

**Fix 3 — Settings: hit targets in the helpers + VoiceOver order (file
`UI.swift`, `SettingsWindowController`).**
In `field()` after `f.frame = ...` (`UI.swift:615`): `A11y.hitTarget(f)`
— one line covers all 22 height-24 fields (incl. the six numeric rows via
`numRow`, `UI.swift:675`). Add `A11y.hitTarget(<toggle>)` at creation for
the eleven height-20 checkboxes (`UI.swift:663-672, 684, 701-706, 742,
749`) and both height-26 popups (`UI.swift:652, 687`), plus
`A11y.hitTarget` on the height-24 plain buttons (`UI.swift:643-644,
659-662, 691-692, 716-719`). Before `return v` (`UI.swift:765`):

```swift
A11y.order([addressField!, enrollButton!, enrollLabel!, modePopup!,
  sirenValueLabel!, chooseSirenButton!, builtInSirenButton!, unknownToggle!,
  openToggle!, loginToggle!, confirmToggle!, powerToggle!, retriesField!,
  timeoutField!, warningField!, alarmField!, batteryField!,
  idleGuardField!, recordingToggle!, recordingPopup!, micStatusLabel!,
  requestMicButton!, privacyLabel!, ntfyToggle!, smtpToggle!,
  telegramToggle!, guidanceLabel!, ntfyServerField!, ntfyTopicField!,
  ntfyGenerateButton!, smtpUserField!, smtpToField!, smtpHostField!,
  smtpPortField!, passwordField!, telegramTokenField!,
  telegramChatIDField!, presenceChecksLabel!, lanProbeToggle!,
  lanKnownIPsField!, lanIPHintLabel!, usbProbeToggle!, errorLabel!,
  cancelButton!, saveButton!], in: v)
```

Warning: `A11y.order` _replaces_ the container's accessibility children,
so anything omitted drops out of VoiceOver traversal. Before applying:
store references to the currently-anonymous views — Choose…/Use-built-in
(`UI.swift:659-662`), Cancel/Save (`:756-760`, name them `cancelButton` /
`saveButton`), `privacyLabel` (`:694`) and `presenceChecksLabel` (`:739`)
as properties. The list deliberately omits only purely decorative field
captions whose text is already the field's accessibility label
(e.g. "Telegram bot token" caption `:728` vs field label `:731`); every
live/informational label (enroll, siren value, mic, guidance, hints,
error) is included above. Cancel/Save already pass 28pt, so they need
no `hitTarget` call.

**Fix 4 — Pill and shield get spoken state (file `UI.swift`,
`DashboardViewController`).**
After `view.addSubview(pill)` (`UI.swift:321`):
`A11y.role(pill, .staticText)`. After `view.addSubview(shieldIcon)`
(`UI.swift:308`): `A11y.role(shieldIcon, .image)`. In `refresh()`,
after `setText(pill, pillText)` (`UI.swift:466`):

```swift
A11y.label(pill, "Lidvero status: \(pillText). \(statusText)")
```

and inside the shield-change branch (`UI.swift:480-482`) add the same
`A11y.label(shieldIcon, ...)` call. Note: `A11y.statusPillAccessibility`
covers the `EngineState` axis only; the pill's snoozed/setup/unverified/
unknown texts (`UI.swift:455-464`) still come from `DisplayState`
(`UI.swift:52-67`), hence composing from `pillText`/`statusText` here.

**Fix 5 — Siren start/stop announcements (file `UI.swift`,
`UIController.refresh`, `UI.swift:150-158`).**
Add a previous-state branch before `lastAnnouncedState = engine.state`
(`UI.swift:157`):

```swift
if lastAnnouncedState == .alarming, engine.state == .recovering || engine.state == .idle {
    A11y.announce("Lidvero siren stopped — alarm cancelled.")
}
```

And split the `.alarming` case (`UI.swift:154`): if
`engine.settings.alarmMode == .siren` announce
`"Lidvero siren started — unlock the Mac to stop."`, else keep the existing
`"Lidvero alarming — unlock the Mac to stop."` (siren starts at
`Engine.swift:1519` inside `panicNow`; the stop surfaces in UI as the
`.alarming → .recovering/.idle` transition from `Engine.swift:1237/1245`,
after `alarm.stopSiren()` in `cleanup` `Engine.swift:1175`).

**Fix 6 — Recording started/stopped announcements (files
`Engine.swift`, then `UI.swift`).**
In `Engine.swift` next to `onChange` (`Engine.swift:31`) add
`var onRecordingChange: ((Bool) -> Void)?`. After `recorder.start(...)`
(`Engine.swift:773`) add `onRecordingChange?(true)`. At the
`recorder.stop()` sites (`Engine.swift:767, 1485, 1558`) announce stop
only when it was recording (guard with a `let was = recorder.isRecording`
before the stop). In `UIController.init` after
`engine.onChange = ...` (`UI.swift:146`):

```swift
engine.onRecordingChange = { recording in
    A11y.announce(recording
        ? "Lidvero recording started — buffering ambient audio on this Mac."
        : "Lidvero recording stopped.")
}
```

**Fix 7 — Live text changes get labels (file `UI.swift`).**
After `setText(statusLabel, statusText)` (`UI.swift:452`) and at the
`resultLabel` writes (`UI.swift:420-421, 504, 522`), add
`A11y.label(<field>, <field>.stringValue)`. In `notifyChanged()`
(`UI.swift:887-896`) after setting `guidanceLabel.stringValue` add
`A11y.label(guidanceLabel, guidanceLabel.stringValue)`. In
`chooseSiren()` / `useBuiltInSiren()` (`UI.swift:850, 857`) add
`A11y.label(sirenValueLabel, "Siren sound: \(sirenValueLabel.stringValue)")`.
In `updateMicAccessUI()` (`UI.swift:829-831`) add
`A11y.label(micStatusLabel, micStatusLabel.stringValue)`.

**Fix 8 — Explicit Tab chains (file `UI.swift`).**
Dashboard, after the button creations (`UI.swift:372-373`), primary-first:

```swift
let tabChain: [NSView] = [armButton!, panicButton!, snoozeButton!,
    testNotifyButton!, testButton!, settingsButton!, logButton!, quitButton!]
for (a, b) in zip(tabChain, tabChain.dropFirst()) { a.nextKeyView = b }
```

Settings, before `return v` (`UI.swift:765`), chain the **interactive
subset** of the Fix-3 list (all controls, none of the static labels —
labels are not key views and would break the chain) in the same visual
order (`for (a, b) in zip(list, list.dropFirst()) { a.nextKeyView = b }`).
Hidden/disabled controls are skipped by AppKit's `nextValidKeyView`
regardless of the chain. Keep existing initial responders
(`UI.swift:380, 606`).

**Fix 9 — Keyboard paths to the menu and to Cancel (file `UI.swift`).**
In `UIController.init` after `button.sendAction(...)` (`UI.swift:136`):

```swift
button.setAccessibilityCustomActions([
    NSAccessibilityCustomAction(name: "Show menu") { [weak self] in
        self?.showContextMenu(); return true
    }])
```

(this initializer/setter pair was probe-verified to compile and run on
macOS 13). In Settings after `cancel.frame = ...` (`UI.swift:757`):
`cancel.keyEquivalent = "\u{1B}"` so Escape cancels like the button.

**Fix 10 — Saved-secret labels follow the placeholder; honour Reduce
Transparency / Increase Contrast (files `UI.swift`, theme owner).**
In each of `updatePasswordPlaceholder()` (`UI.swift:807-811`),
`updateTelegramPlaceholder()` (`:813-817`), `updateNtfyPlaceholder()`
(`:819-823`), after setting `placeholderString` add
`A11y.label(<field>, <field>.placeholderString ?? "")` so VoiceOver hears
"saved in Keychain — leave blank to keep". For the pill
(`UI.swift:467-478`), when `A11y.isReducedTransparencyEnabled` or
`A11y.isHighContrastEnabled` is true, draw the pill on
`NSColor.controlBackgroundColor` with the existing `.labelColor` text
instead of the `system*` fills (`UI.swift:456-464`) — a contrast-safe
pair in both appearances (theme owner to apply where the fill is set).

## 7. VoiceOver announcement script

Exact strings. "Existing" = already posted from `UI.swift` today
(prefix reused strings verbatim so behaviour only grows). New strings
are the Fix 1/5/6 additions. Priority: `.high` for alarming/siren/
failed-save (the existing helper already posts high,
`UI.swift:44-47`), `.high` is fine for the rest in a hurry-driven app.

| Event                                           | Trigger (current code)                                                                                                | Exact string                                                                                                                                 | Status                                                                                                                                                               |
| ----------------------------------------------- | --------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Armed                                           | `UI.swift:169-170` (edge in `refresh`)                                                                                | `Lidvero armed — watching your phone`                                                                                                            | Existing                                                                                                                                                             |
| Disarmed                                        | `UI.swift:171-172`                                                                                                    | `Lidvero protection off`                                                                                                                         | Existing — note `Engine.disarmNow` also sets a 60-min snooze (`Engine.swift:1557`), so on some paths the snooze strings below fire instead; keep both wordings as-is |
| Snooze started                                  | `UI.swift:165-166`                                                                                                    | `Lidvero snoozed until <time> — protection off`                                                                                                  | Existing                                                                                                                                                             |
| Snooze ended (armed)                            | `UI.swift:167-168`                                                                                                    | `Lidvero snooze ended — protection on`                                                                                                           | Existing                                                                                                                                                             |
| Snooze cleared (disarmed)                       | `UI.swift:167-168`                                                                                                    | `Lidvero snooze cleared — protection off`                                                                                                        | Existing                                                                                                                                                             |
| Warning                                         | `UI.swift:153`                                                                                                        | `Lidvero warning — phone did not answer. Unlock to cancel.`                                                                                      | Existing                                                                                                                                                             |
| Alarming, chime mode                            | `UI.swift:154`                                                                                                        | `Lidvero alarming — unlock the Mac to stop.`                                                                                                     | Existing                                                                                                                                                             |
| Siren started                                   | state → `.alarming` with siren mode; siren starts `Engine.swift:1519`                                                 | `Lidvero siren started — unlock the Mac to stop.`                                                                                                | **New (Fix 5)** — replaces the alarming string only in siren mode, never both                                                                                        |
| Siren stopped                                   | `.alarming` → `.recovering`/`.idle` in `refresh` (`UI.swift:150-158`, today the `default: break` at `:155` is silent) | `Lidvero siren stopped — alarm cancelled.`                                                                                                       | **New (Fix 5)**                                                                                                                                                      |
| Recording started                               | `recorder.start` `Engine.swift:773` (via `armNow` `:1550` / `startRecorderIfEnabled` `:765-773`)                      | `Lidvero recording started — buffering ambient audio on this Mac.`                                                                               | **New (Fix 6)**                                                                                                                                                      |
| Recording stopped                               | `recorder.stop` `Engine.swift:767, 1485, 1558` (only when it was recording)                                           | `Lidvero recording stopped.`                                                                                                                     | **New (Fix 6)**                                                                                                                                                      |
| Settings saved (clean)                          | `UI.swift:1131-1132`                                                                                                  | `Settings saved.`                                                                                                                            | **New (Fix 1)** — today the window just closes                                                                                                                       |
| Settings saved with problems                    | `UI.swift:1135-1137`                                                                                                  | `Settings saved. <problem>…` (existing composed text, e.g. `Could not save … in Keychain. Unlock your keychain and try again.` `:1115-1123`) | Existing                                                                                                                                                             |
| Failed save — numeric/port                      | `parseInt` `UI.swift:971`                                                                                             | `Enter a whole number for <name> (<lo>–<hi>).` — the exact `errorLabel` text already composed there                                          | **New (Fix 1)** — today silent                                                                                                                                       |
| Failed save — address / ntfy topic / siren file | `UI.swift:990, 1000, 1006, 1027, 1043`                                                                                | the exact `errorLabel.stringValue` at each site                                                                                              | Existing                                                                                                                                                             |
| Enroll result                                   | `UI.swift:958-961`                                                                                                    | the engine's result message verbatim                                                                                                         | Existing                                                                                                                                                             |
| Test page / test notify result                  | `UI.swift:508, 526`                                                                                                   | the result string verbatim (`Phone found — … (0.4s)` etc.)                                                                                   | Existing                                                                                                                                                             |

## 8. Verification (what was actually run)

- `swift build --scratch-path .build-uia11y` — `UIAccessibility.swift`
  itself compiles clean (first attempt caught a renamed API,
  `setKeyboardFocusRingNeedsDisplay`, fixed to
  `setKeyboardFocusRingNeedsDisplay(_:)`). The full package build is
  currently blocked by **other agents' files**, not this one:
  `Engine.swift:846` (missing `completion` argument) and
  `Engine.swift:1346` (`EpisodeJournal` has no member `recordCode`).
  Reported, not fixed (out of scope).
- Throwaway harness in `/tmp/uia11y-harness` (not in the repo): real
  `UIAccessibility.swift` copied verbatim + a 5-case `EngineState` stub
  matching `Engine.swift:6-12`. Instantiated a dashboard-like container
  with a pill `NSTextField` and 26pt/20pt buttons **without creating a
  window** (VoiceOver reported off), applied every helper, and asserted:
  pill label/help/role (`AXStaticText`, `isAccessibilityElement == true`),
  button role (`AXButton`), navigation order `[pill, panic]` via
  `accessibilityChildrenInNavigationOrder()`, `focusRingType == .exterior`
  (raw 2), hit-target growth 26→28 and 20→28 with superview clamping,
  display-option booleans readable, all six `statusPillAccessibility`
  variants with SF Symbols that actually resolve to images, and
  `announce` posting without error. All assertions passed
  (`HARNESS PASS`). Not verified: real VoiceOver speech, focus-ring
  pixels in a key/non-key window, and Tab behaviour in a live window —
  those need a human/Dogfood pass with VoiceOver on (see Fix 2's
  `shortcut:` note in `UIAccessibility.swift`).
