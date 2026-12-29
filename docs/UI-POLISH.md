# Lidvero — UI polish + interaction spec

Normative presentation spec for Lidvero's AppKit UI, consistent with
`docs/UI-UX-REDESIGN-BRIEF.md` (redesign), `docs/UI-A11Y-AUDIT.md`
(accessibility audit) and `docs/UI-COPY.md` (voice V1–V5). The reusable
primitives that implement this spec live in `Sources/Lidvero/UIInteraction.swift`
(`Interaction`); they compose with `UITheme` (`Sources/Lidvero/UITheme.swift`),
`Motion` (`Sources/Lidvero/UIMotion.swift`), `A11y`
(`Sources/Lidvero/UIAccessibility.swift`) and `UICopy`
(`Sources/Lidvero/UICopy.swift`) and are **not yet wired into `UI.swift`** —
adopting them changes presentation only, never engine behaviour.

Every claim below cites a file/symbol/line so a contributor can verify it
against the tree instead of trusting this document.

---

## 1. The primitives (`Interaction`, `Sources/Lidvero/UIInteraction.swift`)

| Helper                                                  | Contract                                                                                                                                                                                                                                            | Composes with                                                                                                    |
| ------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------- |
| `Interaction.primaryAction(_:action:target:)`           | Rounded, semibold, system-accent-tinted bezel (`UITheme.accent`, `UITheme.swift:52`); **no** `"\r"` key equivalent — one default button per window is the caller's decision (contrast `UITheme.primaryButton`, `UITheme.swift:166-171`)             | `A11y.focusRingFix` (`UIAccessibility.swift:79-83`), hover (below)                                               |
| `Interaction.quietAction(_:action:target:)`             | Flat `.shadowlessSquare` bezel, caption font (`UITheme.captionFont`, `UITheme.swift:40`), no tint — for "Send test alert" (`UICopy.Dashboard.sendTestAlertButton`, `UICopy.swift:89`) so it never competes with arm/disarm                          | same                                                                                                             |
| `Interaction.destructiveAction(_:action:target:)`       | Neutral rounded semibold button (no red bezel, brief §7); two-step confirm is driven by the controller via `armConfirmation`/`confirmArmed`/`consumeConfirmation` (§5)                                                                              | same                                                                                                             |
| `Interaction.chainFocus(_:in:)`                         | Sets `nextKeyView` in array order, last → `nil`, seeds the container window's `initialFirstResponder` with the first view. Hidden/disabled stops are skipped by AppKit's `nextValidKeyView`, so hidden Settings fields need no re-chaining          | fixes the audit's "no code sets `nextKeyView` anywhere" (`UI-A11Y-AUDIT.md` §1)                                  |
| `Interaction.setInitialFocus(_:in:)`                    | `window.initialFirstResponder = view` + `makeFirstResponder` (today only hand-rolled at `UI.swift:380` dashboard and `UI.swift:606` settings)                                                                                                       | —                                                                                                                |
| `Interaction.installShortcuts(on:save:cancel:target:)`  | Finds the Save/Cancel buttons by `target`+`action` and sets `"\r"` / Escape (`"\u{1B}"`); never clobbers an existing Return/Escape owner; `nil` opts out per wiring. Tab order is separate (`chainFocus`). First match wins if selectors are shared | existing Save `"\r"` today (`UI.swift:759`); audit Fix 9                                                         |
| `Interaction.announce(_:priority:)`                     | Rate-limited VoiceOver announcement, main-thread only, returns whether it posted (§4)                                                                                                                                                               | `A11y.announce` (`UIAccessibility.swift:63-68`)                                                                  |
| `Interaction.resetAnnouncementCoalescing()`             | Clears coalescer state (tests; surfaces that must guarantee the next message speaks)                                                                                                                                                                | —                                                                                                                |
| `Interaction.installHoverHighlight(on:)`                | Alpha 0.88 on mouse-enter, 1.0 on leave, `Motion.pressFeedbackDown/Up` on mouse-down/up; mouse-event-only detection so keyboard activation never dips; no-op under Reduce Motion                                                                    | `Motion.pressFeedbackDown/Up` (`UIMotion.swift:261-280`), `Motion.reducedMotionEnabled` (`UIMotion.swift:54-56`) |
| `Interaction.hitTarget(_:atLeast:)`                     | ≥28pt hit target **without moving the bezel** for factory buttons (frame untouched; only the `hitTest` rect grows — §3); falls back to `A11y.hitTarget` frame growth for foreign views                                                              | `A11y.hitTarget` (`UIAccessibility.swift:97-117`)                                                                |
| `Interaction.emptyStateView(title:message:symbolName:)` | Centered symbol + title + one-sentence message (`UITheme.sectionTitleFont`/`captionFont`, `UITheme.swift:34,40`) for the log window and any list                                                                                                    | `UICopy.EmptyStates` (`UICopy.swift:324-333`), `UICopy.LogWindow.emptyText` (`UICopy.swift:475`)                 |

