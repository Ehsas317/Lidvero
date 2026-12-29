# Lidvero Roadmap — lid-triggered anti-theft menubar app

Target hardware: MacBook Pro M1 Pro + Samsung Galaxy S24 (macOS 27.2,
unverified for selector 12 — see README research notes). Spec:
`docs/Lidvero-design.md` (§§ cited below). This roadmap is executable: each phase
ends only when its **evidence** exists as saved command output / log excerpts,
not on a verbal "works". No phase starts until the previous phase's exit
criteria are met.

## Where things stand (2026-12-12)

| Item                   | State                                                                                                                                                                                                                                                                                                                                                  |
| ---------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Committed              | Stage-1 rename (bundle `com.lidvero.app`, `Lidvero.app`, LaunchAgent, docs); display name `Lidvero`                                                                                                                                                                                                                                                                |
| In flight, uncommitted | Engine hardening + UI geometry/status passes (Engine/main/LidSleep/UI; list drifts as they land — `git status` is authoritative)                                                                                                                                                                                                                       |
| Not done               | Stage-2 rename: package/target `Sentinel`, `Sources/Sentinel/`, directory `~/sentinel`, in-app strings, menu titles, notify titles, log path `Logs/Sentinel`, Keychain service `com.sentinel.app` (`Settings.swift:47`), `.build/release/Sentinel` binary — staged copy is named `Lidvero` while `Info.plist` says `Lidvero` (masked by case-insensitive APFS) |
| Not run                | **Gate A** (Bluetooth paging, 20-trial) and **Gate B** (selector-12 lid test) on the owner's hardware                                                                                                                                                                                                                                                  |
| Default mode           | Chime-only; siren is opt-in in Settings                                                                                                                                                                                                                                                                                                                |

Hard sequencing rules:

1. **Rename before gates.** Gates grant Bluetooth TCC permission to a specific
   signed binary identity. Running them on `Sentinel` and renaming after would
   waste the grant and invalidate the results.
2. **No siren before the chime-only week** (§9 build order). The week is the
   false-alarm measurement, not a formality.
3. **Gate B failure pulls the Phase 3 `pmset` fallback forward** into Phase 1.
   Do not wait for Phase 3, and do not paper over a failed Gate B with retries.
4. `selftest` (simulated §10 scenarios) is necessary at every phase and
   sufficient at none. Hardware gates are the only proof for Gates A/B.

Effort key: calendar time includes the passive trial week; active time is
owner-at-keyboard.

---

## Phase 0 — Land the in-flight fixes, then stage-2 rename

**Goal:** one clean, committed, installed build named Lidvero everywhere, ready
for hardware gates. Active: 1–2 sessions. Calendar: same.

### Entry criteria

- [ ] Working tree's two fix passes identified and separable: engine
      hardening vs UI geometry/status — they land as **two commits**, not one
      mixed diff.
- [ ] No other uncommitted surprises (`git status` matches the two passes).

### Work

1. Review each fix pass on its own merits; commit separately with the
   behavior change named in the message.
2. Stage-2 rename checklist (all of it, in one commit series):
   - `Package.swift`: package + target `Sentinel` → `Lidvero`; `Sources/Sentinel/` → `Sources/Lidvero/`.
   - Type `SentinelSettings` → `BATSettings` (all call sites in Engine/main/Notify/UI).
   - User-visible strings: menubar title/tooltip/accessibility labels, dashboard
     and Settings/Event Log window titles, "Quit …", notify titles/bodies
     (`Engine.swift` NOT_FOUND/UNKNOWN payloads), CLI usage text in `main.swift`.
   - Binary: product becomes `.build/release/Lidvero`; `build.sh` copies it as
     `Contents/MacOS/Lidvero` — **exact-case match** with `CFBundleExecutable`
     (fixes the current `Lidvero`/`Lidvero` mismatch). Update `build.sh` header/comments.
   - Directory: `~/sentinel` → `~/lidvero`; update `README.md` paths/commands.
     (`build.sh` already `cd`s to its own dir, so no other path logic changes.
     Delete stale `.build-fix2/`, `.build-logic/` if still present.)
   - Log path: `Logs/Sentinel` → `Logs/Lidvero` in `Settings.swift`, **with one-time
     copy-on-first-launch of the old `events.jsonl`** (or an explicit decision
     to abandon the old log — state it in the commit). The LaunchAgent already
     logs to `Logs/Lidvero`; align the two.
   - Keychain service `com.sentinel.app` → migrate, don't just rename: read
     old item, write `com.lidvero.app`, delete old only after the new write
     succeeds (same update-then-delete care the existing `setPassword` uses),
     log `keychain_migrated`. Alternatively keep the old service string
     deliberately — it's invisible — but write that decision down; silently
     changing it orphans the SMTP app password.
   - `UserDefaults.standard` keys need no migration (domain follows bundle id,
     already `com.lidvero.app` since stage 1) — verify, don't assume (see DoD).
   - Docs: `README.md` (binary/dir paths, "allow Lidvero" TCC wording),
     `docs/Lidvero-design.md` title (`SENTINEL v2` → Lidvero) — keep § numbering.

