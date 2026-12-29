# Lidvero — AppKit UI Design Spec (Normative)

Status: **normative for the Lidvero implementation pass.** Where this spec and
`Sources/Sentinel/UI.swift` disagree, this spec wins and UI.swift changes.
Tokens below are the _only_ approved values. Everything not listed here is
forbidden (no ad-hoc sizes, colors, fonts, symbols, or corner radii).

Scope: menu-bar status item, dashboard `NSPopover`, Settings window, Log
window, right-click menu. AppKit only (no SwiftUI in this target — see
UI.swift:34-36). This document changes no code.

Evidence snapshot: `Sources/Sentinel/UI.swift` read 2026-12-12 (718 lines).
Line numbers (`UI.swift:NNN`) refer to that snapshot; a concurrent editor
may renumber lines, so **symbol names are the stable anchors**. Flagged
violations are registered in §6.

Design intent in one line: **native AppKit defaults wherever they exist;
custom values only where a token below explicitly grants them; semantic
colors only, so Dark Mode is free.**

---

## 1. Color

### 1.1 Palette (complete — no other colors may appear)

| Token       | Value                                                   | Approved use                                                                                                                                                                          |
| ----------- | ------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| C-label     | `.labelColor`                                           | Primary text: popover title, row values, headings, pill text, popover shield icon (default tint).                                                                                     |
| C-secondary | `.secondaryLabelColor`                                  | Row keys, captions/hints/guidance, Settings above-field labels and numeric-row labels, "Protected" status text.                                                                       |
| C-tertiary  | `.tertiaryLabelColor`                                   | **Reserved; not assigned manually anywhere in v1.** Native disabled/placeholder rendering only.                                                                                       |
| C-controlBg | `.controlBackgroundColor`                               | Window/content backgrounds — by _omission_ (native default). Never set a custom fill on a window or content view. The pill (§5.1) is the only manual background in the app.           |
| C-separator | `.separatorColor` (via `NSBox` `.boxType = .separator`) | Divider lines only, height 1pt. Never a custom gray, never a hand-drawn line.                                                                                                         |
| C-red       | `.systemRed`                                            | ALARMING state (pill fill, status text, icon tint); "not enrolled / not protected" status text and Phone-row value; save/enroll error text. Always paired with text (§1.2).           |
| C-orange    | `.systemOrange`                                         | WARNING state (pill fill, status text, icon tint); "screen lock not immediate" status text; setup-incomplete icon tint (not armed or not enrolled) per §1.3. Always paired with text. |
| C-green     | `.systemGreen`                                          | Pill **ARMED fill only**. Never a text color, never an icon tint.                                                                                                                     |
| C-gray      | `.systemGray`                                           | Pill **NOT ARMED fill only**. Never a text color.                                                                                                                                     |

