# Lidvero — Prioritized UI/UX Redesign Brief

Owner question, answerable in 1 second: **(a)** protected? **(b)** phone nearby
right now? **(c)** anything wrong? Everything else is secondary. Lidvero-design.md
§2/§5/§7 are normative product behaviour; this brief changes presentation only.
HIG anchors used throughout: Menu Bar Extras, standard push buttons (one
default button, `Esc` = safe choice), System Settings grouped form,
`NSSwitch` for binary settings, `NSPopUpButton` for bounded choices.

## 0. Ground truth; what prior docs say, and what is now obsolete

Current UI is 1,184 lines (`UI.swift`), not the 718-line snapshot the older
docs cite. `DisplayState` (`UI.swift:49-67 displayState(for:)`) already fixes
several audited faults; do not re-litigate them.

| Prior doc claim                                                                                               | Status now                                                                                                                                                                                                                                                                                                                                                                                        |
| ------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| UI-DESIGN-SPEC §1.3: enrolment is never a pill state; status text coloured; pill text black/bezeled is a wash | **Obsolete/superseded.** `displayState` makes not-enrolled/never-checked/unknown/snoozed pill states (`UI.swift:458-464`), status text is always `.labelColor` by deliberate comment (`UI.swift:423-425`), pill text `.labelColor` (`UI.swift:478`). Still open from spec: `isBezeled = true` + `cornerRadius = 10` (`UI.swift:314-320`) vs spec §5.1 square/un-bezeled — decide once, in §6 #10. |
| UI-DESIGN-SPEC §3.4/§5.5: Settings ≤912pt, non-resizable, hidden notify groups leave phantom gaps             | **Obsolete.** Settings is a 470×1378 scroll document, resizable to 520min (`UI.swift:593-605`); guidance height now dynamically adjusted (`UI.swift:920-933`). The scroll redesign in §4 replaces the spec budget.                                                                                                                                                                                |
| UI-DESIGN-SPEC §4.2: menu-bar title is literal constant `Lidvero`, alarming-vs-warning need not be glanceable     | **Still coded** (`UI.swift:132 button.title = "Lidvero"`, static tooltip `:133`), but now the brief's deliberate exception — see §6 #6 and Open Q1. Spec must be amended if adopted, not silently violated.                                                                                                                                                                                           |
| UI-USABILITY-RISKS personas 2–4 (Critical: “ARMED after UNKNOWN”, invisible snooze)                           | **Mostly fixed in code:** honest `neverChecked`/`unknown`/`snoozed` states (`UI.swift:61-63,434-442`), cause-split warning copy (`UI.swift:431-433`), snooze-until formatting exists (`UI.swift:70-76 snoozedUntilText`, used `:436`). Remaining gaps are listed in §6.                                                                                                                           |
| FIGMA-UI: `NSSwitch` arm control, Battery row, segmented notify, 360×440/560×700                              | **Not adopted; do not transcribe.** Arm is a title-flipping button (`UI.swift:493`), there is no phone-battery data source, notify is three checkboxes (`UI.swift:701-706`). New since Figma: recording (`UI.swift:684-696`), LAN/USB probes (`UI.swift:742-750`) — Figma has no frames for them.                                                                                                 |
| STITCH-UI: tinted pill, telemetry card, icon tiles, “Sentinel Bar” facts                                      | **Reject as spec** (its own hallucination warning, STITCH-UI.md:65-70). Borrow only the hierarchy lesson: one grouped phone line, not six loose rows (§1).                                                                                                                                                                                                                                        |
| UI-COMPETITORS #12: pill should say “ARMED (hold unverified)” until Gate B passes                             | **Still true and still unimplemented:** pill reads `ARMED` (`UI.swift:464`) while README/Lidvero-design §4 say selector-12 is unproven on this Mac. Folded into §6 #1 copy, not a separate state.                                                                                                                                                                                                     |

Engine truth for §2: `EngineState` = idle/checking/warning/alarming/
recovering (`Engine.swift:6-12`); phone evidence is a separate dimension
(`lastResult` FOUND/NOT_FOUND/UNKNOWN, `Engine.swift:22,637-670`).

## 1. Information hierarchy — dashboard popover

**Show exactly 4 things, in this order. Nothing else.**

