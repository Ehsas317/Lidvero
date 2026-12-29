# UI.swift Accessibility / WCAG 2.2 + AppKit Audit (read-only)

- **Snapshot:** 2026-12-12 20:43:05 IST, `Sources/Sentinel/UI.swift`, 718 lines, 36,382 bytes,
  SHA-256 `f5ba9422a61c36ecaf3d933b6b5625d478a8ae81f8ae0f83e75b540fc10e8091`.
  Re-verified unchanged at 20:45:40 IST (same mtime/hash) — the concurrent Telegram-UI edits
  had landed before snapshot; **line numbers are ±few lines if the other agent edits after this hash**.
  Re-grep the quoted symbol before applying any fix.
- **Method:** full static read of UI.swift (skill: `accessibility`, WCAG 2.2). Frame traces computed
  from the literal `y`-arithmetic in `loadView()`/`buildView()` (AppKit origin = bottom-left).
  Contrast ratios computed from approximate macOS light-mode sRGB system colors — **no app was run**,
  so dynamic (Dark Mode / increased-contrast) variants and focus behavior marked "verify" need a
  manual QA pass. `Engine.swift`/`Settings.swift` were read only where UI behavior depends on them
  (`snooze`/`disarmNow`/`enroll` semantics); no other files changed.
- **Severity:** P1 = blocks keyboard/VO users or loses safety-critical text · P2 = major WCAG failure,
  workaround exists · P3 = polish/borderline.

---

## P1 — High

### A1. Dashboard popover never takes keyboard focus; VoiceOver cursor stays on the menu-bar item

- **WCAG:** 2.1.1 Keyboard, 2.4.3 Focus Order, 4.1.3 Status Messages (AA/A)
- **Evidence:** `UIController.togglePopover` (~L109) only calls `popover.show(...)`.
  `DashboardViewController` has no `viewDidAppear`, and there is **zero** `makeFirstResponder` /
  `cancelOperation` anywhere in the file (grep-confirmed). Contrast Settings/Log, which correctly set
  `window.initialFirstResponder` (L413/L557, L709). Result: after opening, Tab order starts from
  wherever the status-item button was; VO users get no announcement that a popover opened and the
  cursor does not move into it. Buttons (L260–268) are native and tabbable _if_ the popover window
  becomes key — that is left to NSPopover default behavior.
- **Fix (exact, minimal):** add to `DashboardViewController`:
  ```swift
  override func viewDidAppear() {
      super.viewDidAppear()
      view.window?.makeFirstResponder(armButton) // primary action; Tab continues panic→snooze→test-notify→wraps to row 1
  }
  ```
  Note: `armButton` is an IUO assigned in `loadView()` (L265), so it is non-nil by `viewDidAppear`.
  Optionally also add a `cancelOperation` override that closes the popover via a new `onClose`
  closure (Esc-to-close is currently unverified — transient popovers often close on Esc only when
  they are key).

### A2. `statusLabel` (single line, h=16) truncates the safety instructions

- **WCAG:** 1.4.4 Resize Text, 1.4.10 Reflow, 1.3.1 Info and Relationships
- **Evidence:** `statusLabel.frame = (14, y-22, 312, 16)` (~L220), plain `NSTextField(labelWithString:)`
  = non-wrapping, clips the tail. At 12pt medium (~6.2px/char ⇒ ~50 chars fit in 312px):
  - L306 "Screen lock is not immediate — set Require password: Immediately in System Settings" = **86 chars ⇒ ~half clipped**, including the actual instruction.
  - L302 warning (55 chars) and L304 not-enrolled (52 chars) are borderline-clipped.
- **Fix (exact):** make it wrapping and give the layout +18px:
  - L197: view height `440 → 458`.
  - L218: `NSTextField(wrappingLabelWithString: "")`.
  - L220: frame `y-22,h16 → y-40,h34` (2 lines) and L221 `y -= 30 → y -= 48`.
  - Net effect: everything below shifts down 18, total height +18, bottom margin unchanged (7px, see trace §G).

### A3. Settings window is fixed 470×910, non-resizable, no scroll/min-size — Save can be off-screen