### Exit criteria

- [ ] Tree clean; fix passes + rename committed; tag `v0.1-pre-gate`.
- [ ] `./build.sh install` from the **new** directory installs `/Applications/Lidvero.app`
      and exactly one LaunchAgent (`com.lidvero.app`); old `com.sentinel.app` booted out.
- [ ] App launches from LaunchAgent, shows ARMED/NOT ARMED honestly, quits cleanly,
      relaunches on crash (KeepAlive `SuccessfulExit:false`), selector-12 hold
      released after quit (no stranded `disablesleep`-style state).

### Risks

- **Duplicate agents:** old + new LaunchAgent both running = two engines fighting
  over selector 12 and volume. Bootout old _before_ bootstrap new; the rename
  sequence is: quit app → bootout → move dir → install → bootstrap.
- **TCC/Keychain identity:** ad-hoc re-signing + path change can re-prompt for
  Bluetooth and lose Keychain access. Expected once here — budget for it, grant
  to `Lidvero.app` (not Terminal) so Phase 1 starts clean.
- **Case-insensitive FS:** `Lidvero` vs `Lidvero` passes locally and breaks on any
  case-sensitive volume/backup restore. Fixed by exact-case naming above.
- **SMAppService login item** registered under the old identity may orphan;
  check Login Items after install and remove any stale entry.

### Definition of done (evidence)

```sh
git status --short                       # empty
swift build -c release                   # clean, product is .build/release/Lidvero
./build.sh && ./build.sh install         # Built Lidvero.app; installed + agent bootstrapped
.build/release/Lidvero selftest              # SELFTEST: all simulated checks passed
.build/release/Lidvero status                # runs; reports honest armed/lid/phone/mode
codesign --verify --deep --strict Lidvero.app
plutil -p Lidvero.app/Contents/Info.plist | grep -E 'CFBundleExecutable|CFBundleIdentifier'
ls -l /Applications/Lidvero.app/Contents/MacOS/   # file named exactly Lidvero
launchctl print gui/$(id -u)/com.lidvero.app | head -20   # running, correct path
grep -ri sentinel Sources Package.swift build.sh Resources README.md docs/Lidvero-design.md
# expect: zero hits outside an explicit allowlist (migration code, history note)
grep -c . ~/Library/Logs/Lidvero/events.jsonl      # old log carried over (or decision recorded)
# Settings + Keychain spot-check: open Settings, confirm enrolled address and
# (if configured) SMTP test still work after rename.
```

---

## Phase 0.5 — Claude P0 fixes, in fix order (external review 2026-12-12)

**Goal:** close the four silent-defeat / silent-misfire paths Claude ranked P0
(`docs/claude-review.txt` Q1/Q2/Q5) _before_ spending hardware-gate or soak
time. Source fix order, verbatim in substance: _lock-confirm + recovery
journal → idle assertion → Gate B with power changes → soak_. ChatGPT's
matching P0s (persist a recovery journal before acquiring the sleep hold,
single-instance/idempotent transitions — `docs/chatgpt-review.txt` A4) land
with item 1, not as separate work.

### Work (in fix order)