Button factories return an expanded-hit-test `NSButton` subclass so
`hitTarget` can grow the acceptance rect without touching the frame; the
visible type is still plain `NSButton` and callers set frames as today
(e.g. the dashboard helper at `UI.swift:357-363`, height 26 at
`UI.swift:360` — all eight dashboard buttons currently fail the 28pt bar,
audit §3b).

## 2. "One screen, one glance" checklists

Owner question, answerable in 1 second (brief §1): **(a)** protected?
**(b)** phone nearby right now? **(c)** anything wrong?

### Dashboard popover (`DashboardViewController`, `UI.swift:254-533`)

- ☐ Line 1 answers (a) in one verb-first sentence, always `.labelColor`
  (today `UI.swift:423-425`; canonical copy `UICopy.Dashboard.status*`,
  `UICopy.swift:33-44`). The screen-lock fault is a smaller caption line
  under it, never a replacement (today it masks protection, `UI.swift:444`).
- ☐ The pill is the **only filled element** and always word + colour:
  `ARMED`/`OFF`/`SNOOZED`/`CAN'T CHECK`/`WARNING`/`ALARMING`
  (`UI.swift:456-464` fills today; pill text `UI.swift:466`).
- ☐ One plain-text phone line answers (b) with time + verdict + cause
  (today split across `UI.swift:340-342` rows; `DisplayState` honesty at
  `UI.swift:52-67` — UNKNOWN is never "phone gone", brief §2).
- ☐ Alerts delivery answers half of (c) in caption text (today the
  `notify` value at `UI.swift:418`).
- ☐ Exactly **one** primary action: the arm toggle via
  `Interaction.primaryAction`, snooze-aware title (today `UI.swift:493`,
  width must be intrinsic — fixed 116pt clips it, brief §5).
- ☐ Snooze sits beside the primary and becomes **Cancel snooze** while
  snoozed (today `snooze()` at `UI.swift:516` silently extends 60 min).
  Disarm copy discloses engine truth: "Turn off for 60 min"
  (`Engine.disarmNow` snooze, brief §5).
- ☐ Panic is separated below a separator and two-step confirmed (§5);
  today it is a 66pt plain button 4pt from Snooze (`UI.swift:370-371`)
  firing `panicNow()` directly (`UI.swift:515`).
- ☐ No Quit in the popover (today `UI.swift:367`; it lives in the menu,
  `UI.swift:222`, with the same confirm treatment if kept).
- ☐ Setup hint shows **only** when setup is incomplete (today's condition
  `UI.swift:492`); it never competes in normal state.
- ☐ No shield pop / pill-fill animation in warning/alarming; Reduce
  Motion gate stays (`UI.swift:80`, animations `UI.swift:470-489`).

### Status menu (context menu + status item, `UIController`, `UI.swift:111-250`)

