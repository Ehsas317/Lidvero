# Lidvero — Iconography & visual identity

The single source of truth for every SF Symbol Lidvero draws:
`Sources/Lidvero/UIIdentity.swift` (`enum UIIdentity`). Companion to
`docs/UI-UX-REDESIGN-BRIEF.md` (hierarchy §1, state model §2, anti-patterns
§7) and `docs/UI-COPY.md` (voice V1–V5: calm, factual, no false certainty).
State → symbol/tint stays owned by `UITheme.statusStyle(for:)`; this layer
delegates to it and adds the menu-bar glyph, phone-evidence glyphs, channel
glyphs, rendering, fallback, and spoken descriptions.

## 0. What exists today (audit of UI.swift)

| Surface              | Glyph today                                                                                                                                                                        | Code                             |
| -------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------- |
| Menu-bar status item | SF `shield` / `shield.fill` image (leading) + literal text title `Lidvero`; image swapped by `shieldIsFilled(_:armed:)`, colour by `contentTintColor` (`systemRed`/`systemOrange`/nil) | `UI.swift:41-42,129-137,177-182` |
| Dashboard header     | 22pt `NSImageView` showing the same `shield.fill`/`shield` pair, tinted, with a spring "pop" on swap                                                                               | `UI.swift:304-308,479-491`       |
| Everything else      | No symbols at all — state, phone, result, notify are text rows                                                                                                                     | `UI.swift:340-344,403-419`       |

Correction to the premise this was commissioned under: the shield is **not**
hand-drawn (no `NSBezierPath` glyph) and the status item is **not** a text
glyph — it is already an SF Symbol image next to a literal `Lidvero` title. The
real gaps are: (a) no template/size discipline (system-symbol images at
default configuration, whose natural height overshoots the requested point
size by ~3pt), (b) no symbols for phone evidence or channels, (c) no
fallback table, (d) no spoken descriptions for icon-only elements, and
(e) `UITheme`'s state mapping existing in one place with nothing else
agreeing to use it.

## 1. Public API (`UIIdentity`)

| Member                                         | Signature                     | Purpose                                             |
| ---------------------------------------------- | ----------------------------- | --------------------------------------------------- |
| `menuBarSymbolName`                            | `static let: String`          | Menu-bar glyph, primary/armed form                  |
| `statusSymbol(for:)`                           | `(EngineState) -> String`     | Delegates to `UITheme.statusStyle(for:).symbolName` |
| `severityTint(for:)`                           | `(EngineState) -> NSColor`    | Delegates to `UITheme.statusStyle(for:).tint`       |
| `menuBarImage(state:armed:snoozed:pointSize:)` | `-> NSImage`                  | Template status-item image, default 18pt            |
| `alertSymbol(for:)`                            | `(String) -> String`          | Phone-evidence glyph for `FOUND`/`NOT_FOUND`/other  |
| `channelSymbol(for:)`                          | `(String) -> String`          | Glyph per alert channel (rawValue or short name)    |
| `symbolImage(_:pointSize:weight:)`             | `-> NSImage?`                 | The one rendering helper (13pt regular default)     |
| `templateImage(named:pointSize:weight:)`       | `-> NSImage?`                 | `symbolImage` + `isTemplate = true`                 |
| `supportedSymbols`                             | `static let [String: String]` | Fallback table (§5)                                 |
| `resolve(_:)`                                  | `(String) -> String`          | Fallback-walking resolver                           |
| `accessibilityDescription(for:)`               | `(String) -> String`          | Spoken description per glyph (§6)                   |

## 2. Symbol table