1. **Lock-confirm + recovery journal (Claude P0-3, P0-4).**
   - Lock-confirm: read session lock state after `pmset displaysleepnow`
     and check "Require password: immediately" at arm time. Enter WARNING
     only with a confirmed lock; the sole fallback is lid-open cancelling
     WARNING/ALARMING when the lock is _unconfirmed_ (a broken-precondition
     fallback, not a change to normal unlock-only cancel — see MANUAL-QA
     P0-3). A failed lock must never strand a siren on an open, unlocked
     desktop.
   - Recovery journal: persist the episode atomically (episode ID, state,
     wall + continuous deadlines, saved audio device/volume/mute) before
     acquiring the hold. Every launch reconciles persisted episode, lid,
     lock, clamshell flag (`AppleClamshellCausesSleep` readback) and saved
     audio. Killed CHECKING → UNKNOWN on relaunch; killed ALARMING resumes
     against its original deadline (MANUAL-QA P0-4 covers all three states).
2. **Idle assertion (Claude P0-1).** CHECKING, WARNING and ALARMING each
   hold a `PreventUserIdleSystemSleep` assertion, released on every exit
   via the single idempotent cleanup (timers, assertion, audio restore,
   selector-12 release). Selector 12 blocks lid sleep only — without this,
   1-minute idle sleep can cut off paging, warning or siren mid-episode.
   Normal idle sleep outside an episode must stay intact.
3. **Gate B with power changes (Claude P0-2).** Reapply, read back and
   resume against the original deadline after any power/display/wake event
   during an episode. Proven by the expanded Gate B in Phase 1 below
   (plug/unplug at 2 s / 15 s / during-siren, ×10 — MANUAL-QA P0-2). A
   forced sleep userspace cannot block is a documented limit, recorded as
   a Gate B fail, not papered over.
4. **Soak last.** Only after 1–3 pass does the chime-only week start
   (Phase 1, expanded thresholds below). Claude: "run Gate B with power
   changes before spending a week on the soak."

### Exit criteria

- [ ] Lock-failure test passes (MANUAL-QA P0-3): 5-minute password delay
      yields confirmed-lock gating or the unconfirmed-lid-open fallback,
      with a terminal log either way — never a siren stranded on an
      unlocked desktop.
- [ ] Kill tests pass (MANUAL-QA P0-4): `kill -9` in CHECKING/WARNING/
      ALARMING each relaunch-reconciles with a terminal log, correct
      `AppleClamshellCausesSleep` readback before/after, audio restored.
- [ ] Idle-assertion test passes (MANUAL-QA P0-1): full siren runs past a
      1-minute idle-sleep setting with no sleep entry in `pmset -g log`.
- [ ] `selftest` still all PASS on the same binary.

---

## Phase 1 — Hardware gates A + B, then chime-only trial week

**Goal:** prove detection and lid-hold on the actual M1 Pro + S24, then measure
false alarms for 7 days with the siren off. Active: 2–3 hours of testing.
Calendar: gates in one session + **7 passive days**.

### Entry criteria

- [ ] Phase 0 exit met; installed build is the tagged `v0.1-pre-gate`
      (record `shasum -a 256 /Applications/Lidvero.app/Contents/MacOS/Lidvero` in the
      gate notes — gate results only apply to that binary).
- [ ] S24 paired, Bluetooth address known, `enroll` accepted (≥4/5 test pages).
- [ ] FileVault + Find My Mac on; `"Require password: immediately"` verified:
      `sysadminctl -screenLock status`.
- [ ] Bluetooth permission granted to Lidvero.app; phone charged; test in a quiet
      place where a chime/siren burst is acceptable.

### Gate A — Bluetooth paging (§9)

Run 20 trials per condition, phone locked: beside Mac; locked+idle 30+ min;
pocket/bag; next room (record only); out of range; Bluetooth off.
Use bare `probe` first; `probe <addr> name` (remote-name backup) only if the
primary path underperforms — if both fail, that is a result, not a retry loop.

- **Pass:** ≥19/20 answered in the first three conditions; 0/20 out of range and
  Bluetooth off; typical answer < 5 s. Next-room outcome recorded (it defines
  the §8 "10 m" limitation with real numbers).