| #   | Element                                                                          | Form                                                      | Exact content rule                                                                                                                                                                                                                              |
| --- | -------------------------------------------------------------------------------- | --------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 1   | Protection sentence (`statusLabel`, `UI.swift:322`)                              | **Plain text, 12 medium, `.labelColor`** (`UI.swift:425`) | One sentence, verb-first: `Protected — siren on` / `Protection off` / `Snoozed until 23:42 — protection off`. Screen-lock fault becomes a _second, smaller_ caption line under it, never a replacement (`UI.swift:444` today masks protection). |
| 2   | Pill (`pill`, `UI.swift:313`)                                                    | **The only filled element**                               | Protection state only: `ARMED` green / `OFF`·`SNOOZED` grey / `CAN'T CHECK`·`WARNING` orange / `ALARMING` red (`UI.swift:456-464` fills). One colour, one word — HIG: colour never alone, word always present.                                  |
| 3   | Phone line (merges `phone`+`result`+`lastCheck`+`rssi` rows, `UI.swift:340-342`) | **Plain text**                                            | Age + verdict + cause: `Phone nearby — 09:41, answered` / `Phone didn't answer — 09:41` / `Couldn't check — 09:41 (Bluetooth?)`. This answers (b).                                                                                              |
| 4   | Alerts line (humanised `notify` row, `UI.swift:418`)                             | **Plain text, caption size**                              | `Phone alerts: Sent · Telegram` / `Phone alerts: Off — siren only` / `Phone alerts: Not sent — retries on wake`. Answers half of (c).                                                                                                           |

**Cut, and where it goes:** `State` row (`UI.swift:403-407`, duplicates pill),
`Lid` row (`UI.swift:410`, irrelevant exactly when readable), raw `RSSI` dBm
number (`UI.swift:415-416` → band word `weak/okay/strong` inside the phone
line; number to Log), `Mode` row (`UI.swift:419`, already in line 1),
`Last alarm` (`UI.swift:417` → Log), `recentSummary` counts
(Engine.swift:295 → Log/tooltip). Setup `hintLabel` (`UI.swift:347`) survives
_only_ in not-enrolled/never-checked/unknown (today's condition,
`UI.swift:492`) — it is onboarding, and must never compete in normal state.

**Numbers rule:** the only numbers on the popover are _times_ (last check,
snooze-until). No dBm, no %, no counts — see §7.

## 2. State model mapping

`DisplayState` (`UI.swift:57-67`) outranks `EngineState` for display: alarming

> warning > snoozed > not-enrolled > never-checked > unknown > screen-lock >
> not-armed > armed. Phone evidence is orthogonal and must be shown separately.

**Critical rule (Lidvero-design §2, Engine.swift:658-668): UNKNOWN is never
“phone gone / not found / missing” in any surface** — pill, status,
announcement, menu. Forbidden phrases for UNKNOWN: `not found`, `missing`,
`gone`, `absent`. Current violation: announcement `UI.swift:153` says “phone
did not answer” for _both_ warning causes, while the status line correctly
splits them (`UI.swift:431-433`). Fix the announcement to match.

| Engine state    | Phone evidence          | SEE (pill / line 1 / phone line)                                                                       | DO                                                                                         |
| --------------- | ----------------------- | ------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------ |
| idle            | FOUND (last check)      | `ARMED` / `Protected — siren on` / `Phone nearby — 09:41`                                              | Nothing. Close lid normally.                                                               |
| idle            | never checked           | `UNVERIFIED` orange / `Not verified yet` / `No check yet — tap Test page` (`UI.swift:440`)             | Tap **Test page** with phone beside Mac.                                                   |
| idle            | UNKNOWN                 | `CAN'T CHECK` orange / `Couldn't check phone` / `Couldn't check — 09:41 (Bluetooth?)` (`UI.swift:442`) | Turn Mac Bluetooth on, pair, **Test page**. Never read as safe, never as stolen.           |
| idle            | not enrolled            | `SET UP` orange / `Set up phone — enroll in Settings` (`UI.swift:438`)                                 | Open Settings → Phone → Enroll.                                                            |
| idle, snoozed   | any (stale)             | `SNOOZED` grey / `Snoozed until 23:42 — protection off` (`UI.swift:436`)                               | **Cancel snooze** to re-arm now, or wait.                                                  |
| idle, not armed | any                     | `NOT ARMED` grey / `Protection off` / phone line greyed with its age                                   | **Turn protection on** (primary button).                                                   |
| checking        | in flight               | `ARMED` / `Checking phone…` (`UI.swift:404`)                                                           | Nothing; reopening lid cancels (Lidvero-design §5).                                            |
| warning         | NOT_FOUND               | `WARNING` orange / `Phone didn't answer — unlock to cancel if this is you`                             | Unlock Mac to cancel, or check bag/phone. Siren in ~10 s.                                  |
| warning         | UNKNOWN + siren policy  | `WARNING` / `Couldn't check phone — not “missing”. Unlock to cancel.` (`UI.swift:432`)                 | Unlock to cancel; fix Bluetooth after.                                                     |
| alarming        | NOT_FOUND/UNKNOWN/panic | `ALARMING` red / `Alarming — unlock the Mac to stop` (`UI.swift:429`)                                  | Unlock Mac. The popover offers no “stop” button — unlock is the mechanism (Lidvero-design §5). |
| recovering      | episode over            | `ARMED`/`OFF` per arm state / `Restoring sound…` (`UI.swift:407`)                                      | Nothing. Do not animate as alarm.                                                          |

