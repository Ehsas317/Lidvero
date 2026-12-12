# BAT — ChatGPT UI/UX critique (AppKit)

> Agent 1 of 10 (ChatGPT UI/UX). Read-only on code. This is the **only**
> repo file written by this agent.
>
> Provenance: ChatGPT conversation **“BAT UI UX critique and redesign”**,
> `https://chatgpt.com/c/6b1d64b8-7e30-83ee-9b95-5024393f735c`, requested
> 2026-12-12 via ego-browser (new task space 11, finished `keep: []`),
> account shown as signed-in Free (“ehsas”). No login blocker.
>
> Prompt basis (parent-supplied description, **not** a fresh code audit by
> this agent): native Swift **AppKit, no SwiftUI** macOS menu-bar anti-theft
> app; popover dashboard with shield icon, status pill, rows
> phone/lid/battery/last result/arm state, buttons
> Test page/Settings/Log/Quit + Arm toggle/Sound alarm/Snooze/Test notify;
> Settings window with protection toggles, phone Bluetooth address +
> retries, notify method None/ntfy/Telegram/Email with conditional fields;
> Log window. Wanted: SIMPLE AESTHETIC, production-ready, trustworthy in
> 2 seconds, usable by a non-technical owner in a hurry/panic.

## How to read this file

- Sections marked **VERBATIM — ChatGPT** are quoted from the reply above
  (table layout re-flowed from ChatGPT’s rendered tables into Markdown;
  wording preserved). Line-break artefact blanks from extraction removed.
- Sections marked **Synthesis (this agent)** are my ranking/judgement.
  They are **not** ChatGPT quotes — do not cite them as such.
- ⚠ marks are synthesis caveats, e.g. where ChatGPT’s concept depends on
  engine/macOS behaviour BAT may not actually have.

---

## 1. Executive synthesis (this agent)

ChatGPT’s central move is one sentence: stop showing five telemetry facts
and synthesise them into **one protection sentence** the owner can trust in
2 seconds — without ever turning `connected`, `configured`, or `unknown`
into false reassurance.

Highest-value, cheapest wins for BAT:

1. Replace the status pill with a sentence headline (“Your Mac is
   protected” / “Protection is off” / …) + one explanatory line.
2. Split three concepts the current UI conflates: Bluetooth _connected_,
   phone _check result_ (reachable / not reachable / **unknown**), and
   overall _protection armed-and-able_.
3. One obvious primary action in the popover (“Find my phone”); demote
   Quit, remove routine “Sound alarm”, confirm before disarming.
4. Dedicated panic/countdown surface where **Cancel alarm ≠ Snooze ≠
   close-window** — ⚠ visibility when the lid is closed / Mac asleep or
   locked is an engine/OS question ChatGPT could not settle.
5. Hide Bluetooth address + retries under Advanced; rename Log → Activity
   with plain-language events, raw detail behind a disclosure.

Everything below is AppKit-only (NSPopover/NSStackView/NSAlert/NSWindow/
NSTableView/NSPopUpButton/NSSecureTextField/SF Symbols) — no SwiftUI, no
web view — as ChatGPT was instructed.

---

## 2. VERBATIM — ChatGPT: direction + critique (§1 of its reply)

> **Design direction: Calm, protective, unmistakable**
>
> Core recommendation: Stop designing BAT as a Bluetooth monitoring
> dashboard. Design it as a personal security control panel.
>
> The owner should not need to understand Bluetooth, connection states,
> retries, notification transports, or detection logic. They need answers
> to three questions:
>
> Is my Mac protected?
>
> Can my phone be reached?
>
> What should I do right now?
>
> The interface should communicate those answers in approximately two
> seconds.
>
> My recommended aesthetic is Apple's own native utility design language:
> restrained, spacious, typographic, neutral surfaces, SF Symbols, minimal
> accent colors, and strong semantic labels.
>
> No decorative gradients, excessive cards, dashboards full of metrics, or
> technical terminology.

> The fundamental problem — The current interface appears to prioritize
> system telemetry over owner decisions. … These are five separate facts.
> The owner has to interpret them and mentally determine whether
> protection is working. That is unnecessary cognitive work. Instead, BAT
> should synthesize those facts into one understandable statement: **Your
> Mac is protected.** Then provide the supporting details underneath.

Current-popover problem table (verbatim content):