- **WCAG:** 1.4.10 Reflow, 2.1.1 Keyboard (unreachable controls)
- **Evidence:** `NSWindow(contentRect: 470×910, styleMask: [.titled, .closable])` (~L407–408); no
  `minSize`, no `autoresizingMask` on any Settings subview (grep: only Log has one, L703). On a
  13″ laptop at scaled resolution (~700–800pt usable height) the bottom-pinned Cancel/Save
  (y=14, L510–514) render below the screen edge and cannot be reached by mouse; keyboard users can
  Tab there but the focus ring (“focus not obscured”, 2.4.11) is invisible.
- **Fix (exact, follows the Log-window pattern at L701–708):** add `.resizable` to the styleMask;
  `window.minSize = NSSize(width: 470, height: 520)`; wrap `buildView()`’s view as the
  `documentView` of an `NSScrollView` with `hasVerticalScroller = true`,
  `scroll.autoresizingMask = [.width, .height]`, content view `autoresizingMask = [.width]`
  (fields keep their fixed x-offsets; vertical scroll exposes Save on short screens).

### A4. Colored status/error text fails WCAG 1.4.3 contrast (AA normal text = 4.5:1)

Computed vs white (light-mode system colors; Dark-Mode dynamic variants differ, verify manually):

| Text (evidence)                                                                                               | Color               | Ratio                       | Verdict                                                              |
| ------------------------------------------------------------------------------------------------------------- | ------------------- | --------------------------- | -------------------------------------------------------------------- |
| `statusLabel` warning/screen-lock (L302, L306)                                                                | systemOrange        | **2.31:1**                  | FAIL normal + large                                                  |
| `statusLabel` alarming/not-enrolled (L300, L304); `labels["phone"]` (L288); Settings `errorLabel` 11pt (L507) | systemRed           | **3.58:1**                  | FAIL normal (passes 3:1 only)                                        |
| pill text (L323, `.black` on red/orange/green/gray fills, L315–321)                                           | black               | 5.86 / 9.09 / 9.43 / 6.44:1 | **PASS** — keep `.black`                                             |
| row keys, hint, result, Settings small labels (L226, 244, 249, 434, 485)                                      | secondaryLabelColor | ~5.1:1 on white             | PASS, narrow margin; popover vibrancy backdrop may lower it (verify) |

- **WCAG:** 1.4.3 Contrast (Minimum) AA; also 1.4.11 for the shield tint (orange = 2.31:1 < 3:1, L89/L329).
- **Fix (exact, loses nothing semantically — the words already say ALARMING / Not enrolled):**
  in `DashboardViewController.refresh()` set `statusLabel.textColor = .labelColor` in **all**
  branches (delete the per-branch `.systemRed/.systemOrange` assignments L300–306), change
  L288 `labels["phone"]?.textColor = enrolled ? .labelColor : .systemRed` →
  `labels["phone"]?.textColor = .labelColor`, and L507 `errorLabel.textColor = .systemRed` →
  `.labelColor` with the existing text prefixed implicitly by content (optionally prepend "Error: "
  in `parseInt`/save failures). Keep color only where it passes: pill fills and shield tint.
  For the tint itself, if orange must stay distinguishable, use a custom dynamic orange
  (`NSColor(dynamicProvider:)` with a darker light-appearance value ≥3:1 on both appearances).

---

## P2 — Medium

### B1. Arm / disarm / snooze are never announced; “Protected — siren on” is shown while snoozed

- **WCAG:** 4.1.3 Status Messages (AA), 1.3.1
- **Evidence:** `UIController.refresh()` (~L76–82) announces **only** `.warning`/`.alarming` edges.
  `toggleArm` (L130 menu, L349–352 dashboard) and `snooze()` (L354) post nothing. Worse,
  `disarmNow()` actually sets a 60-minute snooze (`Engine.swift` L688), the arm button title flips
  to “Snoozed — tap to arm” (L331), yet `statusLabel` falls through to “Protected — siren on”
  (L309–312) and the status-item label stays “Lidvero, armed and watching” (L96) — false during snooze.
  Snooze _expiry_ also has no announcement path (UI only refreshes on `engine.onChange`; add an
  engine timer if expiry announcement is wanted — out of UI-only scope).
