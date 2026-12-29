# Lidvero — Theft-Focused Threat Model

Scope: Lidvero (nee Sentinel), macOS lid-close anti-theft alarm. Spec:
`docs/Lidvero-design.md`. Evidence: current working tree of
`Sources/Sentinel/*.swift`, read 2026-12-12 while two fixers had uncommitted
changes in `Engine.swift`/`main.swift`/`UI.swift` (`git status` shows them
modified). Line citations are as read at that moment; re-grep the anchor
before relying on a line number after a fixer lands.

Constraints honoured throughout: **one Mac app, no Android app/APK, no root
ideally, no accounts/analytics/location/camera/mic, personal (single-owner)
use** (spec §2, `docs/Lidvero-design.md:25-34`). Every countermeasure below is
priced against those constraints; anything needing root, a phone app, or a
second device is marked as out-of-constraint and not recommended.

## 0. How Lidvero actually decides (evidence base)

1. **Arm (lid open).** While the lid is open Lidvero disables _clamshell sleep
   only_ via undocumented `IOPMrootDomain` selector 12, no root, verified
   through `AppleClamshellCausesSleep`
   (`Sources/Sentinel/LidSleep.swift:56-67`, `isArmed` at
   `LidSleep.swift:74-75`). Launch first clears any stale hold
   (`Sources/Sentinel/Engine.swift:57-60`), applies the hold when lid-open
   and undocked (`Engine.swift:101-103`), re-applies on a 60 s timer
   (`Engine.swift:85-87`), on power-source change (`Engine.swift:79-84,121`,
   reapply guard `Engine.swift:137-152`), and on wake
   (`Engine.swift:181-185`).
2. **Trigger (lid closes, undocked).** Real clamshell state is polled every
   0.5 s plus an IOKit interest notification, debounced 0.3 s
   (`LidSleep.swift:89-134`). `handleLidClosed` ignores events unless IDLE,
   skips entirely when an external display is attached, else runs one check
   (`Engine.swift:193-206`). Removing the external display while closed is
   re-routed as a lid close (`LidSleep.swift:168-173`, `Engine.swift:67`).
3. **Check.** Screen is locked (`displaysleepnow`,
   `Engine.swift:255`, `LidSleep.swift:161`) and the enrolled phone address
   is paged directly (`IOBluetoothDevice.openConnection`,
   `authenticationRequired: false`,
   `Sources/Sentinel/Detector.swift:61`), up to `retries` attempts
   (default 3, clamp 1–5, `Sources/Sentinel/Settings.swift:21`; timeout
   default 5 s/attempt, `Settings.swift:22,42`; 2.5 s spacing
   `Detector.swift:106`). An already-connected phone counts as FOUND
   without paging (`Detector.swift:55-60`) — enrollment excludes that
   shortcut and needs ≥4/5 real pages (`Engine.swift:464-483`).
   Results are strictly three-valued: only a genuine page timeout is
   `NOT_FOUND`; Mac Bluetooth off, permission, controller and interrupted
   errors are `UNKNOWN`, never "absent"
   (`Detector.swift:49-54,74-94`; watchdog UNKNOWN `Engine.swift:257-275`).
   RSSI is recorded/logged but **never thresholded**
   (`Detector.swift:57,64`, `Engine.swift:291-298`; spec
   `Lidvero-design.md:53`).
4. **Outcomes.** FOUND → release hold, sleep, done
   (`Engine.swift:301-303,393-425`). NOT_FOUND → notify immediately
   (fire-and-forget, never blocks the siren path,
   `Engine.swift:304-308,322-340`), 10 s warning chime (default,
   `Settings.swift:23`), then siren — **unless alarm mode is chime-only,
   which is the default until the owner enables the siren**
   (`Settings.swift:27,39`; `Engine.swift:354-362`). Siren: built-in
   speakers forced to max/unmuted, re-applied every 0.5 s, prior audio
   restored after (`Sources/Sentinel/Alarm.swift:44-64,137-161`); stops at
   the time limit (default 180 s, `Settings.swift:24`,
   `Engine.swift:367-377`) or the battery floor (default 10 %, checked
   every 5 s, `Settings.swift:25`, `Engine.swift:378-388`). UNKNOWN →
   chime + notify + sleep by default; siren only if the owner set
   `unknownSirens` (`Engine.swift:309-318`); `Settings.swift:28`).
5. **Cancel paths — the whole game.** Unlocking the Mac cancels
   CHECKING/WARNING/ALARMING (`Engine.swift:71-74,227-243`). Reopening the
   lid cancels only CHECKING, never WARNING/ALARMING
   (`Engine.swift:208-225`). Stale/late results are generation-guarded
   (`Engine.swift:250-252,284`). Wake during ALARMING keeps/re-starts the
   siren; wake during CHECKING degrades to UNKNOWN
   (`Engine.swift:154-180`).