| Symbol                          | Used where                                       | Meaning                 | One-line rationale                                                                                                                                     |
| ------------------------------- | ------------------------------------------------ | ----------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `shield.fill`                   | Menu bar (armed), dashboard header               | Lidvero is watching         | Solid silhouette: the only shield form legible at 16pt as a template; matches the existing (owner-approved) shield motif without touching the app icon |
| `shield` (semibold)             | Menu bar (off)                                   | Protection off          | Outline counterpart of the same glyph — quieter when off, strokes thickened to survive 16pt                                                            |
| `shield.slash.fill`             | Menu bar (snoozed)                               | Protection snoozed      | Slashed shield: shape differs from both armed (solid) and off (outline); falls back to outline `shield` where unavailable                              |
| `checkmark.shield.fill`         | Pill/inline, `idle` (via UITheme)                | Watching, OK            | UITheme-owned; checkmark-in-shield = verified-good at pill size, never used in the 16–22pt menu bar                                                    |
| `magnifyingglass`               | Pill/inline, `checking` (via UITheme)            | Checking the phone      | UITheme-owned; literal "looking for the phone"                                                                                                         |
| `exclamationmark.triangle.fill` | Pill/inline, `warning` (via UITheme)             | Warning                 | UITheme-owned; standard caution triangle                                                                                                               |
| `exclamationmark.octagon.fill`  | Pill/inline, `alarming` (via UITheme)            | Siren sounding          | UITheme-owned; octagon = stop, reserved for the one red state                                                                                          |
| `checkmark.circle.fill`         | Pill/inline, `recovering` (via UITheme)          | Recovering              | UITheme-owned; calm closing state, deliberately not alarm-shaped                                                                                       |
| `iphone`                        | Phone line, `FOUND`                              | Phone nearby            | The device that answered — a checkmark would claim generic success, not _what_ answered                                                                |
| `iphone.slash`                  | Phone line, `NOT_FOUND`                          | The phone didn't answer | Slash denies _contact_, not presence — honest per brief §2/V4, never "gone"                                                                            |
| `questionmark.circle`           | Phone line, `UNKNOWN` (+ any unrecognised value) | Couldn't check          | Round `?` is shape-unrelated to the slashed phone — cannot be misread as absence (§3)                                                                  |
| `bell.badge`                    | Alerts line, ntfy                                | ntfy alerts             | Push-subscription bell; badge dot = subscribed/alerts pending                                                                                          |
| `envelope`                      | Alerts line, Email                               | Email alerts            | Universal mail glyph, outline to match `paperplane`                                                                                                    |
| `paperplane`                    | Alerts line, Telegram                            | Telegram alerts         | Telegram's own send glyph; recognised instantly, no explanation needed                                                                                 |
| `bell`                          | Alerts line, unknown/none channel                | Alerts                  | Generic alert; claims no specific channel                                                                                                              |
| `circle.fill`                   | Terminal fallback only                           | (fallback)              | SF Symbols 1 — present on every macOS ≥ 13; drawn only if a chain exhausts                                                                             |

## 3. State → symbol → tint (delegated, unchanged)

`statusSymbol`/`severityTint` forward to `UITheme.statusStyle(for:)` —
exactly one mapping exists, in `UITheme.swift:70-82`, and this layer adds
none. Verified identical (symbol + tint) for all five states.

| EngineState  | Symbol (UITheme)                | Tint (UITheme)       | Menu-bar image (this layer)                                      |
| ------------ | ------------------------------- | -------------------- | ---------------------------------------------------------------- |
| `idle`       | `checkmark.shield.fill`         | `systemGreen`        | `shield.fill` armed / `shield` off / `shield.slash.fill` snoozed |
| `checking`   | `magnifyingglass`               | `controlAccentColor` | `magnifyingglass` (bold)                                         |
| `warning`    | `exclamationmark.triangle.fill` | `systemOrange`       | `exclamationmark.triangle.fill`                                  |
| `alarming`   | `exclamationmark.octagon.fill`  | `systemRed`          | `exclamationmark.octagon.fill`                                   |
| `recovering` | `checkmark.circle.fill`         | `systemGreen`        | per armed/snoozed                                                |

The menu bar used to keep one shield glyph for every state (tint + title
word carried everything). Pixel probes at 18pt showed armed/checking/
warning/alarming rendered **identical** and snoozed identical to off, so
the glyph now swaps shape too — reusing the UITheme state symbols above
(their silhouettes survive 18pt; interior detail inside a shield does
not). Priority mirrors UI.swift's DisplayState chain (alarming > warning

> checking > snoozed > armed/off). State is triple-coded: shape + tint
> (`contentTintColor` = `severityTint`) + short title word — never colour
> alone.

### UNKNOWN vs NOT_FOUND (the row that matters)

