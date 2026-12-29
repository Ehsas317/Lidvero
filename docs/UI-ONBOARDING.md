# Lidvero First-Run Onboarding — UX Spec

Status: **spec only, no code yet.** Implementation later, in AppKit only
(no SwiftUI wizard framework — the CLT SwiftPM toolchain has no SwiftUI macro
plugin; see the comment at the top of `Sources/Sentinel/UI.swift`).
Codebase facts this spec is grounded in: `README.md` (Setup steps 1–6,
limitations, Telegram/ntfy/email setup), `UI.swift` (dashboard popover,
Settings window, enroll + test-notify flows), `Engine.swift`
(`enroll`, `testPageNow`, `sendTestNotification`, screen-lock check),
`Detector.swift` (FOUND / NOT_FOUND / UNKNOWN classification),
`Settings.swift` (UserDefaults persistence, Keychain secrets),
`Notify.swift` (per-method senders and their raw result strings).

Goal: a non-technical owner finishes first run in **under 3 minutes**,
5 steps, one screen each, every screen completable by the fast path
(None notification, or ntfy). Telegram and Gmail branches are offered
inline but explicitly skippable to Settings later — they cannot be
promised inside 3 minutes (BotFather round-trips, app passwords).

Time budget (fast path): Step 1 ≈15 s · Step 2 ≈60–75 s (find address
on phone + 5 test pages, worst case ~30 s of paging) · Step 3 ≈15 s
(None) to ≈45 s (ntfy subscribe) · Step 4 ≈20 s · Step 5 ≈15 s.
Total ≈2–2.5 min.

---

## 1. Container decision: one dedicated window, not popover steps

**Decision: a single `NSWindow` owned by an `OnboardingWindowController`
(mirroring `SettingsWindowController`), with the 5 step layouts swapped
into its content view. Not steps embedded in the dashboard popover.**

|                                                                                                          | Dashboard popover (`behavior = .transient`, 340×440)                                  | Dedicated window (chosen)                                                                              |
| -------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------ |
| Stays open while owner works on the phone (find Bluetooth address, subscribe to ntfy, message BotFather) | No — transient popover closes on outside click / focus loss, exactly during steps 2–4 | Yes — owner leaves it open, comes back                                                                 |
| Secure fields (Telegram token, Gmail app password)                                                       | Cramped, awkward focus retention                                                      | Normal window fields, same pattern as Settings                                                         |
| Width for Telegram/SMTP field stacks                                                                     | 340 px                                                                                | ~560 px                                                                                                |
| VoiceOver                                                                                                | Popover focus juggling                                                                | Window title + first-responder per step (Settings precedent)                                           |
| Reuse                                                                                                    | Dashboard VC is one fixed layout                                                      | `SettingsWindowController` precedent: manual frames, `field()`/`label()` helpers, `NSWindowController` |

Rejected alternative: a sheet on the Settings window. Settings is opened
from the popover and itself closable mid-flow; a sheet would chain two
dismissable surfaces and block the "go do this on your phone / in System
Settings, then come back" tasks, which must be non-blocking.

### Shared chrome (every step)

- Window: titled, closable, centered (Settings pattern), fixed
  560 × 620 content size, manual frame layout like the rest of the app.
  Close button (red dot) = **pause**, never quit, never discard
  already-persisted settings (see §3).
- Title bar text, per step: `Lidvero Setup — Step N of 5: <short title>`.
- Top line, small secondary label: `Step N of 5`.
- Heading: bold 13pt label (Settings `label(_:bold:)` style).
- Body: wrapping 12pt labels; inline result/error label under the
  fields (12pt secondary colour normally, system red on error — same
  `errorLabel` pattern as Settings).
- Footer buttons, same positions every step:
  - **Back** — bottom-left, secondary. Disabled on Step 1.
  - **Skip this step** — bottom-left next to Back, secondary, only
    where §4–§7 allows skipping.
  - **Continue / Finish / Test…** — bottom-right `NSButton`
    `bezelStyle = .rounded` (primary look, as Settings "Save").
- Announcements: use the existing `postAnnouncement(_:)` helper
  (`NSAccessibility.announcementRequested`, high priority). Every step
  entry, success, and error below lists its exact announcement string.
- First responder on step entry: Step 1 → Continue button;
  Step 2 → address field; Step 3 → notification-method popup;
  Step 4 → Recheck button; Step 5 → Finish button.