| Current element | Problem                                                                | Recommendation                             |
| --------------- | ---------------------------------------------------------------------- | ------------------------------------------ |
| Status pill     | Too little context; status might be technically correct but misleading | Use a sentence describing protection       |
| Phone connected | Bluetooth connection doesn't necessarily mean phone paging works       | Show last successful phone check           |
| Lid open/closed | Low-value information during normal use                                | Demote to secondary information            |
| Battery %       | Useful, but not central to theft protection                            | Show low-battery warnings only prominently |
| Last result     | Ambiguous: result of what?                                             | Rename to Last phone check                 |
| Arm state       | Important, but easily lost among rows                                  | Make protection state the visual anchor    |
| Test page       | Technical wording                                                      | Rename to Find my phone                    |
| Sound alarm     | Potentially dangerous if accidentally triggered                        | Separate from routine controls             |
| Snooze          | Ambiguous duration and consequence                                     | Explain exactly what snoozing changes      |
| Test notify     | Technical wording                                                      | Rename to Send test notification           |
| Quit            | Dangerous to make equally prominent as protection controls             | Move to a subdued bottom menu              |

> The biggest conceptual issue: connected ≠ protected
>
> A Bluetooth-connected phone does not necessarily mean BAT can
> successfully page it. These must be separate concepts: Bluetooth
> connection: Is the phone connected? Phone check: Did the phone respond
> to the paging test? Protection: Is BAT armed and able to perform its
> intended protection workflow?
>
> Never display a reassuring green status merely because Bluetooth reports
> connected. Similarly, UNKNOWN must never be translated into Phone lost.

Settings critique (verbatim points):

> Problems: The user has to understand notification transports. They may
> not know what ntfy or Telegram is. A Bluetooth MAC address field is not
> a normal consumer setting. Retry counts are implementation details, not
> owner decisions. Multiple conditional forms can make the window jump
> around. There is no clear distinction between a configured notification
> method and a successfully tested notification method.
>
> Recommendation: Separate everyday settings from advanced setup. Keep
> transport details behind an explicit selection and explain the outcome
> in ordinary language.

Log critique (verbatim points):

> A plain log list is an engineering interface. … They care about: What
> happened? When? Was I notified? Is anything wrong? Do I need to do
> something? Make the default log a readable event history. Keep raw
> diagnostic details available as an optional secondary view.

---

## 3. VERBATIM — ChatGPT: improved popover layout (§2)

> BAT / MAC PROTECTION / **Your Mac is protected** / Protection is armed.
> Your phone check is ready. / ARMED / Protection status / Phone — Ready ·
> Last check successful (READY) / Mac battery — 78% remaining / Last phone
> check — Today, 8:32 PM / Actions: Find my phone / Protection: ON / Test
> notification / Settings / Activity / Quit BAT
>
> Conceptual layout, not a custom-rendered implementation. Build with
> native NSStackView, NSView, NSButton and NSTextField.

Headline states + explanatory sentence (verbatim):

| Condition                | Exact headline                   |
| ------------------------ | -------------------------------- |
| Armed, ready             | Your Mac is protected            |
| Disarmed                 | Protection is off                |
| Armed, phone unavailable | Phone connection needs attention |
| Unknown phone status     | Phone status is unknown          |
| Low battery              | Your Mac battery is low          |
| Internal error           | Protection needs attention       |

> Examples: Protection is armed. Your phone check is ready. / Protection
> is off. Arm BAT before leaving your Mac. / BAT could not confirm that
> your phone is reachable. / BAT cannot currently verify your phone's
> status. Never use a vague All systems normal.

Structure (verbatim order):

- **A. Header** — `BAT` + small `MAC PROTECTION`. “Keep this compact.
  Don't waste vertical space on branding.”
- **B. Primary protection status** — “the most visually prominent section”
  (states above).
- **C. Protection status rows — Three rows maximum.** Phone — Ready / Not
  reachable / Unknown; Mac battery — 78% remaining / Low; Last phone check
  — Today, 8:32 PM / Never checked. “Remove Lid from the normal dashboard.
  Lid state should appear when relevant, especially during an active
  protection event.”
- **D. Primary action** — `Find my phone`. “It should initiate a deliberate
  phone-page test, not trigger the theft siren.”
