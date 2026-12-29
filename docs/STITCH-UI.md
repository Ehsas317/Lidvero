# STITCH-UI — Google Stitch probe for Lidvero UI concepts

Agent 1 of 10 (UI/UX). Read-only on code; this file is the only write.
No Lidvero code was changed for this probe.

## Provenance / access result

- **Date:** 2026-12-12 (Stitch agent-panel timestamps: first generation
  `12 Dec 2026, 20:44`; variant iteration `12 Dec 2026, 20:49`).
- **Tool path:** `ego-browser skill` run first, then a NEW ego task space
  (`Lidvero Stitch UI probe 2026-12-12`, id 10), finished with `keep: []`.
- **URL entered:** `https://stitch.withgoogle.com` → redirected to
  `https://stitch.google.com/` (title "Stitch - Design with AI").
- **Access result: SUCCESS, logged in.** The ego profile was already
  signed in (Account Menu avatar present; "My Projects" sidebar listed
  prior projects, incl. Dec 11, 2026 entries). No login wall, paywall,
  invite screen, or quota prompt appeared at any point in this session.
  Pricing/quota limits were **not** inspected — do not read this as
  "free/unlimited".
- **Project created:** "macOS Security Popover Utility"
  — `https://stitch.google.com/projects/16125420866222806170`
  (screen frames served from
  `https://16125420866222806170.stitched.dev/frame.html?v=7`).
- **Prompts actually submitted (verbatim, abridged only in display):**
  1. Baseline (home "Describe your design" box + Generate):
     "Native macOS menu-bar utility popover, minimal aesthetic, status
     shield icon, protection status pill, phone connected status, battery
     level, large primary button row: Test page, Settings, Log, Quit;
     secondary row: Arm protection, Sound alarm, Snooze, Test
     notification. Light native macOS material, SF typography, lots of
     whitespace, no gradients. Also show a second screen: a macOS
     Settings window for the same app with sections Phone enrollment,
     Protection, Notifications, text fields, toggles, and Cancel and Save
     buttons. Desktop macOS app design only, about 340px wide popover,
     not mobile, not a web landing page."
  2. Variant (in-project Stitch Agent panel, ~41 s):
     "Add a NEW separate variant screen titled Menu Bar Popover Warning
     State. Keep the other screens unchanged. Same 340px light macOS
     popover, same layout, same button rows (Test page, Settings, Log,
     Quit / Arm protection, Sound alarm, Snooze, Test notification), but
     in WARNING / not-enrolled state: orange WARNING pill instead of
     Protected, shield icon tinted orange, status line reads Not
     protected yet - enroll your phone in Settings, phone row shows Not
     enrolled with a red dot, battery row hidden or dimmed. No gradients,
     native macOS look."
- **Timing:** baseline screens + design system done within ~3 min of
  submission (2-min poll still showed status "Styling button and control
  components for macOS menu-bar utility" with dark placeholder frames;
  3-min poll: done). Variant: ~41 s ("1 Screen created"). Agent's own
  summary: "2 Screens + design system created", then "1 Screen created".
- **Evidence captured:** ego screenshots + ego DOM snapshots of the
  screen iframes (text/layout cross-checked screen↔snapshot). Local
  (not in repo): `stitch-landing.png`, `stitch-filled.png`,
  `stitch-gen1.png` (mid-generation placeholders — NOT final),
  `stitch-gen2.png` (46% canvas: both baseline screens),
  `stitch-popover-zoom.png`/`stitch-popover-zoom2.png` (78% popover),
  `stitch-settings-zoom.png` (78% settings),
  `stitch-variant1.png`/`stitch-warning-zoom.png` (warning variant),
  all under the session temp dir
  `/private/var/folders/1f/fqjmn9zs5hj3b68kkg0bxyvc0000gn/T/opencode/`.
- **Not tested:** Export button, Share link, dark-mode preview
  (a "Preview in dark mode" toggle exists on the design-system frame),
  pricing/quota, any code export → AppKit conversion.

**Hallucination warning (applies to everything below):** Stitch invented
product facts that are NOT Lidvero facts — brand "Sentinel Bar / Local Mac
Guard", phone "Maya's iPhone 16 Pro", pairing identifier "SNT-8492-A1",
"Local relay port 58420", "Require Touch ID to disarm", a 15-minute
snooze default. Treat every label below as _Stitch's rendering_, to be
mapped onto Lidvero's real fields (§5), never copied literally.

## Variant 1a — "Menu Bar Popover" (Protected state)

Layout (top→bottom), hierarchy first:

1. **Scene:** the frame is a fake macOS desktop — menu bar strip
   (`Sentinel Bar  File  Protection  Window  Help` left; shield icon,
   wifi, `Sat 7:14 AM` right) over a large near-empty pale-lavender
   desktop. The actual popover card sits top-right under the shield,
   white, rounded corners, soft shadow. Canvas waste is high: the
   popover occupies roughly the top-right quarter of its frame.
2. **Header lockup:** shield-check glyph in a pale-green rounded square;
   two-line title "Sentinel Bar" (bold) / "Local Mac Guard" (small grey).
   Right-aligned pill: pale-green fill, green dot, dark text "Protected".
   This is a tinted pill, not a solid-fill pill.
3. **Telemetry card:** one bordered, pale blue-grey rounded rect holding
   everything stateful: phone glyph + "Maya's iPhone 16 Pro" (medium)
   with sub-line green dot + "Connected"; right end: battery glyph +
   "84%". One card replaces a key/value list.
4. **Primary button row:** four equal tiles, icon above label, thin
   border, white fill: Test page (flask), Settings (gear), Log
   (receipt), Quit (power). Equal widths — unlike Lidvero's uneven text
   buttons.
5. **Divider**, then **secondary 2×2 grid:** left-aligned icon+label
   outline buttons: Arm protection (shield), Sound alarm (megaphone),
   Snooze (snooze/clock), Test notification (bell).

Visuals: flat white cards, thin grey borders, no gradients _inside the
cards_; generous padding. Agent admitted SF Pro/SF Mono were unavailable
on Google Fonts, so it substituted Alata (headline), Instrument Sans
(body), Spline Sans Mono (mono) — i.e. typography is neo-grotesque
_lookalike_, not SF. The "340px" width claim is the agent's text, not
measured from the frame.

## Variant 1b — "Settings Window"