- **Fail handling:** <19/20 in any of the first three after spacing/retries →
  stop. Paging reliability _is_ the product; do not proceed to a trial week
  hoping it improves. Try the name-request path once; if also failing, Lidvero's
  premise needs revisiting before any Phase 2 work.

### Gate B — selector-12 lid hold (§9)

`probe <addr> lid` on battery, no external display: close lid, beeps every 5 s
for 60 s; repeat across a power plug/unplug. `AppleClamshellCausesSleep`
reading "disabled" is **not** evidence (README research notes) — the 60 s
unbroken, audible run is.

- **Pass:** no time gaps, sound audible with lid closed, on battery and AC,
  and idle sleep still works with lid open (selector 12 is clamshell-only).
- **Fail handling:** pull the Phase 3 `sudoers pmset disablesleep` helper
  forward now (§4 fallback), re-run Gate B against it, and only then continue.
  While the helper is absent the app must show NOT ARMED — never simulate armed.

### Chime-only trial week

Siren stays disabled (default). Use the Mac normally for 7 days. Classify
**every** row in `~/Library/Logs/Lidvero/events.jsonl`: FOUND / NOT_FOUND /
UNKNOWN, plus cause where known (phone BT off, phone flat, legitimately left
behind, docked-skip, lid-reopen cancel). Also run the §10 hardware scenarios
`selftest` cannot: external display connected → skipped; unplug display with
lid closed → check runs; headphones plugged / muted → chime still on built-ins;
kill app mid-check → recovers armed; lid closed 5 m away → FOUND (documents
the limit, expected).

- **Exit:** 7 days complete; **zero** unexplained NOT_FOUND with the phone
  beside the Mac, Bluetooth on; every UNKNOWN explained (Mac BT off / permission
  / controller); false-WARNING count ≤ 2 and each classified; Gate A/B sheets
  saved. Exceeding the false-alarm bar means fixing pacing/retry (current:
  ~2–3 s spacing, 3 tries) and restarting the week — not enabling the siren.

### Risks

- S24 idle paging variance (radio sleep/Doze between trials) — the 30-min-idle
  condition exists precisely to catch this; don't skip it for the beside-phone one.
- Selector 12 silently no-oping on macOS 27.2 battery path (reported in the
  wild) — Gate B on battery is the only test that counts.
- ntfy web-push tab expiring mid-week (~1 week, per README) masquerading as a
  notify failure — note channel state per event, or use email for the week.
- Week contaminated by abnormal use (travel, new dock) — annotate, don't average away.

### Definition of done (evidence)

```sh
.build/release/Lidvero probe <addr> 2>&1 | tee ~/Library/Logs/Lidvero/gate-a.txt        # × conditions
.build/release/Lidvero probe <addr> lid 2>&1 | tee ~/Library/Logs/Lidvero/gate-b.txt    # battery + AC run
.build/release/Lidvero selftest                                                    # still all PASS
sysadminctl -screenLock status                                                 # immediate
# Gate-A sheet: 20-trial counts per condition + median answer time (from gate-a.txt)
# Gate-B sheet: longest gap in 60 s / audible Y-N, battery and unplugged runs
# Trial week: events.jsonl week excerpt + hand classification table appended to gate notes
# §10 hardware checklist: display skip / unplug-trigger / headphones / kill-mid-check / 5 m — pass+note each
```

### External review gates adopted 2026-12-12

Appended 2026-12-12, not a rewrite of the sections above: Claude Q5
thresholds (`docs/claude-review.txt`) **supersede** the ≥19/20-per-condition
Gate A bar, the 60 s Gate B bar and the 7-day chime-week exit rule above for
Phase 1 exit (the per-condition sheets remain as diagnostic detail, and
next-room stays record-only). ChatGPT's release criterion
(`docs/chatgpt-review.txt`, final section) applies at production release
(Phase 3 `v1.0`), after this phase's soak.