- **E. Protection toggle** — “standard native switch or checkbox”. On
  disarming, confirmation: **Turn off protection?** / “Your Mac will no
  longer respond to a lid-close protection event.” Buttons: `Keep
protection on` / `Turn off protection`.
- **F. Secondary actions** — Test notification · Settings · Activity
- **G. Footer** — Quit BAT, “small, low-emphasis”.

> Remove from the main dashboard: Retry counts. Bluetooth address. Raw
> last result. Separate Lid open/closed row. Direct Sound alarm button.
> The alarm is an emergency action, not a routine dashboard action. It
> deserves a dedicated interaction with safeguards.

⚠ Synthesis: ChatGPT says “native switch or checkbox” — BAT must pick one
(AppKit `NSSwitch` availability/deployment target to confirm; a checkbox
button is the safer legacy-compatible choice). It does not specify popover
size, dismissal, or keyboard focus — those remain BAT’s to decide.

---

## 4. VERBATIM — ChatGPT: Settings grouping (§3)

> Use one vertically scrollable native NSWindow, preferably approximately
> 520–580 points wide. Avoid tabs initially. Four clearly separated groups
> are easier to understand.

**Group 1 — Protection.** Heading `Protection`:

| Setting              | Control                        | Help text                                                                          |
| -------------------- | ------------------------------ | ---------------------------------------------------------------------------------- |
| Enable protection    | Checkbox                       | BAT watches for your Mac's lid-close protection event while protection is enabled. |
| Play local alarm     | Checkbox                       | BAT plays a loud alarm on your Mac when the confirmed alarm condition occurs.      |
| Confirm before alarm | Checkbox, preferably mandatory | BAT asks for confirmation before sounding the alarm.                               |

> Do not expose internal detection thresholds here. Do not allow disabling
> a critical safety confirmation without an explicit advanced warning, if
> the underlying design permits that choice at all.

**Group 2 — Your phone.** Heading `Phone connection`:

| Setting             | Control                 | Help text                                                           |
| ------------------- | ----------------------- | ------------------------------------------------------------------- |
| Paired phone        | Read-only status        | Shows whether BAT can currently communicate with your paired phone. |
| Phone address       | Advanced editable field | This address identifies your phone for Bluetooth communication.     |
| Connection attempts | Advanced popup          | Choose how many times BAT should retry an unsuccessful phone check. |

> Bluetooth address: major UX recommendation — Do not put an editable MAC
> address field in the primary settings view. … Recommended default:
> Paired phone / Samsung phone / Configured / “BAT uses your paired phone
> for protection checks.” + `Advanced Bluetooth settings` disclosure → …
> “Only change this if you know the correct address for your phone.” Add a
> Copy address button. Ideally, the first-run setup should discover or
> retrieve the address through an appropriate supported pairing workflow,
> rather than asking the owner to type it. **Important: Do not promise
> automatic Bluetooth discovery if the underlying implementation
> deliberately uses a fixed address and does not support it.**

**Group 3 — Phone notifications.** Heading `Emergency notifications`.
First ask: `How should BAT notify you?` Options with one plain description
each (verbatim): None → “BAT will not send a remote notification.” ntfy →
“Receive a notification through the ntfy app on your phone.” Telegram →
“Receive a message through a Telegram bot.” Email → “Receive an email when
BAT sends an alert.” Control: `NSPopUpButton` or radio-style selection.
“Only show the selected method's fields. Use a stable-height form where
practical…” Fields: ntfy (Topic name; Server address “only if
configurable”; help “Enter the topic configured in your ntfy app.”),
Telegram (Bot token, Chat ID; help “Enter the bot details used to deliver
alerts to your Telegram account.”), Email (Recipient email, SMTP server,
Port, Username, Password, Security setting; help “Enter the email server
details used to send your alerts.”).

> Use SecureTextField for credentials. Never display tokens or passwords in
> plain text after saving. … `Send test notification` … After success:
> Test notification sent successfully. Ideally distinguish between accepted
> by the sending service and actually delivered to the phone. Don't claim
> delivery if only the SMTP or API request succeeded.

**Group 4 — Advanced.** Collapsed by default: Bluetooth address override,
retry count, diagnostic logging options, version, support information,
reset configuration. Help: “These settings affect how BAT communicates
with your phone and handles diagnostic information.” “Do not put Quit, log
clearing, or destructive actions beside everyday protection controls.”

---

## 5. VERBATIM — ChatGPT: first-run onboarding (§4)