- **Fix (exact):** in `UIController.refresh()`, track `lastAnnouncedArmed`/`lastAnnouncedSnoozed`
  next to `lastAnnouncedState` (L47) and `postAnnouncement(...)` on edges:
  armed→"Lidvero armed — watching your phone", disarmed→"Lidvero protection off — snoozed for 60 minutes",
  snoozed→"Lidvero snoozed for 60 minutes". Add a snoozed branch **before** the armed branches in all
  three surfaces: pill `"SNOOZED"` + gray fill (L314–322), statusLabel
  `"Snoozed — protection paused"` (L299–313), status-item label `"Lidvero, snoozed"` (L91–96).
  Also set `snoozeButton` help: `snoozeButton.setAccessibilityHelp("Pause protection for 60 minutes")`
  next to L267 (button titles are the accessible name — “Snooze” alone hides the duration).

### B2. Save validation errors: silent, no focus move, no invalid marking; hidden SMTP-port field can block Save

- **WCAG:** 3.3.1 Error Identification, 3.3.3 Error Suggestion, 4.1.3 (AA)
- **Evidence:** `parseInt` (~L597–604) only writes `errorLabel`. No `postAnnouncement`
  (unlike the Keychain path L671), focus stays on Save, VO users must hunt to the bottom of a
  910pt window. Additionally `save()` parses `smtpPortField` unconditionally (L614) — if the
  persisted port were ever invalid while the method is ntfy/telegram, Save is blocked by an
  **invisible** field’s error.
- **Fix (exact):** in the `parseInt` failure branch add
  `window?.makeFirstResponder(f)` and `postAnnouncement(errorLabel.stringValue)` before `return nil`.
  In `save()`, parse the port only when `s.notifyMethod == .smtp` (restructure: read
  `notifyPopup` first, else reuse `engine.settings.smtpPort`). Note there is no AppKit
  “aria-invalid” trait for `NSTextField`; focus-move + announcement + the retained `errorLabel`
  text is the native equivalent — do not invent a fake trait.

### B3. Invalid/empty address is accepted silently (enroll pages 5× then “rejected”; Save persists garbage)

- **WCAG:** 3.3.1, 3.3.3
- **Evidence:** `enroll()` (L581–593) disables both controls and pages with whatever was typed,
  including empty — the eventual “rejected (0/5 — need ≥4; check pairing/range)”
  (`Engine.enroll`, L721) misattributes a typo to radio range. `save()` (L616) copies any
  non-empty `addressField` text into `settings.phoneAddress` with no format check; status then
  reports “Enrolled” based solely on non-emptiness (L90/L276).
- **Fix (exact):** add one local predicate used by both `enroll()` and `save()`:
  trimmed text matches `^[0-9A-Fa-f]{2}([:-][0-9A-Fa-f]{2}){5}$`. On failure, **before** disabling
  anything: `enrollLabel.stringValue = "Enter the Bluetooth address like aa-bb-cc-dd-ee-ff."`,
  `postAnnouncement(...)`, `window?.makeFirstResponder(addressField)`, `return`. In `save()`,
  set the same text on `errorLabel` instead and abort. (Keep the existing found<4 flow — it is
  already announced correctly at L587–591.)

### B4. No keyboard shortcuts for Quit / Settings / Log / Cancel (all menu equivalents are "")

- **WCAG:** 2.1.1 Keyboard (partial — Tab works once A1 is fixed), 2.4.7 Focus Visible relies on it
- **Evidence:** right-click menu items all use `keyEquivalent: ""` (L116–126, incl. “Quit Lidvero”
  L126, “Settings…” L123, “Log…” L124); dashboard buttons (L260–268) set no `keyEquivalent`;
  Settings Cancel (L510) has no Esc equivalent (`cancel()` L595 is button-only). The **only**
  shortcut in the file is Save = Return (L513) — correct and native. There is no `NSApp.mainMenu`
  anywhere (grep), so menu-item equivalents in the status-item menu only fire while that menu is
  tracked; they are **not** global ⌘Q/⌘, — do not claim otherwise in release notes.
- **Fix (exact, minimal honest version):** dashboard buttons — `Quit` button `keyEquivalent = "q"`,
  `Settings…` button `keyEquivalent = ","` (both fire while the popover is key, which A1 enables);
  Settings Cancel button `keyEquivalent = "\u{1b}"`. Menu items: leave `""` (or set the same
  equivalents for while-menu-open typing). A true app-wide ⌘Q/⌘, needs a minimal `mainMenu` —
  larger change, explicitly deferred. Do **not** add single-character/global key monitors
  (WCAG 2.1.4).

