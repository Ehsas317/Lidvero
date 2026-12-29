# Lidvero — Hardware / Manual QA Script (M1 Pro + Galaxy S24)

Owner-run script for the day the build is green. It proves, on this exact
hardware, the two feasibility gates (spec `docs/Lidvero-design.md` §9) plus every
hardware scenario in spec §10 that `selftest` cannot touch. Simulated
state-machine behaviour is covered by `"$LIDVERO_BIN" selftest`; everything here
needs ears, hands, a lid, and the S24.

How to run it:

- Run the steps **in order**. Gate A and Gate B are pass/fail gates: if either
  fails, stop, record why, and do not enable the siren.
- Work through it with the [results log](#6-results-logging-template) open and
  tick off one row per step.
- Each step gives **Setup / Action / Expected evidence / Pass–Fail**. "Evidence"
  is the log line, sound, or timing that decides the step — if you cannot point
  at it, the step has not passed.

Wording used below:

- **LIDVERO_BIN** — the installed app binary. All CLI commands use it; define it
  once in §0.1.
- **Log** — the JSON-Lines event log at `~/Library/Logs/Sentinel/events.jsonl`
  (also viewable in the menu-bar app under **Log…**). Exact event names are in
  the [glossary](#appendix-a--log-event-glossary).
- **Check timings** assume the shipped defaults (page retries 3, page timeout
  5 s, warning 10 s, siren limit 180 s, battery floor 10 %). If you changed
  them, write the real values in the results log — the timings below scale
  with them. A NOT_FOUND check takes ~20 s with defaults
  (3 pages × 5 s + 2 × 2.5 s spacing); a FOUND check usually answers in <1 s.

> Safety first
>
> - The siren forces the built-in speakers to **maximum volume, unmuted**,
>   even with headphones plugged in (§6/C7). Warn everyone in earshot, and for
>   the siren steps temporarily set **Max siren duration** to 30 s in Settings
>   (C6 tells you when to change it back). Unlocking the Mac is the stop button.
> - Opening the lid does **not** cancel WARNING or ALARMING — only unlocking
>   does (spec §5). Keep your password/Touch ID ready.
> - If Gate B's probe is killed with `kill -9`, lid sleep may stay disabled;
>   reboot to restore it. Ctrl-C (`SIGINT`) restores it cleanly.
> - Nothing runs before login, and forcing power-off stops the siren (spec §8).
>   Keep FileVault and Find My Mac on — this script does not test them.

---

## 0. Preflight (do once, before Gate A)

### 0.1 Variables — run this block first in every new Terminal window

Setup: none. Action: paste once per Terminal window, replacing the address.

```sh
cd ~/sentinel
export LIDVERO_BIN="/Applications/Lidvero.app/Contents/MacOS/Lidvero"
export ADDR="aa-bb-cc-dd-ee-ff"          # <-- replace with the S24's Bluetooth address
export LOG="$HOME/Library/Logs/Sentinel/events.jsonl"
```

- Getting `$ADDR`: on the S24, **Settings → About phone → Status information →
  Bluetooth address**. Write it down; every Gate A command needs it.
- Pre-install, the same CLI is `.build/release/Sentinel` in this repo
  (the binary rename to Lidvero lands with the hardening commit). If
  `/Applications/Lidvero.app` is not installed yet, install it the way the README
  describes (`./build.sh install`) — the LaunchAgent steps (C8/C9) need the
  installed app. Everything below uses `$LIDVERO_BIN` either way.

Expected evidence: no error from the exports. Pass = `echo "$ADDR"` prints your
real address (not the placeholder).

### 0.2 Pairing, permissions, screen-lock

Setup checklist ( tick each in the results log):

1. S24 paired with the Mac: **System Settings → Bluetooth** shows the Galaxy
   S24. In that same list, confirm the phone shows **not Connected** — an
   already-connected phone makes every probe answer instantly via the
   already-connected shortcut and invalidates Gate A. Disconnect it in that
   list before each Gate A set if needed.
2. Bluetooth permission granted to **both** runners:
   **System Settings → Privacy & Security → Bluetooth** — allow Terminal
   (Gate A/B probes run from it) and Lidvero (the installed app). If a prompt
   appears during a probe, allow it, then re-run that set.
3. Screen lock is immediate: **System Settings → Lock Screen → Require
   password → Immediately** (the app's `displaysleepnow` lock only locks with
   this). Verify in Terminal:

   ```sh
   /usr/sbin/sysadminctl -screenLock status
   ```

   Expected: output contains `immediate`. Pass = it does; Fail = set it in
   Settings and re-check.

4. MacBook Pro is the target machine, plugged in is fine for preflight; later
   steps say when to unplug. S24 Bluetooth **on** (except where a step says
   off), battery >50 %.
5. App installed and running: the shield icon is in the menu bar. Quit any
   other keep-awake/caffeinate processes so Gate B measures Lidvero, not them.

### 0.3 Simulated tests and status sanity

Action:

```sh
"$LIDVERO_BIN" selftest
"$LIDVERO_BIN" status
```

Expected evidence:

- `selftest` prints `PASS` lines ending with
  `SELFTEST: all simulated checks passed`, plus `SKIP` lines for the hardware
  scenarios — those SKIPs are exactly what this script covers, not failures.
- `status` prints the enrolled phone address (or `(not enrolled)` before you
  enroll — see C1), lid state, `armed: YES` **only if** the app is running
  with the lid open (the hold is applied while open; with the app quit it
  reads `NO (hold inactive …)` — that is expected, not a failure), external
  display state, and alarm mode.

Pass = selftest all-PASS and status output matches reality. Fail = fix the
build/settings before touching hardware gates.

### 0.4 Test settings baseline

In the app (**shield icon → Settings…**), confirm and record these starting
values; steps that change them say so explicitly:

| Setting                | Baseline for this script                |
| ---------------------- | --------------------------------------- |
| Alarm mode             | **Chime only (test week)**              |
| Siren also on UNKNOWN  | off                                     |
| Also check on lid open | off                                     |
| Page retries / timeout | 3 / 5 s                                 |
| Warning chime          | 10 s                                    |
| Max siren duration     | 180 s (temporarily 30 s only for C6–C7) |
| Battery floor          | 10 %                                    |
| Notification method    | None until §4, then as configured       |

Pass = baseline confirmed and written in the results log.

---

## 1. Gate A — Detection (spec §9)

**Pass criteria (spec §9), per set of 20 trials:**

- Phone beside the Mac (locked), locked-and-idle 30+ min, and in a pocket/bag:
  **≥19/20 FOUND**, usual (median) answer time **<5 s**.
- Out of range and Bluetooth off: **0/20 FOUND**.
- Next room: **recorded only**, no pass/fail (documents real range).

Mechanics of every set: the probe pages the phone's address 20 times, ~3 s
apart, printing one `FOUND` / `NO ANSWER` line per trial with `time=…s`,
`rssi=…`, `code=…`, then `RESULT: X/20 found`. A FOUND set takes ~1–2 min; a
NO ANSWER set takes ~2 min 40 s (20 × (5 s timeout + 3 s gap)). Save each
set's output to a named file so the raw trials survive:

```sh
"$LIDVERO_BIN" probe "$ADDR" 2>&1 | tee "$HOME/gateA-<setname>.txt"
```

Before every set: phone Bluetooth **on** (except A6), phone **not Connected**
to the Mac in the Mac's Bluetooth list, Mac Bluetooth on, phone screen locked
at least 10 s before starting (let it settle into idle), and do not touch the
phone during the set.

### A1 — Beside the Mac, locked

- Setup: S24 locked, face-down on the desk ≤0.5 m from the Mac. Wait 10 s
  after locking.
- Action: run the probe (command above, `<setname>` = `beside`).
- Expected evidence: 20 trial lines, each `FOUND  time=<1 s typical, always
<5 s)  rssi=-…`; final line `RESULT: 19/20 found` or `20/20 found`. ≤1
  `NO ANSWER` allowed.
- Pass = ≥19/20 and median `time=` under 5 s. Fail = <19/20, or usual time
  ≥5 s. (One `FOUND (already connected …)` line means the phone was connected
  — disconnect it and re-run; that trial does not count as evidence.)

### A2 — Locked and idle 30+ minutes

- Setup: place the S24 beside the Mac exactly as in A1, lock it, and leave it
  **completely untouched for 30+ minutes** (screen off, no pickups, no
  unlocking). It must go through real idle/Doze, not a fresh lock. Start after
  the 30 minutes expire.
- Action: run the probe (`<setname>` = `idle30`).
- Expected evidence: same shape as A1 — 20 lines, final `RESULT: 19/20 found`
  or better, median time <5 s. This is the decisive trial: it proves the phone
  answers pages while deeply idle, which is the whole detection idea.
- Pass = ≥19/20, median <5 s. Fail = <19/20 (record the actual count; also run
  the diagnostic in the A-troubleshooting note below before declaring Gate A
  dead).

### A3 — In a pocket or bag

- Setup: S24 locked inside a zipped inner pocket of your bag (the harsher,
  more realistic option; a worn pocket is equivalent — record which you used),
  bag on the desk/chair ≤1 m from the Mac. Wait 10 s after locking.
- Action: run the probe (`<setname>` = `bag`).
- Expected evidence: final `RESULT: 19/20 found` or better, median <5 s.
  RSSI will be weaker than A1 — record the range; RSSI is informational only
  until testing proves it separates rooms.
- Pass = ≥19/20, median <5 s. Fail = <19/20.

### A4 — Next room (record only)

- Setup: note the layout first — distance in metres and number/type of walls
  (e.g. "8 m, one plaster wall, door closed"). The probe must run unattended
  while you carry the phone away, so use the delayed start: the command below
  waits 45 s, giving you time to lock the phone and put it in the next room.
- Action:

  ```sh
  (sleep 45; "$LIDVERO_BIN" probe "$ADDR") 2>&1 | tee "$HOME/gateA-nextroom.txt"
  ```

  Start it, immediately lock the phone and carry it into the next room (door
  closed), leave it untouched there until the set finishes (~2 min 40 s if
  mostly NO ANSWER), then return for the output.

- Expected evidence: a final `RESULT: X/20 found` with no requirement on X.
  Record X, the median `time=` of any FOUND trials, and the distance/walls.
- Pass/Fail = none (spec: recorded, not pass/fail). **Risk note:** next-room
  FOUNDs are expected sometimes (Bluetooth reaches ~10 m, through walls).
  Record them honestly — a reliable next-room FOUND means someone taking the
  Mac while you are one room away may trigger nothing (spec §8 limitation).

### A5 — Out of range

- Setup: phone Bluetooth **on** this time. You need the phone ≥30 m away
  (another building, far floor, or parked beyond solid structure — outside
  open-plan 30 m may still be in range of a strong radio; use real distance).
  Same unattended trick, with a longer delay so you can get there before the
  first page.
- Action:

  ```sh
  (sleep 120; "$LIDVERO_BIN" probe "$ADDR") 2>&1 | tee "$HOME/gateA-outofrange.txt"
  ```

  Start it, lock the phone, carry it beyond 30 m, wait until the set ends
  (~2 min 40 s of NO ANSWER expected after the 120 s delay), then return.

- Expected evidence: 20 × `NO ANSWER  time≈5.00s  code=…`, final line
  `RESULT: 0/20 found`.
- Pass = exactly 0/20. Fail = any FOUND (range is longer than 30 m here, or
  the phone was still in range during early trials — retest with more
  distance/delay; a genuine FOUND at true distance is a range finding to
  record, not a probe error).

### A6 — Phone Bluetooth off

- Setup: S24 beside the Mac as in A1, but turn the **phone's** Bluetooth
  **off** (verify the toggle; leave the phone locked beside the Mac).
- Action: run the probe (`<setname>` = `bt-off`).
- Expected evidence: 20 × `NO ANSWER`, final line `RESULT: 0/20 found`.
  Note for later: in the full app this same phone state classifies as
  NOT_FOUND (a genuine page timeout) and will warning-chime/siren — that is
  the documented false-alarm case (spec §8), not a contradiction of this
  0/20 pass.
- Pass = exactly 0/20. Fail = any FOUND (phone Bluetooth was not really off,
  or another device answers that address).

### A6b — Mac Bluetooth off (app-level UNKNOWN, contrast case)

- Setup: ensure the phone is enrolled (C1) or use the app as-is; alarm mode
  must be chime-only with "Siren also on UNKNOWN" **off** (§0.4). Turn the
  **Mac's** Bluetooth off (Control Centre → Bluetooth). Phone beside the Mac,
  Bluetooth on, locked.
- Action: with the app running and lid open (armed), close the lid. Wait ~10 s,
  then reopen the lid and unlock. Turn Mac Bluetooth back on.
- Expected evidence (in `$LOG`, filter with the command below): the check
  resolves **immediately** (no ~20 s paging) as UNKNOWN — `check_result` with
  `"result":"UNKNOWN"` and detail `Mac Bluetooth is off` — then one chime,
  `notify_attempt` with `"kind":"unknown"`, and `recovering_sleep`. **No**
  `warning_started`, **no** `siren_started`. UNKNOWN is never reported as
  absent (spec §2). (The raw probe has no UNKNOWN concept — it just prints
  `NO ANSWER` fast per trial and `0/20`; the UNKNOWN verdict is app-level.)
- Pass = UNKNOWN sequence above, zero warning/siren events for that check.
  Fail = NOT_FOUND/warning/siren, or a ~20 s hang.

Evidence helper (reuse after every app-level step):

```sh
tail -30 "$LOG"
grep -E 'check_started|check_result|phone_found|warning_started|siren_started|alarm_suppressed|alarm_cancelled|recovering_sleep|skipped_docked' "$LOG" | tail -20
```

Gate A troubleshooting (only if A1–A3 fail): confirm the phone is paired and
shows in the Mac's Bluetooth list, Terminal has Bluetooth permission (§0.2),
phone Bluetooth is on and the address is the phone's own (re-read it from the
S24). As a diagnostic only, try the backup method —
`"$LIDVERO_BIN" probe "$ADDR" name` (remote-name request, same thresholds) — to
learn whether page-by-address or the radio path is the problem. The name-mode
result does not replace the Gate A pass criteria.

---

## 2. Gate B — Lid-close sleep hold (spec §9)

**Pass criteria (spec §9): on battery, no external display, lid closed for
60 s logging every second with sound — no gaps, audible throughout. Repeat
while plugging and unplugging power.**

The probe command is `"$LIDVERO_BIN" probe "$ADDR" lid`. It sets the selector-12
hold, asks you to unplug power/displays and close the lid, logs
`awake <n>s  lidClosed=true` once per second for 60 s, and plays the Sosumi
sound approximately every 5 s (at seconds 1, 6, 11, …, 56 — 12 beeps). It
restores lid sleep when done. Quit the menu-bar app first so only the probe's
own hold is being measured. The screen-locks (`displaysleepnow`) at lid close;
you will not see the countdown live — the timestamps in the output file are
the evidence (if your probe ran in a Terminal window on the internal display,
the window content on reopening shows the buffered lines).

Before each run: no external display connected, charger state per the step,
MacBook battery ≥30 %, phone anywhere (the probe's 1–3 opening `attempt`
page checks are not part of the 60 s cadence — but a sleep during them still
shows as a timestamp gap before `awake 1s`).

Save output per run:

```sh
"$LIDVERO_BIN" probe "$ADDR" lid 2>&1 | tee "$HOME/gateB-<setname>.txt"
```

### B1 — Battery only

- Setup: unplug the charger ("Flag set. Unplug power and displays, then close
  the lid" will prompt this). Battery only, no external display.
- Action: run the command, unplug power, close the lid, wait. You have 60 s
  of counting plus the opening attempts; listen beside the closed Mac.
- Expected evidence: `Flag set…`, `LID CLOSED`, then `awake 1s` … `awake
60s`, each timestamp ~1 s after the previous, `lidClosed=true` throughout,
  Sosumi audible at each ~5 s mark with the lid shut, ending
  `Done. Lid sleep restored. PASS = no time gaps above and you heard the sounds.`
  Then the Mac sleeps itself (the probe runs `pmset sleepnow` if the lid
  stayed closed).
- Pass = all 60 lines present, **max timestamp gap ≤2 s**, beeps audible
  throughout. Fail = any gap >2 s, missing seconds, silence, or the Mac
  asleep before 60 s (timestamps stop). If it fails with
  `Could not set the flag (code …). Selector 12 failed` — selector 12 does
  not work on this macOS; Gate B fails, do not enable the siren, and the
  documented fallback is `pmset disablesleep` via a narrow sudoers rule
  (spec §4 / README) — that is a separate owner decision, outside this script.

### B2 — Plug power in mid-run

- Setup: repeat B1 but start **on battery**; keep the charger cable where you
  can plug it in blind (know the port by feel) about 20 s into the 60 s.
- Action: run the probe, unplug power/displays, close lid; at ~20 s after
  `LID CLOSED`, plug the charger in without opening the lid.
- Expected evidence: identical cadence to B1 across the plug-in moment —
  consecutive ~1 s timestamps straight through it, beeps uninterrupted. Note
  the plug-in time in the results log to correlate with the timestamps.
- Pass = no gap at or after the transition, all 60 s logged. Fail = gap/sleep
  at the transition.

### B3 — Unplug power mid-run

- Setup: repeat B1 but start **plugged in** (AC power); unplug the cable
  blind at ~20 s into the run.
- Action: run the probe (leave power connected at start), close the lid, then
  unplug at ~20 s without opening the lid.
- Expected evidence: identical cadence across the unplug — no gap, beeps
  continue on battery. (In the full app the hold is re-applied on power-source
  changes and every 60 s; here the unbroken 1 s cadence across both transitions
  is the hardware proof that the hold survives them.)
- Pass = full 60 s, max gap ≤2 s, no sleep on the transition. Fail = any
  gap/sleep/silence.

Emergency restore if a Gate B run strands the Mac awake with the lid closed
(e.g. you `kill -9`'d the probe): open the lid and reboot, which restores
normal lid sleep.

---

## 3. Integrated app tests (spec §10 hardware scenarios)

Gate A and B must both pass before this section. Unless a step says otherwise:
alarm mode **Chime only**, "Siren also on UNKNOWN" off, warning 10 s, phone
enrolled (C1), app running from `/Applications/Lidvero.app`.

### C1 — Enroll the phone

- Setup: S24 beside the Mac, Bluetooth on, screen unlocked initially, Mac
  Bluetooth on. Get `$ADDR` per §0.1 if needed.
- Action: either the menu-bar path (shield icon → **Settings… → Enroll
  phone**) or the CLI: `"$LIDVERO_BIN" enroll "$ADDR"`.
- Expected evidence: 5 test pages, then `accepted (≥4/5)` (CLI prints
  `RESULT: accepted (4/5) — saved to settings` or `5/5`; the Settings window
  shows the accepted count). `"$LIDVERO_BIN" status` now prints the address
  instead of `(not enrolled)`.
- Pass = ≥4/5 accepted and address saved. Fail = ≤3/5 — recheck pairing,
  range, permissions (§0.2), then re-run; do not proceed with a rejected
  enrollment (later steps would be meaningless).

### C2 — Normal lid close, phone present (FOUND → sleep)

- Setup: phone beside the Mac, locked, Bluetooth on; app armed (lid open).
- Action: close the lid. Do nothing. After ~30 s, open the lid and unlock.
- Expected evidence: in `$LOG` — `check_started`, then `check_result` with
  `"result":"FOUND"` (detail `page answered` or `already connected`),
  `phone_found`, `recovering_sleep` with reason `found`, all within ~5 s of
  lid close. **No** chime, **no** `warning_started`, screen was locked by the
  app, and the Mac slept itself with the lid closed (reopening shows a normal
  wake to the lock screen). Menu bar afterwards: last check FOUND, armed
  again with lid open (`"$LIDVERO_BIN" status` → `armed: YES`).
- Pass = FOUND → silent sleep sequence above. Fail = chime/warning, UNKNOWN,
  or the Mac left awake lid-closed.

### C3 — Docked (external display) skip

- Setup: connect an external display (USB-C/DisplayLink dock or direct
  cable) so the Mac drives it; confirm in **System Settings → Displays** and
  via `"$LIDVERO_BIN" status` → `external: connected (checks skipped)`. Phone
  deliberately **absent** for this test (Bluetooth off, in another room —
  any state that would alarm if checked).
- Action: close the lid. Wait 30 s with the lid closed. The external desktop
  must stay live during the wait.
- Expected evidence: `skipped_docked` in `$LOG` at lid close; **no**
  `check_started` added; no chime/siren; external display keeps showing the
  desktop the whole 30 s (the Mac did not sleep — docked clamshell on the
  external is normal desktop use). Menu shows external connected; "Not armed"
  while docked is **correct behaviour**, not a failure.
- Pass = skipped_docked only, desktop alive at 30 s, zero checks. Fail = a
  check ran, chime sounded, or the Mac slept.

### C4 — Display unplug while lid closed runs the check

- Setup: continue from C3's state (external connected, lid closed, desktop
  live). Phone still absent.
- Action: unplug the external display **without opening the lid**. Wait. The
  check (~20 s) then warning chime (10 s) should follow on their own. Then
  open the lid and unlock to end the test cleanly.
- Expected evidence: a `check_started` (trigger from display removal) a
  moment after unplug, `check_result` NOT_FOUND, `notify_attempt`,
  `warning_started`, one chime, then (chime-only mode)
  `alarm_suppressed_chime_only` and `recovering_sleep`. No check may occur
  before the unplug moment.
- Pass = check starts only after unplug, sequence as above. Fail = no check
  within ~30 s of unplug (Mac left awake in a bag — the exact hazard this
  covers), or a check that started before unplug.

### C5 — Unlock cancels WARNING

- Setup: chime-only mode (§0.4). Phone absent (Bluetooth off beside the Mac
  is the convenient absent-equivalent; remember it only pages — mail/Wi-Fi
  notification paths are unaffected).
- Action: close the lid. Wait for the check (~20 s) and the warning chime.
  **First** open the lid but do not unlock — observe for a few seconds.
  **Then** unlock (Touch ID/password).
- Expected evidence: after NOT_FOUND — `warning_started`, chime sounding.
  Opening the lid alone does **not** stop it (keep listening/watching the
  menu pill: still WARNING; no cancel log line yet). The instant you unlock:
  sound stops (<1 s), `$LOG` gains `alarm_cancelled_unlock`, then `idle`.
  Audio state restored (see C7 for the detailed audio check).
- Pass = lid-open ignored, unlock silences immediately, `alarm_cancelled_unlock`
  present. Fail = sound continues after unlock, or opening the lid cancelled
  it (spec §5: only unlock cancels WARNING/ALARMING).

### C6 — Unlock cancels the SIREN (siren block starts)

- Setup (temporary, siren block): in Settings set **Alarm mode → Siren
  enabled** and **Max siren duration → 30 s**; keep warning at 10 s and
  "Siren also on UNKNOWN" off. Save. Private room, household warned — this
  will be loud with the lid closed. Phone absent as in C5.
- Action: close the lid. Wait through the check (~20 s) and the 10 s warning
  chime until the siren starts. Open the lid (observe: siren continues), then
  unlock.
- Expected evidence: `siren_started` in `$LOG`, two-tone siren audible with
  the lid closed on built-in speakers, continues after lid-open, stops the
  moment you unlock (<1 s). `$LOG`: `alarm_cancelled_unlock` then `idle`; no
  `siren_limit_reached` (you beat the 30 s limit). Previous output device,
  volume and mute are restored afterwards (spot-check: play any sound —
  previous level/device back within ~1 s).
- Pass = siren heard lid-closed, unlock stops it, audio restored. Fail =
  inaudible with lid closed, unlock does not stop it, or volume/device not
  restored. If the siren never starts, check `siren_failed` in `$LOG` and the
  mode actually saved.
- **Do not restore settings yet** — C7 reuses this siren block.

### C7 — Siren routing: headphones plugged in, and muted (siren block)

Two variants; both start from the C6 siren-block settings. The claim under
test (spec §6/§10): the siren forces built-in speakers at max volume,
unmuted, re-applied every 0.5 s — regardless of headphones/mute. (The short
warning _chime_ is **not** forced this way; only judge the siren phase.)

Variant 1 — headphones:

- Setup: wired headphones plugged into the Mac (3.5 mm or wired USB-C/“wired
  headphones” output — avoid Bluetooth headphones here so the phone-page
  result cannot be confounded). Set output to the headphones at ~30 % volume,
  unmuted; confirm you hear a test sound in the headphones only. Phone absent.
- Action: close the lid; wait for check (~20 s) + warning (10 s) + siren.
  Listen: at the headphones **and** at the closed Mac's speakers. Then unlock.
- Expected evidence: siren audible from the **built-in speakers** at full
  volume, silent (for the siren) in the headphones; System Settings → Sound
  output switches to MacBook Pro Speakers while alarming. After unlock:
  output returns to the headphones at the previous ~30 % (test-sound check).
- Pass = siren on speakers only, previous headphone output/volume restored.
  Fail = siren in headphones, quiet on speakers, or nothing restored.

Variant 2 — muted, no headphones:

- Setup: output = MacBook Pro Speakers, volume 0 / muted (menu-bar speaker
  icon or F10). Confirm system sounds are silent. Phone absent.
- Action: as above — close lid, wait for siren, open lid, unlock.
- Expected evidence: despite the prior mute, the siren sounds at max volume
  from the built-in speakers (it unmutes and re-applies every 0.5 s). After
  unlock, the previous muted/zero state is restored (system still silent
  afterwards — that restoration working as designed can feel abrupt; it is
  a pass, not a bug).
- Pass = loud siren despite mute, mute restored after. Fail = siren silent
  or attenuated, or mute not restored.

After C7, **end the siren block**: Settings → Alarm mode back to **Chime
only (test week)**, Max siren duration back to **180 s**, Save. Confirm with
`"$LIDVERO_BIN" status` → `mode: Chime only (test week)`.

### C8 — Kill mid-check: LaunchAgent restart recovery

- Setup: chime-only mode restored. Phone absent-equivalent (Bluetooth off
  beside the Mac) so the check takes the full ~20 s — that is your kill
  window. App running from `/Applications` (the LaunchAgent path — a
  dev-build binary run by hand has no supervisor). Note the current PID:

  ```sh
  launchctl print "gui/$(id -u)/com.lidvero.app" | grep -E 'state|pid'
  ```

- Action: in a Terminal window start a delayed kill, then **immediately**
  close the lid (the kill must land while CHECKING, ~5 s in):

  ```sh
  (sleep 5; pkill -9 -f 'Lidvero.app/Contents/MacOS') &
  ```

  Close the lid right after running that. Do not open it again until the
  sequence below finishes or 90 s elapse. (Use `kill -9` semantics here on
  purpose: the LaunchAgent is `KeepAlive = {SuccessfulExit: false}` — it
  relaunches after a **crash/kill**, not after a clean Quit from the menu.
  A clean Quit staying quit is correct behaviour, not a C8 failure.)

- Expected evidence: total lid-closed awake time under ~90 s, containing:
  first check begins (`check_started`), process dies mid-check, LaunchAgent
  relaunches within ~15 s (10 s throttle + launch) with a **new PID**,
  fresh `started` with `lidClosed=true`, a new bounded check
  (`check_started` → NOT_FOUND), warning chime, `alarm_suppressed_chime_only`,
  `recovering_sleep` — i.e. the recovered instance re-checks once and puts
  the Mac to sleep lid-closed instead of stranding it awake. No lingering
  hold after you reopen: `"$LIDVERO_BIN" status` with lid open and app running
  shows `armed: YES`.
- Pass = new PID within ~30 s, recovery sequence in `$LOG`, Mac asleep
  lid-closed afterwards, armed again on reopen. Fail = no relaunch in 30 s
  (LaunchAgent not installed — reinstall via `./build.sh install` and redo),
  no fresh check, or Mac still awake lid-closed after 90 s. Recovery if it
  fails: open the lid, relaunch manually
  (`open -a /Applications/Lidvero.app`), and if the hold looks stranded reboot.

### C9 — Relaunch with lid already closed

- Setup: chime-only mode. Phone absent-equivalent (Bluetooth off). App
  running, lid open, armed. This exercises the launch-time branch (started
  with `lidClosed=true`), distinct from C8's mid-check kill.
- Action: kill the app **while the lid is open**, then close the lid
  immediately — inside the LaunchAgent's ~10 s throttle window, so the
  relaunching instance starts with the lid already closed:

  ```sh
  pkill -9 -f 'Lidvero.app/Contents/MacOS'
  # now close the lid immediately (human-fast, <10 s)
  ```

  Leave the lid closed until the sequence below completes (~40 s), then open
  and unlock.

- Expected evidence: within ~30 s of the kill, `$LOG` shows the new instance's
  `started` event with `"lidClosed":true`, immediately followed by
  `check_started` → NOT_FOUND → `warning_started` → chime →
  `alarm_suppressed_chime_only` → `recovering_sleep`. If `started` instead
  shows `lidClosed:false` (you closed the lid after the relaunch), the test
  was inconclusive — redo it and close faster.
- Pass = `started(lidClosed=true)` → bounded check → sleep sequence. Fail =
  relaunched instance idles awake lid-closed with no check, or never
  relaunches.

### External review gates adopted 2026-12-12 — Claude P0 tests (P0-1–P0-5)

Appended 2026-12-12 from Claude P0-1–P0-4 + Gate B release check
(`docs/claude-review.txt` Q5); these **extend** C5–C9, they do not replace
them. Phase 1 exit thresholds (Gate A 60-trial / Gate B 10×5 min / soak
counts) live in `docs/ROADMAP.md` §Phase 1 "External review gates adopted
2026-12-12". Where a step needs the siren, temporarily re-enter the C6
siren block and restore §0.4 baseline afterwards unless the step says
otherwise. Add one results-log row per P0 step (§6.1).

#### P0-1 — 1-minute idle-sleep, full-siren run (Claude P0-1 idle assertion)

- Setup: siren block with **Max siren duration → 180 s for this step only**
  (the point is a full-length siren; warn the household, private room).
  Phone absent-equivalent. On battery, **Battery idle sleep → 1 minute**
  in System Settings (record it; restore afterwards) — selector 12 blocks
  lid sleep only, so without a `PreventUserIdleSystemSleep` assertion the
  Mac would idle-sleep mid-episode. No external display.
- Action: close the lid and do nothing. Listen through check (~20 s) +
  warning (10 s) + siren. Do not unlock until the siren stops at its
  limit (or ≥60 s of siren have clearly sounded), then open + unlock.
- Expected evidence: `$LOG` shows `check_started` → `check_result`
  NOT_FOUND → `warning_started` → `siren_started`, then
  `siren_limit_reached` (180 s) or `alarm_cancelled_unlock` after >60 s of
  siren — timestamps prove the siren ran **past the 1-minute idle mark**
  with no silence gap and no intervening sleep/wake events. Cross-check:
  `pmset -g log` has **no sleep entry** in the episode window. Audio
  device/volume restored after (spot-check as in C6).
- Pass = siren uninterrupted past 1 minute to limit/cancel, no sleep
  entry, audio restored. Fail = siren dies/silences at ~1 minute, Mac
  asleep before unlock (timestamps stop, wake sequence on reopen), or
  audio not restored. Restore idle-sleep setting + §0.4 baseline after.

#### P0-2 — Plug/unplug at 2 s / 15 s / during-siren, ×10 each (Claude P0-2)

- Setup: siren block with Max siren duration temporarily **30 s** (C6 —
  repeatability over 30 reps; P0-1 already proves >1 min). Phone
  absent-equivalent. Charger cable placed to plug/unplug blind by feel;
  note each transition time in the results log to correlate with `$LOG`
  timestamps. Start each rep fresh (previous rep ended by unlock, app
  re-armed with lid open).
- Action: per timing point, 10 reps, alternating plug-in and unplug:
  (a) **2 s** after lid close (early CHECKING); (b) **15 s** after lid
  close (late CHECKING, before the ~20 s NOT_FOUND verdict); (c) **during
  the siren** (WARNING already passed, ALARMING sounding). Transition
  without opening the lid; let each rep run to its terminal log
  (`recovering_sleep` or unlock-cancel), then reopen/unlock to reset.
- Expected evidence: every rep ends with a terminal sequence in `$LOG`
  (`check_started` → … → `warning_started` → `siren_started` →
  `alarm_cancelled_unlock`/`siren_limit_reached` → `recovering_sleep`/
  `idle`); chime/siren cadence is continuous across the transition (no
  > 2 s silence gap attributable to it); `pmset -g log` shows **no sleep
  > entry** at any transition; after reopening, `"$LIDVERO_BIN" status` shows
  > the Protection hold applied / `armed: YES` (hold re-applied + read back
  > after the power change).
- Pass = 10/10 reps complete at **each** timing point, no gap/sleep at
  any transition. Fail = any rep gaps, sleeps, loses the hold, or ends
  without a terminal log. A forced brief sleep at plug-in that userspace
  cannot block is recorded as a **documented limit + Gate B fail**, not
  waved through. Restore §0.4 baseline after the siren block.

#### P0-3 — 5-minute password-delay lock-failure test (Claude P0-3)

- Setup: **Chime only** (§0.4 baseline; testing the fallback safely, no
  siren to strand). Phone absent-equivalent. Set **Require password →
  After 5 minutes**, verify: `/usr/sbin/sysadminctl -screenLock status`
  no longer reads `immediate`. (`pmset displaysleepnow` now sleeps the
  display _without locking_ — the broken precondition under test.)
- Action: close the lid; wait for the check verdict (~20 s). Then open
  the lid **without unlocking** (Touch ID/password withheld) and observe
  for ~15 s — with an unconfirmed lock this is exactly where a stranded
  WARNING would keep chiming on an open, unlocked desktop. Then unlock
  to end the test.
- Expected evidence: `screenlock_not_immediate` in `$LOG` at arm/check,
  and the episode must take **one** of Claude's two accepted paths, each
  with a terminal log line naming the unconfirmed lock / fallback taken
  (record the exact event + `reason` seen): **(a)** WARNING is never
  entered without a confirmed lock — the episode aborts via
  `recovering_sleep` to sleep; or **(b)** WARNING is entered, but
  lid-open **without** unlock cancels it (fallback only — normal
  unlock-only cancel per C5 is unchanged when the lock _is_ confirmed).
  No normal-path `warning_started` → chime-to-expiry sequence on the
  unlocked desktop under either path.
- Pass = path (a) or (b) with terminal log, and `immediate` restored +
  re-verified after. Fail = WARNING proceeds as normal, lid-open ignored,
  chime runs to expiry on the open unlocked desktop (no authenticate
  event can ever arrive). Restore **Immediately** afterwards.

#### P0-4 — `kill -9` in CHECKING / WARNING / ALARMING, clamshell readback before/after (Claude P0-4)

Extends C8 (CHECKING only) and C9 (closed relaunch) to all three episode
states. Siren block (30 s temp, as C6) for the ALARMING rep; chime-only
suffices for CHECKING/WARNING reps.

- Setup: app running from `/Applications/Lidvero.app` (LaunchAgent path, as
  C8). Phone absent-equivalent (full ~20 s check window). Before **each**
  rep, record the readback + PID:

  ```sh
  "$LIDVERO_BIN" status   # "Protection hold: applied" = AppleClamshellCausesSleep is false
  launchctl print "gui/$(id -u)/com.lidvero.app" | grep -E 'state|pid'
  ```

- Action: one rep per state. Close the lid, then land `pkill -9` (C8
  command) at: **CHECKING** ~5 s in; **WARNING** once `warning_started`
  chime is audible; **ALARMING** once the siren is audible. Leave the lid
  closed; wait for relaunch + terminal sequence (≤~90 s), then reopen.
  Repeat the readback block after relaunch and after the episode ends.
- Expected evidence (per rep): before kill, `status` readback shows
  Protection hold **applied**; after kill, LaunchAgent relaunches with a
  **new PID** (≤~30 s) and `started` reconciles the persisted episode —
  **CHECKING** rep: `check_result` UNKNOWN (never NOT_FOUND from the
  killed check alone) → chime → `recovering_sleep`; **WARNING** rep:
  episode resumes against its original deadline (does not restart a full
  siren, does not strand awake lid-closed) → terminal log;
  **ALARMING** rep: siren resumes against its **original** deadline →
  `siren_limit_reached`/`alarm_cancelled_unlock` → `recovering_sleep`.
  After the terminal log, readback shows the hold **clear** with lid open
  re-armed (`armed: YES`), and audio is restored to the **pre-siren**
  device/volume (relaunch must not save the max-volume/internal-speaker
  state as the "original" — spot-check as in C6/C7).
- Pass = 3/3 reps: new PID, state-correct reconciled sequence with
  terminal log, hold readback correct before/after, audio restored,
  Mac asleep lid-closed after terminal (see P0-5). Fail = no relaunch,
  episode restarted/duplicated, stranded awake, hold stuck
  applied/clear wrongly after terminal, or audio left at max/wrong
  device. Recovery if stranded: open lid, relaunch manually, reboot if
  the hold looks stranded. Restore §0.4 baseline after.

#### P0-5 — Post-release sleep ≤10 s check (Gate B release)

- Setup: any episode that terminates with the lid still closed — a FOUND
  close (C2), a suppressed WARNING (C5), or a P0-4 terminal sequence.
  No power/display change during the check. You cannot watch a closed
  lid sleep live, so the evidence is timestamps (below), not eyeballs.
- Action: let the episode reach its terminal log with the lid closed;
  keep the lid closed ≥15 s past it. Only then reopen and collect:

  ```sh
  tail -20 "$LOG"                       # recovering_sleep timestamp
  pmset -g log | tail -30               # system sleep entry timestamp
  "$LIDVERO_BIN" status                     # Protection hold should be clear
  ```

- Expected evidence: `recovering_sleep` (with its `reason`) in `$LOG`,
  followed by a `pmset -g log` sleep entry **≤10 s later**; no terminal
  `sleep_failed` without a subsequent successful sleep entry; `status`
  Protection hold **clear** (release actually happened — clearing
  selector 12 with the lid closed must be verified to sleep the Mac, not
  assumed).
- Pass = sleep entry ≤10 s after `recovering_sleep`, hold clear. Fail =
  > 10 s awake lid-closed after release, sleep entry absent, or hold
  > still applied after the terminal log.

Release criterion (ChatGPT, `docs/chatgpt-review.txt` final section —
adopted with these gates): **100 consecutive real-world lid-close cycles**
without an unexplained sleep failure, false alarm, stuck sleep hold or
unrecoverable process state, **followed by deliberate fault injection**
(Bluetooth disabled, phone powered off, network unavailable, process
killed, battery critically low). P0-2/P0-4 above are the process-killed
and power-change fault injections; the 100-cycle count and the remaining
faults gate production release (ROADMAP Phase 3), not these steps alone.

---

## 4. Notification delivery (ntfy + SMTP test sends)

As built, there is **no "Send test" button** — do not hunt for one. The test
send _is_ a real NOT_FOUND trigger (step N0), run once per method. This also
proves the real code path: notify fires the moment NOT_FOUND is decided,
in parallel with the warning, and never blocks the chime/siren.

### N0 — Shared trigger procedure (used by N1 and N2)

- Setup: notification method configured and Saved in Settings (per N1/N2),
  alarm mode **Chime only** (no siren needed for a delivery test), phone
  Bluetooth **off** (absent-equivalent — its Wi-Fi/mail/browser reception is
  unaffected), S24 nearby with a charged battery, Mac on a network the
  notification service can reach.
- Action: confirm app armed with lid open, then close the lid. Watch/listen
  for the check (~20 s) → notification attempt → warning chime (10 s) →
  `alarm_suppressed_chime_only` → sleep. Then open the lid, unlock, and check
  the phone and the dashboard notification status. Turn phone Bluetooth back
  on afterwards.
- Expected evidence (common): `$LOG` gains `notify_attempt` (kind
  `not_found`) at NOT_FOUND time, **before** `warning_started` completes;
  dashboard notification status ends as `sent` (and queued count 0). The
  phone-side arrival per method is in N1/N2.
- Pass/Fail is decided per method below; the trigger itself fails only if no
  `notify_attempt` appears.

### N1 — ntfy web push

- Setup: Settings → Notification method **ntfy web push**; server
  `https://ntfy.sh`; topic = a long random string (the topic is the only
  credential — treat it as a secret). Save. On the S24 browser, open
  `https://ntfy.sh/<topic>` and tap **Subscribe**; allow notifications if
  prompted. Leave that tab open for the test. (Known behaviour: an ntfy web
  subscription left unopened for ~a week pauses — reopen it monthly; see the
  README. That is a subscription property, not an app failure.)
- Action: run N0.
- Expected evidence: a push arrives on the S24 (lock screen / browser
  notification, subject "Sentinel: Mac may be unattended") during the check
  or within ~1 minute after it, while the Mac is still in/near WARNING.
  Dashboard status `sent`.
- Pass = push received on the phone + status `sent`. Fail = no push within
  2 min or status shows `failed: … (queued)` — check topic spelling,
  subscription alive in the browser tab, and that the tab was subscribed
  before the trigger.

### N2 — Email (Gmail SMTP)

- Setup: Settings → Notification method **Email (Gmail SMTP)**; sender =
  a **separate** Gmail account you control (mail-to-yourself may not notify
  promptly), recipient = an address the S24's Gmail checks promptly,
  host `smtp.gmail.com`, port `465` (the app refuses any other host/port —
  that refusal is by design), app password from Google Account → Security →
  App passwords entered in the password field and **Saved** (stored in
  Keychain; the placeholder reads "App password saved" afterwards).
- Action: run N0.
- Expected evidence: mail with subject `Sentinel: Mac may be unattended`
  lands in the recipient inbox (visible in the S24 Gmail app after sync,
  typically ≤1–2 min). Dashboard status `sent`, queued count 0.
- Pass = mail received + status `sent`. Fail = no mail after ~5 min or
  status `failed: … (queued)` — recheck app password (a normal account
  password will be rejected), sender/recipient addresses, and that the
  password was actually saved (non-empty field at Save time).

### N3 — Optional: offline queue and retry on wake (spec §6/§10)

- Setup: chime-only, either method configured (ntfy is easiest to observe).
  Turn the **Mac's Wi-Fi off** (leave Mac Bluetooth on). Phone absent-equivalent.
- Action: run the N0 trigger lid-close. After `recovering_sleep`, open the
  lid/unlock (app wakes), turn Mac Wi-Fi back on.
- Expected evidence: at trigger time the send fails and queues — dashboard
  shows `queued` (≥1) / `failed: … (queued)`; the warning/chime path was
  unaffected (sequence identical). After Wi-Fi returns and the app wakes,
  the queued notification flushes and arrives on the phone; queued count
  returns to 0.
- Pass = queued while offline, delivered after reconnect+wake, chime never
  blocked. Fail = notification lost, or the check/warning waited on the
  network.

After N1–N3: leave the better-performing method configured for the chime-only
week (both may be tested; only one method is active at a time), phone
Bluetooth back **on**.

---

## 5. Chime-only week — false-alarm tally (spec §9 step 4)

One week in **Chime only** mode, counting false alarms, before the siren is
enabled. A "false alarm to count" is every NOT_FOUND that reaches the end of
WARNING and logs `alarm_suppressed_chime_only` — in siren mode each of those
would have sounded the siren. UNKNOWN chimes (`check_result` UNKNOWN with no
warning) would **not** have sounded under the default policy; tally them
separately.

### W0 — Week start (snapshot)

- Setup: alarm mode **Chime only (test week)**, "Siren also on UNKNOWN" off,
  "check on lid open" off (unless you deliberately changed it — then record
  the date you changed it; mid-week setting changes make the tally hard to
  read). Notification method from §4 active and proven. Use the Mac normally
  for the week — including closing the lid whenever you leave it, which is
  the point.
- Action:

  ```sh
  export LOG="$HOME/Library/Logs/Sentinel/events.jsonl"
  cp "$LOG" "$HOME/Library/Logs/Sentinel/events.pre-chime-week-$(date +%F).jsonl"
  for e in check_started phone_found warning_started alarm_suppressed_chime_only siren_started skipped_docked; do printf '%s ' "$e"; grep -c "$e" "$LOG" || true; done
  printf 'UNKNOWN results: '; grep -c 'check_result.*UNKNOWN' "$LOG" || true
  ```

- Expected evidence: baseline counts recorded in the results log. Keep the
  pre-week copy — the app rotates the live log at 5 MB keeping only one
  backup (`.1`), so this copy is your week boundary.
- Pass = baseline saved and settings frozen. Fail = siren enabled or unknown
  settings — fix before starting the clock.

### W1 — Daily tally (2 minutes, same time each day)

- Action: append one row per day to the week-tally table (§6) from that
  day's log lines:

  ```sh
  grep -E 'check_result|warning_started|alarm_suppressed_chime_only' "$LOG" | tail -40
  ```

  For every `alarm_suppressed_chime_only` that day, write: time, and the
  cause if you know it (phone Bluetooth off, phone left in another
  room/building, phone flat, Mac left lid-closed while you were nearby…).
  An entry with no known cause is **unexplained** — count it separately.
  Also note any UNKNOWN chimes and whether the §4 notification arrived.

- Expected evidence: one tally row per day, every suppressed alarm annotated
  the same day (memory fades; second-guessing a week later invalidates the
  count).
- Pass = daily rows complete. Fail = days reconstructed from memory.

### W2 — Week end: totals and the siren decision

- Action: re-run the W0 counting loop; subtract the baseline.
- Expected evidence: deltas for `check_started` (total lid-close checks),
  `phone_found` (FOUND sleeps), `alarm_suppressed_chime_only` (would-be
  sirens), UNKNOWN results, `siren_started` (must be 0 all week).
- Decision (owner's call — the spec sets no numeric threshold): the
  conservative rule this script recommends is **enable the siren only with
  0 unexplained suppressed alarms in the week**. Every explained alarm must
  have a cause you accept and can avoid repeating (e.g. "phone Bluetooth
  was off because I toggled it for a car kit"). Any unexplained alarm, or a
  pattern you don't accept: fix the cause (habit, range finding from A4,
  notification gaps) and **restart the week from W0**. The spec gives no
  pass number — record whichever rule you applied in the results log so the
  decision is auditable.
- Pass = decision recorded with totals. Fail = siren enabled on an
  uncounted or unexplained week.

---

## 6. Results-logging template

Copy these three tables into your notes (or a spreadsheet) and fill them as
you go. One row per step; raw Gate A/B trial lines live in the
`~/gateA-*.txt` / `~/gateB-*.txt` files saved by the `tee` commands.

### 6.1 Per-step results

| ID                     | Date/time | Setup confirmed (values)           | Evidence seen (log line / sound / timing) | Result X/20, counts, gaps  | Pass / Fail  | Notes / follow-up |
| ---------------------- | --------- | ---------------------------------- | ----------------------------------------- | -------------------------- | ------------ | ----------------- |
| 0.2                    |           | screenLock `immediate`? address?   |                                           |                            |              |                   |
| 0.3                    |           |                                    | selftest PASS lines; status output        |                            |              |                   |
| A1 beside              |           | locked ≤0.5 m, not connected       |                                           |                            |              |                   |
| A2 idle30              |           | untouched 30+ min                  |                                           |                            |              |                   |
| A3 bag                 |           | bag/pocket (which), ≤1 m           |                                           |                            |              |                   |
| A4 nextroom            |           | distance/walls:                    |                                           |                            | n/a (record) |                   |
| A5 outrange            |           | ≥30 m, BT on                       |                                           |                            |              |                   |
| A6 bt-off              |           | phone BT off, beside               |                                           |                            |              |                   |
| A6b Mac-BT-off         |           | Mac BT off, unknownSirens off      |                                           |                            |              |                   |
| B1 battery             |           | unplugged, battery %               |                                           | max gap s; beeps heard     |              |                   |
| B2 plug                |           | plugged at ~20 s                   |                                           | max gap s                  |              |                   |
| B3 unplug              |           | unplugged at ~20 s                 |                                           | max gap s                  |              |                   |
| C1 enroll              |           |                                    |                                           | accepted _/5               |              |                   |
| C2 FOUND               |           | phone beside locked                |                                           |                            |              |                   |
| C3 docked              |           | external connected, phone absent   |                                           | checks run: 0?             |              |                   |
| C4 unplug              |           | lid closed docked, then unplug     |                                           |                            |              |                   |
| C5 unlock-warning      |           | chime-only, phone absent           |                                           |                            |              |                   |
| C6 unlock-siren        |           | siren mode, 30 s limit (temp)      |                                           |                            |              |                   |
| C7a headphones         |           | wired phones ~30 %, siren block    |                                           |                            |              |                   |
| C7b muted              |           | muted/0, siren block               |                                           |                            |              |                   |
| C8 kill-mid-check      |           | chime-only, LaunchAgent pid was:   |                                           | new pid; total awake s     |              |                   |
| C9 closed-relaunch     |           | killed lid-open, closed <10 s      |                                           | started lidClosed?         |              |                   |
| P0-1 idle-sleep siren  |           | 1-min idle sleep, 180 s siren      |                                           | siren past 1 min? sleeps?  |              |                   |
| P0-2 power ×10         |           | 2 s / 15 s / siren, plug+unplug    |                                           | reps passed per timing     |              |                   |
| P0-3 lock-failure      |           | password delay 5 min, chime-only   |                                           | path (a)/(b)? terminal?    |              |                   |
| P0-4 kill ×3 states    |           | CHECKING/WARNING/ALARMING reps     |                                           | hold before/after; new pid |              |                   |
| P0-5 release sleep     |           | terminal episode, lid still closed |                                           | sleep ≤10 s after release? |              |                   |
| N1 ntfy                |           | topic subscribed in phone browser  |                                           | push arrived? status?      |              |                   |
| N2 SMTP                |           | sender/recipient/app-pwd saved     |                                           | mail arrived? status?      |              |                   |
| N3 offline queue (opt) |           | Mac Wi-Fi off at trigger           |                                           | queued→delivered?          |              |                   |
| W0 week start          |           | chime-only, baseline file saved    |                                           | baseline counts attached   |              |                   |

### 6.2 Gate summary (spec §9 verdicts)

| Gate              | Criterion                           | Observed                          | Verdict |
| ----------------- | ----------------------------------- | --------------------------------- | ------- |
| A1 beside locked  | ≥19/20, median <5 s                 |                                   |         |
| A2 idle 30+ min   | ≥19/20, median <5 s                 |                                   |         |
| A3 pocket/bag     | ≥19/20, median <5 s                 |                                   |         |
| A4 next room      | record only                         | _/20, median _ s, distance/walls: |         |
| A5 out of range   | 0/20                                |                                   |         |
| A6 phone BT off   | 0/20                                |                                   |         |
| B1 battery 60 s   | 60 lines, max gap ≤2 s, beeps heard |                                   |         |
| B2 plug mid-run   | no gap at transition                |                                   |         |
| B3 unplug mid-run | no gap at transition                |                                   |         |

### 6.3 Chime-only week tally (one row per day + totals)

| Date              | Checks (delta)                                                                                              | FOUND | NOT_FOUND suppressed (= would-be sirens) | of which unexplained | UNKNOWN chimes | Notification OK? | Causes noted           |
| ----------------- | ----------------------------------------------------------------------------------------------------------- | ----- | ---------------------------------------- | -------------------- | -------------- | ---------------- | ---------------------- |
|                   |                                                                                                             |       |                                          |                      |                |                  |                        |
| **Week total**    |                                                                                                             |       |                                          |                      |                |                  | Decision rule applied: |
| **Baseline (W0)** | check_started: ; phone_found: ; warning_started: ; alarm_suppressed_chime_only: ; siren_started: ; UNKNOWN: |       |                                          |                      |                |                  |                        |

---

## 7. Troubleshooting quick table

| Symptom                                              | Likely cause                                                                                                                     | Go to                                                                                                                                        |
| ---------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------- |
| Gate A beside <19/20                                 | Phone still "Connected" to Mac (shortcut inflates then confuses), no BT permission for Terminal, wrong address, phone not paired | §0.2, disconnect in BT list, A-troubleshooting diagnostic (`name` mode)                                                                      |
| A2 fails but A1 passes                               | Phone deep-idle not answering pages                                                                                              | Record count honestly; try `name` diagnostic; this is a Gate A fail by spec                                                                  |
| A5 FOUND >0                                          | Phone still in true range (≤~30 m open space)                                                                                    | More distance/delay, retest; genuine long range = record as risk (§8)                                                                        |
| Gate B: timestamps stop / Mac sleeps lid-closed      | Selector-12 hold ineffective on this macOS, or a display/power still attached                                                    | Unplug everything, redo B1; if `Could not set the flag` → Gate B fail, `pmset disablesleep` fallback decision (spec §4), do not enable siren |
| Gate B logs fine, beeps not heard                    | Lid-closed acoustics / output device                                                                                             | Listen at the MacBook itself; the app siren forces speakers (C7) but the probe's `afplay` uses the default output                            |
| No relaunch after kill (C8/C9)                       | Clean Quit used instead of `kill -9`, or LaunchAgent not installed                                                               | Kill with `pkill -9 -f 'Lidvero.app/Contents/MacOS'`; reinstall via `./build.sh install`; verify `launchctl print gui/$(id -u)/com.lidvero.app`      |
| `status` says `armed: NO` with lid open, app running | Hold dropped (power change, selector failure)                                                                                    | Reopen/lid-cycle, check `started` log; persistent NO = Gate B-class failure                                                                  |
| Notification `failed: … (queued)`                    | ntfy topic/subscription stale; SMTP app password wrong or unsaved; offline                                                       | N1/N2 checks; N3 queue behaviour is expected offline                                                                                         |
| False alarms in chime week                           | Phone BT off / flat / left behind; next-room range (A4)                                                                          | W1 cause column; fix habit or accept explicitly; unexplained → restart week (W2)                                                             |

---

## Appendix A — Log event glossary

From `~/Library/Logs/Sentinel/events.jsonl` (one JSON object per line,
`ts` + `event` + optional `check` ID and fields). The events this script
looks for:

| Event                                               | Meaning                                                                                    |
| --------------------------------------------------- | ------------------------------------------------------------------------------------------ |
| `started`                                           | App (re)launched; fields show `armed`, `lidClosed`                                         |
| `skipped_docked`                                    | Lid closed/unplug with external display — check skipped                                    |
| `woke` / `woke_alarming_kept` / `woke_warning_kept` | Wake handling (alarm survives wake)                                                        |
| `check_started`                                     | A check began (`trigger`: `lid_close` etc.), screen locked                                 |
| `check_result`                                      | `result` = `FOUND` / `NOT_FOUND` / `UNKNOWN`, plus `rssi`, `attempts`, `elapsed`, `detail` |
| `phone_found`                                       | FOUND path taken (log, release, sleep)                                                     |
| `check_cancelled_lid_opened`                        | Lid reopened during CHECKING — check cancelled                                             |
| `check_cancelled_unlock`                            | Unlock during CHECKING — cancelled                                                         |
| `check_interrupted_by_wake`                         | Sleep interrupted a check → UNKNOWN                                                        |
| `check_watchdog_timeout`                            | Hung check force-finished as UNKNOWN (30 s bound by default)                               |
| `notify_attempt`                                    | Notification send started (`kind`: `not_found` / `unknown`)                                |
| `notify_not_configured`                             | Siren enabled but no notification method set                                               |
| `warning_started`                                   | 10 s warning chime running (`seconds` field)                                               |
| `alarm_suppressed_chime_only`                       | WARNING expired in chime-only mode — the would-be siren (week tally unit)                  |
| `siren_started`                                     | Siren sounding (`seconds` limit field)                                                     |
| `siren_limit_reached`                               | Siren stopped at the time limit                                                            |
| `siren_battery_floor`                               | Siren stopped at the battery floor (on battery)                                            |
| `siren_failed`                                      | Audio player failed to start (see `error` field)                                           |
| `alarm_cancelled_unlock`                            | Unlock during WARNING/ALARMING silenced everything                                         |
| `recovering_sleep`                                  | Audio restored, hold released, Mac sleeping (`reason` field)                               |
| `idle`                                              | Back to IDLE (`reason` field, e.g. `unlocked`)                                             |
| `battery_floor_sleep`                               | Lid-closed idle on low battery — released and slept instead of lingering                   |
| `sleep_failed` / `sleep_retry_failed`               | `sleepnow` failed; one retry scheduled                                                     |
| `screenlock_not_immediate`                          | "Require password: Immediately" not set — arming anyway, lock may not engage               |

Useful commands (copy-paste):

```sh
tail -f "$LOG"                                              # live tail (open before closing the lid)
grep -E 'check_started|check_result' "$LOG" | tail -20      # recent checks
"$LIDVERO_BIN" status                                           # phone / lid / armed / external / mode
launchctl print "gui/$(id -u)/com.lidvero.app" | grep -E 'state|pid'   # LaunchAgent + current PID
```

Installed-app stdout/stderr (LaunchAgent) live at
`~/Library/Logs/Lidvero/stdout.log` and `~/Library/Logs/Lidvero/stderr.log` if the
menu-bar app ever misbehaves silently.

---

_End of script. Gates A+B green + C/N steps passed + a counted chime-only
week (W) with an explicit decision rule is the bar for enabling the siren._