> The first-run experience should be a small native wizard… Use an NSWindow
> with a central content area and bottom navigation buttons. Four steps
> are enough.

| Step                   | Headline                     | Body (one line)                                                                                                                                                                                                                 | Primary button                                            |
| ---------------------- | ---------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------- |
| 1 Introduce protection | Protect your Mac             | BAT helps protect your Mac by checking your paired phone when its protection event occurs. _(ChatGPT also gave a variant: “BAT watches for your configured lid-close protection event and can attempt to contact your phone.”)_ | Get started                                               |
| 2 Connect your phone   | Set up your phone            | BAT uses your paired phone to check whether it can be reached during a protection event.                                                                                                                                        | Continue (secondary: I need help)                         |
| 3 Choose notifications | Choose how to receive alerts | If BAT detects a confirmed protection event, it can send an alert using your chosen notification method.                                                                                                                        | Save notification settings (secondary: Set this up later) |
| 4 Test your setup      | Let's test your protection   | Check that BAT can reach your phone and send a test notification before you rely on it.                                                                                                                                         | Run tests                                                 |

Step 2 detail: “Show: Phone setup status. Bluetooth address, if it must be
supplied. Clear pairing instructions. … Do not ask the owner to enter a
Bluetooth address without explaining exactly where it comes from.”
Step 4 rows: `Phone check — Not tested / Passed / Needs attention`;
`Notification test — Not tested / Passed / Needs attention / Skipped`.
Success state (verbatim):

> You're ready to go / Your phone check succeeded and your notification
> test was accepted. / SETUP COMPLETE / Turn on protection

> Do not mark setup successful merely because configuration fields were
> saved. A successful test should mean the actual phone check succeeded
> and the selected notification service accepted its test request.

Permissions wording (verbatim):

> Allow BAT to send notifications? / BAT uses notifications to let you know
> when a protection event needs your attention. / Button: Allow
> notifications
>
> If denied: Notifications are disabled. BAT can still run, but macOS
> alerts will not appear.
>
> BAT needs Bluetooth access to communicate with your paired phone. /
> Button: Allow Bluetooth access

⚠ Synthesis: pick **one** Step-1 body (ChatGPT gave two). Also confirm
which permissions BAT actually triggers (local notifications? Bluetooth
usage description?) before copying this wording — do not show a pre-prompt
for a permission the OS flow doesn’t use.

---

## 6. VERBATIM — ChatGPT: panic-moment UX (§5)

> This is BAT's most important interface. A panic interface must prioritize
> comprehension, not visual elegance.

**Scenario A — Lid closed** (verbatim messages): `Checking your phone` /
“BAT is trying to reach your paired phone.” · `Phone responded` / “Your
phone responded to the check.” · `Phone not reachable` / “BAT could not
reach your phone.” · `Status unknown` / “BAT could not determine whether
your phone is nearby.” “Never equate a failed check with proof of theft.”
“Do not automatically interpret UNKNOWN as theft or absence.” “The normal
dashboard should not be the primary communication surface here. If BAT is
able to present a notification or other permitted interface, use concise
status messaging.”

**Scenario B — Siren imminent** (verbatim surface):

> BAT · PROTECTION ALERT / **Alarm will sound soon** / `00:10` / Confirm
> whether this is an authorized situation before the countdown ends. /
> Phone status: Unknown — no confirmed response / **[Cancel alarm]** /
> Cancel this alarm without disabling future protection.

Must-be-impossible-to-miss (verbatim list): a large headline; a visible
countdown; a single obvious cancel action; an explicit explanation of what
cancellation does; an audible/visual warning where technically
appropriate. “Do not use a tiny notification with a dismiss button. Do not
use a color-only warning.” Countdown copy: `Alarm will sound in 10
seconds` — avoid “Alert pending”, “Threat detected”, “Confirmation
required” (“vague or unnecessarily frightening”).

Actions (verbatim semantics):

> Primary: Cancel alarm. Secondary: Snooze protection. These must have
> different meanings. Cancel alarm: stops the imminent siren but leaves
> future protection enabled. Snooze protection: temporarily suspends the
> specified protection behavior for a clearly stated duration. … Pause
> protection? / Protection will be paused for 10 minutes. BAT will resume
> automatically afterward. Buttons: Keep protection on / Pause for 10
> minutes. **Only offer snooze if the underlying detection state machine
> can safely implement it.**