### B5. All fonts are fixed point sizes — macOS “Larger Text” is ignored

- **WCAG:** 1.4.4 Resize Text (AA) by intent; currently text does not clip at OS settings _because_
  it never scales, which is precisely the failure for users who need it larger.
- **Evidence:** every font is `.systemFont(ofSize:)` (11–15pt; L209, 215, 219, 226, 229, 243–249,
  269, 433, 485, 507, Log L705); grep: **0** uses of `preferredFont(forTextIn:)`.
- **Fix (exact direction, phased):** replace control/body fonts with
  `NSFont.preferredFont(forTextIn: .body)` / `.caption1` variants (defaults ≈ current sizes, so
  the traced frames stay valid at default settings), then derive row heights from
  `fittingSize` when the implementation pass touches A2/A3. Minimum viable first step: dashboard
  buttons + `errorLabel` + row values. Full Dynamic-Type-correct layout (stack views) is out of
  “minimal fix” scope — flag it as its own pass.

### B6. Contradictory status surfaces (pill vs statusLabel vs menu-bar label vs tint disagree)

- **WCAG:** 1.3.1, 3.2.3 Consistent Identification (interpretive)
- **Evidence:** three independent priority chains — status-item label (L92–96: alarming > warning >
  not-enrolled > not-armed > armed), `statusLabel` (L299–313: … > not-enrolled > screen-lock >
  not-armed > armed/chime), pill (L314–322: alarming > warning > **armed** > not-armed),
  tint (L22–31: alarming > warning/not-enrolled/not-armed-orange). Consequences:
  screen-lock-not-immediate ⇒ pill **ARMED** (green) + orange warning text + VO “armed and
  watching”; enrolled=No but armed=Yes ⇒ pill ARMED vs red “Not protected yet”.
- **Fix (exact):** extract one priority function returning `(pillText, statusText, a11yText, tint?)`
  with order: alarming > warning > snoozed > not-enrolled > screen-lock > not-armed >
  armed(chime-only variant) — and drive `refresh()` (L91–97), dashboard status (L299–322) and
  `statusTintColor` (L22–32) from it. This subsumes the snoozed branch in B1.

### B7. Long test/notify results truncate on the single-line `resultLabel`

- **WCAG:** 1.4.10 Reflow; error surfacing (3.3.1) for notify failures
- **Evidence:** `resultLabel` frame (312×16, L248–251) is a non-wrapping label; result strings
  embed free-text detail (L341, L360) that routinely exceeds ~55 chars at 11pt. The full text is
  announced via `postAnnouncement` (good) but the persistent visual record clips.
- **Fix (exact):** in the shared `setText` helper (L183–185) add `field?.toolTip = value`
  (one line, fixes result/status tooltips everywhere). Optionally switch `resultLabel` to
  `wrappingLabelWithString:` with frame height 16→30 and steal 14px from the gap above
  `hintLabel` (trace §G shows hint bottom 93 / result top 85 — only 8px spare, so this needs the
  A2-style +height shift; tooltip-only is the truly minimal fix).

### B8. “Snoozed — tap to arm” likely clips its 116px button; checkbox title likely clips

- **Evidence:** `armButton` width 116 (L265) at 11pt (L269): “Snoozed — tap to arm” (21 chars ≈
  120px) exceeds it; “Turn protection on/off” fits barely. Settings `unknownToggle` (L461):
  73-char title in a 420px frame at default 13pt ≈ 470px needed — the parenthetical tail clips.
- **Fix (exact):** shorten the snoozed title at L331 to `"Snoozed — arm now"` (fits current 116px,
  no layout change). Shorten L461 to `"Siren also on UNKNOWN (default: chime only)"` and put the
  explanation in `unknownToggle.setAccessibilityHelp("…Bluetooth problem…")`.

### B9. Keychain/launch-at-login partial-failure message can clip in the 40px `errorLabel`

- **WCAG:** 3.3.1 (the text exists but is partially unreadable visually)
- **Evidence:** `errorLabel` frame (25, 48, 420, 40) (L506–508), wrapping 11pt ≈ 3 lines max.
  Combined messages (L657–671: launch hint + Gmail-KEYCHAIN + Telegram-KEYCHAIN, each ~90–130
  chars) reach ~250 chars ≈ 4 lines ⇒ last line(s) clipped. Flow otherwise **correct**: settings
  persisted, window stays open, secrets retained for retry (L668 comment), announced at L671.