- ☐ Menu-bar title carries a short word, not colour alone (`Lidvero` /
  `Lidvero off` / `Lidvero !` / `Lidvero ALARM`); today static `UI.swift:132` with
  static tooltip `UI.swift:133` (brief §6 #6 — amend DESIGN-SPEC §4.2).
- ☐ Status-item spoken label names the state (today `UI.swift:183-193`,
  applied `UI.swift:193`; canonical `UICopy.StatusMenu.a11y*`,
  `UICopy.swift:117-125`).
- ☐ Menu arm title matches the popover arm title in every state,
  including snoozed (today they disagree: menu `UI.swift:216` vs popover
  `UI.swift:493`).
- ☐ Disabled status row is honest about setup (`UI.swift:211` today;
  `UICopy.StatusMenu.statusPhoneNotSetUp`, `UICopy.swift:104`).
- ☐ Quit is separated below a separator (today `UI.swift:222`) and, if
  confirmation is adopted, uses the same two-step pattern as panic.

### Settings window (`SettingsWindowController`, `UI.swift:538-1154`)

- ☐ First viewport (520pt minimum, `UI.swift:596`) shows **Phone +
  Protection** complete; Alerts header visible (brief §5).
- ☐ Groups in ownership order: Phone → Protection → Alerts → Recording
  (own group, privacy first) → Extra checks → Advanced (brief §4; today
  one flat column `UI.swift:632-766`, recording buried at
  `UI.swift:684-696`).
- ☐ Binary settings are switches, multi-select notify stays checkboxes,
  bounded choices are popups (brief §4; today toggles are checkboxes
  `UI.swift:663-672,684,742,749`, notify `UI.swift:701-706` correct).
- ☐ Cancel/Save live in a **sticky footer outside the scroll** with an
  always-reserved error slot (today inside the 1378pt document at
  `UI.swift:756-760`, `errorLabel` at `UI.swift:752-754`).
- ☐ Return = Save, Escape = Cancel via `Interaction.installShortcuts`
  (today only Save's `"\r"` at `UI.swift:759`); the address field's
  Return still enrolls (`UI.swift:642`).
- ☐ Explicit Tab chain in visual order via `Interaction.chainFocus`
  (today: zero `nextKeyView` assignments, audit §5b) and initial focus
  on the address field (`UI.swift:606`, kept).
- ☐ Every validation failure announces **and** focuses the offending
  field — including numeric fields (today `parseInt` is silent,
  `UI.swift:968-975` writes `UI.swift:971`; audit Fix 1).
- ☐ Saved-secret fields update their spoken label when the placeholder
  changes to the saved variant (`UI.swift:807-823`; audit Fix 10).

### Log window (`LogWindowController`, `UI.swift:1159-1184`)

- ☐ Window title names it ("Lidvero — Event Log", `UI.swift:1164`;
  `UICopy.LogWindow.title`, `UICopy.swift:474`).
- ☐ Empty case uses `Interaction.emptyStateView` (symbol + title +
  one sentence) instead of bare text (today `"(no events yet)"` at
  `UI.swift:1182`; `UICopy.LogWindow.emptyText`, `UICopy.swift:475`).
- ☐ Text stays selectable, not editable, mono (`UI.swift:1170-1172`),
  initial first responder (`UI.swift:1175`).
- ☐ The text view gets an accessibility label (today none — the one
  unnamed control of 53, audit §3d).

## 3. Spacing rhythm (from `UITheme`, `UITheme.swift:17-27`)

| Token                               | Value | Where it is used                                                                                                                                                      | Today in `UI.swift`                                                                                                                                             |
| ----------------------------------- | ----- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `spacingXS` (`UITheme.swift:17`)    | 4pt   | Intra-control gaps only: pill icon↔text (`UITheme.swift:233`)                                                                                                         | Nothing may sit 4pt from a destructive neighbour — panic/Snooze gap is exactly this today (`UI.swift:370-371`), the mis-tap the redesign removes (brief §6 #10) |
| `spacingS` (`UITheme.swift:18`)     | 8pt   | Pill horizontal padding (`UITheme.swift:239,245`); empty-state stack rhythm (`UIInteraction.emptyStateView`); **minimum gap between adjacent buttons** (brief §6 #10) | Dashboard/popover margins are literals (14pt at `UI.swift:300`) — adopted values land here                                                                      |
| `spacingM` (`UITheme.swift:19`)     | 12pt  | Within-group block separation (label → control group)                                                                                                                 | Guidance block offset today (`UI.swift:709`, `y -= 12`)                                                                                                         |
| `spacingL` (`UITheme.swift:20`)     | 16pt  | Between groups inside one section                                                                                                                                     | Row pitch today is literal 21pt (`UI.swift:338`) — rhythm target, not yet adopted                                                                               |
| `spacingXL` (`UITheme.swift:21`)    | 20pt  | Caption-to-field and hint-to-field spacing                                                                                                                            | Hint rows pitch 20 today (`UI.swift:646-647`)                                                                                                                   |
| `spacingXXL` (`UITheme.swift:22`)   | 24pt  | Section pitch; field height base (fields are 24 today, `UI.swift:615`)                                                                                                | Numeric rows pitch 26 (`UI.swift:678-683`) — rhythm target                                                                                                      |
| `cornerRadius` (`UITheme.swift:27`) | 6pt   | Grouped-content cards (`UITheme.styleGroupedView`, `UITheme.swift:89-97`)                                                                                             | Pill uses its own height/2 (`UITheme.swift:242`); the shipped pill's layer radius 10 (`UI.swift:319`) vs spec is brief §6 #9 — decide once                      |

Honesty note: `UITheme` itself says integration is the caller's job
(`UITheme.swift:9-10`); `UI.swift` does not consume these tokens yet.
New code uses the tokens; existing literals are migrated only when their
surface is next touched (see §7).

**Hit targets without visual change.** `A11y.hitTarget`
(`UIAccessibility.swift:97-117`) grows the frame, so the bezel grows too
(its own shortcut note, `UIAccessibility.swift:92-95`).
`Interaction.hitTarget` upgrades this for factory buttons: the returned
button class overrides `hitTest(_:)` to accept points up to
`(28 − size)/2` outside the frame while frame and bezel stay
pixel-identical — the Apple-native answer for small controls. Foreign
views fall back to frame growth (documented in code). Expansion is
clipped by superview bounds at layout edges.

## 4. Announcement matrix

All announcements go through `Interaction.announce` (main-thread only,
`.high` priority — the existing helper already posts high,
`UI.swift:44-47`; canonical strings are the `UICopy` sentence-case
forms, `UICopy.swift:128-134`). **Rate rule (exact):** a message
identical to the last announced message is dropped while within 1.0s of
that announcement; any message arriving <0.3s after the last announcement
is dropped (max ~1 per 300ms) regardless of priority; dropped messages
do not move either timestamp. Empty/whitespace messages drop. Call
`Interaction.resetAnnouncementCoalescing()` only in tests or when the
next message must speak unconditionally. Alarming/siren/failed-save
events are edge-triggered (`UI.swift:150-176`), so in practice they do
not land inside a 300ms burst; if one ever does, it is dropped by design
rather than queued — the pill/status text still shows the state.

| Event                         | When (trigger)                                                          | Exact string (canonical target)                                                                                                                                    | Today                                                                                |
| ----------------------------- | ----------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------ |
| Armed                         | arm edge in `refresh` (`UI.swift:169-170`)                              | `Lidvero is armed and watching for your phone.` (`UICopy.swift:133`)                                                                                                   | `Lidvero armed — watching your phone` (`UI.swift:170`)                                   |
| Disarmed                      | disarm edge (`UI.swift:171-172`)                                        | `Lidvero protection is off.` (`UICopy.swift:134`)                                                                                                                      | same meaning (`UI.swift:172`)                                                        |
| Snooze started                | snooze edge (`UI.swift:165-166`)                                        | `Lidvero snoozed until <time>. Protection is off.` (`UICopy.swift:130`)                                                                                                | `UI.swift:166`                                                                       |
| Snooze ended (armed)          | snooze-end edge (`UI.swift:167-168`)                                    | `Lidvero snooze ended. Protection is on.` (`UICopy.swift:131`)                                                                                                         | `UI.swift:168`                                                                       |
| Snooze cleared (disarmed)     | snooze-end edge (`UI.swift:167-168`)                                    | `Lidvero snooze cleared. Protection is off.` (`UICopy.swift:132`)                                                                                                      | `UI.swift:168`                                                                       |
| Warning — phone didn't answer | `state → .warning` with NOT_FOUND (`UI.swift:153`)                      | `Lidvero warning. The phone didn't answer. Unlock the Mac to cancel.` (`UICopy.swift:128`)                                                                             | `UI.swift:153` (correct for this cause only)                                         |
| Warning — couldn't check      | `state → .warning` with UNKNOWN                                         | `Lidvero warning. Lidvero couldn't check the phone. Unlock the Mac to cancel.` _(new string; no `UICopy` constant yet — brief §2 requires the split `UI.swift:153` lacks)_ | conflated at `UI.swift:153`                                                          |
| Alarming (chime mode)         | `state → .alarming`, mode ≠ siren (`UI.swift:154`)                      | `Lidvero is alarming. Unlock the Mac to stop the siren.` (`UICopy.swift:129`)                                                                                          | `UI.swift:154`                                                                       |
| Siren started                 | `state → .alarming`, mode = siren (siren starts in engine, brief §5)    | `Lidvero siren started. Unlock the Mac to stop the siren.` _(audit Fix 5 wording, V5 punctuation)_                                                                     | silent distinction today                                                             |
| Siren stopped                 | `.alarming → .recovering/.idle` edge                                    | `Lidvero siren stopped. The alarm is cancelled.` _(audit Fix 5)_                                                                                                       | silent today (`default: break`, `UI.swift:155`)                                      |
| Recording started             | recorder start (engine callback, audit Fix 6)                           | `Lidvero recording started. Buffering sound on this Mac.` _(audit Fix 6)_                                                                                              | never announced anywhere in UI                                                       |
| Recording stopped             | recorder stop while recording (audit Fix 6)                             | `Lidvero recording stopped.` _(audit Fix 6)_                                                                                                                           | never announced                                                                      |
| Settings saved (clean)        | save success, window closes (`UI.swift:1131-1132`)                      | `Settings saved.` (`UICopy.Errors.settingsSavedPrefix` trimmed, `UICopy.swift:269`)                                                                                | silent today (audit Fix 1)                                                           |
| Settings saved with problems  | save with non-fatal messages (`UI.swift:1135-1137`)                     | `Settings saved. <problem>…` — composed text verbatim (`UICopy.Errors.*`, `UICopy.swift:264-269`)                                                                  | `UI.swift:1137`                                                                      |
| Save failed — validation      | any `errorLabel` write in `save()` (`UI.swift:990,1000,1006,1027,1043`) | the exact `errorLabel` string (`UICopy.Errors.*`, `UICopy.swift:256-263`)                                                                                          | announced today at those sites                                                       |
| Save failed — numeric/port    | `parseInt` failure (`UI.swift:971`)                                     | `Enter a whole number for <name>, from <lo> to <hi>.` (`UICopy.Errors.wholeNumber`, `UICopy.swift:252-254`)                                                        | **silent today** (audit Fix 1) — announce + focus the field                          |
| Channel send failed           | test-alert / incident result (`UI.swift:526`, dashboard result line)    | the result string verbatim, built from `UICopy.Errors.*` per channel (e.g. `ntfyNetworkError`, `UICopy.swift:285-287`; `telegramTokenInvalid`, `UICopy.swift:291`) | announced today (`UI.swift:526`); brief §6 #7 stops discarding `ok` (`UI.swift:527`) |

Test-page results keep the existing announcement (`UI.swift:235`,
`UI.swift:508`) with wording from `UICopy.TestResults`
(`UICopy.swift:337-359`). Nothing announces on a timer or poll; every
row above is edge-triggered or completion-triggered.

## 5. Destructive-action pattern (panic / Quit-class actions)

**Why a panic must never be one stray click.** Today "Sound alarm" is a
66pt plain button 4pt from Snooze (`UI.swift:370-371`) firing
`engine.panicNow()` on the first click (`UI.swift:515`, brief §5).
Manual panic is a _test_ — real alarms are automatic — so friction
costs nothing, while one tired tap costs a full-volume siren (brief §5,
§6 #4). The engine already no-ops panic in warning/alarming (brief §5);
the UI pattern below is the visual half of the same guarantee.

**Pattern (controller stays in control; the button keeps the caller's
target/action):**

```swift
@objc func panic(_ sender: NSButton) {
    guard Interaction.confirmArmed(sender) else {
        Interaction.armConfirmation(sender)   // first click: arm only
        return                                 // action does NOT fire
    }
    _ = Interaction.consumeConfirmation(sender)
    engine.panicNow()                          // second click: fire
}
```

| Aspect                                                          | Exact behaviour                                                                                                                                                                                                                                                                                                                                                      |
| --------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Idle title                                                      | Caller's title, e.g. `Sound siren` (`UICopy.Dashboard.soundSirenButton`, `UICopy.swift:87`)                                                                                                                                                                                                                                                                          |
| First click                                                     | Arms only. Title becomes `Click again to confirm`; bezel tints warning-orange at 30% (`UITheme.warning`, `UITheme.swift:54` — caution, not alarm red, brief §7); spoken label becomes `<title>. Click again to confirm.` with help `This action needs a second click within 3 seconds.` No announcement is posted for arming (the focused button's label carries it) |
| Second click ≤3s (default window, `armConfirmation(_:window:)`) | `consumeConfirmation` restores title/bezel/label and returns true; only then does the controller fire                                                                                                                                                                                                                                                                |
| Click after window                                              | `confirmArmed` finds the deadline passed, restores the button, returns false — the click **re-arms** and does not fire                                                                                                                                                                                                                                               |
| Expiry                                                          | A main-queue timer restores the button at the deadline as a courtesy; the deadline check in `confirmArmed` is authoritative                                                                                                                                                                                                                                          |
| Cancel                                                          | `Interaction.disarmConfirmation(_:)` — call when the popover closes, the button is disabled, or the surface refreshes into a no-op state (warning/alarming)                                                                                                                                                                                                          |
| Disabled while warning/alarming                                 | Recommended alongside (engine no-ops regardless, brief §5); disabling mid-window must call `disarmConfirmation`                                                                                                                                                                                                                                                      |

The same pattern covers Quit-from-popover if it is kept at all (brief §5
prefers removing it there), and any future irreversible action. Routine
or reversible actions never use it — no modal `NSAlert` for a test-class
action (brief §5's alert suggestion is superseded by this inline
two-step, which keeps one-tap _intentional_ confirmation without a
modal).

## 6. What we deliberately do not do

(brief §7, `UI-UX-REDESIGN-BRIEF.md:255-275`, plus interaction corollaries)

- **No threat levels, scores, gauges, or "confidence %".** RSSI is a band
  word (`weak/okay/strong`), never a fabricated percentage.
- **No red-alert aesthetics.** Red is reserved for the ALARMING pill and
  real errors (`UITheme.danger`, `UITheme.swift:55`; today
  `statusTintColor`, `UI.swift:92-100`). The panic button stays neutral;
  arming tints orange, never red; no flashing.
- **No second accent colour.** System colours only (`UITheme.swift:44-55`);
  the primary button's tint is the user's system accent at 18% alpha.
- **No animation competing with the siren:** no shield pop/pill pulse in
  warning/alarming; Reduce Motion gates everything (`UI.swift:80`,
  `Motion.reducedMotionEnabled`, `UIMotion.swift:54-56`). Hover/press
  feedback is alpha-only and mouse-only — never a scale/bounce.
- **No gamification, streaks, badges, or celebratory states.** "Phone
  found 9/10" is a Log fact, not a score.
- **No nagging onboarding.** Setup hint only while setup is incomplete
  (`UI.swift:492`); no first-run tour, no hover tooltips as the only
  explanation, no daily reminders.
- **No icon-tile rows, telemetry cards, or fake phone battery** (Lidvero has
  no phone-battery source). Text buttons are the HIG standard here.
- **No announcement chatter:** no polling announcements, no coalescer
  bypass (`.high` does not skip the 300ms rule, §4), no announcing
  intermediate "checking…" states that resolve in under a second.
- **No keyboard-only or mouse-only affordances:** every hover effect has
  a keyboard equivalent (focus ring via `A11y.focusRingFix`); press
  feedback never implies state a keyboard user cannot reach.
- **No new menu-bar encodings beyond words:** no badge counts glued to
  the shield beyond the brief §6 #6 short word.

## 7. Remaining polish (prioritized, max 12)

| #   | What                                                                                                                                                                                       | Why it matters for the owner                                                                                 | Effort                               | Risk                                                                                                 |
| --- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------ | ------------------------------------ | ---------------------------------------------------------------------------------------------------- |
| 1   | Wire two-step panic: replace plain button (`UI.swift:370`) + direct handler (`UI.swift:515`) with `destructiveAction` + §5 contract; separate below separator; disable in warning/alarming | One stray click can no longer sound the siren; manual panic is only a test                                   | S                                    | Low — manual path only; automatic alarms untouched                                                   |
| 2   | Adopt `primaryAction` for the arm toggle and `quietAction` for Send test alert; remove Quit from popover (`UI.swift:367`)                                                                  | One obvious action per surface; arm/disarm stops competing with utility buttons                              | S                                    | Low — title-width reflow on snooze-aware titles (`UI.swift:493`)                                     |
| 3   | Route every `postAnnouncement` (`UI.swift:44-47`) through `Interaction.announce`; add siren-started/stopped + recording rows (§4)                                                          | VoiceOver owners hear state changes without bursts; closes audit Fix 1/5/6 silence                           | S (routing) / M (recording callback) | Medium — 300ms rule can drop a badly-timed first message; edge-triggered callers make this rare (§4) |
| 4   | `chainFocus` + `setInitialFocus` on dashboard and settings; `installShortcuts` Escape→Cancel                                                                                               | Keyboard/VoiceOver order becomes guaranteed, not subview accident (audit §5, Fix 8/9); Escape always cancels | S                                    | Low — hidden/disabled stops auto-skip                                                                |
| 5   | `hitTarget` adoption via factories (dashboard 26pt `UI.swift:360`, settings 20–24pt `UI.swift:615,664-672`)                                                                                | 3/53 controls ≥28pt today (audit §2); invisible expansion for factory buttons means zero layout churn        | M                                    | Medium — fallback views grow visually; migrate surface-by-surface                                    |
| 6   | Log window: accessible name + `emptyStateView` for the empty case (`UI.swift:1170-1172,1182`)                                                                                              | The one unnamed control (audit §3d) and the bare `(no events yet)` text become a named, explained surface    | S                                    | Low                                                                                                  |
| 7   | Pill/shield spoken state (audit Fix 4): `A11y.role`/`label` on pill (`UI.swift:313-321`) and shield (`UI.swift:304-308`)                                                                   | Colour-adjacent state reaches VoiceOver as words, matching the visible pill text (`UI.swift:466`)            | S                                    | Low                                                                                                  |
| 8   | Fix silent numeric save failures: announce + focus in `parseInt` (`UI.swift:971`, audit Fix 1)                                                                                             | Today Return on Save can produce silence with no idea which of six fields is wrong                           | S                                    | Low                                                                                                  |
| 9   | Dashboard 4-line hierarchy (brief §1/§6 #1): cut 9 rows to protection sentence + pill + phone line + alerts line; diagnostics to Log                                                       | The 2-second read (protected? phone nearby? wrong?) replaces a 9-row scan                                    | M                                    | Medium-high — owners who read RSSI/counts lose them from the popover (Log keeps them)                |
| 10  | Settings regroup + sticky footer (brief §4/§6 #5): footer out of the scroll document (`UI.swift:756-760`), Recording own group (`UI.swift:684-696`)                                        | Save/Escape always reachable; opt-in microphone exfiltration no longer hides inside Protection               | L                                    | Medium — layout rework; settings keys unchanged if fields move verbatim                              |
| 11  | Menu-bar words (brief §6 #6): dynamic title/tooltip in `refresh` (`UI.swift:132-133` static today)                                                                                         | Café glance and colour-blind read are the same fix                                                           | S                                    | Low-medium — menu-bar width churn; needs the DESIGN-SPEC §4.2 amendment                              |
| 12  | UNKNOWN-honest announcements + copy adoption (brief §6 #2): split `UI.swift:153`, replace literals with `UICopy` constants per `docs/UI-COPY.md` §2–3                                      | The ears hear "couldn't check", never "phone missing" (Lidvero-design §2 core guarantee)                         | S                                    | Low — wording only; lint forbidden UNKNOWN phrases                                                   |

## 8. Adoption notes for integrators (exact `UI.swift` touch points)

No existing file was changed to land this spec. When wiring in, the
mechanical edits are: dashboard button helper (`UI.swift:357-363`) →
`Interaction` factories + stored references for the discarded buttons
(`UI.swift:365-367`); `panic()` (`UI.swift:515`) → §5 contract;
`postAnnouncement` (`UI.swift:44-47`) → `Interaction.announce`;
`cancel`/`save` key equivalents (`UI.swift:756-760`) →
`Interaction.installShortcuts`; zero `nextKeyView` sites → audit Fix 8
chains via `Interaction.chainFocus`; log empty text (`UI.swift:1182`)
→ `Interaction.emptyStateView`. One new copy constant is needed for the
UNKNOWN-warning announcement (§4) — add it to `UICopy.StatusMenu` rather
than inlining it at the call site.