- Return key: Continue is bound (`keyEquivalent = "\r"`) on Steps 1, 4, 5
  only. On Step 2, Return in the address field runs the test (existing
  Settings behaviour: `addressField.action = #selector(enroll)`).
  On Step 3, Return is _not_ bound (secure fields must not advance accidentally).

---

## 2. Vocabulary rule (applies to every step)

Reuse the dashboard's existing human mapping (`humanResult` in `UI.swift`):

- `FOUND` → **"Phone found"**
- `NOT_FOUND` → **"Phone not found"** / in enroll context "phone didn't answer"
- `UNKNOWN` → **"Couldn't check"**

**UNKNOWN is never worded as absence or failure of the phone.** Any
UNKNOWN copy must contain the sentence pattern
_"this doesn't mean your phone is missing"_ (exact variants per step
below). Rationale, from `Detector.swift`: only a genuine page timeout is
NOT_FOUND; Mac Bluetooth off, permission denied, controller errors, and a
bad address are all UNKNOWN. The engine's notification body already says
it verbatim: _"Bluetooth/controller problem — UNKNOWN, not absent"_ —
onboarding copy must not contradict it.

Raw detector detail strings the UI may receive (Step 2 mapping depends on
them): `"page answered"`, `"already connected"`, `"Mac Bluetooth is off"`,
`"bad Bluetooth address '<addr>'"`, `"page failed (code N)"`.

---

## 3. Persistence and resume rules (read before the steps)

Existing persistence facts (no new model invented):

- `SentinelSettings` property setters write `UserDefaults`
  (suite `com.lidvero.app`) **immediately**. `Engine.enroll` already relies on
  this: on ≥4/5 it sets `phoneAddress` at once, before any Save.
- Settings window fields (retries, notify fields…) persist only on
  **Save**; Cancel discards. Secrets persist only on Save, and
  blank = keep (`updatePasswordPlaceholder` / `updateTelegramPlaceholder`).
- `screenLockImmediate` is **in-memory only**, recomputed by
  `sysadminctl -screenLock status` at launch and after enrollment.
  Nothing about Step 4 persists.
- `alarmMode` default is already `Chime only (test week)`; `unknownSirens`
  default off; `notifyMethod` default `None`.

Onboarding rules built on those facts:

1. **Per-step immediate persist, mirroring enroll.** Step 2's success
   persists `phoneAddress` the moment the test passes (existing engine
   behaviour). Step 3's Continue — and Step 3's Test button — first
   persist `notifyMethodRaw` + that method's fields via the existing
   setters, and secrets to Keychain (blank = keep), _then_ advance/test.
   This must happen before test: `Engine.sendTestNotification` reads
   `settings.notifyMethod` in memory, so an unpersisted method would
   report "not configured".
2. **Typed-but-not-persisted text is lost on close.** Address text after
   a failed test, notify fields/secrets before Continue/Test: gone.
   (Same contract as Settings Cancel. Secure fields are never persisted
   speculatively.)
3. **Only two new UserDefaults keys** (the entire new state):
   - `onboardingCompleted` (Bool) — set on Finish or "Skip setup".
   - `onboardingStep` (Int 1–5) — written on every step advance and on
     window close, so resume lands where the owner stopped.
4. **Auto-show:** at launch (after `engine.start()` + UI init), if
   `onboardingCompleted == false`, show the window at
   `max(onboardingStep, 1)` and `NSApp.activate` (Settings precedent).
   Legacy installs: key absent **and** `phoneAddress` non-empty → set
   `onboardingCompleted = true` silently once, never show (the owner
   already enrolled the old way). Key absent and phone empty → fresh
   install, Step 1.
5. **Close mid-flow = pause.** Window closes, app keeps running in the
   menu bar, dashboard reflects whatever is already persisted
   (e.g. phone enrolled → dashboard stops showing the empty state).
   Next launch auto-reopens at the saved step. Closing never reopens
   immediately (no nagging within a session).
6. **Revisit anytime:** Settings gains one secondary button,
   **"Run first-run setup again…"**, directly under the Phone enrollment
   section. It opens the onboarding window at Step 1 with all persisted
   values prefilled. Reopening never clears `phoneAddress`, notify
   settings, or secrets. Right-click menu item "Enroll phone…" (shown
   today when not enrolled) routes to onboarding at the resume step
   when incomplete, else to Settings as today.
7. **Onboarding never touches:** armed/snoozed state, `alarmMode`
   (except rule in Step 5), `unknownSirens`, retry/timeout numbers,
   LaunchAgent. Those stay in Settings.