- **Fix (exact):** L508 height `40 → 64` (top becomes 112; telegram field bottom is 130 ⇒ 18px
  gap; buttons end at 42, label bottom stays 48 ⇒ 6px gap). No other frames move. Optionally
  mirror B2’s focus move: `window?.makeFirstResponder(cancel)` is wrong — focus should go to the
  relevant secret field (`passwordField`/`telegramTokenField`) on respective failures.

---

## P3 — Low / verify

| #   | Finding                                                                                                                                                                                                                                                                                      | Evidence                                                    | Minimal fix                                                                                                                                                                                                                                                                                                     |
| --- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| C1  | Every announcement uses `.high` priority, incl. routine test results/enroll/save — will interrupt VO speech mid-utterance                                                                                                                                                                    | `postAnnouncement` L16–19; callers L139, 346, 364, 590, 671 | Add a `priority` parameter: `.high` only for warning/alarming (L78–79), `.medium` elsewhere. Announcement **element** (`NSApp`) and API use are correct AppKit practice — keep. Note: announcements posted while the screen is locked (alarming state) may not be spoken until unlock; inherent, document only. |
| C2  | Decorative/duplicated elements exposed to VO: `shieldIcon` (image desc “Lidvero”, L13–14, no element exclusion L204–207), row key labels duplicate the value’s combined label (L225 vs L181), `NSBox` separators (L200, L444)                                                                    | as listed                                                   | `shieldIcon.setAccessibilityElement(false)`, key labels `setAccessibilityElement(false)`, separators `.setAccessibilityElement(false)` (loop in `sep()`)                                                                                                                                                        |
| C3  | Status-item help is mouse-only (`toolTip` L58); VO gets the dynamic label (L97, good) but no action hint. Image `accessibilityDescription: "Lidvero"` (L13–14) duplicates the button title “Lidvero” (L57)                                                                                           | L13–14, L57–58, L97                                         | `statusItem.button?.setAccessibilityHelp("Lidvero — click for dashboard, right-click for menu")` beside L58; create the status-item images without `accessibilityDescription` (or rely on the explicit label — verify VO doesn’t double-read)                                                                       |
| C4  | Successful Save closes the window silently (focus destination undefined for an agent app)                                                                                                                                                                                                    | L665–666                                                    | `postAnnouncement("Settings saved")` before `window?.close()`                                                                                                                                                                                                                                                   |
| C5  | Settings-from-dashboard doesn’t close the popover (Log does) — transient popover may linger over the new window                                                                                                                                                                              | L65 vs L66; behavior `.transient` L70                       | Mirror L66: append `self?.popover.performClose(nil)` in the `onSettings` closure (verify — transient may already close on activation)                                                                                                                                                                           |
| C6  | Log window: no `minSize` (shrinkable to unreadable); content refreshes only on `showWindow` (L713), never live while open — new siren/warning events don’t appear for a VO user already reading it                                                                                           | L694–717                                                    | `window.minSize = NSSize(width: 400, height: 200)`; refresh in `windowDidBecomeKey` (needs delegate/callback — small) or accept + document. `initialFirstResponder = textView` (L709) and selectable text are correct.                                                                                          |
| C7  | Hidden notify-method fields (L565–569): verify AppKit’s key-view loop skips `isHidden` fields (expected yes; if a hidden field can take focus, Tab lands in nowhere). Also `guidanceLabel` telegram text (L575, ~210 chars) is borderline for its fixed 44px height at 11pt (3 lines ≈ 40px) | L484–487, L565–569                                          | Verify manually first. If clipping: shorten L575 by ~40 chars (drop the `getUpdates` URL clause into the field’s help) — **or** frame h44→56 with `y-=12→24` before and `y-=34→46` after (shifts fields down 12; last field bottom 130→118 still clears the B9-raised errorLabel top at 112 by 6px).            |
| C8  | Menu-bar state for sighted users is tint-only between warning/degraded (both orange, L22–31) — mitigated by shape (fill vs outline, L84–88) and full text on open; VO label already differentiates (L92–96)                                                                                  | L22–31, L84–97                                              | No change required for AA text; optional custom orange ≥3:1 (see A4) for 1.4.11. Fixed title “Lidvero” (L57) is a **pass**: no width jitter/truncation in the menu bar.                                                                                                                                             |
| C9  | Busy states silent: “paging…” (L337) and enroll “paging 5×…” (L585) update labels only; result announcement follows seconds later                                                                                                                                                            | L335–348, L581–593                                          | `postAnnouncement("Paging phone…")` / `("Enrolling — paging phone 5 times…")` at start (medium priority per C1)                                                                                                                                                                                                 |
| C10 | `hintLabel` fixed h=42 wrap (L245) is exactly 3 lines at 11pt — borderline descender clip; hides when enrolled (L330) leaving a dead gap (acceptable)                                                                                                                                        | L243–246, L330                                              | Verify; if clipped, h42→48 by shifting `resultLabel` down (needs A2 height budget)                                                                                                                                                                                                                              |

