# LIDVERO — Logo Design System (Datum Hinge 2.0)

Production assets in this directory. Source of truth: `svg/` (hand-authored from the
ChatGPT Round-3 coordinate spec; generator is `build.py`, every coordinate is in it).
Render proof: `contact-sheet.png` + ink table below. Full ChatGPT process: `chatgpt-transcript.md`.

## 1. Concept (winner, and why)

ChatGPT Round 1 produced four concepts; Round 2 (hostile self-critique) killed two and merged two:

| Concept            | Idea                                                                                           | R2 verdict                                                         |
| ------------------ | ---------------------------------------------------------------------------------------------- | ------------------------------------------------------------------ |
| **A. Datum Hinge** | Angled lid slab + horizontal base + structural hinge at left; wedge channel opens to the right | **MERGE → winner base**                                            |
| B. Vero Fold       | Single polygon: L outside, V negative space inside                                             | KILL — 2u V channel collapses at 16px; generic fintech/AI monogram |
| C. Threshold Seal  | Open enclosure + lid slab (shield heritage)                                                    | KILL — reads as antivirus shield; heritage hurts new identity      |
| D. Trusted Gap     | Two separated polygons; the gap is the logo                                                    | **MERGE → merged feature** (controlled negative-space channel)     |

**Winner: Datum Hinge 2.0** = A rebuilt with D's channel as the identity feature, A's tiny
hinge notch deleted, and a structural rectangular hinge column (3u wide) in its place.
Honest characterisation: at 18px monochrome it reads as a bold angular "<"/folded-hinge
bracket (lid slab at 22° over a horizontal base, closed by a vertical hinge spine on the
left, wedge opening right). It does **not** read as a laptop pictogram, shield, padlock or
Bluetooth rune — that was the point — but the "lid" metaphor is abstract, carried by the
22° slab + wedge + (in colour) the gold hinge pillar. The lead should judge that trade-off
on the contact sheet; it is the deliberate outcome of the Round-2 critique, not an accident.

Rejected heritage: Lidvero's shield-point-down + phone cut-out is retired (Round 2: shield
silhouette overwhelms any lid signal and screams generic antivirus).

## 2. Construction (18 × 18 master grid, origin top-left, y down)

All menubar masters are on this grid; app icon/lockups scale the same grid (×48 on 1024).

- **Lid slab** — polygon (3.00,6.80) (14.10,2.30) (15.25,5.14) (4.15,9.64).
  Long axis 22.07° above horizontal (rising right), perpendicular thickness ≈3.0u,
  square end caps, sharp corners (radius 0), no taper.
- **Base slab** — (3.00,12.50)→(15.00,15.50), 12u × 3u horizontal rectangle.
- **Hinge column** — (2.50,7.50)→(5.50,13.50), 3u wide × 6u tall, overlaps lid and base
  (structural connector, no screw/dot/notch).
- **Negative-space channel** — region right of the hinge between lid underside and base
  top; ≈3.4u vertical clearance at the hinge widening to ≈6.0u at x=12. Never filled, never outlined.
- **Armed silhouette** = exact union polygon of the three parts (intersections: hinge-top×lid-cap
  (3.283,7.50); lid-bottom×hinge-right (5.50,9.093)). This union polygon is what `armed.svg` draws.
- Colour version only: hinge rectangle painted in the accent, drawn _under_ lid and base,
  so gold shows only as the hinge pillar inside the channel/left edge (its "datum" block).

### Clearspace & minimum size

- Clearspace: **1.5u** minimum on all sides (2u preferred in app icon). Nothing enters it.
- Menu-bar template: designed at 18px on the 18-grid (1u = 1px at 1×; exact ×2 at 36px).
- App icon: minimum 32px (16px is a stress test only — expect the channel wedge to grey).
- Optical note (ChatGPT R3): shift the mark ~0.25–0.4px left at 18px; the delivered
  masters are mathematically centred and were judged legible as-is on the contact sheet.

## 3. Palette (colour assets only — menubar templates are alpha-only)

| Role                                          | Dark appearance | Light appearance |
| --------------------------------------------- | --------------- | ---------------- |
| App-icon background (squircle, r=230/1024)    | `#171D25`       | `#E9ECEB`        |
| Primary mark                                  | `#F2F3F0`       | `#202830`        |
| Hinge datum accent (colour version only)      | `#D5A65B`       | `#B77E32`        |
| Secondary (unused in current masters)         | `#A8B8C0`       | `#657982`        |
| Alert (state colour in UI, never in template) | `#B85D55`       | `#A9413D`        |

Rule: only the hinge may carry accent colour. Remove it and the mark must still work
(it does — the menubar set is pure alpha).

## 4. Typography (wordmark)

**Manrope SemiBold (600), title case "Lidvero", tracking −0.02em**, fallback stack
`"Manrope","Inter","SF Pro Display","Helvetica Neue",Arial,sans-serif`.
Lockup SVGs carry the wordmark as `<text>` with that stack (not outlined paths) — the PNG
renders substitute the local fallback sans (Manrope/Inter are not installed on this machine).
Before shipping brand-critical lockups, outline the text in Manrope SemiBold on a machine
that has it. No custom V, no LID/VERO split, no italics.

## 5. The six menu-bar states (18-grid, fill #000, alpha carries the drawing)