Per-step close consequences are repeated in each step below; §9 collects
them into one table.

---

## 4. Step 1 — Welcome: what Lidvero does and doesn't do

Short title: `Welcome`. Time: ~15 s. No fields. Nothing persists
except `onboardingStep = 1`.

### On-screen copy (exact)

```
Lidvero Setup — Step 1 of 5: Welcome

Your Mac's ears, watching for your phone.

Lidvero protects this Mac when you close the lid. It quietly checks that
your phone is nearby over Bluetooth. If the phone doesn't answer, Lidvero
notifies you (if you set that up in Step 3) and chimes a warning —
unlocking the Mac cancels it. If your phone answers, the Mac just
goes to sleep.

What Lidvero does not do:
• It can't see beyond about 10 metres, and sometimes not through walls.
• If someone takes the Mac with the lid open, or while you're still
  nearby, Lidvero won't notice.
• Phone Bluetooth off or a flat phone battery looks like "phone gone"
  and will cause a false alarm.
• Forcing the power off stops Lidvero. Nothing runs before you log in,
  so keep FileVault and Find My Mac on — Lidvero doesn't replace them.
• Lidvero relies on a lid setting Apple doesn't publish. A macOS update
  could break it; if so, Lidvero shows "Not armed" instead of failing quietly.

No accounts, no location tracking, no camera or microphone.
Lidvero only talks to your phone when the lid closes — it never scans
continuously.
```

(Wording sources: README "How it works" and "Limitations", Engine
behaviour: lid-close check, 10 s default warning chime, unlock cancels,
FOUND → sleep.)

### Buttons

| Button       | Position             | Action                                                                                 | Notes                                 |
| ------------ | -------------------- | -------------------------------------------------------------------------------------- | ------------------------------------- |
| Back         | bottom-left          | —                                                                                      | Disabled on Step 1                    |
| Skip setup   | bottom-left          | Sets `onboardingCompleted = true`, closes window, dashboard empty state remains (§8.2) | Secondary. Label exactly "Skip setup" |
| **Continue** | bottom-right primary | Advance to Step 2, persist `onboardingStep = 2`                                        | Always enabled; Return-bound          |

### VoiceOver

- On entry: `Step 1 of 5. Welcome. Lidvero checks your phone is nearby when you close the lid. It has limits — this screen lists them.`
- Continue: `Step 2 of 5. Add your phone.`

### Close mid-flow

Close button → `onboardingStep = 1` saved, `onboardingCompleted` still
false. Relaunch reopens Step 1. Dashboard unchanged (still empty state).

---

## 5. Step 2 — Add your phone (Bluetooth address + test)

Short title: `Add your phone`. Uses `Engine.enroll` unchanged in
semantics: 5 real pages (`allowAlreadyConnected = false`), 1 s apart,
address saved iff ≥4 answer. Revisit prefill: if `phoneAddress` already
set, field shows it and Continue is enabled from the start.

### On-screen copy (exact)

```
Step 2 of 5

Add your phone

First, pair the phone with this Mac: System Settings → Bluetooth →
pair your Galaxy S24 (if it isn't paired already).

Then, on the phone, find its Bluetooth address:
Settings → About phone → Status information → Bluetooth address.
It looks like AA:BB:CC:DD:EE:FF.

Keep the phone beside the Mac, with Bluetooth on. Lidvero will page it
5 times — this can take up to 30 seconds. If macOS asks to let Lidvero
use Bluetooth, click Allow.

[ Bluetooth address field ............ AA:BB:CC:DD:EE:FF ]   [ Test phone ]
```

(Field placeholder reuses Settings: `Bluetooth address (aa-bb-cc-dd-ee-ff)`.
Colons and hyphens both accepted; field value trimmed — same trimming
Settings enroll already does.)

### Pre-test validation (new UI-side check, §10.2)

Empty field → Test button disabled. Malformed address (not six hex
pairs) → error line, **no pages sent**:

```
That doesn't look like a Bluetooth address. On the phone it's shown
like AA:BB:CC:DD:EE:FF — check you copied all 12 characters.
```

VO: `That doesn't look like a Bluetooth address. Check you copied all 12 characters.`

### Buttons