Menu-bar surface (`UIController.refresh`, `UI.swift:150-195`): tint + fill
today (`UI.swift:177-182`); a11y labels already honest (`UI.swift:184-192`).
Sighted glance needs words — §6 #6.

## 3. Wireframes (60–72 cols; copy is exact)

### 3a. Dashboard — normal (protected, phone nearby)

```
+------------------------------------------------------------------+
| [shield.fill] Lidvero                                [   ARMED   ]   |
| Protected — siren on                                             |
| Phone nearby — last check 09:41, answered                        |
| Phone alerts: Sent · Telegram                                    |
|------------------------------------------------------------------|
| [ Turn protection off                         ] [ Snooze     ]   |
| [ Test page ]                                                    |
| Settings…   Log…                                                 |
+------------------------------------------------------------------+
```

### 3b. Dashboard — alarming

```
+------------------------------------------------------------------+
| [shield.fill] Lidvero                              [  ALARMING  ]   |
| Alarming — unlock the Mac to stop                                |
| Phone didn't answer — 09:41                                      |
| Phone alerts: Sent · Telegram                                    |
|------------------------------------------------------------------|
| Unlock the Mac to stop. Sound alarm is off while alarming.       |
|                                                                  |
| Settings…   Log…                                                 |
+------------------------------------------------------------------+
```

### 3c. Dashboard — phone didn't answer (warning, “check it”)

```
+------------------------------------------------------------------+
| [shield.fill] Lidvero                              [  WARNING   ]   |
| Phone didn't answer — unlock to cancel if this is you            |
| Check your bag and double-check Bluetooth on the phone.          |
| Phone alerts: Sent · Telegram                                    |
|------------------------------------------------------------------|
| Unlocking the Mac cancels. Siren in a few seconds if you don't.  |
|                                                                  |
| Settings…   Log…                                                 |
+------------------------------------------------------------------+
```

For the UNKNOWN twin of 3c every noun changes: pill `CAN'T CHECK`, line 1
`Couldn't check the phone — this is not “phone missing”`, line 2
`Turn Bluetooth on, then tap Test page.`

### 3d. Settings window (full-height scroll, System Settings grouping)

```
+------------------------------------------------------------------+
| Phone                                                            |
|  Bluetooth address  [ aa-bb-cc-dd-ee-ff          ] [Enroll]      |
|  On the S24: Settings > About phone > Status information.        |
|  Enrolled — 5/5 pages answered.                                  |
| Protection                                                       |
|  Alarm mode            [ Siren enabled          v ]              |
|  Launch at login       (o)---------  On                         |
|  Check on lid open     (o)---------  On                         |
|  Check when power unplugs (o)-------  On                         |
|  Siren also on UNKNOWN ( )---------  Off   Chime only on UNKNOWN  |
|  Confirm phone again before siren (o)-  On                         |
|  Screen lock: Immediately required for unlock-to-cancel.         |
| Alerts                                                           |
|  [x] Telegram   [ ] ntfy   [ ] Email                             |
|  Bot token [ saved in Keychain — leave blank to keep ]           |
|  Chat ID   [ 123456789                                   ]         |
|  [ Test notify ]  Last verified: 09:38                            |
| Recording                                                        |
|  Off by default. On an incident the last minutes are sent to     |
|  your Telegram chat. macOS shows the mic indicator.              |
|  Record ambient audio  ( )---------  Off                         |
|  Keep last             [ 3 minutes                v ]              |
|  Microphone access: Not asked yet                                |
|  [ Request microphone access ]                                   |
| Extra checks                                                     |
|  A positive here can mask a theft on the same Wi-Fi. Leave off.  |
|  Check phone over Wi-Fi (ICMP)  ( )-----  Off                    |
|  Phone IP address(es)  [ 192.168.1.42                      ]       |
|  Check phone over USB (plugged in) ( )----  Off                  |
| Advanced                                                         |
|  Page retries [ 3 ]  Page timeout [ 5 s ]  Warning [ 10 s ]      |
|  Max siren [ 180 s ]  Battery floor [ 10 % ]  Idle guard [ 0 min ]|
|  Siren sound: Built-in two-tone   [ Choose… ] [ Use built-in ]   |
+------------------------------------------------------------------+
| [error slot — always reserved]               [Cancel] [ Save ]   |
+------------------------------------------------------------------+
```

