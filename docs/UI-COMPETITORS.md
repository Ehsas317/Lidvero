# UI Competitors — menu-bar popover & dashboard patterns for Lidvero

Date: 2026-12-12. Scope: research only, no code changed. Lidvero baseline is
`Sources/Sentinel/UI.swift` as read on this date (see §1).

Method: TinyFish `search` first, then `fetch_content` on official product
pages, vendor docs/manuals, GitHub READMEs and reputable reviews. Every
pattern below cites its URL. "Layout evidence" describes what the cited
screenshot/docs/manual actually show or state — I did not run any of these
apps. Evidence is graded inline: **[official screenshot/docs]**,
**[secondary description]**, **[search snippet]** (fetch failed/blocked, see
§8). Do not treat snippet-only claims as verified.

## 1. Lidvero today — the 2-second test

Current UI (`UI.swift`):

- **Status item**: `NSStatusItem`, variable length, SF Symbol `shield` /
  `shield.fill` + literal text `Lidvero` (`imageLeading`), tooltip "click for
  dashboard, right-click for menu". Tint: red alarming, orange warning, orange
  also when not-armed/not-enrolled and lid open, else system default.
  Accessibility label states the condition in words ("Lidvero, armed and
  watching", "Lidvero, alarming", …). Left-click → popover; right-click → `NSMenu`
  (status line, Enroll if needed, Turn protection on/off, Test page, Settings,
  Log, Quit).
- **Popover** (`DashboardViewController`, 340×440, `.transient`): header row
  shield + "Lidvero" + pill (bezeled label, black text; `ARMED` green /
  `NOT ARMED` gray / `WARNING` orange / `ALARMING` red). One sentence
  `statusLabel` with a fixed priority: alarming > warning > not-enrolled >
  screen-lock-not-immediate > not-armed > chime-only > siren-on.
- **9 dashboard rows** in 3 separator groups: State / Lid / Phone;
  Last check / Result / RSSI; Last alarm / Notification / Mode. Values
  right-aligned, keys secondary. `Phone` goes red when not enrolled.
- **Confidence data already exists but is buried**: `resultLabel` shows the
  last test result, else `Engine.recentSummary` = "Last 10 checks: _n_ FOUND ·
  _n_ NOT_FOUND · _n_ UNKNOWN" (`Engine.swift:187–195`). RSSI is shown as a
  raw `dBm` number with no interpretation.
- **Buttons**: row 1 Test page / Settings… / Log… / Quit; row 2 Turn
  protection on-off / Sound alarm (panic) / Snooze / Test notify. 8 buttons,
  none bezeled prominent; the primary action (arm/disarm) is not visually
  primary.
- **Settings window**: fixed 470×910, single long column, three bold section
  headers (Phone enrollment / Protection / Phone notification), enroll
  applies immediately, everything else on Save; notify-method fields show/hide
  per popup selection with a guidance paragraph; secrets blank-to-keep with
  placeholder text. No sidebar/tabs, no scroll view — it fits only because
  hidden fields collapse the column's meaning, not its frame.
- **Log window**: resizable 680×440, monospaced `NSTextView`, newest-first,
  400 lines, selectable, no filtering/search/highlighting.

2-second audit (what a glancing user must answer): _Am I protected right
now?_ — pill + status sentence answer this, well. _What is broken?_ — partly:
not-enrolled and screen-lock faults surface in the sentence, but selector-12
NOT ARMED, Bluetooth-off UNKNOWN, and notify failures only appear as row
values. _Can I trust it?_ — weakest: the recent-checks tally is one 11pt
secondary line, and RSSI is an unexplained number.

## 2. Bartender (macbartender.com)

1. **Bartender Bar: hidden items live in a bar beneath the menu bar, summonable
   by hover/click/hotkey, independently themed.** Layout evidence: Bartender 5
   page describes "Access your hidden menu bar items in the Bartender Bar
   beneath the menu bar" with screenshot `BartenderBar@2x.png`; Bartender 7
   adds Liquid Glass theming of that bar separate from the menu bar.
   **[official docs/screenshot]** — https://www.macbartender.com/Bartender5/
   and https://www.macbartender.com/
2. **Triggers: show an item only when its condition matters** (battery
   unplugged, VPN on public Wi-Fi, mic live in meetings). Evidence: "items
   appear exactly when they matter" + trigger conditions list (battery level,
   Wi-Fi network, location, time). **[official docs]** —
   https://www.macbartender.com/