> Do not make the countdown window's close button equivalent to
> cancellation. Likewise, clicking outside the window must not silently
> cancel the alarm.

After the alarm (verbatim): `Alarm stopped` / “The alarm has stopped.
Protection is still on.” Show why it sounded, whether the phone responded,
whether a notification was sent, current protection state. Actions: `View
activity` / `Dismiss`. “Never leave the user wondering whether BAT is
still protecting the Mac.”

⚠ Synthesis — load-bearing unknown: with the lid closed the Mac may be
asleep/locked and **no window may be visible or clickable at all**
(ChatGPT hedges with “when/if BAT is able to present…”). Before building
this panel, BAT must verify on real hardware: does the countdown surface
appear with lid closed, screen locked, and on battery vs. AC? If not, the
honest panic copy is the notification/phone-side path + post-event
“Alarm stopped / still protected” state — do not ship a cancel button that
cannot be reached.

---

## 7. VERBATIM — ChatGPT: status without colour alone (§6)

> Every important state should have: An SF Symbol. A plain-language label.
> A consistent visual treatment. A short explanation where needed.

| State                  | SF Symbol                    | Text                | Treatment                         |
| ---------------------- | ---------------------------- | ------------------- | --------------------------------- |
| Armed                  | shield.checkered             | Armed               | Shield + solid label              |
| Disarmed               | shield.slash                 | Protection off      | Slashed shield + explicit text    |
| Phone lost/unreachable | smartphone + exclamationmark | Phone not reachable | Warning symbol + explanatory text |
| Lid closed             | laptopcomputer               | Lid closed          | Laptop symbol + event label       |
| Low battery            | battery.25                   | Low battery         | Battery symbol + percentage       |
| Error                  | exclamationmark.triangle     | Needs attention     | Warning triangle + explanation    |

> One important correction: use Phone not reachable, not Phone lost. BAT
> cannot establish that the phone has physically been lost or stolen.

Menu-bar states (verbatim): Armed → Normal shield + `ARMED`; Disarmed →
Slashed shield + `OFF`; Needs attention → Shield with warning indicator +
`WARNING`; Protection error → Shield with error indicator + `ERROR`.
Tooltip example: “BAT — Armed. Phone check ready.” Implementation notes:
template SF Symbols, monochrome where possible, “Do not depend on
red/green”, no animation for ordinary changes. Precedence (verbatim
order): active alarm/countdown → critical protection error → protection
unavailable → phone status requires attention → low battery → normal
armed → disarmed; keep secondary conditions visible inside the popover.

⚠ Synthesis: verify every symbol name exists at BAT’s deployment target
(`shield.checkered` in particular — do not ship a blank icon if it doesn’t
resolve). ⚠ Menu-bar `NSStatusItem` text (`ARMED`/`WARNING`) eats menu-bar
width on crowded bars — prototype icon-only + tooltip vs. icon+short text
before committing; ChatGPT proposes text but does not address width.

---

## 8. VERBATIM — ChatGPT: Log → Activity (§7)

> Rename Log to Activity. … A non-technical owner understands activity.
> They don't necessarily understand logs.

Default view (verbatim example): `Activity` / `BAT HISTORY` / `TODAY` /
Latest first / “Protection enabled — Today, 8:15 PM — BAT protection was
turned on.” / “Phone check successful — Today, 8:14 PM — Your paired phone
responded.” / “Test notification accepted — Today, 8:12 PM — Your
notification service accepted the test.” / `Recent activity` / `View
technical details`.

Event mapping (verbatim): `ARM_ENABLED`→Protection enabled ·
`ARM_DISABLED`→Protection turned off · `PAGE_SUCCESS`→Phone check
successful · `PAGE_FAILED`→Phone not reachable · `PAGE_UNKNOWN`→Phone
status unknown · `LID_CLOSED`→Mac lid closed · `ALARM_STARTED`→Alarm
started · `ALARM_CANCELLED`→Alarm cancelled · `NOTIFY_SENT`→Notification
accepted · `NOTIFY_FAILED`→Notification failed · `LOW_BATTERY`→Mac battery
low · `INTERNAL_ERROR`→BAT needs attention. “Never turn unknown results
into failed results.”