Phone evidence is orthogonal to `EngineState` (brief §2); `UITheme` has no
UNKNOWN entry because the engine state machine has no such state — UNKNOWN
lives in `DisplayState` (`UI.swift:63`) and in `lastResult`. Its glyph rules:

| Evidence                                          | Glyph                 | Spoken                         | Never                                                                        |
| ------------------------------------------------- | --------------------- | ------------------------------ | ---------------------------------------------------------------------------- |
| `FOUND`                                           | `iphone`              | "Phone nearby"                 | —                                                                            |
| `NOT_FOUND`                                       | `iphone.slash`        | "The phone didn't answer"      | a bare `?`, a faded phone, anything meaning _absent/gone_                    |
| `UNKNOWN` (and `—`, `never`, empty, unrecognised) | `questionmark.circle` | "Lidvero couldn't check the phone" | `iphone.slash`, empty space, greyed-out phone — anything readable as absence |

`alertSymbol(for:)` fails honest: every unrecognised result maps to
`questionmark.circle`, so a new sentinel can never render as NOT_FOUND by
default. NOT_FOUND's slash denies contact only; UNKNOWN's `?` denies
knowledge only. The two shapes share no strokes — circle-plus-slash-phone
vs circle-plus-question-mark — so they stay distinct in a 13pt glance and
in monochrome print.

## 4. Menu-bar icon evaluation

Decision: **`shield.fill`** (armed form), outline `shield` semibold (off form).