3. **Presets + Groups collapse density**: named layouts and multi-item groups
   (cloud drives together, Wi-Fi+VPN together) behind one customisable item.
   Evidence: Presets/Groups sections with `Presets@2x.png`, `Groups.gif`.
   **[official docs/screenshot]** — https://www.macbartender.com/Bartender5/
4. **Settings organised by live item list, not abstract tabs**: preferences
   show active menu-bar items / system items / apps-with-settings in a left
   column, with per-item controls and actions pinned at column bottom.
   **[search snippet]** — https://macbartender.com/b3gettingstarted/bartender-preferences
   (fetch of the `www.` URL returned 404; §8).
5. **Right-click on the bar = style panel with Reset**. MacStories describes
   the Menu Bar Style panel "accessible with just a right-click on the menu
   bar" including a "Reset menu bar" button. Gravity for Lidvero: destructive
   customisation always ships with a one-click reset. **[secondary
   description]** — https://www.macstories.net/reviews/bartender-5-is-the-essential-menu-bar-upgrade-for-macos-sonoma/

Transferable core: condition-triggered visibility, grouping-to-reduce-density,
reset escape hatch. Not transferable: screen-capture of other apps' menu-bar
items (purple capture badge, permissions) — Lidvero must never imitate this;
Liquid Glass bar theming (§7).

## 3. Ice (github.com/jordanbaird/Ice)

1. **A separate "Always-Hidden" section and an Ice Bar strip below the menu
   bar**, so hidden is distinct from temporarily-shown. README feature list +
   gallery caption "Show hidden menu bar items below the menu bar" with
   screenshot. **[official README/screenshot captions]** —
   https://github.com/jordanbaird/Ice
2. **Drag-and-drop layout editor as the settings surface** ("Drag and drop
   interface to arrange individual menu bar items", gallery screenshot).
   **[official README]** — same URL.
3. **Search panel for menu-bar items** (gallery: "Menu bar item search") and
   hotkeys to toggle sections/spacers. **[official README]** — same URL.
4. **Auto-rehide + show-on-hover/scroll/click-empty-area**: temporary reveal
   that returns to rest without a close action. **[official README]** —
   same URL.
5. **Appearance settings split per mode (light/dark have different settings)**
   and section-divider icons made toggleable. **[official README]** — same URL.

Transferable core: three-state visibility (shown / hidden / always-hidden) as
a _concept_ maps to Lidvero's armed/snoozed/disarmed fault hierarchy; auto-rehide
maps to popover transience already present. Drag-to-arrange and item search
are menu-bar-manager concerns Lidvero does not have — reject for Lidvero (§6).

## 4. AlDente (apphousekitchen.com)

1. **Menu-bar stats at a glance**: "See charge, health and power draw at a
   glance" in the menu bar itself; Pro adds Power Flow, temperature, maximum
   capacity and an energy-hungry-apps widget in the popover.
   **[search snippet — official-domain fetch was hijacked, §8]** —
   https://aldente-app.com (snippet) corroborated by vendor feature index
   https://apphousekitchen.com/aldente-overview/features/
2. **One primary control in the popover: the charge-limit slider**
   (20–100%, drag or type a number + Enter; double-click slider to charge back
   to limit in Sailing Mode). GitHub: "click on the AlDente icon in your menu
   bar and set your desired charge limit, for example 80%". **[official
   README + release notes]** —
   https://github.com/AppHouseKitchen/AlDente-Battery_Care_and_Monitoring
   and https://apphousekitchen.com/aldente/AlDente1.28.5.html