Empty state (verbatim): `No activity yet` / “BAT will show protection
checks, alerts and important changes here.”
Error state (verbatim): `Activity couldn't be loaded` / “BAT couldn't read
your recent activity. Your protection status is shown separately in the
main window.” / Button: `Try again`.
Technical details behind disclosure only: event id, timestamp, Bluetooth
result, retry count, transport response, error code, diagnostic message —
plus `Copy diagnostic details`.

---

## 9. VERBATIM — ChatGPT: ranked quick wins + AppKit architecture (§8)

ChatGPT’s own ranking (verbatim content, paraphrase-free):

| #   | Idea                                                            | Impact      | Effort     | AppKit feasibility |
| --- | --------------------------------------------------------------- | ----------- | ---------- | ------------------ |
| 1   | Replace technical status pill with a clear protection headline  | Very high   | Low        | Excellent          |
| 2   | Distinguish phone reachable, unreachable and unknown            | Very high   | Low–medium | Excellent          |
| 3   | Redesign popover around protection state and one primary action | Very high   | Medium     | Excellent          |
| 4   | Add confirmation before disarming                               | Very high   | Low        | Excellent          |
| 5   | Build dedicated alarm/countdown interface                       | Very high   | Medium     | Excellent          |
| 6   | Replace Log with readable Activity history                      | High        | Medium     | Excellent          |
| 7   | Hide Bluetooth address and retries under Advanced               | High        | Low        | Excellent          |
| 8   | Add first-run onboarding wizard                                 | High        | Medium     | Excellent          |
| 9   | Add notification configuration descriptions and test results    | High        | Low–medium | Excellent          |
| 10  | Add consistent icon + word status system                        | High        | Low        | Excellent          |
| 11  | Add explicit snooze duration and automatic resume messaging     | High        | Low–medium | Excellent          |
| 12  | Add empty, error and unknown states to every window             | High        | Low        | Excellent          |
| 13  | Improve VoiceOver labels and keyboard navigation                | Medium–high | Low–medium | Excellent          |
| 14  | Add copyable diagnostic details                                 | Medium      | Low        | Excellent          |
| 15  | Add low-battery warning and appropriate status precedence       | Medium      | Low–medium | Excellent          |

AppKit architecture (verbatim): menu-bar icon `NSStatusItem + NSImage`;
dashboard `NSPopover`; layout `NSStackView`; headline `NSTextField`; rows
`NSStackView + NSTextField + NSImageView`; toggle `NSSwitch or NSButton
checkbox`; Settings `NSWindow + NSViewController`; notify selection
`NSPopUpButton`; conditional fields `NSStackView with controlled
visibility`; Advanced `NSDisclosureButton / NSStackView`; Activity
`NSTableView`; countdown `NSWindow + NSTextField + NSProgressIndicator`;
confirmation `NSAlert`; credentials `NSSecureTextField`.

> 1. Don't make the UI state machine authoritative. The UI must observe the
>    actual protection state from the underlying BAT service/state machine.
> 2. Avoid relying on color and layout alone. Use accessibility labels…
> 3. Avoid unnecessary animations and dynamic resizing. Keep the popover
>    stable…

Final verdict (verbatim, abridged only by line-breaks):

> BAT should feel like a safety device, not a diagnostic tool. …
> Understandable in two seconds… One obvious action… Never create false
> confidence — Unknown is unknown. Connected is not necessarily reachable.
> Configured is not tested. Armed is not necessarily healthy. … My
> implementation priority: Redesign the popover first, then fix status
> semantics, then build the panic interface, then simplify Settings, then
> Activity and onboarding. … BAT's interface must not promise protection
> that its underlying Bluetooth and macOS event-handling mechanisms cannot
> guarantee.

---

## 10. Ranked synthesis table (this agent — not ChatGPT)

Re-ranked for BAT’s actual build order (cheap truth-in-labelling first,
panic surface only once hardware visibility is proven). Impact/effort are
judgements for a solo AppKit codebase, not ChatGPT’s.