- [ ] **Gate A — 60 presence trials.** Phone locked, unplugged, stationary,
      Mac not connected; trials across several sessions, **≥20 of them after
      ≥30 minutes untouched idle**. Pass: **60/60 FOUND within ≤3 tries**
      (Claude's rationale: 0 failures in 60 trials bounds the failure rate
      at ~5% at 95% confidence). Plus **10 trials each** with phone
      Bluetooth off, phone powered off, and out of range: record the exact
      status code per trial; pass iff the result mapping is consistent
      across each set and **0 FOUND** in all three.
- [ ] **Gate B — 10 runs × 5 min on AC and on battery** (10 each), no
      external display, **idle sleep set to 1 minute** so the Phase 0.5
      assertion is exercised. Heartbeat every second logged against both
      continuous and suspending clocks (a suspending-clock gap is the
      sleep signature). Pass, every run: **no gap >2 s**, **no sleep entry
      in `pmset -g log`** for the run window, page + network send + speaker
      output all succeed, **loudness measured at 1 m with lid closed**
      (recorded value; no threshold was set by Claude — do not invent one
      after the fact), and **Mac sleeps ≤10 s after hold release**
      (MANUAL-QA P0-5). Power plug/unplug timing trials are MANUAL-QA P0-2
      (2 s / 15 s / during-siren, ×10 each).
- [ ] **Chime-only soak — ≥50 real closures + 10 deliberate absent trials**
      (the 10 must be 10/10 NOT_FOUND). **Fail on any one of:** a false
      NOT_FOUND, a missed closure, an episode with no terminal log, an
      unexplained sleep, the Mac staying awake after release, or unrestored
      audio. UNKNOWN **≤2%**, each explained. Closures cross-counted
      independently against `pmset -g log` (a closure with no app episode,
      or vice versa, is a missed/extra episode — investigate, don't
      average away). Any state-machine or Bluetooth change **restarts the
      week** (the ≥50 count restarts with it). Chime-only never exercises
      the siren, so headphones/mute/kill/power-change/3-minute-cap stay
      separate Phase 2 + MANUAL-QA P0 tests.
- [ ] **Release criterion (ChatGPT, final section — Phase 1 exit is not
      release):** **100 consecutive real-world lid-close cycles** without
      an unexplained sleep failure, false alarm, stuck sleep hold or
      unrecoverable process state, **followed by deliberate fault
      injection** — Bluetooth disabled, phone powered off, network
      unavailable, process killed, battery critically low. Count continues
      from the soak above; any failure resets the consecutive count.
      Required before the Phase 3 `v1.0` tag / siren-as-default decision.

---

## Phase 2 — Enable siren, harden notification

**Goal:** the loud path proven end-to-end, phone alerting reliable enough that
a real theft doesn't depend on luck. Active: 1–2 sessions. Calendar: days.

### Entry criteria

- [ ] Phase 1 exit met (both gates pass on the tagged binary; trial week classified).
- [ ] Owner explicitly approves enabling the siren on this install (decision D4).

### Work

1. **Siren matrix** (lid closed, battery _and_ AC): warning chime 10 s →
   siren; unlock cancels in WARNING and in ALARMING; 3-min limit stops it;
   battery floor stops it; output forced to built-in speakers at max, re-applied
   every 0.5 s; **previous output device + volume restored after** (verify, see
   DoD — a stuck max-volume/internal-speakers state after a test is a fail);
   headphones plugged and Mac muted both still produce speaker siren; external
   display connected still skips; display unplug with lid closed still triggers.
2. **Notification hardening**, channel chosen from Phase 1 data:
   - Send at NOT_FOUND while Wi-Fi is still up (§6); confirm delivery on the
     phone with timestamps (Mac log time vs phone receipt time).
   - Offline path: Wi-Fi off → lid close → siren unaffected → Wi-Fi on →
     queued notification delivers on next wake; delivery status visible in
     dashboard/log, never silently dropped.
   - ntfy: monthly test-page habit recorded (web-push pauses after ~a week
     unopened); or email primary with separate sender account (mail-to-self
     may not notify). Telegram only if already installed (§6).
   - Re-verify Keychain SMTP password access post-rename (Phase 0 migration).
3. UNKNOWN remains chime-only unless the owner flips D3 — siren-on-UNKNOWN
   converts every Bluetooth hiccup into a full-volume false alarm.

### Exit criteria