6. **Notify.** ntfy web push (https-only except localhost,
   `Sources/Sentinel/Notify.swift:99-105`) or Gmail SMTP pinned to
   `smtp.gmail.com:465` before the Keychain is touched
   (`Notify.swift:130-145`); app password stored
   `WhenUnlockedThisDeviceOnly`, non-synchronizing
   (`Settings.swift:61,72`). Failures queue in UserDefaults and flush on
   start/wake (`Notify.swift:31-81`, `Engine.swift:104-106,186-188`).
   Method `none` completes as "not configured" (`Notify.swift:20-21`) and
   siren-with-no-notify is logged at launch (`Engine.swift:62-64`).
7. **Persistence.** LaunchAgent `KeepAlive={SuccessfulExit:false}`,
   `ThrottleInterval=10`, `RunAtLoad`
   (`Resources/com.lidvero.app.plist:11-19`), installed by
   `build.sh:16-23`. A crash relaunch happens; a clean Quit does not
   (release-on-terminate `Engine.swift:107-109,123-133`).
8. **Hygiene.** Every exit path releases the hold and sleeps a
   lid-closed Mac so it cannot sit awake in a bag
   (`Engine.swift:393-443`), including battery-floor sleep while idle
   (`Engine.swift:141-145`). Event log is `0600` in a `0700` dir, rotated
   at 5 MB (`Settings.swift:98-137`).

Assets: (A1) the Mac itself, (A2) the phone-as-presence-oracle (its BT
address is the _only_ "owner is here" signal), (A3) notification secrets
(ntfy topic, SMTP app password), (A4) the local event log (presence
history), (A5) battery/availability, (A6) owner trust in the alarm
(alarm fatigue = self-DoS). Trust boundary is physical: **whoever holds
an unlocked, logged-in Mac session is fully trusted** — unlock cancels,
Disarm/Quit are one menu click in that session
(`Engine.swift:447-454`, `Sources/Sentinel/UI.swift:103-113`).

Notation per scenario: STRIDE = Spoofing, Tampering, Repudiation,
Information disclosure, Denial of service, Elevation of privilege.
"Present?" = a mitigation exists in current code, cited. Cheap fixes are
labelled `[cheap]` and obey the constraints above.

---

## 1. Opportunist grab-and-run

_Unskilled thief, no planning, takes the Mac in seconds. Does not know
Lidvero exists (still a factor: visible shield icon, siren noise is the
deterrent)._

### 1A. Lid closed, phone out of range — the designed-for case

| STRIDE | Finding                                                                                                        |
| ------ | -------------------------------------------------------------------------------------------------------------- |
| S      | No spoof surface used; thief carries nothing paired. Present: n/a.                                             |
| T      | Tampering only after the fact (see §4).                                                                        |
| R      | Check outcome + RSSI + attempts logged per check-ID (`Engine.swift:291-298`). Present, local only.             |
| I      | Nothing disclosed to thief; screen locked at check start (`Engine.swift:255`).                                 |
| D      | Siren is the counter-DoS; it runs regardless of network (notify is parallel, `Engine.swift:322-340`). Present. |
| E      | No privilege gain: selector 12 needs no root (`LidSleep.swift:6-13`).                                          |

**Mitigation present? Yes — this is the one fully covered path:**
undocked lid-close → lock → ≤3 pages → NOT_FOUND → notify + 10 s warning
→ siren (`Engine.swift:193-206,304-308,342-388`). Residual: the thief
gets ~16–26 s (pages + warning) of quiet walking before any noise, and
the owner may be hundreds of metres away when the email/ntfy arrives.

`[cheap]` Shorten the window: warning default is already only 10 s
(`Settings.swift:23`); retries=1 halves check latency at some false-alarm
cost. No code change.

### 1B. Lid closed, owner/phone still in Bluetooth range

Cafe/car-park grab: owner 5 m away with bags, thief takes the closed Mac
and walks. The page still answers (BT is ~10 m, through walls — spec
`Lidvero-design.md:110`), Mac reports FOUND, releases, and sleeps
(`Engine.swift:301-303`). No re-check ever fires; the skipped design
option "one re-check 60 s after FOUND" (spec `Lidvero-design.md:154`) is
explicitly not implemented (README §11 table: "Skipped (keeps the
single-check rule)").

| STRIDE | Finding                                                                                                                                                  |
| ------ | -------------------------------------------------------------------------------------------------------------------------------------------------------- |
| S      | **Spoofing-by-proximity:** the _real_ phone spoofs "owner present" at 5–10 m. No RSSI gate exists to disagree (`Detector.swift:57,64` recorded, unused). |
| T      | None needed by thief.                                                                                                                                    |
| R      | Log says FOUND — actively misleading evidence afterwards (`Engine.swift:302`).                                                                           |
| I      | None.                                                                                                                                                    |
| D      | Mac goes to sleep — availability of the alarm is denied by distance, not attack.                                                                         |
| E      | None.                                                                                                                                                    |