| Button         | Position                | Enabled when                                                          | Action                                                                                                             |
| -------------- | ----------------------- | --------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------ |
| Back           | bottom-left             | always                                                                | Step 1                                                                                                             |
| Skip this step | bottom-left             | always                                                                | Advance to Step 3 **without** enrolling; inline/dashboard shows not-enrolled (§8.2). Does not write `phoneAddress` |
| **Test phone** | right of field, primary | field non-empty & well-formed; disabled while testing                 | Runs `Engine.enroll`; label becomes "Checking…" (disabled) during the run                                          |
| **Continue**   | bottom-right primary    | only after a successful test (≥4/5) or a previously persisted address | Advance to Step 3, persist `onboardingStep = 3`                                                                    |

### States (result line under the field; VO mirrors it verbatim)

**Running** (existing Settings wording, extended):

```
Paging your phone 5 times… keep it beside the Mac with Bluetooth on.
```

VO: `Checking your phone. This can take up to 30 seconds.`

**Success — 5/5 or 4/5** (`phoneAddress` persisted by the engine):

```
Phone found — 5 of 5 pages answered. Added.
```

```
Phone found — 4 of 5 pages answered. Added. One page didn't answer;
that's okay.
```

VO: same text. Continue becomes enabled; focus moves to Continue.

**Failure — phone didn't answer** (enough NOT_FOUND trials, no UNKNOWN,
e.g. 2/5):

```
Only 2 of 5 pages answered — Lidvero needs at least 4. Keep the phone
beside the Mac with Bluetooth on, check the address matches the phone
exactly, then try again.
```

VO: `Only 2 of 5 pages answered. Lidvero needs at least 4. Keep the phone beside the Mac with Bluetooth on, check the address, then try again.`
Nothing is saved (engine behaviour). Test button re-enabled.

**Failure — couldn't check / UNKNOWN** (any UNKNOWN trial and phone
answered `<4`; this wording takes precedence over "didn't answer"
whenever an UNKNOWN trial is present and found == 0; if 1–3 answered
_and_ some trials were UNKNOWN, say so before the count):

```
Lidvero couldn't check your phone. That doesn't mean your phone is
missing — the Mac couldn't run the check. Turn Bluetooth on in the
Mac's menu bar, and allow Lidvero in System Settings → Privacy &
Security → Bluetooth, then try again.
```

With 1–3 answers prepend: `Your phone answered 2 of 5 pages, but
Lidvero couldn't run the other checks. …` (same remainder).
VO: `Lidvero couldn't check your phone. That doesn't mean your phone is missing. Turn Mac Bluetooth on and allow Lidvero in Privacy and Security settings, then try again.`
A secondary button appears next to Test: **Open Bluetooth settings…**
(opens System Settings → Privacy & Security → Bluetooth; implementation
opens the pane if a reliable URL exists, otherwise System Settings and
the printed path above is the instruction — never a dead button).
Special case: if trial detail is `Mac Bluetooth is off`, first
sentence becomes:

```
Your Mac's Bluetooth is off, so Lidvero couldn't check. Turn Bluetooth
on in the Mac's menu bar, then try again. This isn't a
"phone not found" result.
```

**Failure — wrong address / phone out of range** is
indistinguishable from "didn't answer" by the detector and is covered
by that copy ("check the address matches… exactly"). Do not invent a
distinct message.

### Close mid-flow

- Before testing: typed address **lost**; `onboardingStep = 2` saved.
- **During** the 5 pages: the background enroll still completes;
  ≥4 ⇒ `phoneAddress` persisted even though the window is closed
  (completion handler must tolerate a closed window). Reopen lands on
  Step 2 with the saved address prefilled, success line shown,
  Continue enabled. `<4` ⇒ nothing saved; reopen shows Step 2 clean.
- After success, before Continue: `phoneAddress` persisted; reopen
  Step 2, Continue enabled (re-test optional).

---

## 6. Step 3 — Choose how Lidvero messages your phone

Short title: `Notifications`. A `NSPopUpButton` with the existing
`NotifyMethod` raw values — `None`, `ntfy web push`,
`Email (Gmail SMTP)`, `Telegram bot` — identical to Settings, including
show/hide of per-method fields and the guidance label (Settings
`notifyChanged()` pattern). Default selection: persisted method, else
**None**.

### On-screen copy (exact, chrome)

```
Step 3 of 5

How should Lidvero message your phone?

None is fine to start — Lidvero still chimes and logs everything, it just
won't message your phone. You can change this anytime in Settings.
If a message can't be sent, Lidvero queues it and retries later; the
alarm is never blocked by messaging.

Notification method        [ None ▾ ]
```

### Buttons (all methods)