3. **Settings window tabbed by job, reached by gear in the popover**:
   "Click on the AlDente Pro icon… Open the AlDente settings by clicking on
   the 'gear' button. Click on the 'Charge' tab." Appearance is its own area:
   Settings → Appearance → Menu Bar (what the item shows: icon only vs icon +
   live values) and Appearance → Other (Dock icon). **[official feature
   docs]** — https://apphousekitchen.com/aldente-overview/features/ and
   https://apphousekitchen.com/faq/
4. **Feature state hides now-irrelevant controls**: Automatic Discharge hides
   the manual Discharge button because the app is in control; status text
   explains how to stop it (raise limit ≥ current %). **[official feature
   docs]** — https://apphousekitchen.com/aldente-overview/features/
5. **Live status icons / hardware percentage option**: popover can show a
   power-flow diagram and a "hardware battery percentage" read from the
   battery management system instead of the OS estimate. **[official docs via
   search snippet]** — https://koffret.com/learn/aldente-menubar

Transferable core: exactly one dominant control in the popover; gear → tabbed
settings by job (Charge/Appearance); hide controls the current mode makes
meaningless, with a sentence saying why. Lidvero's analogue of the slider is
arm/disarm + mode — currently buried among 8 equal buttons.

## 5. CoconutBattery & Battery Buddy (battery health)

### CoconutBattery (coconut-flavour.com)

1. **Health = one ratio, always shown as % with both raw numbers beside it**:
   full-charge capacity ÷ design capacity. Secondary walkthrough of the
   developer's own Mac screenshot: 5,955 mAh full / 6,249 mAh design shown as
   95%. **[secondary description of official screenshot]** —
   https://mole.fit/blog/coconutbattery-vs-system-settings-mac and
   https://tendmac.app/guides/coconutbattery-alternatives
2. **The Mac view is one dense at-a-glance card**: current charge (mAh),
   health %, full + design capacity, manufacture date, cycles, temperature,
   discharge rate (W) — "what you get at a glance" per the guide's reading of
   the official screenshot (`macOS26_main_mac_bright.png` on the official
   page). **[secondary + official image inventory]** —
   https://www.coconut-flavour.com/coconutbattery/
3. **History as a trend line, plus manual snapshots**: logged capacity plotted
   against design capacity over time; free version lets users add manual
   "snapshot" datapoints in the History tab. **[secondary]** —
   https://tendmac.app/guides/coconutbattery-alternatives and
   https://trms.me/check-your-macs-battery-health-with-coconutbattery
4. **Menu-bar details are opt-in pinned stats, not the whole dashboard**:
   comparison table lists "Mac Battery Details in Menu Bar" (free) vs
   iPhone/iPad details, Wi-Fi, notifications (Plus). **[official docs]** —
   https://www.coconut-flavour.com/coconutbattery/
5. **Honest provenance**: manufacture date disappears when Apple randomises
   serials — FAQ says so instead of showing a fake/blank value.
   **[official docs]** — same URL.

### Battery Buddy (batterybuddy.app)

1. **The icon itself carries state**: a face whose expression changes with
   charge; sad at ≤20%. **[secondary]** —
   https://macbookbatterymonitor.com/compare/macbookbatterymonitor-vs-battery-buddy
2. **Click → exactly three facts**: percentage, charging status, time
   remaining. "That is the entire app. There is no health [history]."
   **[secondary]** — same URL; coded minimalism echoed on the official site:
   "It's like the default battery indicator in your menu bar, but cute."
   **[official]** — https://batterybuddy.app/
3. **No internet, no account** (privacy statement on official page).
   **[official]** — same URL. (Matches Lidvero's constraints; cite as proof the
   minimal pattern ships.)

Transferable core: **ratio + raw numbers together** (Lidvero: recent FOUND tally
_n_/10 beside last result and RSSI band), **trend over snapshot** (today:
`recentSummary`), and Battery Buddy's click→three-facts discipline for the
status item. Reject: inventing a single "confidence %" from one page —
CoconutBattery's % works only because numerator and denominator are both
measured properties; Lidvero must show the tally, not a fabricated score.

## 6. KeepingYouAwake & Lungo (single-purpose toggles)