**Mitigation present? No.** Residual risk: **high for exactly the
grab-and-walk scenario in busy places**, and it is silent — the owner
gets no FOUND notification at all.

`[cheap]` (a) Notify on FOUND too when RSSI is weak (e.g. below a
calibrated threshold from Gate A trials): one extra send in
`applyOutcome` (`Engine.swift:301-303`), zero new infra. RSSI through
walls is noisy (spec `Lidvero-design.md:53`), so this must be _informational
chime/notify only, never a siren trigger_. (b) Delayed re-check: keep the
Mac awake 60 s after FOUND and re-page once (`Engine.swift:303` is the
single insertion point); costs one minute of battery per lid-close,
directly buys the grab-and-walk case. This is spec §11.2, still an owner
decision.

### 1C. Lid open when grabbed — walked away unlocked or screen-locked

No lid-close event ever fires if the lid stays open: the thief simply
carries the open Mac away (screen may lock by idle timer, but Lidvero never
checks). Check-on-lid-open exists but defaults **off**
(`Settings.swift:29`, `Engine.swift:223`; toggle
`UI.swift:395-396`). Even with it on, it fires only if the lid _opens_,
not if the Mac merely leaves.

| STRIDE | Finding                                                                                                                                                        |
| ------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| S      | N/A.                                                                                                                                                           |
| T      | N/A.                                                                                                                                                           |
| R      | No check is ever logged; absence of evidence (`Engine.swift:208-225` only logs `lid_opened`).                                                                  |
| I      | Open/unlocked session may expose data — outside Lidvero, mitigated only by macOS lock settings (Lidvero checks "immediately" but arms anyway, `Engine.swift:112-119`). |
| D      | Alarm denied by omission.                                                                                                                                      |
| E      | Unlocked session = full trust (see §3/§4).                                                                                                                     |

**Mitigation present? No (optional partial).** Residual: **high** — this
is the easiest opportunistic path and Lidvero is blind to movement, not just
to lid state.

`[cheap]` Flip `checkOnLidOpen` default on (spec §11.1, already
recommended there, `Lidvero-design.md:153`): covers "thief opens lid to peek"
and the return-to-desk case, costs one page per lid-open. True
walk-away detection needs motion/proximity sensing Lidvero deliberately does
not have — accept, don't bolt on.

### 1D. Already idle-slept with lid closed, then grabbed

Owner closes lid while phone present → FOUND → Mac sleeps
(`Engine.swift:301-303`). Thief later picks up the sleeping Mac. No
wake, no lid event, no check. Wake only happens if the thief opens the
lid — and lid-open during CHECKING cancels (`Engine.swift:210-217`), and
with `checkOnLidOpen` off nothing runs at all.

**Mitigation present? No.** Residual: **high, silent.** `[cheap]` Same
as 1C: `checkOnLidOpen` on is the only in-constraint partial cover
(opens → page → if phone absent and no unlock in 10 s, alarm). A sleeping
Mac that is never opened cannot be protected without wake-on-motion —
out of scope, relies on Find My (spec `Lidvero-design.md:116`).

---

## 2. Leave-behind (no thief — owner walks away from a closed Mac)

Owner closes the lid in a meeting room while the phone is beside them,
leaves; or closes it at home, walks out, Mac stays on the desk/train
seat. FOUND at lid-close → sleep → **nothing ever re-checks**
(`Engine.swift:301-303`). The Mac sits unalarmed indefinitely; Lidvero has
no timer-based revalidation after FOUND.

STRIDE-lite: **S** — presence at T0 is stale evidence treated as
permanent truth. **T** — none. **R** — log shows a clean FOUND, no
"left behind" trail. **I** — n/a. **D** — the recurring check that would
notice absence is denied by design (single-check rule). **E** — n/a.

**Mitigation present? Partial, opt-in only:** `checkOnLidOpen` (default
off, `Settings.swift:29`) alarms if a _finder_ opens the lid and nobody
unlocks within the warning window — which at least shouts when a stranger
opens it, and nudges the owner if they return and open it without the
phone. Residual: a closed, unopened, left-behind Mac is silent forever.

`[cheap]` The 60 s re-check (§1B) only extends the window a minute.
Honest in-constraint options: (a) enable check-on-lid-open; (b) accept
and rely on Find My Mac for pure forgetfulness (spec
`Lidvero-design.md:111,116` already documents this). Do not add periodic
wake-pages: violates "never kept awake longer than a check needs"
(spec `Lidvero-design.md:34`) and drains battery in bags.

---

## 3. Insider / false-owner

_Partner, kid, colleague, or the owner themselves in a bad state.
Knows the Mac (maybe the password), does not necessarily know Lidvero.
This is where false alarms and silent cancels both live._