| Button                     | Position                       | Enabled when                                                                                                                                                                   | Action                                                                                                        |
| -------------------------- | ------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------- |
| Back                       | bottom-left                    | always                                                                                                                                                                         | Step 2                                                                                                        |
| Skip this step             | bottom-left                    | always                                                                                                                                                                         | Same as Continue with current (persisted) values; on first run that is None                                   |
| **Send test notification** | inline under fields, secondary | method ≠ None **and** that method's required fields non-empty (secrets: typed _or_ already saved in Keychain). Disabled for None with caption "Choose a method above to test." | Persists method+fields+secrets first (§3.1), then `Engine.sendTestNotification`; disabled + "Sending…" during |
| **Continue**               | bottom-right primary           | always                                                                                                                                                                         | Persists method+fields+secrets, advances to Step 4                                                            |

Continue is **never blocked** by a failed/unrun test — warn, don't gate.
First-run None Continue persists `notifyMethodRaw = None` (already the
default; written explicitly so "Skipped" is a deliberate choice).

### 6a. None (default)

No fields. Under the popup:

```
No phone message will be sent. The chime, siren (once enabled) and
event log still work.
```

Test button disabled (caption above). VO on selecting None:
`No phone notification. Lidvero will still chime and log.`

### 6b. ntfy web push

Fields: server `https://ntfy.sh` (prefilled with persisted
`ntfyServer`), topic (prefilled `ntfyTopic`).

```
On the phone, open https://ntfy.sh/<your topic> in its browser and
tap Subscribe. Pick a hard-to-guess topic — anyone who knows it can
read these alerts, so treat it like a password.

Note: the phone browser tab pauses alerts if left unopened for about
a week. Open it once a month, or send a test from the dashboard.
```