Forbidden everywhere: `.black`, `.white`, any hex/RGB color, any
`NSColor(named:)` asset color, any `window.appearance` / `view.appearance`
override. The sole sanctioned background assignment is the pill fill
(§5.1); the sole sanctioned text-on-fill pairing is pill text in
C-label (dynamic: black-ish in Light, white-ish in Dark, tracking the
system fill's own appearance adaptation).

### 1.2 Color never carries meaning alone

Color may only **reinforce** information already present as text, shape,
or accessibility label. Every colored element must simultaneously differ
in words or shape:

- Pill: fill color **and** word (`ALARMING` / `WARNING` / `ARMED` / `NOT ARMED`).
- Status line: colored sentence text (the words alone carry the meaning).
- Shield icon: tint **and** fill shape (`shield.fill` = armed, `shield` = not armed).
- Phone row: red value **and** the words `not enrolled`.
- Error label: red **and** the error sentence.
- Menu-bar item: tint is a _redundant_ cue only. The menu-bar title never
  changes (§4.2), so alarming-vs-warning is **not** distinguishable by
  sighted glance at the menu bar alone — that is accepted, because the
  popover pill/status text and the accessibility label (§4.2) carry it.
  Do not add new menu-bar encodings (no badge text, exclamation, or extra
  symbols) to fix this.

A11y announcements already exist for state changes
(`postAnnouncement`, UI.swift:16-19,78-79) and must remain the non-visual
carrier; color changes must never be the only thing that changes.

### 1.3 State → color matrix (normative)

Surface priority (first match wins): alarming > warning > not enrolled >
screen-lock-not-immediate > not armed > protected (chime/siren).
This is the order coded at UI.swift:299-313; the comment at UI.swift:298
omits screen-lock and must be corrected to match (see V-29).

| State                     | Pill fill + word                                                      | Status line (text color)                      | Icon tint¹ | Phone row value        |
| ------------------------- | --------------------------------------------------------------------- | --------------------------------------------- | ---------- | ---------------------- |
| Alarming                  | C-red / `ALARMING`                                                    | "ALARMING — unlock…" (C-red)                  | C-red      | —                      |
| Warning                   | C-orange / `WARNING`                                                  | "Warning — phone not found…" (C-orange)       | C-orange   | —                      |
| Not enrolled              | (falls through to armed/not-armed rows — pill encodes arm state only) | "Not protected yet — enroll…" (C-red)         | C-orange   | `not enrolled` (C-red) |
| Screen lock not immediate | (as above)                                                            | "Screen lock is not immediate — …" (C-orange) | —          | —                      |
| Not armed (enrolled)      | C-gray / `NOT ARMED`                                                  | "Not armed — protection is off" (C-label)     | C-orange   | `Enrolled` (C-label)   |
| Armed, chime-only         | C-green / `ARMED`                                                     | "Protected — chime only…" (C-secondary)       | none²      | `Enrolled` (C-label)   |
| Armed, siren              | C-green / `ARMED`                                                     | "Protected — siren on" (C-secondary)          | none²      | `Enrolled` (C-label)   |

¹ Icon tint applies to both the menu-bar button (`statusTintColor`,
UI.swift:22-32,89) and the popover header icon (UI.swift:329).
² "None" means: menu bar = `nil` tint (native template rendering);
popover icon = C-label. This asymmetry is intentional (status-bar
templates vs. in-window content) and is not a violation.

Rules that follow from the matrix:

- **Enrollment is not a pill state.** Not-enrolled shows only in the
  status line (red text), the Phone row (red value), and the orange icon
  tint. The pill keeps showing `ARMED`/`NOT ARMED`. Deliberate.
- **Lid state must never affect tint.** The current `&& !engine.lidClosedNow`
  suppression (UI.swift:27) is a violation (V-03): lid open/closed is
  already its own popover row; tint must be a pure function of the
  matrix above.
- Disarmed-but-enrolled intentionally gets an orange _icon_ with a gray
  _pill_ and label-colored _status text_: the menu bar has no words to
  spare, so the icon is its attention cue. In the popover the words win.
  Codified, not a violation.

### 1.4 Dark Mode

Free, by construction: every token above is a dynamic system color.
Requirements: (a) no appearance pinning anywhere; (b) pill text uses
C-label so it inverts with the system fills; (c) verify Light **and**
Dark screenshots of the popover in alarming, warning, armed, and
not-armed states before sign-off (§7). Any literal color reintroduces
the Dark Mode bug class wholesale — hence the ban in §1.1.

---

## 2. Typography

All fonts are `NSFont.systemFont(ofSize:weight:)` (leading/system face).
**Integer point sizes only**, from the closed set **{11, 12, 13, 15}**.
Weights allowed: `regular`, `medium`, `semibold`, and `bold` (pill only).

| Token           | Size / weight / color                                 | Use (only)                                                                                                                                                                                                                                              |
| --------------- | ----------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| T-title         | 15 semibold, C-label                                  | Popover header word `Lidvero`. The only 15pt text in the app.                                                                                                                                                                                               |
| T-status        | 12 medium, color per §1.3                             | Popover status line (one line).                                                                                                                                                                                                                         |
| T-rowKey        | 12 regular, C-secondary                               | Popover row keys (`State`, `Lid`, …) **and** Settings numeric-row labels (§3.4). Same role, same look.                                                                                                                                                  |
| T-rowValue      | 12 medium, C-label (C-red for Phone-not-enrolled)     | Popover row values, right-aligned.                                                                                                                                                                                                                      |
| T-pill          | 11 **bold**, C-label, centered                        | Pill word (§5.1).                                                                                                                                                                                                                                       |
| T-caption       | 11 regular, C-secondary                               | Hints, test-result line, Settings above-field labels, small notes, guidance text. Wrapping variant is the same token (§5.6).                                                                                                                            |
| T-error         | 11 regular, C-red                                     | Settings error label. Same size as caption; color + words carry it.                                                                                                                                                                                     |
| T-section       | 13 semibold, C-label                                  | Settings section headers (`Phone enrollment`, `Protection`, `Phone notification`). The only 13pt _set_ font — matches the native control size.                                                                                                          |
| T-buttonDefault | **unset** (AppKit default)                            | First-row popover buttons, Enroll/Cancel/Save, popup titles, checkboxes, **all editable text fields including secure fields**. Never set `.font` on these.                                                                                              |
| T-buttonCompact | 11 regular                                            | **Only** the popover's second action row (arm / panic / snooze / test-notify). Documented exception: four actions across 312pt with a long dynamic arm title (§5.3) do not fit at the default size. This exception must not spread to any other button. |
| T-log           | 11 `monospacedSystemFont` regular, native text colors | Log `NSTextView` only. Do not set its `textColor`/`backgroundColor`.                                                                                                                                                                                    |

### 2.1 Dynamic Type stance (fixed popover)

macOS AppKit has no iOS Dynamic Type and this app must not simulate one:
no `preferredFont(forTextStyle:)`, no autoshrinking, no scaling with
Accessibility "larger text" settings. The popover and Settings window are
fixed-size (§3); fonts are absolute points from the table above.
Known, accepted limitation: users who need larger text get no larger
popover — mitigation is the VoiceOver labels/announcements (§4.2) and
the resizable Log window. Do not "fix" this by reflowing the popover;
if it is ever revisited it is a product decision, not a styling tweak.

Current state is mostly compliant: every size in UI.swift is in the
closed set except the Log's 11.5 (V-04), and native controls correctly
leave `.font` unset — that omission is normative, keep it.

---

## 3. Spacing & layout

### 3.1 Grid

Base grid **8pt**. Half-grid **4pt** is allowed only for intra-row
leading (text frame → next text frame) and tight control gaps explicitly
tokenized below. Margins, major gaps, and window sizes are multiples
of 8. Text _frame heights_ (16/18/20pt line boxes) are exempt — the grid
governs positions and gaps, not glyph boxes.

| Token                         | Value       | Use                                                                                           |
| ----------------------------- | ----------- | --------------------------------------------------------------------------------------------- |
| S-grid                        | 8 (half: 4) | All spacing math.                                                                             |
| S-marginPopover               | 16          | Popover horizontal inset.                                                                     |
| S-marginSettings              | 24          | Settings horizontal inset.                                                                    |
| S-gap                         | 8           | Standard gap between blocks/controls.                                                         |
| S-gapTight                    | 4           | Row leading, field-to-field leading.                                                          |
| S-sepBlock                    | 8 + 1 + 8   | Gap, separator, gap — the only separator rhythm, everywhere.                                  |
| S-padTopPopover / S-padBottom | 16 / 24     | Popover vertical padding (24 bottom absorbs ≤8pt rounding slack; Lidvero verifies by screenshot). |
| S-padTopSettings              | 24          | Settings first header inset from window top.                                                  |
| S-footerPadBottom             | 16          | Settings footer buttons' distance from window bottom.                                         |

### 3.2 Popover budget

- Width **344** (multiple of 8), horizontal margin 16 → content width **312**.
- Height **≤472** with the setup hint visible; **≤416** enrolled
  (hint hidden, §5.6). Height is driven by the blocks below; Lidvero must
  screenshot-verify no overlap/clipping in both heights.
- Block order and heights: header 24 → gap 4 → status 16 →
  sepBlock → 3 rows → sepBlock → 3 rows → sepBlock → 3 rows →
  gap 8 + hint (lines×16) → gap 8 + result 16 → gap 8 →
  button row 1 (28) → gap 8 → button row 2 (28). Total lands at
  472/416 with the bottom pad absorbing the remainder.
- Header: icon 24×24 at margin; title at margin+24+8; pill 84×20
  right-aligned to the content edge.
- Rows: key column **128** wide, gap 8, value column **176** wide
  right-aligned to the content edge (128+8+176 = 312). Row text frame
  16 high, row **step 20** (16 + 4 leading).
- Separators: `NSBox` `.separator`, height 1, full content width,
  placed only via S-sepBlock. No magic `y ± k` fudge offsets.

### 3.3 Buttons (all surfaces)

- `bezelStyle = .rounded` on **every** push button, set explicitly
  (including Cancel). Corner radius = the native rounded-bezel radius.
  **Never** `wantsLayer`, `cornerRadius`, custom bezels, or filled/tinted
  buttons. There is exactly one button look in this app.
- Height token **28** for every explicitly framed push button
  (dashboard rows, Enroll, Cancel/Save), regardless of font token —
  the compact row at 11pt keeps 28 so both rows align.
- Widths are **intrinsic** (`sizeToFit()` / `intrinsicContentSize`),
  never hardcoded per title — with two exceptions: the pill (84,
  §5.1) and the Settings footer pair (80 each, §3.5; titles are short
  and fixed). Dashboard rows are justified: first button at the content
  leading edge, last at the content trailing edge, inter-button
  gaps **≥ 8**, distributed evenly.
- Exceptions that are _not_ violations: `NSPopUpButton` height 26 and
  checkbox height 20 are native control heights — keep, don't unify.
- Save keeps `keyEquivalent = "\r"`. Cancel **should** get `Esc`
  (native dialog convention); currently missing (V-31, SHOULD).

### 3.4 Settings window rhythm

Window: width **472** (multiple of 8), margin 24 → content **424**.
Non-resizable (`.titled, .closable` only — ratified). Height is
**derived** from visible blocks (§5.5), budget ≤912; it must adapt when
the notification method changes the visible field groups.

Section rhythm (top to bottom, repeating):

1. Section header: T-section, frame 18, then gap 8 (step 26 to next block top).
2. Above-field label (where used): T-caption, frame 18, then gap 8 to the field.
3. Text/secure field: height **24**, full content width unless tokenized
   narrower (enroll row, numeric rows, SMTP host/port). Field-to-field
   step **28** (24 + 4 leading).
4. Popup: height 26, **intrinsic width** (`sizeToFit()`), never a
   hardcoded 220/280.
5. Checkbox: height 20, full content width, step **24** (20 + 4).
6. Numeric row: T-rowKey label on the left (column width = content −
   field − gap), numeric field **70** wide **right-aligned to the
   content edge**, height 24, step 28. The label is a row key
   (12 regular C-secondary), not caption style.
7. Enroll row: address field **296** + gap 8 + Enroll button **120**
   (= 424 exactly), both height tokenized (field 24 / button 28 —
   vertically centered on each other).
8. SMTP host/port row: port field 70 right-aligned to the content
   edge; host field takes the remainder (424 − 70 − 8 = **346**).
9. Between sections: S-sepBlock (8+1+8). No offset fudges.

Field label widths summary: above-field labels span full content width
(424, T-caption, single-line, may truncate — keep strings short);
numeric-row labels span content−78 (left-aligned T-rowKey).
Editable fields never get a set font (T-buttonDefault covers fields).

### 3.5 Settings footer

- Cancel **80×28**, Save **80×28**, gap **8**, pair right-aligned to
  the content edge (right margin 24, same as everything else),
  bottom pad 16.
- Error label: T-error, wrapping, **height-40 slot reserved always**
  (prevents layout jump when a save error appears), its bottom edge
  8 above the footer buttons' top edge. Reserved-but-empty is correct
  here — unlike guidance/hint slots (§5.6), which collapse.

### 3.6 Log window

680×440, resizable — ratified as-is (both dimensions multiples of 8).
Scroll view inset 0, both scrollers on. Only the font token changes
(V-04).

---

## 4. Iconography & menu bar

### 4.1 Shield states

Allowed SF Symbols in v1: **`shield` and `shield.fill` — nothing else.**
No bell, gear, checkmark, or exclamation symbols anywhere; all actions
are text buttons/menu items (§3.3). Both images are created once with
`accessibilityDescription: "Lidvero"` (UI.swift:13-14 — ratified; the header
icon is decorative because the state is spoken by the status line text
and pill).

| Context                          | Armed         | Not armed | Size                       |
| -------------------------------- | ------------- | --------- | -------------------------- |
| Menu bar (`NSStatusItem` button) | `shield.fill` | `shield`  | Intrinsic (never frame it) |
| Popover header (`NSImageView`)   | `shield.fill` | `shield`  | 24×24                      |

Tint: exactly the §1.3 icon-tint column. Fill encodes armed-ness only;
tint encodes urgency only; neither encodes enrollment or lid state.
Initial image values before first `refresh()` are irrelevant — the
normative mapping is what `refresh()` must produce (UI.swift:84-88,
324-328 already implement this mapping).

### 4.2 Menu-bar item

- `variableLength` status item; `imagePosition = .imageLeading`;
  title is the literal **`Lidvero`, constant in every state** — never
  state-dependent text, badges, or punctuation (UI.swift:57 ratified).
- `toolTip` is the constant string
  `Lidvero — click for dashboard, right-click for menu` (UI.swift:58 ratified).
  Not state-dependent.
- Accessibility label is the only state-varying text (UI.swift:92-97 ratified):
  `Lidvero, alarming` / `Lidvero, warning` / `Lidvero, not enrolled` /
  `Lidvero, not armed` / `Lidvero, armed and watching`.
- Left-click toggles the popover; right-click shows the menu
  (UI.swift:61,104-107 ratified). Menu items use native menu font —
  never set a menu item font.
- The menu's disabled status line (UI.swift:115-116) is text, per §1.2:
  `Not enrolled — open Settings to enroll` / `Armed — watching` /
  `Not armed`. Keep wording; it is part of the color-alternative encoding.

---

## 5. Components inventory

Each component: normative tokens → current UI.swift anchor → verdict.

### 5.1 Pill (K1)

Tokens: `NSTextField`, not editable/selectable, `drawsBackground = true`,
**`isBezeled = false`** (square corners — accept native; no layer radius),
T-pill, centered, frame **84×20**, fill+word per §1.3, text color
**C-label**. Words: `ALARMING`, `WARNING`, `ARMED`, `NOT ARMED` (all fit
84pt at 11 bold — verified sizes, keep).

Current: frame/font/alignment correct (UI.swift:212-216); word/fill
matrix correct (UI.swift:314-322). **Violations:** text `.black`
(UI.swift:323, V-01) and `isBezeled = true` (UI.swift:213, V-02 — a
bezeled field draws a contrasting border around the fill).

### 5.2 Status line + label/value rows (K2)

Tokens: status line = T-status, one line, full content width, color per
§1.3, priority per §1.3. Rows = T-rowKey (left, C-secondary) +
T-rowValue (right-aligned, C-label), columns/step per §3.2, empty
values shown as `—` in C-label (not tertiary). Every value field carries
an accessibility label `"<Key>: <value>"` (ratified, UI.swift:181,230);
row keys are plain labels (VoiceOver reads key+value as the pair).

Current: fonts, colors, right-alignment, and a11y labels all match the
tokens (UI.swift:218-235, 285-295). **Violations are geometric only:**
step 21 → 20, key width 130 → 128, value x 150 → 152 (V-08); the
status-line block spacing (V-09). The screen-lock status string is long
(UI.swift:306) — at 12 medium in 312pt it must fit one line without
truncation; Lidvero must verify at build time, and if it wraps, the block
grows by one 16pt line and the popover budget absorbs it (do not shrink
the font to fit).

### 5.3 Toggle (arm) button — dynamic titles (K3)

Tokens: `NSButton`, `.rounded`, height 28, **T-buttonCompact (11)** —
this is the §2 compact exception — width **intrinsic, recomputed on
every title change**; the second button row re-justifies around it.
Titles (words ratified, do not reword in the styling pass):
`Turn protection on` / `Turn protection off` / `Snoozed — tap to arm`.
Semantics (ratified from UI.swift:349-352): tap arms unless
armed-and-not-snoozed, in which case it disarms.

Current: title logic (UI.swift:331-332) and compact font
(UI.swift:269) match. **Violations:** fixed width 116 with no
re-fit on title change (UI.swift:265) — `Snoozed — tap to arm` at 11pt
is wider than `Turn protection off` and will clip (V-14).
**Consistency bug to fix in the same pass:** the right-click menu arm
item (UI.swift:120,130) toggles purely on `armed` and always says
on/off, while the popover button is snooze-aware — when snoozed+armed
the two surfaces disagree on both title and effect (V-30). Normative:
menu item shows the same title and performs the same action as the
popover toggle button in every state.

### 5.4 Dashboard nav buttons + destructive-adjacent actions (K4)

Tokens: row 1 (`Test page`, `Settings…`, `Log…`, `Quit`) = `.rounded`,
height 28, **T-buttonDefault (font unset)**. Row 2 (`Sound alarm`,
`Snooze`, `Test notify`) = `.rounded`, height 28, **T-buttonCompact**.
All text-only, intrinsic widths, justified per §3.3. `Sound alarm` gets
**no** special color/bezel (no red button — text + §1.2 discipline;
its effect is confirmed by the alarming pill/status/audio, UI.swift:353).

Current: bezel and first-row default font correct (UI.swift:253-263);
row-2 compact font correct (UI.swift:269). **Violations:** height 26
(UI.swift:256, V-12), hardcoded widths and 6pt/4pt gaps
(UI.swift:260-268, V-13).

### 5.5 Secure / blind-keep fields (K5)

Applies to the Gmail app-password field (`passwordField`,
UI.swift:494-497) and Telegram bot-token field (`telegramTokenField`,
UI.swift:499-502). Tokens: `NSSecureTextField`, height 24, full content
width, T-buttonDefault (no font set), placeholder + a11y label per below.
**No reveal/eye toggle** (native secure fields have none — do not add one).

Behavioral rules (all currently implemented — ratified as spec):

1. Loaded value is **always empty** (UI.swift:532,535); a saved secret
   is never written into the field.
2. Placeholder is the only state signal: saved →
   `App password saved — leave blank to keep` /
   `Telegram bot token saved in Keychain — leave blank to keep`;
   unsaved → `App password (stored in Keychain)` / `Bot token from @BotFather`
   (UI.swift:540-550).
3. Save with empty field = keep existing secret; non-empty = replace,
   then clear the field and refresh the placeholder (UI.swift:649-656,677-684).
4. On keychain failure the window stays open, the typed secret **stays
   in the field**, and the error appears in the T-error label
   (UI.swift:659-672). Accessibility labels: `App password`,
   `Telegram bot token` (ratified).

Sibling field: the Bluetooth address field is a normal field (height
24, placeholder carries the format hint, UI.swift:418-424,448) and
**Enroll applies immediately**, unlike everything else which applies on
Save — this asymmetry is documented in-UI (UI.swift:454) and ratified;
do not "unify" it in a styling pass.

**Layout violation attached to this component:** all three
notification-method field groups are laid out stacked and merely
`isHidden`-toggled (UI.swift:488-504,565-569), leaving phantom gaps —
up to ~280pt of blank window for method `None`. Normative: hidden
groups occupy **zero** height; on method change the fields below
reflow up and the window height adapts (§3.4). Same rule collapses the
empty guidance block (V-23/V-24).

### 5.6 Guidance / caption labels (K6)

Tokens: `NSTextField(wrappingLabelWithString:)`, T-caption
(11 regular C-secondary), leading-aligned, frame height =
**lines × 16** computed from the actual string and width (never a fixed
magic height), gap 8 above and below unless a block token says otherwise.
Instances: popover setup hint (UI.swift:243-246), Settings guidance
(UI.swift:484-487), Settings small notes (UI.swift:452-454), enroll
status (same `label(small:)` helper, UI.swift:431-437).

Collapse rule: when the text is empty or the hint's condition is met
(enrolled), the label occupies **zero height** — the popover height
drops 416 (§3.2) instead of leaving a blank band.

Current: style tokens match (UI.swift:244,485). **Violations:** fixed
42pt hint frame with a 50pt step (UI.swift:245-246, V-11); hidden hint
leaves its slot reserved as blank space in the normal enrolled state
(UI.swift:330, V-15); guidance fixed 44pt frame shown even when empty
(UI.swift:484-487,577, V-23). The Settings error label is the one
ratified exception to collapsing (§3.5).

### 5.7 Settings controls (K7)

Tokens: popups `NSPopUpButton` height 26 intrinsic width (ratified
height, UI.swift:459,481); checkboxes height 20 full width, native
checkbox font (UI.swift:461-466 ratified); section rhythm per §3.4.
**Violations:** popup widths 280/220 (V-20); numeric-field right edge
440 ≠ content edge 445 (UI.swift:469, V-21); SMTP port right edge 392
(UI.swift:493, V-22); separator fudge offsets (UI.swift:456,478, V-19);
all step irregularities (V-18); Cancel bezel unset (UI.swift:510, V-26);
footer geometry (UI.swift:511-514, V-27).

### 5.8 Log text view (K8)

Tokens: T-log only; `isEditable = false`, `isSelectable = true`
(ratified, UI.swift:706); native colors. **Violation:** 11.5pt
(UI.swift:705, V-04) → 11pt. Window/scroll geometry ratified (§3.6).

---

## 6. Violations register (current UI.swift vs. this spec)

Every current value that violates §§1-5. "Change to" cites the governing
token. Severity: **C** = color/dark-mode/a11y-meaning risk,
**L** = layout/geometry, **T** = type, **S** = structure (phantom space).

| #    | Sev   | Current (evidence)                                                                                                                                                                                                                                                       | Change to                                                                                     |
| ---- | ----- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | --------------------------------------------------------------------------------------------- |
| V-01 | C     | Pill text `.black` (UI.swift:323)                                                                                                                                                                                                                                        | C-label (§1.1, §5.1)                                                                          |
| V-02 | C     | Pill `isBezeled = true` (UI.swift:213)                                                                                                                                                                                                                                   | `false`; square filled pill (§5.1)                                                            |
| V-03 | C     | Icon tint suppressed when lid closed: `&& !engine.lidClosedNow` (UI.swift:27-28)                                                                                                                                                                                         | Remove lid condition; pure §1.3 matrix (§1.3)                                                 |
| V-04 | T     | Log font 11.5pt (UI.swift:705)                                                                                                                                                                                                                                           | 11pt monospaced (T-log, §2)                                                                   |
| V-05 | T     | Numeric-row labels get C-label (default 12 regular, no secondary) (UI.swift:433-434,468)                                                                                                                                                                                 | C-secondary (T-rowKey, §2, §3.4)                                                              |
| V-06 | L     | Popover width 340, margin 14 everywhere (UI.swift:197,200,205,210,216,220,227,231,245,250,260)                                                                                                                                                                           | Width 344, margin 16, content 312 (§3.2)                                                      |
| V-07 | L     | Header icon 22×22 at x14; title x42 w180; pill x242 (UI.swift:204-216)                                                                                                                                                                                                   | Icon 24×24; title x = 16+24+8 = 48, w 188; pill x = 244 (§3.2)                                |
| V-08 | L     | Row step 21; key w130; value x150 (UI.swift:227-234)                                                                                                                                                                                                                     | Step 20; key 128; value x 152, w 176 (§3.2)                                                   |
| V-09 | L     | Separator gaps 4/14; status block step 30 (UI.swift:220-222,237,239)                                                                                                                                                                                                     | S-sepBlock 8+1+8 everywhere (§3.1)                                                            |
| V-10 | L     | Result block step 30 (UI.swift:250-251)                                                                                                                                                                                                                                  | gap 8 + frame 16 (§3.2)                                                                       |
| V-11 | L     | Hint frame fixed 42, step 50 (UI.swift:245-246)                                                                                                                                                                                                                          | Height = lines×16 from fitting (§5.6)                                                         |
| V-12 | L     | Dashboard button height 26 (UI.swift:256)                                                                                                                                                                                                                                | 28 (§3.3)                                                                                     |
| V-13 | L     | Hardcoded button widths 92/84/64/54 and 116/66/54/64; gaps 6 (row 1) / 4 (row 2) (UI.swift:260-268)                                                                                                                                                                      | Intrinsic widths, justified, gaps ≥8 (§3.3)                                                   |
| V-14 | L     | Arm button fixed w116, title changes without re-fit (UI.swift:265,331-332)                                                                                                                                                                                               | Intrinsic width recomputed per title; row re-justifies (§5.3)                                 |
| V-15 | S     | Hidden hint (enrolled) reserves its slot → blank band (UI.swift:330)                                                                                                                                                                                                     | Collapse to zero; popover height 416 (§3.2, §5.6)                                             |
| V-16 | L     | Settings width 470, margin 25, content 420 (UI.swift:407,418,431,435,440,444 and all x:25 frames)                                                                                                                                                                        | Width 472, margin 24, content 424 (§3.4)                                                      |
| V-17 | L     | Enroll row: gap 7 (322 − (25+290)); button height 24 (UI.swift:448-451)                                                                                                                                                                                                  | Gap 8; address 296 / button 120 (§3.4); button h 28 (§3.3)                                    |
| V-18 | L     | Settings steps drift: header 26 (UI.swift:447) vs 24 (UI.swift:457,479); notes 18/20/20 (UI.swift:452-454); popup label→popup 26/28 (UI.swift:458-460,480-483); checkboxes 22/22/24 (UI.swift:462-466); numeric rows 26 (UI.swift:472-476); fields 26 (UI.swift:488-504) | §3.4 rhythm: header step 26, label→field gap 8, field step 28, checkbox step 24, note step 22 |
| V-19 | L     | Separator magic offsets `sep(y+19)`, `sep(y+22)` (UI.swift:456,478)                                                                                                                                                                                                      | S-sepBlock placement only (§3.1)                                                              |
| V-20 | L     | Popup widths 280 / 220 (UI.swift:459,481)                                                                                                                                                                                                                                | Intrinsic (`sizeToFit()`) (§3.4)                                                              |
| V-21 | L     | Numeric field x370+w70 = 440 ≠ content edge 445 (UI.swift:469)                                                                                                                                                                                                           | Right-align to content edge (x 378 at w70 in new geometry)                                    |
| V-22 | L     | SMTP port x322+w70 = 392, 53pt short of edge; host w290 (UI.swift:492-493)                                                                                                                                                                                               | Port right-aligned; host w 346 (§3.4)                                                         |
| V-23 | S     | Guidance fixed h44, shown empty for method None (UI.swift:484-487,577)                                                                                                                                                                                                   | lines×16; collapse when empty (§5.6)                                                          |
| V-24 | S     | Hidden notify groups keep stacked space (UI.swift:488-504,565-569)                                                                                                                                                                                                       | Zero-height when hidden; reflow + window height adapts (§5.5)                                 |
| V-25 | L     | Error label pinned y48, footer gap 6, footer bottom 14 (UI.swift:508,511-514)                                                                                                                                                                                            | Error bottom = footer top − 8; footer bottom pad 16 (§3.5)                                    |
| V-26 | L     | Cancel button: no `bezelStyle` set (UI.swift:510-511)                                                                                                                                                                                                                    | Explicit `.rounded` on every push button (§3.3)                                               |
| V-27 | L     | Footer: Save right edge 466 (margin 4), gap 6 (UI.swift:511-514)                                                                                                                                                                                                         | Right-align to content edge; gap 8 (§3.5)                                                     |
| V-28 | S     | Settings height fixed 910 regardless of visible groups (UI.swift:407,440)                                                                                                                                                                                                | Derived height ≤912, adapts per method (§3.4) — consequence of V-23/V-24                      |
| V-29 | — doc | Priority comment omits screen-lock (UI.swift:298 vs. code 305-306)                                                                                                                                                                                                       | Comment corrected to §1.3 order; no runtime change                                            |
| V-30 | C     | Menu arm item snooze-blind (title + action) vs. popover toggle (UI.swift:120,130 vs. 331,349-352)                                                                                                                                                                        | Menu mirrors popover toggle title+action in all states (§5.3)                                 |
| V-31 | L     | Cancel has no `Esc` equivalent (UI.swift:510)                                                                                                                                                                                                                            | SHOULD: add `Esc` (§3.3)                                                                      |

Explicitly **not** violations (ratified current behavior): `.font` left
unset on native controls/fields/buttons (§2); NSBox `.separator`
dividers (UI.swift:201,445); no manual C-tertiary/C-controlBg anywhere;
no `appearance` overrides; only `shield`/`shield.fill` used
(UI.swift:13-14); constant menu-bar title/tooltip (UI.swift:57-58);
blind-keep secure-field logic (§5.5); Settings/Log window
style masks (UI.swift:408,697); popover-first-row default button font
vs. second-row 11pt compact exception (UI.swift:269, §2).

---

## 7. Lidvero compliance checklist

- [ ] Light + Dark screenshots: popover in alarming / warning /
      not-enrolled / not-armed / armed, hint visible and hidden;
      Settings for each notification method (no phantom gaps, window
      height adapts); menu bar in each tint state.
- [ ] No clipping: status line (incl. screen-lock string), pill words,
      `Snoozed — tap to arm` at intrinsic width, popup titles.
- [ ] Overlap-free at the §3.2 budgets (472 / 416) — bottom pad absorbs
      slack, nothing collides.
- [ ] VoiceOver pass: menu-bar labels per state (§4.2), row
      `"<Key>: <value>"` labels, secure-field labels, announcements on
      state change and test results.
- [ ] Grep gate on the diff: no `.black`, `.white`, hex/`0x` colors,
      `cornerRadius`/`wantsLayer`, non-{11,12,13,15} font sizes, or
      `systemSymbolName:` values other than `shield`/`shield.fill`.
- [ ] Behavior unchanged except V-30 (menu/popover toggle parity) and
      layout heights from collapsing hidden blocks; engine logic,
      strings (except where a token above ratifies existing wording),
      and a11y labels untouched.

---

_End of spec. Implementation follows §§1-5; §6 is the change list;
§7 is the sign-off gate._