Attack/accident paths: (i) partner/kid moves the Mac while the owner's
phone is elsewhere → NOT_FOUND → siren; (ii) owner with phone BT off or
flat → page times out → NOT_FOUND → siren (phone-side BT-off is a
_timeout_, hence NOT_FOUND — `Detector.swift:78-94` — whereas
Mac-side BT-off is UNKNOWN/chime-only, `Detector.swift:49-54`);
(iii) anyone with the login password/Touch ID unlocks during
WARNING/ALARMING → alarm cancelled by design
(`Engine.swift:227-243`), or simply Disarms/Quits from the menu
(`Engine.swift:447-454`); (iv) owner forgot Lidvero is in chime-only default
(`Settings.swift:27,39`) and a real theft only chimes once
(`Engine.swift:356-362`).

| STRIDE | Finding                                                                                                                                                                               |
| ------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| S      | **Spoofing: any unlocked session speaks as owner.** Unlock = identity proof Lidvero accepts (`Engine.swift:71-74`). A partner's finger on Touch ID is indistinguishable.                  |
| T      | Insider can tamper freely once unlocked: disarm, quit, delete log/queue — no second factor, no audit shipped off-Mac (log is local `0600`, `Settings.swift:98-137`, owner-deletable). |
| R      | Logs record `alarm_cancelled_unlock` (`Engine.swift:240`) — repudiation is _recorded_ but only on the machine the insider controls.                                                   |
| I      | Presence history (when phone was/wasn't beside Mac) is readable by any local session via the Log window (`UI.swift:563-589`). Low sensitivity, real nevertheless.                     |
| D      | **False-alarm fatigue is the insider DoS:** repeated kid/partner sirens train the owner to leave chime-only on or disable Lidvero — after which §1A silently stops existing.              |
| E      | No elevation needed; menu-bar Disarm/Quit need only an unlocked session (`UI.swift:103-113,135`).                                                                                     |

**Mitigation present? Partially, by design:** unlock-cancel is the
_intended_ false-alarm escape hatch (spec `Lidvero-design.md:89`), warning
window gives 10 s to reach out and unlock (`Engine.swift:342-352`), and
one week of chime-only counting is the spec's own onboarding
(`Lidvero-design.md:130`). Residual: **medium-high, and it is social, not
technical** — Lidvero cannot tell "partner moving the Mac" from "thief who
found the password", and must not try (no Android app, no second factor
in constraints).

`[cheap]` (a) Document + surface the mode loudly (already: dashboard
shows chime-only, `UI.swift:271-274`); make enabling the siren a
deliberate checklist step after the chime week. (b) Enrol a _second_
presence address if the household shares the Mac — today there is
exactly one `phoneAddress` (`Settings.swift:20`), so a partner's phone
never counts; a small list is a contained change, still no phone app.
(c) Keep "Require password: immediately" actually set — Lidvero detects and
logs when it is not (`Engine.swift:112-119`) but arms anyway; enrollment
could refuse/warn harder (`Engine.swift:468-480` already computes it).

---

## 4. Tech-savvy thief

_Knows exactly what Lidvero is, has minutes of unsupervised physical access
to the closed Mac. Threat-modelled honestly: every defence below that
depends on a running, logged-in user session ends here._

### 4A. Force-off / reboot

Hold power button → siren stops instantly; nothing runs before login on
next boot (LaunchAgent is per-user, `RunAtLoad`,
`Resources/com.lidvero.app.plist:18-19`). **Mitigation present? No, and none
possible** without root/daemon firmware hooks (out of constraint).
Residual: total, but the thief still faces FileVault + activation lock.
Documented accepted risk (spec `Lidvero-design.md:114`); countermeasure is
Find My Mac, which Lidvero explicitly does not replace
(`Lidvero-design.md:116`).

### 4B. Kill the agent / quit / disarm / bootout

If the Mac is unlocked or the thief has the password: Quit Lidvero
(`UI.swift:135`), Disarm (`Engine.swift:451-454`), or `launchctl bootout`
the agent — none is authenticated beyond the session. If the Mac is
locked but logged in: `kill -9` of the process is an _unsuccessful_ exit,
so `KeepAlive={SuccessfulExit:false}` relaunches it after the 10 s
throttle (`Resources/com.lidvero.app.plist:11-17`) and
`Engine.start` re-runs a bounded check if launched lid-closed/full wake
(`Engine.swift:90-100`) — decent crash resilience, **but** a clean
SIGTERM/Quit is a successful exit and stays dead, and `launchctl bootout`
removes the job entirely. Reboot-to-login-user then `bootout` before
opening the app also fully works.