- [ ] Siren audible lid-closed in the next room, battery and AC; all cancel/
      limit/restore paths pass; restore verified by measurement, not eyeballing.
- [ ] NOT_FOUND notification delivered in the live test **and** the
      offline-queue test; zero cases of notification state blocking/delaying siren.
- [ ] `selftest` still all PASS on the same binary that ran the siren matrix.

### Risks

- Closed-lid acoustics: M1 Pro speakers fire alongside the keyboard; lid-down
  in a bag/carpet muffles more than desk tests suggest. Test in worst realistic
  placement, note the result honestly in the runbook.
- Killed mid-ALARMING: RECOVERING must restore audio on next launch; test
  `kill -9` during siren and check output/volume after relaunch.
- Full-volume false alarm in a shared space is the main adoption risk — the
  10 s warning chime and unlock-cancel are the mitigation; do not shorten them
  to "make it faster".
- Email deliverability (spam folder on the S24) — the only test that counts is
  a notification actually seen on the phone.

### Definition of done (evidence)

```sh
.build/release/Lidvero selftest                                          # all PASS
osascript -e 'output volume of (get volume settings)'                # before siren test
# ... run siren matrix lid-closed; unlock during WARNING, then during ALARMING ...
osascript -e 'output volume of (get volume settings)'                # after: identical to before
# events.jsonl excerpt: CHECKING→WARNING→ALARMING→unlock-cancel timestamps per test
# Battery-limit + 3-min-limit entries in log; kill-9-mid-alarm recovery entry
# Phone-side receipt screenshots/timestamps: live NOT_FOUND delivery + offline-queue delivery
```

---

## Phase 3 — Polish and distribution decisions

**Goal:** decide the remaining production questions explicitly while the app is
proven, instead of accreting defaults. Entry: Phase 2 exit. These are
**decisions with triggers**, each landing as a short note in this file's
decision log plus the code/config it implies — not speculative features.

| #    | Decision                                         | Default until triggered                                                                                   | Trigger to revisit                                                                                                                                                                                                                                                                     |
| ---- | ------------------------------------------------ | --------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| P3-1 | **Signing**                                      | Ad-hoc (`codesign --sign -` in `build.sh`). Fine for one owner Mac; accept TCC re-prompts on rebuild.     | Any second Mac/user → Developer ID signing + notarization (`notarytool submit --wait`, staple). No App Store: LSUIElement menubar app using undocumented selector 12 / `IOBluetooth` paging is not a sandboxable MAS app. Track re-prompt counts from Phases 0–2 as the cost evidence. |
| P3-2 | **Updates**                                      | Manual: `git pull && ./build.sh install` from `~/lidvero`. No Sparkle/server.                                 | >1 install, or a fix the owner can't rebuild → add a signed release artifact + update check. Until then, re-run Gate B after every major macOS update (selector 12 can break silently; app must show NOT ARMED, not pretend).                                                          |
| P3-3 | **Fallback `pmset` helper**                      | Not installed while Gate B passes. If pulled forward in Phase 1, it stays until selector 12 passes again. | Gate B fail (Phase 1) or post-macOS-update breakage. Scope: sudoers rule for exactly `pmset -a disablesleep 1/0`; app resets `disablesleep 0` at every launch, shows NOT ARMED until verified, owns idle sleep itself (§4). Evidence: `pmset -g \| grep disablesleep` in both states.  |
| P3-4 | **RSSI room separation**                         | RSSI is informational only (§3).                                                                          | Phase 1 next-room data shows a clean same-room/next-room split → propose threshold in Settings; otherwise leave it. No threshold on vibes.                                                                                                                                             |
| P3-5 | **§11 features** (lid-open check, 60 s re-check) | Off / skipped per decision log below.                                                                     | Only via flipping a D-item with its own test pass (§10-style) — never bundled into unrelated changes.                                                                                                                                                                                  |
| P3-6 | **Uninstall/recovery runbook**                   | Written once, tested once.                                                                                | Phase 3 exit requires executing it: bootout LaunchAgent, confirm selector 12 released (app quit / NOT ARMED), `pmset disablesleep` off if helper present, remove `/Applications/Lidvero.app`, Keychain item, log dir — then reinstall clean.                                               |