Footer is **outside** the scroll (see §4): Cancel/Save never scroll away.

## 4. Settings information architecture

Today: one flat column (`buildView`, `UI.swift:632-766`) — Phone enrollment
`:640`, then _everything_ under “Protection” `:650-696` (mode, siren, five
toggles, six numeric fields, recording+mic+privacy), Phone notification
`:699`, Extra checks `:737`. Proposed order (ownership frequency, then risk):

| Group            | Contents (move, don't rename settings)                                                                                                                                                                                | Why here                                                                                                                         |
| ---------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------- |
| **Phone**        | address field + Enroll (`UI.swift:641-647`), enrolled status                                                                                                                                                          | First-run task; `Enroll` applies immediately, all else on Save — keep that asymmetry documented (`:647`).                        |
| **Protection**   | `modePopup` (`:652`), launch-at-login (`:667`), lid-open (`:665`), power-unplug (`:671`), UNKNOWN-siren (`:663`), confirm-before-siren (`:669`), screen-lock read-only row (new; today dashboard-only `UI.swift:444`) | Everyday arm behaviour + the one fault whose fix lives outside Lidvero.                                                              |
| **Alerts**       | three method checkboxes + per-method fields (`:701-734`), guidance (`:878-896`), **Test notify button lives here**, last-verified time                                                                                | Delivery is configured and verified in one place.                                                                                |
| **Recording**    | toggle, keep-last popup, mic status/request, privacy text (`:684-696`)                                                                                                                                                | **Own group, privacy first.** Burying opt-in mic→Telegram exfiltration inside “Protection” is the worst placement in the window. |
| **Extra checks** | LAN/USB toggles + IPs + masking warning (`:739-750`)                                                                                                                                                                  | Optional, risky, default OFF (Lidvero-design §3) — below Recording, above Advanced.                                                  |
| **Advanced**     | retries/timeout/warning/alarm/battery/idle-guard numerics (`:678-683`), custom siren picker (`:659-662`), SMTP host/port (`:722-723`)                                                                                 | Rarely touched; bounded fields (`parseInt` ranges `UI.swift:980-986`) suit popovers/steppers better than free text.              |

Toggle vs field: binary settings → `NSSwitch` rows (HIG System Settings;
today all are `NSButton(checkboxWithTitle:)` `:663-672,684,742,749`, and
notify methods `:701-706` stay checkboxes — multi-select, not switches).
Bounded choices → popup (alarm mode, recording minutes already popups
`:652,687`). Free text only where the value is genuinely free (BT address,
IPs, Chat ID, credentials). **Sticky footer:** Cancel/Save (`UI.swift:
756-760`) currently sit at y=14 _inside_ the 1378pt document — they scroll
away. Move them to a fixed footer bar below the scroll view; `Esc`=Cancel,
Return=Save (Save already has `keyEquivalent "\r"`, `:759`; add `Esc`).

## 5. Interaction details

- **Primary button (one only):** the arm toggle. Today it is first responder
  (`UI.swift:380 makeFirstResponder(armButton)`) but visually identical to
  seven siblings (`UI.swift:369-372`). Make it the sole default/prominent
  button; title stays snooze-aware (`Snoozed — tap to arm`, `:493`) and its
  width must be intrinsic — fixed 116pt clips that title (spec V-14).
- **Silence must be one tap:** Snooze sits beside the primary (`UI.swift:
371`). While snoozed its title becomes **Cancel snooze** and it calls
  `armNow()` — today `snooze()` (`UI.swift:516`) _extends_ another 60 min
  silently and the button never updates. Disarm copy must disclose engine
  truth: `disarmNow()` sets a 60-min snooze (Engine.swift:1554-1564), so the
  button reads “Turn off for 60 min”, not “Turn protection off”.
- **Panic must be hard:** “Sound alarm” (`UI.swift:370`) is a 66pt plain
  button 4pt from Snooze, one tap to `panicNow()` (`UI.swift:515`,
  Engine.swift:1495). Separate it below a separator, require an `NSAlert`
  (default = Cancel), disable it in warning/alarming (engine already no-ops,
  Engine.swift:1497). Manual panic is a _test_ — real alarms are automatic —
  so friction costs nothing. Same `NSAlert` for Quit (`UI.swift:367,532`);
  better: remove Quit from the popover entirely (it exists in the right-click
  menu, `UI.swift:222`, which must get the same snooze-aware arm title —
  today menu `:216` and popover `:493` disagree when snoozed, spec V-30).
- **Tests:** “Test page” (radio) stays on the dashboard; “Test notify”
  (delivery) moves to Settings→Alerts beside its fields. Two identical
  buttons, two different truths — separating them is the fix.
- **Small screens:** popover drops from 9 rows/8 buttons to 4 lines/3 actions
  (~300pt tall vs 458, `UI.swift:297`). Settings first viewport at the 520pt
  minimum (`UI.swift:596`) must show Phone + Protection complete; Alerts
  header visible. Recording/Extra/Advanced below the fold is acceptable —
  they are opt-in.
- **Animation:** keep Reduce-Motion gating (`UI.swift:80`); kill the shield
  pop + pill-fill animations (`UI.swift:470-489`) in warning/alarming — motion
  must never compete with a siren.

## 6. The 10 highest-impact changes, ranked

| #   | Change (where)                                                                                                                                                                                                                                                                                 | Why                                                                                                     | Effort | Risk if wrong                                                                                                                                |
| --- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------- | ------ | -------------------------------------------------------------------------------------------------------------------------------------------- |
| 1   | **One protection sentence + phone line; cut 9 rows to 4 lines** (§1) on `statusLabel`/`pill` (`UI.swift:322,340-344`), demote screen-lock to caption (`:444`). Copy: “Protected” must not claim Gate B — use `Armed — siren on` not `Protected` until selector-12 is proven (Competitors #12). | The 2-second read. Today it takes pill+sentence+9-row scan.                                             | M      | Hiding diagnostics owners use — mitigated: RSSI/counts/alarms remain in Log.                                                                 |
| 2   | **UNKNOWN honesty everywhere:** split announcement at `UI.swift:153` to mirror `:431-433`; pill `CAN'T CHECK`; phone line “(Bluetooth?)”. Lint forbidden phrases for UNKNOWN.                                                                                                                  | Lidvero-design §2's core guarantee; today the ears hear “phone did not answer” for a BT-off Mac.            | S      | Over-warning on BT flakes — copy says “couldn't check”, not alarm language.                                                                  |
| 3   | **Snooze visible + undo:** pill/status/menu show `snoozedUntilText` (`UI.swift:70-76,436`); Snooze→“Cancel snooze” (`:516`); disarm label “Turn off for 60 min”; menu parity (`:211,216` vs `:493`).                                                                                           | A 60-min unprotected window is currently invisible (usability-risk Persona 4, Critical).                | S      | Owners surprised protection resumes — that surprise is the point; announce expiry (`UI.swift:167-168` exists for VoiceOver, extend to pill). |
| 4   | **Confirm + separate panic and Quit; remove Quit from popover** (`UI.swift:367,370,515,532`). `NSAlert`, safe default.                                                                                                                                                                         | One tired tap = full-volume siren or silent death of protection (clean Quit is not relaunched, README). | S      | Confirm slows a _real_ manual panic — acceptable: real alarms are automatic.                                                                 |
| 5   | **Sticky Settings footer + regroup IA** (§4): footer out of document (`UI.swift:756-760`), Recording/Advanced split (`:684-696,678-683`).                                                                                                                                                      | Save/Escape must always be reachable; privacy settings must not hide inside Protection.                 | M      | Layout rework regressions — fields move verbatim, settings keys unchanged.                                                                   |
| 6   | **Words in the menu bar:** dynamic title/tooltip in `UIController.refresh` (`UI.swift:132-133` static today): e.g. `Lidvero` armed, `Lidvero off`, `Lidvero !` warning, `Lidvero ALARM`. Amend DESIGN-SPEC §4.2 explicitly.                                                                                    | Café glance + colour-blind read are the same fix; fill/tint alone fails both.                           | S      | Menu-bar width churn — keep ≤4 extra chars; a11y labels (`:184-192`) unchanged.                                                              |
| 7   | **Alerts-failing outranks “Protected”:** status branch from `notifyStatus` (`UI.swift:418`); stop discarding `ok` in `testNotify` (`UI.swift:527 _ = ok`) — red + timestamped result; humanise queue strings.                                                                                  | Today a failed Telegram test renders in the quietest text under a green pill.                           | S      | Alert fatigue if transient — only persistent/test failures surface.                                                                          |
| 8   | **A11y labels for pill/status; cause-accurate announcements** for arm/snooze/UNKNOWN-finish (`postAnnouncement` calls `:150-176` cover only warning/alarming + edges; `setText` `:281-285` sets no label).                                                                                     | VoiceOver owners currently get silence for most transitions.                                            | S      | Announcement chatter — keep edge-triggered as today.                                                                                         |
| 9   | **Pill to spec:** `isBezeled=false`, drop `cornerRadius` layer (`UI.swift:314-320`) _or_ amend spec to ratify rounded pill — pick one, delete the other claim.                                                                                                                                 | Two normative docs currently contradict the shipped control.                                            | S      | Cosmetic only.                                                                                                                               |
| 10  | **Intrinsic button widths + ≥8pt gaps, 28pt height** (`UI.swift:357-373` hardcoded 92/84/64/54/116/66/54/64 at 26pt).                                                                                                                                                                          | Clipped snooze title; 4pt gaps invite mis-taps (§5).                                                    | S      | Row reflow on dynamic titles — recompute on title change (`:494`).                                                                           |

## 7. Deliberately NOT do

- **No threat levels, scores, gauges, or “confidence %”.** RSSI is a band
  word (`weak/okay/strong`), never a fabricated percentage — CoconutBattery's
  % works only because both its numbers are measured (Competitors §5).
- **No red-alert aesthetics.** Red is reserved for ALARMING pill + real
  errors (existing `statusTintColor`, `UI.swift:92-100`). Panic button stays
  neutral; no red bezels, no flashing.
- **No second accent colour.** System colours only (spec §1.1 tokens);
  Figma `#0071E3` accent and Stitch hexes stay in Figma/web.
- **No animation competing with the siren:** no shield pop/pill pulse in
  warning/alarming; Reduce Motion already gates all of it (`UI.swift:80`).
- **No gamification, streaks, badges, or celebratory states.** “Phone found
  9/10” is a fact for the Log, not a score to chase.
- **No nagging onboarding.** Setup hint appears only when setup is incomplete
  (`UI.swift:492`); no first-run modal tour, no daily “check your settings”.
- **No icon-tile button rows, telemetry cards, or fake phone battery**
  (Stitch inventions; Lidvero has no phone-battery source). Text buttons are the
  HIG standard for popovers.
- **No new menu-bar encodings beyond words:** no badge counts/exclamations
  glued to the shield (spec §1.2) beyond the §6 #6 short word.

## 8. Open questions (≤5, with recommended defaults)

1. **Menu-bar words vs spec's constant `Lidvero`?** _Default: adopt §6 #6_ —
   `Lidvero` / `Lidvero off` / `Lidvero !` / `Lidvero ALARM`, amend spec §4.2 in the same
   commit. If rejected, the popover changes (#1) still stand alone.
2. **Does “disarm” remain a 60-min snooze** (Engine.swift:1554)? _Default:
   yes for now_, labelled honestly as “Turn off for 60 min” (§5 #3). A true
   indefinite disarm is an engine decision, not a UI one.
3. **Keep manual “Sound alarm” in the popover at all?** _Default: keep,
   separated + confirmed + disabled while alarming_ (§5). Removing it is one
   line if the owner prefers zero manual siren.
4. **RSSI: band word or hide entirely?** _Default: band word in the phone
   line_ (`weak/okay/strong`, thresholds from existing `lastRSSI` values);
   raw dBm to Log only. Hide entirely if thresholds feel arbitrary.
5. **Switches (`NSSwitch`) or keep checkboxes in Settings?** _Default:
   switches for binary settings, checkboxes only for multi-select notify
   methods_ (§4) — matches System Settings. Visual-only change; no keys move.