White window card (traffic-light dots, centred title "Sentinel Bar
Settings") centred in another oversized pale frame. Single scrolling
column, three headed sections, each a bordered group card; footer row.

- **Phone enrollment** (header + pale-green "Enrolled" pill at right):
  label "Enrolled device name" → text field "Maya's iPhone 16 Pro" →
  helper "Displayed in the menu-bar popover and alert history."
  Two-up row: "Pairing identifier" (`SNT-8492-A1`, phone glyph) and
  "Local relay port" (`58420`).
- **Protection:** iOS-style blue switch rows (label + grey sublabel left,
  switch right): "Arm automatically when Mac sleeps" / "Engages
  protection 10 seconds after display lock." (on); "Sound alarm on lid
  open" (on); "Require Touch ID to disarm" (off).
- **Notifications:** "Push alert to enrolled phone" / "Sends an immediate
  notification when lid open or power disconnect is detected." (on);
  "Low battery reminder" / "Notify when enrolled phone drops below
  20%." (on); "Snooze duration (minutes)" / "Default pause window when
  clicking Snooze in the popover." + small right-aligned numeric field
  `15`.
- **Footer:** left small grey "All changes saved locally."; right
  Cancel (white/outline) + Save (solid blue).

## Variant 1c — "Sentinel Bar - Design System" frame

Auto-generated alongside: type samples (Headline LG Alata 600; Body SM
Instrument Sans 400; Mono SM Spline Sans Mono 400), component previews
(Badge "Protected"; Button Save / Disabled; Input Field "Enrolled
device name"), and a token palette: Primary Container `#0070EB`,
Secondary `#405E96`, Secondary Container `#A1BEFD`, Tertiary Container
`#C64F00`, Surface `#F9F9FF`, Surface Container `#ECEDF9`, Outline
`#717786`, Success `#166534`, Warning `#9A3412`, Background `#F9F9FF`,
Error Container `#FFDAD6`, Inverse Primary `#ADC6FF`. These are
Material-flavoured web tokens, not macOS system colours — palette
inspiration at most; do not import into AppKit.

## Variant 2 — "Menu Bar Popover Warning State"

Same 340px popover geometry and both button rows, re-skinned for the
not-protected state (agent: "Added @Menu Bar Popover Warning right
beside @Menu Bar Popover … All existing screens remain unchanged"):

- Menu-bar shield glyph tinted orange/brown.
- Header icon tile becomes pale orange; pill becomes tan/orange
  "● WARNING" (dark text on tint — still not solid orange).
- New status line under the header, small brown-red text:
  "Not protected yet - enroll your phone in Settings" (this is Lidvero's own
  copy from `UI.swift`, supplied via the variant prompt).
- Telemetry card: "No phone paired" + red dot "Not enrolled"; battery
  shows dimmed `battery_unknown` / `--%`.
- All eight buttons unchanged in position/label.
- Note: this frame's desktop background shows a subtle
  lavender→pink wash (gradient in the _scene_, not the card) despite
  the "no gradients" instruction — prompt compliance is approximate.

Variant count: 2 design variants (Protected, Warning) across the 2
requested screens, produced in one project. A third cosmetic variant
was not needed to answer the steal-vs-drop question.

## What's steal-worthy for AppKit (Lidvero) — and what to drop

**Steal (hierarchy/patterns only, reimplemented natively):**

1. **Tinted status pill** (pale fill + dot + dark text) instead of Lidvero's
   current solid `systemRed/Orange/Green`-fill pill with black text
   (`pill` in `DashboardViewController`). Tinted reads calmer and scales
   to `ARMED / WARNING / ALARMING / NOT ARMED` without four loud fills.
2. **One telemetry card** grouping phone identity + connection dot +
   battery, instead of six loose key/value rows. Lidvero already has the
   phone row (`labels["phone"]`); a grouped card frames it as _the_
   thing being watched. (Lidvero has no phone-battery value today — see §5.)
3. **Header lockup:** shield in a tinted rounded square + two-line
   title/subtitle. Lidvero's header is shield + "Lidvero" + pill on one line;
   the subtitle slot could carry the priority status line that today
   lives in `statusLabel`.
4. **Four equal primary tiles** (icon-over-label) for Test
   page/Settings/Log/Quit — clearer hit targets and equal emphasis than
   Lidvero's 92/84/64/54 pt text-only buttons. Cost: taller popover; in
   AppKit this is `NSButton` image-above-title or a custom cell — a
   judgment call, not free.
5. **Settings section cards with label + helper + control rows**, and
   switches instead of bare checkboxes, for the existing toggles.
   Helper text under a field is the single most portable idea here —
   Lidvero's Settings already has guidance copy, but only for the notify
   method.
6. **Settings footer:** persistent "saved locally" note left,
   Cancel/Save right (Lidvero has Cancel/Save; it has no footer note — its
   `errorLabel` sits above the buttons instead).

**Drop / do not import:**

- All invented facts and names (§Provenance): device name field,
  pairing identifier, relay port, Touch ID toggle, "arm on sleep",
  phone low-battery reminder semantics, snooze=15 default.
- Palette hexes and substituted fonts (Alata/Instrument Sans/Spline
  Sans Mono). Lidvero is AppKit/SF-system by construction; Stitch tokens
  would fight `labelColor`/`systemGreen` etc. and Dynamic Light/Dark.
- The oversized fake-desktop frames (popover is a small card lost in a
  lavender scene) and the "Sentinel Bar" branding.
- The _loss_ Stitch imposes: Variant 1 drops Lidvero's diagnostic rows
  entirely (State/Lid/Last check/Result/RSSI/Last alarm/Notification/
  Mode, hint + result lines). Cleaner, but spec §7's dashboard is
  deliberately diagnostic; stealing the minimalism means consciously
  demoting those rows, not silently deleting them.

## Mapping to Lidvero `Sources/Sentinel/UI.swift`

| Stitch element                                                | Lidvero home (`UI.swift`)                                                                                                                                | Fit                                                                                                                                                         |
| ------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Shield + title + subtitle header                              | `shieldIcon`, "Lidvero" title (l.204–211)                                                                                                                | Steal lockup; subtitle ← `statusLabel` (l.218–221)                                                                                                          |
| "Protected" tinted pill                                       | `pill` field (l.212–217); colours set l.314–323 (`ARMED/WARNING/ALARMING/NOT ARMED`, solid fills)                                                    | Steal tint treatment; keep Lidvero's four states/copy                                                                                                           |
| Phone row "Connected" + green dot                             | `labels["phone"]` row (l.236, l.287–288: Enrolled/not enrolled, red when unenrolled)                                                                 | Direct; Stitch card also wants a phone name — Lidvero stores only BT address (`SettingsWindowController.addressField`, l.448)                                   |
| Battery "84%"                                                 | **No Lidvero equivalent.** Lidvero's only battery UI is the Mac-side siren floor (`batteryField` "Stop siren below battery, %", l.476)                       | Gap: showing phone battery needs a new data source — do not fake it from Mac battery                                                                        |
| 4 icon tiles: Test page/Settings/Log/Quit                     | `button()` row l.253–263 (`testButton`, Settings…, Log…, Quit; `.rounded`, text-only)                                                                | Steal equal tiles if popover height allows                                                                                                                  |
| 2×2: Arm protection/Sound alarm/Snooze/Test notification      | `armButton/panicButton/snoozeButton/testNotifyButton` l.265–269; actions l.349–367                                                                   | Direct; note Lidvero arm label is dynamic ("Turn protection on/off", "Snoozed — tap to arm", l.331) — Stitch's static "Arm protection" loses state              |
| Warning variant status line + "Not enrolled"                  | `statusLabel` priority chain l.299–313 (exact copy "Not protected yet — enroll your phone in Settings" already in Lidvero)                               | Already Lidvero's copy; Stitch independently validates the priority-line pattern                                                                                |
| Settings "Phone enrollment" section + Enrolled pill           | `label("Phone enrollment")` l.447; `addressField`+`enrollButton` l.448–454                                                                           | Lidvero field is a Bluetooth address, not a device-name field — keep address semantics                                                                          |
| "Pairing identifier" / "Local relay port"                     | —                                                                                                                                                    | Invented; no Lidvero counterpart. Drop                                                                                                                          |
| Protection switches                                           | Checkboxes `unknownToggle/openToggle/loginToggle` l.461–466 + `modePopup` l.459–460 + numeric rows l.467–476                                         | Steal switch+helper row pattern; Lidvero's numeric fields (retries/timeout/warning/alarm/battery floor) have no Stitch equivalent — Stitch simplified them away |
| Notifications section                                         | "Phone notification" l.479: `notifyPopup`, guidance label, ntfy/SMTP/Telegram field groups l.481–504                                                 | Stitch's generic toggles omit Lidvero's per-method credential fields; Lidvero structure wins on completeness                                                        |
| "Snooze duration (minutes)" = 15                              | Snooze is hardcoded `engine.snooze(minutes: 60)` (l.354)                                                                                             | Steelman: a real missing-setting candidate — but 15 is Stitch's invention, not a requirement                                                                |
| Footer "All changes saved locally." + Cancel/Save             | `cancel`/`save` l.510–514; `errorLabel` l.506–508                                                                                                    | Steal footer note; keep Lidvero's error label (Stitch has no error surface)                                                                                     |
| (absent in Stitch) diagnostic rows, hint, result announcement | Rows l.236–240 (`state/lid/lastCheck/result/rssi/lastAlarm/notify/mode`), `hintLabel` l.243–246, `resultLabel` l.248–251, a11y announcements l.16–19 | Dropping these is Stitch's minimalism cost — decide explicitly                                                                                              |

## Verdict vs Figma / ChatGPT approaches

Scoped honestly: this agent ran **Stitch only**. No Figma or ChatGPT
session was observed here; the comparison below is properties of the
tools as used/known, and the synthesis agent should merge it with the
Figma/ChatGPT agents' own evidence rather than treat it as measured.

- **Speed to presentable concepts: Stitch wins here.** Two usable
  screens + a design-system frame in ~3 min, a state variant in ~41 s,
  via one prompt each. A Figma route (per the Figma agent's brief,
  canvas/vector authoring) would be slower to first presentable frame
  but produces editable, component-true artifacts. A ChatGPT/image
  route produces a picture, not editable screens.
- **Editability/iteration: Stitch is genuinely good.** Screens are DOM
  (ego snapshots expose real text/buttons/switches), the agent panel
  adds screens without disturbing others, and frames are addressable
  (`@Menu Bar Popover`). Iterating a Figma mock is likewise editable
  but manual; iterating an image is regeneration roulette.
- **Fidelity to Lidvero/macOS truth: Stitch is the weakest of the three
  _in this run_.** It hit the requested layout (340px popover, correct
  button rows, both screens, light/no-gradient cards) and then
  hallucinated the product layer (names, relay port, Touch ID, snooze
  default), substituted fonts because SF is unavailable to it, and
  shipped Material-style tokens. Figma can be constrained by Lidvero's real
  copy/values if the author supplies them; an image model would
  typically garble small text worse. None of the three produces AppKit
  semantics — switches, pills, and tiles must be reimplemented in
  `UI.swift` either way.
- **Best use of Stitch here:** a 30-minute hierarchy sketch — steal the
  tinted pill, telemetry card, header lockup, tile row, and
  settings-card/helper pattern (§5); discard its tokens, fonts, names,
  and invented settings. Do not use it as a pixel spec for AppKit, and
  do not let its minimalism silently delete Lidvero's diagnostic rows.

## Open risks / unknowns

- Quota/pricing and Export fidelity untested (Export/Share buttons
  exist; neither was clicked).
- Dark mode untested (design-system frame has a dark-preview toggle;
  Lidvero must support system Light/Dark via AppKit dynamic colours, which
  a static web mock does not prove).
- The Stitch account was a pre-existing logged-in ego profile; whose
  account/quota was consumed is not recorded here.
- "340px" and spacing values are agent claims, unmeasured against the
  rendered frames (frames include oversized scenes around the cards).