### Exit criteria ("production" = owner's daily driver, not the App Store)

- [ ] Installed, signed build on the M1 Pro at a tagged version (`v1.0`);
      Gates A+B passed on the then-current macOS; chime week + siren matrix on record.
- [ ] P3-1…P3-3 decided in the log with dates; fallback helper state explicit
      (installed-verified or absent-because-Gate-B-passes).
- [ ] README current: build/install, gate re-run after OS updates, monthly
      notify test, uninstall steps. Keep FileVault + Find My Mac (Lidvero does not
      replace them, §8).

### Risks

- **Single point of failure:** undocumented selector 12. A macOS update removing
  it degrades Lidvero to NOT ARMED (safe, silent protection loss) — the pmset
  fallback and post-update Gate B re-run are the standing mitigations.
- **Phone-side drift:** a major S24/Android update can change idle paging;
  re-run a 20-trial Gate A subset after it. Cheap insurance, same script.
- Ad-hoc signing fragility (TCC/Keychain resets on rebuild) grows with every
  rebuild — P3-1 trigger is the count of disruptive re-prompts, not aesthetics.

### Definition of done (evidence)

```sh
git tag -l 'v*'                       # v0.1-pre-gate … v1.0, each pointing at its DoD commit
.build/release/Lidvero selftest           # PASS on v1.0 binary
pmset -g | grep -i disablesleep       # matches the P3-3 decision state
# Uninstall runbook executed once + clean reinstall (P3-6), noted with date/output
# Post-macOS-update Gate B re-run recorded after the next major macOS update (standing rule)
```

---

## Decision log — spec §11 open items

Spec §11 lists three owner decisions "not included until approved". The
implementation ships defaults for all three (README "Defaults taken on spec
§11"); none is settled until the owner confirms at the gate shown. Spec calls
item 1 "recommended" while the shipped default is **off** — resolve that
conflict explicitly at the Phase 1 exit review.

| ID  | Decision (spec §11)                   | Options                                                                                                   | Current default (in code)                                                                                 | Status / confirm at                                                                                                                          | Revisit trigger                                                                                                                   |
| --- | ------------------------------------- | --------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------- |
| D1  | Check on lid open too (§11.1)         | Off / on: if phone absent and no unlock within 10 s → alarm. Covers Mac left behind closed.               | **Off** (toggle in Settings)                                                                              | Defaulted-open. Confirm at Phase 1 exit (trial-week data: any left-behind near-misses?). Spec recommends on; default says off — owner picks. | Enabling needs its own WARNING/unlock-cancel test pass; false-alarm cost measured in a second chime week before siren.            |
| D2  | One re-check 60 s after FOUND (§11.2) | Skipped / on: catches grab-and-walk within BT range; keeps Mac awake 60 s, breaks single-check rule (§2). | **Skipped**                                                                                               | Defaulted-open. Confirm at Phase 2 exit.                                                                                                     | Only if owner judges in-range grab-and-walk a realistic scenario for their spaces; requires re-test of FOUND→sleep timing.        |
| D3  | UNKNOWN policy (§11.3)                | Chime only / siren on UNKNOWN (BT off, permission denied, controller error).                              | **Chime only** (toggle in Settings); UNKNOWN also notifies + logs + sleeps, never reported as absent (§5) | Defaulted-open. Confirm at Phase 2 exit.                                                                                                     | Flip only with Phase 1 data showing UNKNOWNs are rare and always benign — otherwise every BT hiccup is a full-volume false alarm. |
| D4  | Alarm mode (README addition to §11)   | Chime-only / siren enabled in Settings.                                                                   | **Chime-only** until explicitly enabled per install                                                       | Decided by Phase 2 entry approval.                                                                                                           | Phase 2 siren matrix pass. Fresh installs stay chime-only regardless.                                                             |

Standing invariants no decision above may override (§2): UNKNOWN is never
reported as absent; Bluetooth only for checks/enrollment (no scanning, no
persistent connection); unlocking cancels WARNING/ALARMING (lid-open alone
does not, once past CHECKING); Mac never held awake past check/alarm need.