| STRIDE | Finding                                                                                                                                                                                                                                                                 |
| ------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| S      | None needed — session is already "owner".                                                                                                                                                                                                                               |
| T      | **Tampering is unbounded in an unlocked session:** binary, plist, queue, logs all owner-writable. Lidvero has no integrity self-check.                                                                                                                                      |
| R      | A non-repudiation trail exists only if the thief leaves the process alive (`Settings.swift:98-137`); killing/quit-once-dead leaves Lidvero itself unable to log its own death (notify-on-clean-quit is not implemented; only a launch-time log line, `Engine.swift:62-64`). |
| I      | Kill removes the notifier too — owner may never learn.                                                                                                                                                                                                                  |
| D      | Denial is trivial and permanent until owner re-enables.                                                                                                                                                                                                                 |
| E      | `launchctl bootout`/quit from the owner's own session is privilege-_appropriate_ — Lidvero cannot distinguish thief from owner here. That is the design's hard wall.                                                                                                        |

**Mitigation present? Partial (crash-only).** Residual: **high against
this actor, accepted implicitly.** `[cheap]` (a) `KeepAlive=true`
(relaunch even on clean quit) delays casual quit — still defeated by
`bootout`, and it makes legitimate Quit impossible, so it trades
usability for very little. Not recommended without an "owner quit"
PIN. (b) A tiny watchdog LaunchAgent that restarts Lidvero if missing is
user-space and rootless — but it is exactly the arms race a savvy thief
wins with `bootout` on both jobs; complexity not justified for personal
use. **Honest cheap answer: keep the screen locked (immediately) and
accept that an unlocked Mac is lost to Lidvero.** The one real gain is
notifying on shutdown/quit while still alive — a best-effort
"Lidvero stopping" send reusing `Notifier` (`Notify.swift:18-27`) from
`shutdown()` (`Engine.swift:123-133`); network may already be gone, so
treat as bonus, never a guarantee.

### 4C. Turn off the Mac's Bluetooth (or revoke permission)

Page path returns UNKNOWN (`Detector.swift:49-54`); default policy is
chime + notify + **sleep, no siren** (`Engine.swift:309-318`). A thief
who toggles BT in Control Center (needs unlocked session) _or_ simply
waits for the owner's phone to die converts NOT_FOUND-siren into silent
UNKNOWN-sleep. Permission revocation surfaces identically.

**Mitigation present? Weak:** the `unknownSirens` toggle exists
(`Settings.swift:28`) at the cost of sirening on every controller hiccup.
Residual: **medium-high.** `[cheap]` Leave default chime-only (false
siren on genuine controller errors would destroy trust faster); instead
notify treats UNKNOWN as first-class (it already does,
`Engine.swift:313,326-329`) — owner who sees repeated UNKNOWNs should
investigate. Accept.

### 4D. Clone / spoof the enrolled Bluetooth address

`openConnection(..., authenticationRequired: false)`
(`Detector.swift:61`) — _any_ device radioing the enrolled address and
answering a page is FOUND. The Classic BD_ADDR is not a secret: it is
visible to the paired Mac, enumerable by nearby radios, and printed in
the phone's own settings (enrollment flow, spec `Lidvero-design.md:38`).
A seeded clone in the thief's pocket (or a confederate left in the room)
silences Lidvero permanently while the Mac is carried away.

**Mitigation present? No** — RSSI is logged but not compared to an
enrolled profile (`Detector.swift:64`, `Engine.swift:293`), and the
remote-name backup path exists only in the CLI probe
(`Sources/Sentinel/main.swift:43-45`), not in the engine.
Residual: **low likelihood for ordinary theft, total when present.**
Documented accepted (spec `Lidvero-design.md:115`). `[cheap]` None within
constraints worth having: RSSI/name checks are spoofable too and would
add false alarms; an authenticated challenge needs software on the
phone — explicitly out of scope. Accept and document.

### 4E. Block the network

Wifi off, Faraday bag, or simply carrying the Mac out of coverage
before the send lands: notify fails, is queued in UserDefaults
(`Notify.swift:31-37`), and flushes only on a later start/wake
(`Engine.swift:104-106,186-188`) — i.e. next time _someone_ uses the
stolen Mac, if ever. Siren is unaffected (present:
`Engine.swift:322-340`, spec `Lidvero-design.md:145`), so local deterrence
stands; remote awareness does not. The queue itself lives on the stolen
machine — a thief who never wakes it (or wipes it) destroys the evidence
copy. ntfy additionally needs its browser tab alive on the phone
(web-push pause after ~a week unopened — README research notes).

**Mitigation present? Partial (siren yes, notify no).** Residual:
**medium** (owner learns late or never). `[cheap]` Two independent
channels are already supported (ntfy _or_ SMTP, `Notify.swift:18-27`) —
configure both if the code grows a second send; today it is one method
at a time. No other in-constraint channel exists without a phone app.

### 4F. Open the lid during CHECKING

Reopening during CHECKING cancels the check and ignores the late result
(`Engine.swift:210-217`, generation guard `Engine.swift:284`). A thief
who grabs the Mac, sees/hears it stay awake, and keys the lid open
within the page window (~5–16 s + watchdog margin,
`Engine.swift:260`) aborts the only check that would have caught them —
no WARNING is ever entered, so the "reopen ≠ cancel" protection
(`Engine.swift:219-220`) never engages.