(Second paragraph = README research note; guidance first paragraph
extends Settings' existing "tap Subscribe… acts as a password" line.)

| Result                 | On-screen line (result label)                                                          | VoiceOver                                              |
| ---------------------- | -------------------------------------------------------------------------------------- | ------------------------------------------------------ |
| Empty topic            | `Enter a topic first.` (no send attempted)                                             | same                                                   |
| Sent (`ntfy HTTP 2xx`) | `Test sent — check the phone browser tab for “Lidvero test”.`                              | `Test notification sent.`                              |
| HTTP error             | `ntfy didn't accept it (HTTP 404). Check the topic matches the one you subscribed to.` | `Test failed. ntfy didn't accept it. Check the topic.` |
| Network error          | `Couldn't reach ntfy. Check the Mac's internet connection, then try again.`            | `Test failed. Couldn't reach ntfy.`                    |

### 6c. Telegram bot

Fields: secure token field (placeholder `Bot token from @BotFather`,
or `Telegram bot token saved in Keychain — leave blank to keep` when one
exists — existing Settings placeholder logic), chat ID field
(placeholder `Chat ID (e.g. 123456789)`).

```
1. In Telegram, message @BotFather and send /newbot. Copy the bot
   token it gives you — it's a secret, anyone with it can message
   as your bot. Lidvero stores it in your Keychain and never shows it again.
2. Message your new bot /start once.
3. In a browser, open https://api.telegram.org/bot<TOKEN>/getUpdates
   and find message.chat.id — that's your chat ID (negative for groups).
Paste both below, then Send test notification.
```

(Steps are README's Telegram setup verbatim in substance.)

| Result                                            | On-screen line                                                                                                                                                                                                 | VoiceOver                                     |
| ------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------- |
| Token missing/malformed (not `<digits>:<secret>`) | `That token doesn't look right. Copy the full token from @BotFather — it looks like 123456789:AA…`                                                                                                             | `Test failed. That token doesn't look right.` |
| Chat ID empty/invalid                             | `Chat ID is missing. Send your bot /start once, then read chat ID from the getUpdates page above.`                                                                                                             | `Test failed. Chat ID is missing.`            |
| Sent (`Telegram sent`)                            | `Test sent — check Telegram for “Lidvero test”.`                                                                                                                                                                   | `Test notification sent.`                     |
| API error                                         | `Telegram said no. Check the token and chat ID, then try again.` (+ small secondary detail line with the raw message, e.g. `error_code 401 …`, for support — dashboard already surfaces raw messages this way) | `Test failed. Telegram said no.`              |

### 6d. Email (Gmail SMTP)

Host/port are **not shown** — fixed `smtp.gmail.com:465`, the only
destination Lidvero will ever use (existing hard guard in
`Notify.sendSMTP`); the onboarding UI must not offer fields that the
sender would refuse.

Fields: sender Gmail address, recipient ("Notify address"), secure app
password field (placeholder `App password (stored in Keychain)`, or
`App password saved — leave blank to keep`).

```
Use a separate sender account if you can, and a Gmail app password
(Google Account → Security → App passwords) — not your normal Gmail
password. Mailing yourself may not reliably notify.
```

| Result                              | On-screen line                                                                                                   | VoiceOver                                     |
| ----------------------------------- | ---------------------------------------------------------------------------------------------------------------- | --------------------------------------------- |
| Bad address (spaces / `<>` / empty) | `Check both email addresses — no spaces or angle brackets.`                                                      | `Test failed. Check both email addresses.`    |
| No app password                     | `Enter your Gmail app password (blank means “keep the saved one” — there isn't one yet).`                        | `Test failed. Enter your Gmail app password.` |
| Sent (`SMTP sent`)                  | `Test sent — check the recipient inbox for “Lidvero test”.`                                                          | `Test notification sent.`                     |
| Send/dialogue error                 | `Email didn't send. Check the app password and both addresses, then try again.` (+ raw detail line, as Telegram) | `Test failed. Email didn't send.`             |

### Close mid-flow

- Before Continue/Test: method selection, fields, and typed secrets
  **lost**; persisted method stays whatever it was (None on first run).
- After Test (persists first, §3.1) or Continue: method + fields in
  UserDefaults, secrets in Keychain — all survive close. Reopen Step 3
  shows persisted method/fields; secret fields empty with
  "saved — leave blank to keep" placeholders.

---

## 7. Step 4 — Screen-lock check

Short title: `Screen lock`. Lidvero runs `/usr/sbin/sysadminctl -screenLock
status` (existing `checkScreenLockImmediateSetting()` logic:
lowercased contains `"immediate"`) on entry and on Recheck. Lidvero only
_reads_ this setting — it cannot change it. If not immediate, Lidvero arms
anyway today (logs `screenlock_not_immediate`, dashboard shows the
orange line) — onboarding copy must match that behaviour, not imply
blocking.

### On-screen copy (exact)

```
Step 4 of 5

One Mac setting to check

When Lidvero closes the lid it locks the screen. That only works if
your Mac locks immediately:

System Settings → Lock Screen → "Require password: Immediately"

Lidvero checks this for you — it can't change the setting itself.
```

**State: immediate (success)**

```
✓ Screen lock is set to Immediately. Good — closing the lid will
  actually lock, so unlocking can cancel a warning or alarm.
```

VO: `Screen lock is set to Immediately. Good.`

**State: not immediate (warn-but-continue)**

```
⚠ Not set to Immediately yet. Lidvero will still turn on, but it works
best with "Require password: Immediately" — unlocking is how you
cancel a warning or alarm. Fix it now in System Settings → Lock
Screen, or later anytime. The dashboard will remind you until it's set.
```

VO: `Warning. Screen lock is not immediate. Lidvero will still turn on. You can fix this in System Settings Lock Screen, or continue and fix it later.`

**State: couldn't read** (empty/unparseable `sysadminctl` output —
see §10.5; today this collapses into "not immediate", onboarding must
distinguish it):

```
Lidvero couldn't read your Lock Screen setting. Continue anyway, and
check System Settings → Lock Screen → "Require password:
Immediately" yourself.
```

VO: `Lidvero couldn't read your Lock Screen setting. You can continue and check it yourself.`

### Buttons

| Button                                                                          | Position             | Enabled when | Action                                                                        |
| ------------------------------------------------------------------------------- | -------------------- | ------------ | ----------------------------------------------------------------------------- |
| Back                                                                            | bottom-left          | always       | Step 3                                                                        |
| **Open Lock Screen settings**                                                   | inline, secondary    | always       | System Settings → Lock Screen (same deep-link caveat as §5)                   |
| **Recheck**                                                                     | inline, secondary    | always       | Re-run `sysadminctl` check, refresh state copy + `engine.screenLockImmediate` |
| **Continue anyway** (not-immediate / couldn't-read) or **Continue** (immediate) | bottom-right primary | always       | Advance to Step 5. Warn-but-continue: never gated                             |

### Close mid-flow

Nothing new persists (the setting is macOS's; Lidvero's read is in-memory
and recomputed at launch, on enroll, and here). `onboardingStep = 4`
saved. Reopen re-runs the check fresh — never trust a stale read.

---

## 8. Step 5 — Chime-only trial, then Finish

Short title: `Start safely`. Explains the existing default
(`AlarmMode.chimeOnly` = "Chime only (test week)") and what actually
happens on a lid-close in that mode (Engine: NOT_FOUND → notification +
10 s warning chime, unlock cancels; after warning, confirm page, then
chime again and log `alarm_suppressed_chime_only` — **no siren**;
UNKNOWN → chime only by default).

### On-screen copy (exact) — first-run / chime-only variant

```
Step 5 of 5

Start in chime-only mode

For your first week Lidvero will chime instead of sirening. Close the lid
without your phone nearby and you'll hear a short warning chime —
unlock the Mac to cancel it. Lidvero logs what it would have done, so
you can check the Log for false alarms before trusting the siren.

After a quiet week, enable the siren in Settings → Alarm mode →
"Siren enabled". Until then, the dashboard Mode row reads
"Chime only (test week)".

Keep your phone's Bluetooth on and charged when you leave the Mac,
and leave Lidvero running (it's in your menu bar).
```

**Revisit variant** (setup re-run while `alarmMode == .siren`;
setup must not silently downgrade the owner's siren):

```
Step 5 of 5

You're already set up

Your siren is enabled and this setup won't change it. False alarms
are in Log…; every setting here is also in Settings.
```

VO variant: `Step 5 of 5. Your siren is already enabled. Setup won't change it.`

### Buttons

| Button     | Position             | Action    |
| ---------- | -------------------- | --------- |
| Back       | bottom-left          | Step 4    |
| **Finish** | bottom-right primary | See below |

### Finish behaviour

1. Persist mode: on a **true first run** (flow never completed before),
   explicitly persist `alarmMode = Chime only (test week)` — idempotent,
   it is already the default, and it makes "trial week" a recorded
   choice. On revisit (`onboardingCompleted` already true), **leave
   `alarmMode` untouched**.
2. Persist `onboardingCompleted = true`; clear nothing else.
3. Close the onboarding window; open the dashboard popover so the owner
   sees the resulting state (§8.1).
4. Announce (VO): enrolled →
   `Lidvero setup finished. Chime-only mode is on — the siren stays off until you enable it in Settings.`
   enrolled-but-skip-phone variant →
   `Lidvero setup finished. Lidvero isn't protecting yet — add your phone anytime from Settings or Set up Lidvero.`

### Close mid-flow

Close before Finish ⇒ `onboardingCompleted` still false,
`onboardingStep = 5` saved; relaunches reopen Step 5. Persisted phone
and notify settings from Steps 2–3 remain in effect (Lidvero is already
configured; only the "finished" flag is outstanding).

### 8.1 Dashboard state after Finish (existing rows, expected values)

| Row / element                | Enrolled path                                                                                             | Phone skipped                                             |
| ---------------------------- | --------------------------------------------------------------------------------------------------------- | --------------------------------------------------------- |
| Status line                  | `Protected — chime only (no siren yet)` (or orange screen-lock line if Step 4 warned — existing priority) | `Not protected yet — enroll your phone in Settings` (red) |
| Pill                         | `ARMED` (green) when hold applied                                                                         | whatever hold state engine reports (`ARMED`/`NOT ARMED`)  |
| Phone row                    | `Enrolled`                                                                                                | `not enrolled` (red)                                      |
| Notification row             | `Off` if None, else `engine.notifyStatus`                                                                 | same                                                      |
| Mode row                     | `Chime only (test week)`                                                                                  | same                                                      |
| Menu-bar accessibility label | `Lidvero, armed and watching`                                                                                 | `Lidvero, not enrolled`                                       |

(All strings above are the dashboard's current strings; onboarding adds
none except the empty-state changes in §8.2.)

### 8.2 Empty-state dashboard (before enrollment) — copy changes

Current dashboard when `phoneAddress` is empty: red status line
`Not protected yet — enroll your phone in Settings`, red Phone row
`not enrolled`, and hint label _"Setup: pair your phone (Bluetooth),
then Settings → Enroll. Run the probe gates before enabling the siren
— see README."_ (hidden once enrolled). The probe-gates sentence is
developer language (README Gates A/B); a non-technical owner must not
meet it on first run. Changes:

- Status line → `Not protected yet — tap “Set up Lidvero” to add your phone` (red, same priority slot).
- Hint label (visible iff not enrolled) →
  ```
  Set up Lidvero in three steps: add your phone, choose a notification,
  and try chime-only mode. About 3 minutes.
  ```
- New button in the hint area, visible iff not enrolled:
  **Set up Lidvero** (primary). Opens onboarding at the resume step
  (`onboardingStep` if incomplete, else Step 2 when enough is done —
  simplest compliant rule: resume step, Step 2 minimum when phone missing).
  Hidden once enrolled; Settings remains the route for changes.
- Menu-bar button accessibility unchanged: `Lidvero, not enrolled`.
- Right-click menu title when not enrolled →
  `Not enrolled — finish setup` and its action opens onboarding
  (replacing today's "Enroll phone…" → Settings route; §3.6).

---

## 9. Resume/close matrix (summary of §3 + per-step notes)

| Closed at                      | Persisted already                                             | Lost                                 | Reopen lands on                                                                         |
| ------------------------------ | ------------------------------------------------------------- | ------------------------------------ | --------------------------------------------------------------------------------------- |
| Step 1                         | `onboardingStep=1`                                            | —                                    | Step 1                                                                                  |
| Step 2, before test            | step=2                                                        | typed address                        | Step 2, empty field                                                                     |
| Step 2, during test            | step=2; address saved iff test reached ≥4                     | in-flight UI only                    | Step 2, saved address + Continue                                                        |
| Step 2, after success          | `phoneAddress`, step=2                                        | —                                    | Step 2, Continue enabled                                                                |
| Step 3, before Continue/Test   | step=3                                                        | method choice, fields, typed secrets | Step 3, last persisted method (None first-run)                                          |
| Step 3, after Test or Continue | `notifyMethod` + fields, secrets in Keychain, step=3          | —                                    | Step 3, fields prefilled, secrets blank=keep                                            |
| Step 4                         | step=4                                                        | nothing (read-only check)            | Step 4, fresh `sysadminctl` read                                                        |
| Step 5, before Finish          | step=5, all settings above                                    | `onboardingCompleted` still false    | Step 5                                                                                  |
| Finish / Skip setup            | `onboardingCompleted=true` (+ chime-only on first-run Finish) | —                                    | Never auto-shows again; Settings "Run first-run setup again…" or dashboard "Set up Lidvero" |

Quit-app mid-test is the hard boundary: UserDefaults writes already made
survive; a test/enroll still in flight saves nothing.

---

## 10. Implementation gaps this spec requires (no code in this task)

Current code cannot render several states above as-is:

1. **`Engine.enroll` completion is `(Int, String)`** — a count and one
   generic string (`accepted (n/5)` / `rejected (n/5 — need ≥4; check
pairing/range)`). Step 2's BT-off vs didn't-answer vs UNKNOWN copy
   needs per-trial results/details. Extend the completion (e.g. trial
   outcomes array) or add a sibling API; keep CLI `enroll` and Settings'
   `enrollLabel` working off the same data. The completion must also be
   safe when the onboarding window already closed (§5).
2. **No address-format validation exists** (Settings passes the raw
   trimmed string; a bad address burns 5 UNKNOWN trials). UI validates
   six hex pairs before calling enroll (§5).
3. **New UI surface:** `OnboardingWindowController` + 5 step layouts;
   `onboardingCompleted`/`onboardingStep` keys; auto-show in
   `UIController` launch path; Settings "Run first-run setup again…"
   button; dashboard empty-state button/hint swap; context-menu routing.
   All manual-frame AppKit, reusing `postAnnouncement` and Settings
   field/label helpers. No new dependencies.
4. **Step 3 persist-before-test** needs the notify subset of
   `SettingsWindowController.save()` (field writes + Keychain
   blank=keep for both secrets) callable before
   `Engine.sendTestNotification` — extract or duplicate that subset;
   do not change Settings' Save/Cancel contract.
5. **Screen-lock read is a bare Bool** (`screenLockImmediate`, default
   `true` in memory). Step 4's "couldn't read" state needs the
   `sysadminctl` output distinguished (empty/unparseable vs parsed
   non-immediate), and `checkScreenLockImmediateSetting()` is private —
   expose a refresh entry point. Dashboard priority line is unaffected.
6. **System Settings deep links** (Bluetooth pane, Lock Screen pane):
   open the pane if a reliable URL is available on the target macOS,
   otherwise open System Settings; on-screen printed paths (§5, §7)
   are the fallback instruction either way. Verify on-device before
   shipping a hard-coded pane URL.

Not required by this spec: Gate A (20-page probe) and Gate B (lid test)
stay README/CLI rituals referenced from Step 5's "check the Log" advice
only — they do not fit a 3-minute first run and are not added to the flow.