| Candidate                           | @16pt                                                                                                              | @18pt                             | @22pt      | Light/dark (template)                                                                  | Verdict                                                                                                                                     |
| ----------------------------------- | ------------------------------------------------------------------------------------------------------------------ | --------------------------------- | ---------- | -------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------- |
| `shield.fill`                       | Solid silhouette, reads instantly                                                                                  | Same                              | Same       | Alpha-only: system draws black on light menu bar, white on dark, inverted on selection | **Chosen.** Single-weight, no interior detail to collapse; matches dashboard/app-icon shield family                                         |
| `shield.lefthalf.filled`            | Half-tone seam muddies; reads as battery/gauge                                                                     | Seam visible but meaningless      | Acceptable | Same template behaviour                                                                | Rejected: the half-fill encodes nothing Lidvero knows (armed is binary, Gate B unproven), and at 16pt it invites a "half protected" misread     |
| `lock.shield`                       | Padlock + shield = two glyphs in one box, cluttered                                                                | Busy but decipherable             | OK         | Same                                                                                   | Rejected: double metaphor, and a padlock claims locked-down certainty the brief explicitly forbids claiming before Gate B (competitors #12) |
| `antenna.radiowaves.left.and.right` | Thin radiating arcs fade to noise (measured wider box: 18×16 normalised vs shield's 14×16 — detail spread thinner) | Arcs legible, reads "wireless on" | OK         | Same                                                                                   | Rejected: implies continuous broadcast/Bluetooth presence, which Lidvero does not have (it pages on lid close); also not a protection glyph     |

All four resolve on macOS 13+ (verified at runtime, §7). The shield family
shares one bounding box at every size (14×16, 16×18, 19×22 after
normalisation); legibility differences are interior-detail density, which
is why the solid form wins at 16pt and the outline form needs semibold.

**No overlay dot.** `menuBarImage` draws one glyph and nothing else. Brief
§7 forbids "badge counts/exclamations glued to the shield … beyond the §6 #6
short word", and a ~4pt dot on an 18pt shield reads as dust in the menu bar.
Alarming is already triple-coded without a badge: red tint, `Lidvero ALARM`
title word, "Lidvero, alarming" accessibility label + spoken announcement.

Measured rendered sizes (`templateImage`, regular weight; height normalised
to the requested point size, aspect preserved; all `isTemplate = true`,
single `NSSymbolImageRep`):

| Requested | `shield.fill` | `shield` (semibold) |
| --------- | ------------- | ------------------- |
| 16pt      | 14×16         | 15×16               |
| 18pt      | 16×18         | 17×18               |
| 22pt      | 19×22         | 20×22               |

## 5. Template rendering, scale, retina, fallback

- **Template only in the menu bar.** `templateImage` sets `isTemplate = true`
  (system symbol images are template by default; it is set explicitly so the
  contract survives API changes). Alpha carries the drawing; appearance and
  selection highlight carry the colour. Never set a tint colour _and_ bake
  colour into the image.
- **Vector rep, both scales.** `symbolImage` builds
  `NSImage(systemSymbolName:)` + `SymbolConfiguration(pointSize:weight:scale:.medium)`.
  The result holds one `NSSymbolImageRep` — a vector rep AppKit rasterises
  at the backing scale factor (1x/2x) at draw time. No bitmap reps are added
  and none are needed on the SF path; nothing is ever upscaled from a raster.
- **Custom menu-bar templates (sanctioned exception, §7).** `menuBarImage`
  first tries bundled PNG templates (`Resources/MenuBar/<state>-{18,36,54}.png`,
  alpha-only, `isTemplate = true`); on any miss it falls back to the SF
  vector path above. Masters (ChatGPT-designed "Datum Hinge" set,
  2026-12-13): `assets/logo/lidvero/svg/menubar/*.svg` (regenerator:
  `assets/logo/lidvero/build.py`; rationale + transcript alongside).
- **Exact-height normalisation.** SF glyphs measure taller than their point
  size (font-relative). `symbolImage` rescales `image.size` so height equals
  the requested point size, preserving aspect (§4 measurements). This is a
  logical-size change on the vector rep, not a bitmap scale.
- **Fallback (`resolve`).** If `NSImage(systemSymbolName:)` returns nil for
  a name on the running OS, walk `supportedSymbols` until a name resolves;
  unknown names and cycles terminate at `circle.fill` (SF 1, always present
  on macOS ≥ 13). `symbolImage` renders the resolved name, so a missing
  glyph degrades silently instead of blanking or crashing; it returns nil
  only if the terminal fallback also fails. The table covers every name
  this app requests: the menu-bar pair, the four evaluated candidates,
  UITheme's five state symbols, evidence and channel glyphs, and their
  `.fill`/outline neighbours as chain links.

## 6. Accessibility — spoken descriptions

`accessibilityDescription(for:)` maps glyph → sentence; it never returns a
symbol name, and unmapped names yield "Lidvero status icon". State-specific
wording (e.g. warning-by-UNKNOWN vs warning-by-NOT_FOUND) stays with the
caller's labels/announcements (`UI.swift:183-193` already splits those);
these cover the icon's own meaning for icon-only elements.

| Symbol                                        | Spoken                         |
| --------------------------------------------- | ------------------------------ |
| `shield.fill`, `checkmark.shield.fill`        | "Lidvero is watching your phone"   |
| `shield`                                      | "Lidvero protection is off"        |
| `magnifyingglass`                             | "Lidvero is checking the phone"    |
| `exclamationmark.triangle.fill` / `.triangle` | "Lidvero warning"                  |
| `exclamationmark.octagon.fill` / `.octagon`   | "Siren is sounding"            |
| `checkmark.circle.fill` / `.circle`           | "Lidvero is recovering"            |
| `iphone`                                      | "Phone nearby"                 |
| `iphone.slash`                                | "The phone didn't answer"      |
| `questionmark.circle` (+ `.fill`, bare)       | "Lidvero couldn't check the phone" |
| `bell.badge`                                  | "ntfy alerts"                  |
| `envelope`                                    | "Email alerts"                 |
| `paperplane`                                  | "Telegram alerts"              |
| `bell`                                        | "Alerts"                       |
| anything else                                 | "Lidvero status icon"              |

## 7. Do NOT

- No ad-hoc custom glyphs. Exception (owner-approved 2026-12-13): the
  `assets/logo/lidvero/` SVG set ("Datum Hinge": six menu-bar templates +
  app logo/icon, ChatGPT-designed + human-produced vectors) is the
  one sanctioned custom-drawn family — same six state meanings, own
  geometry, sources + generator in `assets/logo/lidvero/`. Menu-bar rendering
  tries the bundled template PNGs first and falls back to SF Symbols via
  `symbolImage` if an asset is missing. Any other custom path needs its
  own deliberate amendment here.
- No emoji anywhere in icon positions (voice rule V1).
- No multicolour template images: menu-bar images are alpha-only templates;
  never bake a colour into a template rep or set `isTemplate` on artwork
  whose colour carries meaning.
- No symbol that implies certainty Lidvero does not have: no padlock/`lock.*`
  before Gate B, no radiowaves implying continuous presence, no
  absence-shaped glyph for UNKNOWN (§3).
- No badges, dots, counts, or exclamation overlays glued to the menu-bar
  shield (brief §7); state rides tint + short title word + label.
- No second copy of the state→symbol/tint mapping: `UITheme` owns it,
  `UIIdentity` delegates. No hardcoded tint colours outside `UITheme`.
- No bitmap scaling of symbols. One sanctioned rasterisation: the
  `assets/logo/lidvero/` menu-bar PNGs (18/36/54px from the SVG masters) ship in
  `Resources/MenuBar/`; the app-icon pipeline (`Resources/`) is separate.
- No symbol name without a `supportedSymbols` entry and a spoken
  description — add both when adding a glyph.

## 8. Verification (macOS 27.2.1, `NSImage(systemSymbolName:)` headless CLI)

Throwaway harness in `/tmp/uiident-harness` (not in the repo) compiled the
real `UITheme.swift` + `UIIdentity.swift` with a stub `EngineState`
(identical cases to `Engine.swift:6-12`). Symbol images resolve without a
running `NSApplication`; no headless limitation was hit.

- All five UITheme symbols + tints: `themeMatches=true`, all resolve.
- Menu-bar candidates `shield.fill`, `shield.lefthalf.filled`, `lock.shield`,
  `antenna.radiowaves.left.and.right`, `shield`: all resolve on this OS.
- Evidence: FOUND→`iphone`, NOT_FOUND→`iphone.slash`,
  UNKNOWN/`—`/`never`/empty→`questionmark.circle`; all resolve.
- Channels: ntfy raw/short→`bell.badge`, Email raw/short→`envelope`,
  Telegram raw/short→`paperplane`, None/empty→`bell`; all resolve.
- `menuBarImage` (8 state×armed×snoozed combos): template, exact heights
  16/18/22pt at request; filled 14×16@16, 16×18@18, 19×22@22; outline
  15×16, 17×18, 20×22.
- Bogus name: `resolve` → `circle.fill`; `symbolImage` returns the
  `circle.fill` fallback image (never nil, never crashes).
- Spoken descriptions: all §6 rows reproduced exactly; bogus →
  "Lidvero status icon".

Package build (`swift build --scratch-path .build-uiident`): no diagnostics
for `UIIdentity.swift`. The build as a whole currently fails in
`UIDashboard.swift` (parallel agent's in-progress file — `override` /
trailing-closure errors at its lines 222/268 across two runs); reported,
not fixed, per ownership. `UIIdentity.swift` itself compiles clean in the
same module invocation and standalone with `UITheme.swift`.

## 9. Adoption notes for other owners (no changes made here)

Exact, mechanical swaps when `UI.swift` is next edited:

1. Delete `shieldImage`/`shieldFillImage` (`UI.swift:41-42`),
   `currentShieldName` (`:123`, `:271`), and `shieldIsFilled` (`:102-105`).
2. Status item: `button.image = UIIdentity.menuBarImage(state: engine.state, armed: armedNow, snoozed: snoozedNow)`
   in `refresh()` (replaces `:177-181`); keep `contentTintColor` but source
   it from the display-state chain as today (menu-bar tint is DisplayState,
   not raw EngineState — `severityTint(for:)` is for EngineState surfaces
   such as the pill).
3. Dashboard header: `shieldIcon.image = UIIdentity.symbolImage(UIIdentity.menuBarSymbolName, pointSize: 22)` initially;
   on swap use `statusSymbol(for:)` if the header should show state, or
   keep the fill/outline pair via `menuBarImage(...)` at 22pt. Drop the
   `shieldPop` animation in warning/alarming per brief §5.
4. Phone line / alerts line (when built per brief §1): prefix with
   `symbolImage(alertSymbol(for: engine.lastResult), pointSize: 13)` and
   per-channel `symbolImage(channelSymbol(for: method.rawValue))`, each
   with `accessibilityDescription(for:)` as its label.
5. App icon (`Resources/AppIcon1024.png`, `Lidvero.icns`): untouched — this
   layer does not redesign it.