**Mitigation present? No — this is a spec-mandated owner convenience**
(spec `Lidvero-design.md:89,142`) that doubles as a thief escape hatch.
Residual: **medium** (needs fast, informed reaction). `[cheap]`
Log-and-notify on `check_cancelled_lid_opened` (`Engine.swift:215`
already logs; a notify reusing `sendNotification` at
`Engine.swift:325-340` would tell the owner "check cancelled by lid
open" — cheap, no behaviour change). Do **not** remove the cancel: the
owner legitimately reopens within seconds constantly.

### 4G. Wait out / muffle the siren

Siren self-terminates at 180 s default (`Settings.swift:24`,
`Engine.swift:368-377`) or the 10 % battery floor
(`Engine.swift:382-385`), then releases and sleeps. Lid-closed speakers
in a bag/car boot are badly muffled — Lidvero forces built-in max volume
(`Alarm.swift:152-161`) but cannot un-muffle a bag; loudness with lid
closed is a spec test item, not a §8 guarantee
(`Lidvero-design.md:93,123-124`). A thief who simply keeps walking for
three minutes wins the acoustic battle; the Mac is then inert.

STRIDE-lite: **D** (time-boxed deterrence), **T** (bag = muffling,
nothing to tamper in code). **Mitigation present? Partial.** `[cheap]`
Raise `alarmSeconds` (clamp to 3600 exists, `Settings.swift:24`) and
lower `batteryFloorPercent` if dwell-time noise is preferred over
battery reserve — settings, not code. Accept that enough time always wins.

---

## 5. Accidental triggers & false negatives (no attacker)

| Trigger                                       | Path                                                                                                                        | Mitigation present?                                                                                                                                                                                                    | Residual / cheap fix                                                                                                                                                                                                                                   |
| --------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Docked desk, lid closed                       | Docked skip, hold released (`Engine.swift:198-204`); launched-docked skip (`Engine.swift:91-95`)                            | **Present.**                                                                                                                                                                                                           | Low. Edge: external display _removed_ while closed correctly re-triggers (`LidSleep.swift:168-173`) — but removal while lid _open_ correctly does nothing, so undock-then-grab-open (§1C) is still blind.                                              |
| Kids closing/opening lid                      | Lid-close → check → possibly WARNING/siren; kid cannot cancel (unlock only, `Engine.swift:219-220,227-243`)                 | **Partial:** warning window + phone-nearby FOUND usually benign.                                                                                                                                                       | A kid closing the lid with the owner's phone in another room gets a 10 s chime then full siren they cannot stop. `[cheap]` Household rule + chime-week counting; no code fix within constraints (a "snooze" gesture would be a thief bypass, cf. §4F). |
| Pets on keyboard / lid                        | Same lid path; cat sitting on lid = lid-close check                                                                         | **Partial** as above.                                                                                                                                                                                                  | Low-medium nuisance; battery cost per incident is one check + possible siren-to-floor.                                                                                                                                                                 |
| Lid bounce / flaky sensor                     | 0.5 s poll + 0.3 s debounce (`LidSleep.swift:108-134`), IDLE-state guard (`Engine.swift:197`)                               | **Present.**                                                                                                                                                                                                           | Low.                                                                                                                                                                                                                                                   |
| Power event: AC unplug drops selector-12 hold | Immediate IOPS callback reapply (`Engine.swift:79-84,121,149-152`) + 60 s timer (`Engine.swift:85-87`)                      | **Present, small race window:** a lid-close landing between hold-loss and callback processing sleeps the Mac before any check (selector-12 fragility is documented spec `Lidvero-design.md:59-62`, README research notes). | `[cheap]` None beyond existing reapply; accept. If Gate B fails, the `pmset disablesleep` fallback needs root/sudoers — out-of-constraint, owner decision (spec `Lidvero-design.md:72`).                                                                   |
| Battery floor reached                         | Siren stops, Mac sleeps (`Engine.swift:382-385`); idle-closed low battery sleeps without lingering (`Engine.swift:141-145`) | **Present** (by design).                                                                                                                                                                                               | Theft-relevant: a nearly-flat Mac gives a short siren. Owner setting, `Settings.swift:25`.                                                                                                                                                             |
| Wake mid-check (sleep/power blip)             | CHECKING→UNKNOWN, chime/notify, sleep (`Engine.swift:165-180`); ALARMING survives wake (`Engine.swift:158-162`)             | **Present.**                                                                                                                                                                                                           | Low — interrupted checks never masquerade as absence.                                                                                                                                                                                                  |
| macOS update breaks selector 12               | `isArmed` false → UI shows NOT ARMED/orange (`LidSleep.swift:75`, `UI.swift:19-20,69-79`); app still runs                   | **Partial:** visible locally, **not notified remotely** — a silent loss of protection while away.                                                                                                                      | `[cheap]` Surface NOT ARMED in the notification status/dashboard prominently (largely exists) and re-run Gate B after OS updates (README). No code change needed; document.                                                                            |
| BT permission revoked / controller wedge      | UNKNOWN → chime-only default (`Detector.swift:49-54`, `Engine.swift:309-318`)                                               | **Present as safe degradation.**                                                                                                                                                                                       | False _negative_ (see §4C).                                                                                                                                                                                                                            |
| Phone BT off / flat (owner side)              | Page timeout → NOT_FOUND → WARNING → siren (`Detector.swift:78-94`)                                                         | **No mitigation** beyond warning window + unlock cancel.                                                                                                                                                               | The classic false alarm; spec `Lidvero-design.md:113`. Mitigated socially by the chime week (`Lidvero-design.md:130`), not technically.                                                                                                                        |

STRIDE-lite for this section: mostly **D** (availability/trust denied
by accidents — alarm fatigue per §3) and **R** (log faithfully records
accidents, which is how the chime week is counted,
`Engine.swift:291-298`). No **S/I/E** surface is added by accidents.

---

## 6. Cross-cutting STRIDE summary

| Asset              | S                                                         | T                                                       | R                                              | I                                   | D                                                                                                                              | E                                                                                                                  |
| ------------------ | --------------------------------------------------------- | ------------------------------------------------------- | ---------------------------------------------- | ----------------------------------- | ------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------ |
| A1 Mac             | Clone-address spoof (§4D); proximity spoof (§1B)          | Unlocked-session tamper (§4B)                           | Local log only                                 | Open-session data if unlocked       | Force-off (§4A); wait-out (§4G)                                                                                                | Lidvero confers none; session trust is total                                                                           |
| A2 Presence oracle | Single address, `auth:false` (`Detector.swift:61`)        | Address in plaintext UserDefaults (`Settings.swift:20`) | FOUND/NOT_FOUND logged                         | Address enumerable by nearby radios | Phone BT off/flat (§5); Mac BT off (§4C)                                                                                       | N/A                                                                                                                |
| A3 Notify secrets  | ntfy topic = bearer secret in URL (`Notify.swift:95-120`) | Topic in UserDefaults (`Settings.swift:32`)             | Suppressed mail leaves queue only on-Mac       | Topic holder can subscribe/spoof    | Network block (§4E)                                                                                                            | SMTP pinned + Keychain-when-unlocked (`Notify.swift:132-145`, `Settings.swift:61`) — strongest boundary in the app |
| A4 Event log       | N/A                                                       | Owner-deletable                                         | Itself the R control (`Settings.swift:98-137`) | Presence patterns to local sessions | Delete with disk wipe                                                                                                          | N/A                                                                                                                |
| A5 Battery         | N/A                                                       | N/A                                                     | N/A                                            | N/A                                 | Repeated lid cycles → repeated sirens to floor; bounded by debounce/state guard (`LidSleep.swift:121-134`, `Engine.swift:197`) | N/A                                                                                                                |
| A6 Owner trust     | False-owner unlock (§3)                                   | Habitual disarm                                         | N/A                                            | N/A                                 | False-alarm fatigue (§3, §5)                                                                                                   | N/A                                                                                                                |

Net assessment: Lidvero's security boundary is **exactly the macOS login
boundary**. Everything inside a logged-in session is trusted (correctly,
for a personal tool); everything outside it depends on one unauthenticated
Bluetooth page and a time-boxed siren. That is a coherent personal-use
posture — provided the gaps below are owned explicitly.

---

## 7. Top-10 residual risks (ranked for personal use)

Ranking weighs likelihood in ordinary life × consequence, not elegance
of attack. "§8?" = whether spec §8 (`Lidvero-design.md:108-117`) already
documents/accepts it.

| #   | Residual risk                                                                                                                                                                                            | §8?                                                                                                                                                                                          | Cheap countermeasure within constraints                                                                                                                                                              |
| --- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 1   | **Grab with lid open, or of an idle-slept closed Mac — no lid event, no check ever runs** (§1C, §1D).                                                                                                    | **Documented §8:112** ("taken with lid open, or closed after idle-slept, triggers nothing").                                                                                                 | Enable `checkOnLidOpen` (default off today, `Settings.swift:29`) — covers lid-opened-by-thief at least. Movement detection: out of scope.                                                            |
| 2   | **Siren never enabled:** default alarm mode is chime-only (`Settings.swift:27,39`); a forgotten owner gets one chime + notify + sleep for a real theft (`Engine.swift:356-362`).                         | **Gap in §8** (process in §9 step 4/§11, `Lidvero-design.md:130,153-155`; not a §8 limitation).                                                                                                  | Onboarding checklist after chime week; dashboard already shouts the mode (`UI.swift:271-274`).                                                                                                       |
| 3   | **In-range grab / leave-behind:** FOUND through walls at ~10 m, RSSI recorded but unused, no re-check after FOUND (`Engine.swift:301-303`). Mac sleeps silently while thief exits range.                 | **Documented §8:110-111**; the missing 60 s re-check is §11.2 (`Lidvero-design.md:154`), not §8.                                                                                                 | Weak-RSSI FOUND notify-only + optional 60 s re-check (§1B) — both small, error-tolerant if notify-only.                                                                                              |
| 4   | **Force-off / hold power / reboot to login:** siren and Lidvero both dead until owner logs in (§4A).                                                                                                         | **Documented §8:114.**                                                                                                                                                                       | None in Lidvero; FileVault + Find My (`Lidvero-design.md:116`).                                                                                                                                              |
| 5   | **Unlocked-session kill/disarm/quit/bootout** by savvy thief or insider with password/Touch ID (§4B, §3). Clean quit isn't relaunched (`SuccessfulExit:false`, `Resources/com.lidvero.app.plist:11-15`).     | **Gap in §8** — §8 lists force-off/clone/filevault advice only.                                                                                                                              | Keep-password-immediately discipline (`Engine.swift:112-119`); optional best-effort "Lidvero stopping" notify from `shutdown()` (`Engine.swift:123-133`). KeepAlive-everything is not recommended (§4B). |
| 6   | **Lid opened during CHECKING cancels the check** (~seconds window, §4F) — informed thief escapes before WARNING ever arms (`Engine.swift:210-217`).                                                      | **Gap in §8** (mandated owner behaviour in §5/§10, `Lidvero-design.md:89,142`; its hostile use is unlisted).                                                                                     | Notify on `check_cancelled_lid_opened` (already logged, `Engine.swift:215`); keep the cancel for the owner.                                                                                          |
| 7   | **Presence-oracle fragility, both directions:** Mac BT off/permission → UNKNOWN → silent sleep by default (§4C); phone BT off/flat → NOT_FOUND siren false alarm (§5).                                   | **Partially §8:113** (phone side); Mac-side UNKNOWN-no-siren is the §11.3 policy choice (`Lidvero-design.md:155`), default chime-only (`Settings.swift:28`) — **gap as a stated §8 limitation**. | Leave defaults; treat repeated UNKNOWN notifies as an investigate-me signal. `unknownSirens` toggle exists if owner prefers noise.                                                                   |
| 8   | **Cloned/spoofed BT address answers the page** (`authenticationRequired:false`, `Detector.swift:61`) → permanent FOUND (§4D).                                                                            | **Documented §8:115** ("unlikely for an ordinary thief").                                                                                                                                    | None in-constraint (authenticated challenge needs phone software). Accept.                                                                                                                           |
| 9   | **Siren is time-boxed and muffleable:** 180 s default, battery floor 10 %, lid-closed-in-bag acoustics (§4G). Thief waits it out; Mac then inert.                                                        | **Gap in §8** (duration/floor are §5/§6 settings, `Lidvero-design.md:86,93`; §8 silent on wait-out).                                                                                             | Raise `alarmSeconds` / lower floor in Settings (`Settings.swift:24-25`) if owner prefers endurance over battery reserve.                                                                             |
| 10  | **Remote awareness dies with the network:** blocked/offline Mac queues notify on the stolen machine itself; ntfy web-push also lapses if its tab goes unopened ~a week (§4E). Siren still fires locally. | **Gap in §8 as a limitation** (siren-unaffected + queued retry specified at `Lidvero-design.md:99,145`; loss-to-thief consequence unstated).                                                     | Monthly test-page habit (README); second channel when code supports sending to both. Local siren remains the in-constraint mitigation.                                                               |

Honourable mentions not in the top 10: silent NOT ARMED after a macOS
update breaks selector 12 (locally visible, not remotely notified —
§5); docked-skip false negative if an external display is attached to a
Mac that is then grabbed with surface attached (removal-while-closed
re-triggers, `LidSleep.swift:168-173`); ntfy topic acting as a shared
bearer secret (§6, A3); log/queue destruction by disk wipe (inherent to
a device-local alarm).

## 8. Bottom line

Lidvero reliably covers exactly one theft shape — **undocked lid-close with
the phone genuinely absent and the siren enabled** (§1A) — and degrades
honestly (UNKNOWN ≠ absent) everywhere its sensors fail
(`Detector.swift:74-94`). Its top residual risks are not exotic: no
event on open/idle grabs (#1), a default-off siren (#2), in-range
silence (#3), and total trust in an unlocked session (#5) — of which
§8 already accepts #1, #3, #4, #8, partially #7, and leaves #2, #5, #6,
#9, #10 as gaps to either document in §8 or close with the cheap,
in-constraint items above. Keep FileVault + Find My Mac on; Lidvero is a
noise-making tripwire for the grab-and-run moment, not a tracker and
not a vault (spec `Lidvero-design.md:116`).