| State    | Geometry difference (silhouette only)                                                                                 | File                       |
| -------- | --------------------------------------------------------------------------------------------------------------------- | -------------------------- |
| armed    | Complete solid union (lid+hinge+base)                                                                                 | `svg/menubar/armed.svg`    |
| **off**  | Same construction at **2.0u slab thickness** (lid2/base2/hinge2 in `build.py`) — lighter weight, bigger channel       | `svg/menubar/off.svg`      |
| snoozed  | Armed stock with a **2.6u diagonal transparent slice** (40°, through hinge centre) boolean-cut through lid+hinge+base | `svg/menubar/snoozed.svg`  |
| checking | Lid **translated up-right and detached** from the hinge (gap ≥3u); hinge+base core unchanged. No tab, no rays         | `svg/menubar/checking.svg` |
| warning  | Armed + **3×3u tab** rising from the base top into the channel at x=12–15 (lid in normal place). Gap tab→lid ≈3.0u    | `svg/menubar/warning.svg`  |
| alarming | Armed with **expanded base** 17u×5u (0.5,12.5)→(17.5,17.5); lid+hinge unchanged. No rays                              | `svg/menubar/alarming.svg` |

Checking↔warning distinction: checking = detached lid, intact core; warning = attached lid,
channel blocked by a tab. Armed↔alarming: 12×3 base vs 17×5 base.

### Production deviations from the ChatGPT Round-3 spec (all forced by render proof)

1. **Off**: ChatGPT specified a "broken-perimeter 3u outline" and itself flagged it
   unproven. First build (1.5u stroke on the union) rendered as mush at 18px (ink 52.5%,
   _more_ than armed solidity-wise). Rebuilt as 2.0u lightweight filled slabs (ink 23.5%
   @18px, clean). This follows the app's own precedent (`shield` semibold outline vs
   `shield.fill`) in weight terms.
2. **Snoozed**: ChatGPT's slash band missed the hinge and barely nicked the base, and an
   evenodd knockout left solid slash tails outside the glyph (rendered as a scribble;
   first snoozed build was literally blank due to a malformed path, caught by ink check).
   Final: band re-aimed through the hinge centre, applied as a true boolean difference
   (convex half-plane clipping in `build.py`). No solid slash bar — the slice is transparent.
3. **Checking lid** translated (−1.0,+0.4)u from ChatGPT's coordinates so it keeps ≥1u
   canvas margin (theirs touched x=17.98).
4. ChatGPT's Round-3 SVG code block did not survive text extraction; geometry was rebuilt
   from its numeric spec (lid/base/hinge/slash/tab/alarming coordinates above are quoted
   verbatim from that spec).
5. Warning and alarming are exactly as specified; they are the two weakest states at 18px
   (see §7) and are flagged for the lead rather than silently redesigned further.

## 6. Do / Don't

**Do:** preserve the 22° lid angle in every state · keep every feature ≥2u at 18px (3u in the
solid states) · keep the wedge channel open and right-widening · keep square corners ·
design menubar glyphs at 18px, never shrink the 1024 icon · test at 18+36px in both appearances.

**Don't:** add a shield, checkmark, padlock, Bluetooth rune, screw-head or dot · round the
corners · fill or outline the channel · differentiate states by colour/opacity/animation only ·
add gradients/glow/metric decoration to make the large icon "interesting" · put text in the mark.

## 7. Render proof (evidence)

- XML: all 15 SVGs pass `xmllint --noout`.
- Ink coverage (alpha>10, % of pixels) — no blank renders:

  | state    | 18px | 36px | 54px | 128px |
  | -------- | ---- | ---- | ---- | ----- |
  | armed    | 35.5 | 28.2 | 29.0 | 27.9  |
  | off      | 23.5 | 20.3 | 19.4 | 18.8  |
  | snoozed  | 29.3 | 22.6 | 22.5 | 21.1  |
  | checking | 35.8 | 27.9 | 29.2 | 27.9  |
  | warning  | 38.3 | 30.9 | 31.8 | 30.7  |
  | alarming | 53.4 | 43.1 | 45.0 | 43.2  |

- Visual inspection (`contact-sheet.png`, viewed by the designer): app icons and lockups
  clean at 1024/512; at native 18px (×8 nearest) armed, off, checking, alarming read
  instantly; warning reads as armed-with-blocked-channel (smallest wedge notch of the set —
  acceptable, weakest state); snoozed reads as a diagonally sliced mark, distinct from
  checking's detached lid. **Known limits:** (a) monochrome armed is an abstract hinge
  bracket/"<" — product metaphor is subtle without the gold hinge; (b) alarming is
  "armed on a thick plinth" rather than explosive; (c) wordmark PNGs use a fallback font
  (Manrope not installed here). Lead may reasonably ask for a warning/alarming strengthening
  pass — geometry hooks are isolated in `build.py` (`TAB`, `XBASE`).
- Bonus icns attempt **failed honestly**: `iconutil` rejects the generated iconset
  ("Invalid Iconset") despite correct dimensions (Lidvero's own set converts fine; likely a
  PNG chunk/profile detail from rsvg/sips). `renders/iconset/` (10 PNGs, correct sizes) and
  the 1024 master are delivered for the lead to build `Lidvero.icns` by their usual route.

## 8. Files

- `svg/app-icon-dark.svg`, `app-icon-light.svg`, `app-icon-transparent.svg` (1024 canvas)
- `svg/mark-transparent.svg`, `mark-transparent-light.svg`
- `svg/logo-horizontal-{dark,light}.svg`, `logo-stacked-{dark,light}.svg` (dark = for light backgrounds, light = for dark backgrounds)
- `svg/menubar/{armed,off,snoozed,checking,warning,alarming}.svg` (18-grid, alpha-only)
- `renders/`: `app-icon-*-1024.png`, `mark-*-1024.png`, `logo-*-512.png`,
  `menubar/{state}-{18,36,54,128}.png`, `iconset/*.png` (10)
- `contact-sheet.png`, `chatgpt-transcript.md`, `build.py`, `contact2.py`, this file.
  (`prompt{1,2,3}.txt`, `reply*-main.txt`, `ego-*.js`, `chatgpt-*.png` are process evidence.)