### KeepingYouAwake (keepingyouawake.app / GitHub)

1. **Left-click toggles; right-click menu carries the variants**: Activate for
   Duration submenu (5/10/15/30 min, 1/2/5 h, Indefinitely). **[secondary]** —
   https://favtray.com/blog/keepingyouawake-mac
2. **Option-click a duration sets it as the new default for the plain click**
   (changelog: "hold down the option key and click inside the 'Activate for
   Duration' menu to set the default duration for the menu bar icon").
   **[official changelog]** — https://github.com/newmarcel/KeepingYouAwake
3. **Preferences own the customisation** (custom durations editable in
   Preferences); the menu stays a fixed short list. **[official changelog]** —
   same URL. Official screenshot exists
   (https://keepingyouawake.app/screenshot@2x.a4259f34.jpg) but was not
   visually OCR'd here — menu claims rest on the sources above. **[flagged]**
4. **Guardrail stated in-product**: won't keep a closed-lid Mac awake, "due to
   sensible macOS limitations" (README FAQ). Lidvero already follows this honesty
   pattern; keep it. **[official README]** —
   https://github.com/newmarcel/KeepingYouAwake

### Lungo (Mac App Store / Sindre Sorhus)

1. **Inverted click convention, configurable**: right-click activates by
   default; left-click activation is a settings switch; a saved default
   duration is what plain activation uses. **[official listing via secondary]**
   — https://www.macosmenubar.com/lungo and
   https://apps.apple.com/us/app/lungo/id1263070803?mt=12
2. **Countdown is the status**: remaining time shown rather than a static
   on/off. **[search snippet]** — https://downloadpcsoft.info/lungo
3. **Power-aware auto-off** (turns off when adapter disconnects) and
   display-sleep separation are settings, not popover clutter.
   **[secondary]** — https://www.macosmenubar.com/lungo

Transferable core: Lidvero already does left=popover/right=menu; the steal is
**option-click-to-set-default** and **variants in the right-click menu, not
the popover** (candidates: Test page variants, Snooze durations 15/60/240,
siren test vs notify test). Snooze currently hardcodes 60 min in one button —
a right-click duration submenu is the KeepingYouAwake pattern verbatim.

## 7. Raycast & Arc (settings/popover UX at scale)

### Raycast (manual.raycast.com)

1. **Settings = named sidebar tabs, v2 redesigned "cleaner layout that matches
   the refreshed look"**: Account (top-left, profile at a glance), General,
   Launcher, Shortcuts, Keyboard, Advanced, Applications, then _each installed
   extension its own sidebar entry_. Screenshots per tab
   (`mac-settings-account.png`, …). **[official manual]** —
   https://manual.raycast.com/settings
2. **Search Settings (⌘F) jumps to the exact pane** — "Select a result to
   jump straight to the right place." **[official manual]** — same URL.
3. **Configure in place**: ⌘K Action Panel → Configure Command/Extension;
   ⇧⌘, jumps to that item's settings. Settings reachable from the point of
   use, not only from a hub. **[official manual]** — same URL.
4. **Per-command enable toggles keep the fast surface clean**: disabled
   commands "won't appear in Root Search… useful for hiding commands you
   don't use to keep your search results clean". **[official manual]** —
   same URL.
5. **Menu-bar presence is itself a setting with a system caveat**: "Show in
   Menu Bar" toggle + note that on macOS 26 the item must also be allowed in
   System Settings → Menu Bar, else macOS keeps it hidden. **[official
   manual]** — same URL. (Directly relevant: Lidvero's shield can be hidden by
   the OS; a settings note beats a missing icon mystery.)

### Arc (browser; principles only)

1. **Nothing in the main area; everything in an auto-hiding sidebar** —
   "There is no interface element in the main working area… everything is
   tucked away in the sidebar that auto-hides." **[secondary analysis]** —
   https://blog.logrocket.com/ux-design/ux-analysis-arc-opera-edge/
2. **Figure-ground discipline**: content is the figure, chrome is the ground;
   colour reserved for interactive elements; soft corners, negative space.
   **[secondary]** — same URL.
3. **Spaces as dots at sidebar bottom**, switched by trackpad swipe; favourites
   directly under the address bar — status/switcher pinned to edges, content
   in the middle. **[secondary]** — same URL. Official site still presents
   sidebar tabs with ⌘S hide/show:
   https://arc.net/ **[search snippet]**

Transferable core: sidebar-tab settings (AppKit `NSTabView`/split view —
feasible, §9), edge-pinned status, colour only on interactives/faults. Arc
itself is a browser shell, not a popover — steal the restraint, not the layout.

## 8. Anti-theft dashboards — Prey & Cerberus

### Prey (preyproject.com / panel)

1. **Three-column device page**: left column = Devices / Settings / Control
   Zones; centre = Map / Reports / Hardware Information / Activity log tabs;
   right column = actions. Below the device icon sits the single red
   **Missing** button; its modal sets report frequency (2/5/10/20 min) and
   advanced options before anything runs. **[official help]** —
   https://help.preyproject.com/article/195-how-does-prey-work
2. **Action column grouped by consequence**: Lock, Alarm (30 s, can't be
   muted), Alert message (≤250 chars, must be dismissed), then Pro-gated
   File Retrieval / Wipe. Destructive actions are separated and gated.
   **[official]** — same URL; matrix at
   https://support.preyproject.com/hc/en-us/articles/49235012908301-Exploring-your-Prey-panel-Security-actions
3. **Fleet dashboard answers "what needs me?" first**: summary beside the left
   menu; hard numbers (devices Missing, not checked in ≥2 days, outdated
   Prey) each with a View Devices button; latest reports; last-location
   day/time heat grid; registered-actions counts on hover. **[official help]**
   — https://help.preyproject.com/article/276-reviewing-your-fleet-status-dashboard
4. **Honest delivery state**: actions queue while offline/asleep and execute
   on reconnect; prerequisites (internet, powered on, logged-in session) are
   stated, not implied. **[official support]** —
   https://support.preyproject.com/hc/en-us/articles/49235012908301-Exploring-your-Prey-panel-Security-actions
   (Lidvero's `notifyStatus` "queued" is the same instinct — surface it equally.)

### Cerberus (cerberusapp.com)

Consumer site is JS-template-rendered and returned `{{placeholder}}` shells
on fetch (§10) — claims below rest on search snippets + Catering only the
_pattern_, not the product:

1. **Command-first dashboard**: Locate on map, loud alarm even if silent,
   lock with code, persistent on-screen message, photo capture. **[search
   snippets]** — https://www.cerberusapp.com/home/en and
   https://play.google.com/store/apps/details?id=com.lsdroid.cerberus
2. **Cerberus Enterprise docs (MDM product — different scope, included only
   for dashboard mechanics)**: Commands panel = selector whose extra
   parameters "appear dynamically when you select the command" (Validity
   value+unit for undelivered commands); disruptive commands ask confirmation;
   lost mode shows a page banner and _hides_ the Enable command until
   disabled; history table below the controls — Creation date / Command /
   Validity / Status / Error / Execution date, sortable, paginated,
   expandable rows; status vocabulary Sent / Success / Answered / Waiting for
   the device / Failed / Cancelled. **[official docs]** —
   https://enterprise.cerberusapp.com/docs/books/user-manual/page/commands
3. **Read-back verification**: after sending a setting, the server re-reads
   ~30 s later and logs a warning if the device acknowledged but didn't apply
   it. **[official docs]** — same URL. (Lidvero analogue: after arming, re-read
   `AppleClamshellCausesSleep` and say what you verified — the README already
   warns the read alone isn't proof; UI must not overclaim.)

Lockitron (smart-lock door hardware, defunct) has no current dashboard
evidence and no transferable popover pattern — omitted deliberately rather
than padded.

## 9. Steal / Adapt / Reject — mapped to Lidvero `UI.swift` elements

| #   | Pattern (source)                                                                                          | Verdict                                      | Lidvero element                      | Concrete adaptation                                                                                                                                                                                                                                                                                                                                                  |
| --- | --------------------------------------------------------------------------------------------------------- | -------------------------------------------- | -------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 1   | One dominant popover control; mode hides meaningless buttons (AlDente §4.2/4.4)                           | **Adapt**                                    | Buttons row                      | Make arm/disarm the single prominent button (`bezelStyle .roundRect`, default key equivalent); demote panic/snooze/test-notify to secondary, show `Sound alarm` only in `warning`/`alarming` states instead of always.                                                                                                                                               |
| 2   | Ratio + raw numbers, trend not snapshot (CoconutBattery §5)                                               | **Steal**                                    | Dashboard rows + `resultLabel`   | Promote `recentSummary` into the Last-check group as its own row: "Phone confidence — 9/10 found (last 10)". Keep raw RSSI but add a band word (weak/okay/strong) beside dBm. Never render a %.                                                                                                                                                                      |
| 3   | Click → 3 facts; icon carries state (Battery Buddy §5)                                                    | **Adapt**                                    | Status item                      | Tooltip already states condition; add confidence to tooltip ("armed — phone found 9/10 recent checks"). Do not add a face; `shield`/`shield.fill` + tint is Lidvero's icon-state channel.                                                                                                                                                                                |
| 4   | Variants in right-click menu; option-click sets default (KeepingYouAwake §6)                              | **Adapt**                                    | Right-click menu + Snooze button | Snooze → right-click submenu (15/60/240 min) + option-click sets default; "Test page" gains "Test page ×20 (Gate A)" entry. Left-click popover unchanged.                                                                                                                                                                                                            |
| 5   | Sidebar-tab settings; configure-from-context; per-command toggles (Raycast §7)                            | **Adapt**                                    | Settings window grouping         | Replace 470×910 single column with `NSTabView` tabs: Phone / Protection / Notifications (same three groups, same fields). Add "Configure" affordance: dashboard fault sentence (e.g. screen-lock) opens Settings on the relevant tab. Skip ⌘F search — 3 tabs don't need it.                                                                                         |
| 6   | Menu-bar-hidden-by-OS caveat note (Raycast §7.5)                                                          | **Steal**                                    | Settings → Protection footer     | One secondary line: "If the shield disappears, allow Lidvero in System Settings → Menu Bar." Costs one label.                                                                                                                                                                                                                                                            |
| 7   | Edge-pinned status; colour only on faults/interactives (Arc §7)                                           | **Steal**                                    | Pill + statusLabel               | Already mostly true (pill + tint). Fix the exception: pill `ARMED` green is decorative colour on the healthy state — CoconutBattery/Arc discipline says healthy = neutral, colour = needs-you. Consider gray `ARMED`/neutral shield, save green for "just verified". At minimum keep red/orange strictly fault-only (already true for tint except not-armed orange). |
| 8   | "What needs me?" counts first, View-devices drill-in (Prey §8.3)                                          | **Adapt**                                    | Status sentence priority         | Lidvero's priority sentence is the same idea for n=1 device. Add drill-in: tapping/clicking the sentence when not-enrolled or screen-lock-fault opens Settings (see #5) instead of being dead text.                                                                                                                                                                      |
| 9   | Red single destructive-mode button + modal pre-flight (Prey Missing §8.1)                                 | **Adapt**                                    | Panic `Sound alarm` button       | Keep panic one-click (it's a test, reversible by unlock) but label consequence honestly: "Sound alarm (test)". Do not add a confirmation modal — Prey's modal sets report cadence Professionals need; Lidvero panic has no parameters.                                                                                                                                   |
| 10  | Dynamic fields per selected command; status vocabulary (Cerberus Ent. §8.2)                               | **Steal (already half-present)**             | Settings notify section + Log    | Notify fields already appear dynamically per method — keep. Borrow the status words for the Notification row: Sent / Queued / Failed (already in `notifyStatus` strings — align wording, don't invent new ones).                                                                                                                                                     |
| 11  | Command-history table w/ expandable rows (Cerberus Ent. §8.2)                                             | **Reject for popover; Adapt for Log window** | Log window                       | Log stays a window (correct), but gain: newest-first (already), filter field (FOUND/NOT_FOUND/UNKNOWN/alarm), and copy-selected (already selectable). A sortable table is over-build for a 400-line JSONL tail.                                                                                                                                                      |
| 12  | Read-back verification, don't overclaim (Cerberus Ent. §8.3; CoconutBattery §5.5)                         | **Steal**                                    | Armed pill semantics             | Pill says `ARMED` when `engine.armed` (lid-hold requested). Gate B unverified = selector-12 may not hold. Until Gate B passes on this Mac, pill/status should read "ARMED (hold unverified)" or equivalent — UI must not claim what README §Research says is unproven.                                                                                               |
| 13  | Bartender Bar / triggers / presets (Bartender §2; Ice groups §3)                                          | **Reject**                                   | —                                | Requires capturing/rearranging other apps' menu-bar items (screen-recording permission, purple badge) or a second overlay bar. Lidvero has one item; triggers already exist as Engine state. Nothing to steal beyond the vocabulary.                                                                                                                                     |
| 14  | Drag-and-drop layout, item search, spacing (Ice §3)                                                       | **Reject**                                   | —                                | Menu-bar-manager features; Lidvero manages only its own item.                                                                                                                                                                                                                                                                                                            |
| 15  | Power-flow diagram, maps, photo/screenshot reports, fleet counts (AlDente Pro §4.1; Prey §8; Cerberus §8) | **Reject**                                   | —                                | Web/server/MDM surface: location, camera, accounts — all explicitly out of Lidvero scope (README: no accounts/analytics/location/camera/mic).                                                                                                                                                                                                                            |
| 16  | Liquid Glass theming, SwiftUI sidebar/search/settings (Bartender 7 §2; Raycast §7.1)                      | **Reject under CLT**                         | Whole UI                         | See §10. Recreate the _information architecture_ in AppKit; do not chase the material.                                                                                                                                                                                                                                                                               |

### Priority order (smallest first)

1. **#12 honesty fix** (pill/status wording until Gate B passes) — copy change.
2. **#2 confidence row** — one dashboard row reusing existing `recentSummary`.
3. **#1 button hierarchy** — restyle/reorder existing buttons; gate panic by state.
4. **#4 snooze/test variants in right-click menu** — menu items only.
5. **#5/#6/#8 settings tabs + fault drill-in + menu-bar note** — the only
   structural change; AppKit `NSTabView` with existing fields moved verbatim.
6. **#11 log filter** — `NSSearchField` + line filtering over existing text.

## 10. CLT / AppKit hard limits — what Lidvero cannot do

Lidvero builds with the Command Line Tools SwiftPM toolchain; `UI.swift:34–36`
states the constraint directly: _"No SwiftUI: the CLT SwiftPM toolchain has
no SwiftUI macro plugin, so @State/@ObservedObject cannot compile here."_

Flagged as **cannot adopt as-is** (would require full Xcode + SwiftUI
rewrite, out of scope):

- **SwiftUI `MenuBarExtra` popovers, `@State` reactivity, Charts** —
  CoconutBattery-style history _charts_ and Raycast's live settings search
  assume SwiftUI. AppKit substitutes exist (manual `refresh()` — already the
  Lidvero pattern; hand-drawn sparkline via `NSBezierPath` if ever justified),
  but the frameworks themselves are unavailable.
- **Liquid Glass materials** (Bartender 7 bar, modern Raycast) — new-SDK
  SwiftUI/AppKit glass effects; CLT toolchain here predates/targets below it.
  `NSVisualEffectView` vibrancy is the ceiling. Reject on sight in reviews.
- **Menu-bar item rearrangement / capture** (Bartender, Ice) — needs Screen
  Recording permission + private menu-bar APIs + shows macOS purple capture
  badge (Bartender blog documents the workaround tax). Lidvero must never ask
  for Screen Recording.
- **Web dashboard / accounts / push / maps / remote commands** (Prey panel,
  Cerberus web) — architecturally excluded by Lidvero design (no accounts, no
  server, no location/camera). Steal only their _information patterns_
  (§9 #8–#11), never the surface.
- **Not a limit**: sidebar-tab settings (`NSTabView`), popover buttons/menus,
  tooltips, accessibility labels, log filtering — all plain AppKit, all
  feasible without new dependencies. Do not let "Raycast does it" become an
  excuse to add SwiftUI.

## 11. Source & fetch-failure log (honesty appendix)

| Source                                                                                      | Result                                                                                                                                                                                                                                                             |
| ------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| https://www.macbartender.com/ , /Bartender5/                                                | Fetched OK (official docs + image inventory).                                                                                                                                                                                                                      |
| https://macbartender.com/b3gettingstarted/bartender-preferences                             | **404 on fetch** (`www.` host). Pattern #2.4 rests on search snippet only.                                                                                                                                                                                         |
| https://www.macstories.net/reviews/bartender-5-…                                            | Fetched OK.                                                                                                                                                                                                                                                        |
| https://github.com/jordanbaird/Ice                                                          | Fetched OK (README + gallery captions; screenshots are GitHub user-attachment images, not independently viewed pixel-by-pixel).                                                                                                                                    |
| https://aldente-app.com                                                                     | **Fetch returned unrelated "Docker-OSX" content — domain content mismatch/hijack.** AlDente claims rest on search snippets of that domain + official vendor site apphousekitchen.com + GitHub README. Treat aldente-app.com itself as untrusted until re-verified. |
| https://apphousekitchen.com/aldente-overview/features/                                      | Fetched OK (truncated in tool output; feature names + Activation steps quoted).                                                                                                                                                                                    |
| https://github.com/AppHouseKitchen/…                                                        | Fetched OK. Note: repo states current AlDente is closed-source; legacy code only.                                                                                                                                                                                  |
| https://www.coconut-flavour.com/coconutbattery/                                             | Fetched OK (official). `coconutbattery.org` redirects to `.net` third-party-looking mirror — not used as authority.                                                                                                                                                |
| https://tendmac.app/guides/coconutbattery-alternatives , https://mole.fit/…                 | Fetched OK (secondary descriptions of official screenshots).                                                                                                                                                                                                       |
| https://batterybuddy.app/                                                                   | Fetched OK but sparse (privacy + one-liner); face/time-remaining claims are secondary.                                                                                                                                                                             |
| https://keepingyouawake.app/ + GitHub                                                       | Fetched OK; screenshot image exists but was not visually analysed — menu claims from changelog/secondary.                                                                                                                                                          |
| https://www.macosmenubar.com/lungo                                                          | Fetched OK; screenshots are App Store listing images (URLs in page).                                                                                                                                                                                               |
| https://manual.raycast.com/settings                                                         | Fetched OK (full manual text).                                                                                                                                                                                                                                     |
| https://blog.logrocket.com/ux-design/ux-analysis-arc-opera-edge/                            | Fetched OK at `/ux-design/` path. The `/ux-analysis-…` path 404s — use the fetched URL.                                                                                                                                                                            |
| https://help.preyproject.com/article/195…, /276… + support.preyproject.com security-actions | Fetched OK. `https://docs.preyproject.com/features` **404 on fetch** (search snippet existed) — not cited for load-bearing claims. `panel.preyproject.com` is login-gated — not accessed.                                                                          |
| https://www.cerberusapp.com/home/en                                                         | **JS app shell** — fetch returned `{{template}}` placeholders, no readable copy. Consumer claims rest on search snippets + Play listing; Enterprise docs page fetched OK and is cited separately as MDM mechanics only.                                            |
| Lockitron                                                                                   | Not researched: defunct smart-lock hardware, no current dashboard/popover evidence found worth citing.                                                                                                                                                             |

Skipped: actually running any competitor app or viewing screenshot pixels
beyond captions/descriptions/secondaries; iOS companion panels
(CoconutBattery iPhone tab, Cerberus Android client UI) — Lidvero has no phone
UI surface. Risk: snippet-sourced items (#4 AlDente stats, Bartender
preferences column, Cerberus consumer commands) should be re-verified
against a live screenshot before any of them drives a code change.