| Rank | Idea                                                                                                                                                                       | Impact                     | Effort                                   | AppKit feasibility                                                                         |
| ---- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------- | ---------------------------------------- | ------------------------------------------------------------------------------------------ |
| 1    | Sentence headline replaces pill (“Your Mac is protected” / “Protection is off” / needs-attention variants) + 1 explanatory line                                            | Very high                  | Low                                      | Excellent — NSTextField in NSPopover/NSStackView                                           |
| 2    | Reachable / not reachable / **unknown** phone-check semantics; never green on “connected” alone; sentence driven by engine state, not checkbox                             | Very high                  | Low–med (needs honest state from engine) | Excellent — text+symbol; risk is engine truth, not UI                                      |
| 3    | Confirm before disarm (NSAlert copy in §3); demote Quit to footer; remove routine Sound alarm from popover                                                                 | Very high                  | Low                                      | Excellent                                                                                  |
| 4    | One primary popover action “Find my phone”; rename Test notify→“Send test notification”; drop raw “Last result”→“Last phone check”                                         | High                       | Low                                      | Excellent                                                                                  |
| 5    | Icon+word status system + precedence (alarm>error>unavailable>phone>low-batt>armed>off); warning text in menu-bar tooltip; prototype menu-bar text width                   | High                       | Low                                      | Excellent, ⚠ verify SF Symbol names exist (esp. `shield.checkered`)                        |
| 6    | Hide Bluetooth address + retries in collapsed Advanced; primary Settings shows paired-phone read-only status                                                               | High                       | Low                                      | Excellent — disclosure + NSStackView visibility                                            |
| 7    | Settings: 4 groups, no tabs initially; popup notify method + plain descriptions; only selected method’s fields; NSSecureTextField; “accepted ≠ delivered” test result copy | High                       | Medium                                   | Excellent                                                                                  |
| 8    | Log→Activity: plain event mapping (§8), raw details behind disclosure, “Copy diagnostic details”; empty/error copy as quoted                                               | Medium–high                | Medium                                   | Excellent — NSTableView                                                                    |
| 9    | Dedicated panic/countdown window: “Alarm will sound in 10 seconds”, Cancel-alarm vs Snooze-protection split, close≠cancel, post-alarm “still on” state                     | Very high **if reachable** | Medium                                   | ⚠ Feasible as NSWindow, **unproven with lid closed/locked/asleep — gate on hardware test** |
| 10   | Explicit snooze only if state machine supports it: “paused for 10 minutes, resumes automatically” + confirm alert                                                          | Medium                     | Low–med                                  | Excellent UI-wise; do not ship copy the engine can’t honour                                |
| 11   | 4-step onboarding wizard ending in real phone+notify tests; success ≠ saved fields                                                                                         | High                       | Medium                                   | Excellent — NSWindow wizard; ⚠ confirm actual permission triggers first                    |
| 12   | Empty/error/unknown states in every window (copy in §5/§8)                                                                                                                 | Medium                     | Low                                      | Excellent                                                                                  |
| 13   | Low-battery prominence only when low; battery % demoted from primary rows                                                                                                  | Medium                     | Low                                      | Excellent                                                                                  |
| 14   | VoiceOver labels, tab order, explicit button names; stable popover size (no jump on notify switch)                                                                         | Medium                     | Low–med                                  | Excellent                                                                                  |

### Recommended popover (consolidated copy — synthesis of ChatGPT §2)

```
BAT                                    MAC PROTECTION
[shield-check] Your Mac is protected
               Protection is armed. Your phone check is ready.
Phone            Ready · Last check successful        READY
Mac battery      78% remaining
Last phone check Today, 8:32 PM
[ Find my phone ]                      <- primary, not the siren
Protection  [checkbox/switch: ON]      <- off only via confirm alert
Send test notification · Settings · Activity
Quit BAT                               <- small footer
```

Removed from normal view: lid row, raw last result, retry/Bluetooth
fields, direct Sound alarm, vague pill-only status.

### Open items before implementing any of this

1. ⚠ Lid-closed/locked/asleep: can any BAT window/notification actually be
   seen and acted on? (Determines whether §6’s countdown panel is real or
   theatre.) Test on hardware, battery + AC.
2. ⚠ Does BAT’s engine expose reachable/not-reachable/unknown distinctly,
   and “notification accepted vs delivered”? UI copy must not outrun it.
3. ⚠ Snooze: does the state machine support timed pause + auto-resume?
4. ⚠ SF Symbol availability at deployment target; `NSSwitch` vs checkbox.
5. ⚠ Which macOS permissions does BAT actually request, and when?
6. Menu-bar crowding if status words (`ARMED`/`WARNING`) sit beside icon.

---

_End of Agent 1 (ChatGPT) deliverable. Verbatim excerpts §2–§9; synthesis
§1/§10. ChatGPT footer in source: “ChatGPT can make mistakes. Check
important info.”_