---

## G. Geometry traces (computed from source arithmetic; no overlaps found at default fonts)

**Dashboard** (340×440, L197): header y=412 (shield/title), pill (242,412,84,20) fits
“NOT ARMED” at 11pt bold; statusLabel 390–406; 9 rows h=16 step 21 (State/Lid/Phone 368/347/326,
LastCheck/Result/RSSI 287/266/245, LastAlarm/Notification/Mode 206/185/164); separators at
382/301/220/139; hintLabel 93–135 (h=42); resultLabel 69–85; button row 1 (Test/Settings/Log/Quit)
39–65; button row 2 (Arm/Panic/Snooze/TestNotify) **7–33 — only 7px bottom margin**, which is why
A2 must grow the popover height rather than push content down. All button heights 26, widths ≥54
⇒ WCAG 2.5.8 target-size (≥24×24) **passes**; rows are 4px-suppressed spacers in row 2
(arm 130 → panic 134) — spacing exceptions apply (2.5.8 overlap exception), note only.
Fixed 340 width ⇒ no horizontal reflow at larger text until B5 is done.

**Settings** (470×910, `buildView` L439–515; bottom→top highlights): telegramChatIDField 130–154;
**42px dead gap**; errorLabel 48–88; Cancel/Save 14–42. Successive control frames touch but do not
overlap (tightest: enrollLabel top 838 vs addressField bottom 844 = 6px; modePopup top 738 =
“Alarm mode” label bottom 738 = 0px frame-touch, glyphs have internal padding; sep1 at y=781 sits
1px under the “Enrolling applies…” label bottom 782 — visually tight, not overlapping).
`guidanceLabel` 394–438 vs notifyPopup bottom 436 = 2px gap (the L486 comment’s intent works,
but see C7). Numeric fields (370+w70) right-align at 440 < 445 content edge ✓. Conclusion:
**no frame overlaps at shipping fonts**; the risks are A3 (window taller than small screens),
A2/B7/B9/C8/C10 (text longer than its fixed box), and B5 (no scaling path when fonts do grow).

## Passes worth keeping (do not regress in the fix pass)

- Status is **never color-only**: pill text, statusLabel text, row values, shield fill-shape,
  and the dynamic status-item accessibility label (L91–97) all carry the state textually (1.4.1 ✓ modulo B6 consistency).
- Pill black-on-fill contrast passes AA in all four states (A4 table).
- Every dashboard button’s accessible name = visible title; Settings popups/num-fields/password/
  telegram fields all have explicit `setAccessibilityLabel` (L460, 469, 483, 493, 496, 501);
  row values get combined “Key: value” labels (L181).
- `initialFirstResponder` correct in Settings (L413/557) and Log (L709); Save has Return
  key-equivalent (L513); address-field Return triggers Enroll (L449) — native keyboard flow.
- Announcements exist and use the correct API/element for: warning, alarming, test-page result
  (both entry points, L139/L346), test-notify incl. failure (L364), enroll result (L590),
  Keychain/launch-at-login partial failure (L671) — gaps are B1/C4/C9 only.
- Keychain-failure UX flow (settings saved, window stays open, secrets retained, specific
  guidance text) is right; only focus+clipping (B2/B9) need work.
- Log text is selectable and VO-browserable; target sizes ≥24px throughout.

## Suggested fix-pass order

A1 → A2 → A4 → B1+B6 (one shared status function) → B2+B3+B9 (error surfacing bundle) →
A3 → B4 → B7/B8 (one-liners) → C-items opportunistically. B5 needs its own layout decision.
