# Lidvero — Red-Team Audit (adversarial, read-only)

Date: 2026-12-12. Tree audited: working tree on disk at `/Users/apple/sentinel`
(HEAD `62b84e5`; `git status` = uncommitted feature pack modifying all
`Sources/Sentinel/*.swift`, `build.sh`, plists, docs). Line numbers are that
tree. Scope read: `docs/Lidvero-design.md` (spec), `docs/THREAT-MODEL.md`,
`docs/RECOVERY-DESIGN.md`, `docs/INTEGRATION-NOTES.md`, all 8 Swift files,
`Package.swift`, `build.sh`, `Resources/*.plist`, `README.md`, `Lidvero-Brain/*.md`.
No files edited, nothing installed/run mutating. Tags: **CONFIRMED** =
traced in code on disk; **SPECULATIVE** = needs hardware/runtime proof.
RECOVERY-DESIGN (Stages 1–6) is design-only on disk — every item it lists as
"pending" was verified absent by grep, not taken on faith.

## Verdict

| Mode                       | Verdict                                                                                                                                                                                                                                                                                                         |
| -------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **Siren enabled**          | **NO-SHIP.** Exit paths, lock precondition, idle/power sleep survival, and degraded-siren honesty are all unproven or broken in code (P0-1…P0-6). Do not enable until Top-5 below + Gate A/B on this exact Mac.                                                                                                 |
| **Chime-only (soak week)** | **CONDITIONAL GO** for the owner's own soak — it bounds harm (no siren strand; P0-2/P0-5 degrade to one chime). Conditions first: fix P1-8 (/tmp flock) and P1-9 (selftest clobbers live settings), turn off P0-6 default triggers, pass Gate A. Without those two 10-minute fixes, even chime-only is no-ship. |

The one sound core: tri-state UNKNOWN≠absent for the common paths
(`Detector.swift:44-54,72-84`; watchdog/wake UNKNOWN `Engine.swift:225-240,323-334`),
generation guards on detector results (`Engine.swift:346`), SMTP host pin
before Keychain (`Notify.swift:140-143`), audio save-before-force with
restore-on-degraded (`Alarm.swift:75-77,118-122`). Everything around that
core — sleep survival, lock, recovery, triggers, persistence — is where it breaks.

---

## Findings (ranked)

### P0 — block siren mode

**P0-1 Idle sleep can suspend the Mac mid-episode. CONFIRMED (absence) / SPECULATIVE (timer).**
Scenario: (1) Owner leaves battery idle sleep at ≤3 min (`pmset -b sleep 1` is
within normal range). (2) Lid closes, phone absent. (3) Selector-12 only
blocks _clamshell_ sleep (`LidSleep.swift:66-77`); nothing holds idle sleep,
CHECKING/WARNING runs, Mac suspends, siren never sounds (or pauses).
Evidence: zero `PreventUserIdleSystemSleep`/`IOPMAssertion` in `Sources/`
(grep); RECOVERY-DESIGN §1 designs it, Brain/Missed Items admit pending.
Fix: implement RECOVERY §1 exactly — acquire once at episode begin, release
only in single cleanup, re-acquire after wake. Hardware-gate with 1-min idle.

**P0-2 Unconfirmed lock strands WARNING/ALARMING; or hands thief an unlocked session. CONFIRMED.**
Scenario A (owner strand): (1) "Require password" delayed 5 min. (2)
`displaysleepnow` sleeps display, session stays unlocked (`Engine.swift:318`
discards result; `LidSleep.swift:190` Bool = "pmset launched" only).
(3) NOT_FOUND → WARNING; lid-open never cancels (`Engine.swift:284-285`) and
no unlock event will ever arrive (never locked) → full siren the owner cannot
cancel by the designed path. Scenario B (thief): same unlock state lets thief
open lid onto live desktop and Quit Lidvero.
Evidence: no `isScreenLocked()` anywhere; `checkScreenLockImmediateSetting`
only logs and arms anyway (`Engine.swift:129-136`, fragile
`contains("immediate")` at `:131`); RECOVERY §3 pending.
Fix: RECOVERY §3 — tri-state lock check at WARNING entry; if unconfirmed,
lid-open cancels that episode; poll-synthesised unlock backup.

**P0-3 No episode journal: kill -9 / crash mid-episode loses the episode and the audio. CONFIRMED.**
Scenario: (1) `kill -9` during ALARMING (or crash). (2) LaunchAgent
`KeepAlive{SuccessfulExit:false,Crashed:true}` + 10 s throttle
(`Resources/com.lidvero.app.plist:11-19`) relaunches it. (3) `Engine.start`
finds lid closed, runs a _fresh_ check (`Engine.swift:107-116`) — caps reset
(another 180 s), saved volume/output never restored (no journal; `start()`
has no audio-restore), and the 10 s+ dead window is unprotected: a lid-close
in that window is a normal sleep, no check.
Evidence: no `EpisodeJournal` in tree (grep); RECOVERY §2 pending.
Fix: RECOVERY §2 journal (fsync+rename, saved-audio snapshot before forcing,
wall deadlines) + launch reconcile table. Until then, do not claim crash recovery.

**P0-4 Power/wake events mid-episode are ignored; caps dilate across sleep. CONFIRMED (code) / SPECULATIVE (clock behaviour).**
Scenario: (1) AC unplug during CHECKING/WARNING/ALARMING (or forced micro-sleep).
(2) `powerSourceChanged→reapplyHoldIfNeeded` early-returns unless IDLE+lid-open
(`Engine.swift:138-148,185-201`) — selector-12 loss never repaired mid-episode.
(3) `handleWake` WARNING branch only logs `woke_warning_kept` (`:223-224`);
all caps are bare `asyncAfter` (`:416,440`) with no remaining-time recheck, so
sleep time is donated to WARNING/siren duration per RECOVERY §4 analysis.
Fix: RECOVERY §4 — ContinuousClock deadlines + recheck-on-wake/power +
`reapplyEpisodeHolds` from wake/power paths.

**P0-5 Degraded siren still reports ALARMING and notifies "siren will sound". CONFIRMED.**
Scenario: (1) Thief/conditions make `forceAndVerify` fail (device churn,
headphones/BT present at start). (2) `Alarm.startSiren` returns false with
_no reapply timer_ (`Alarm.swift:92-95`) — yet may be playing looped audio to
the wrong device (`:81-94`). (3) Engine stays `.alarming`, schedules limits
regardless (`Engine.swift:497-502`), and the already-sent notification said
"siren will sound" (`:371,393`). Owner believes protection is acoustic; it isn't.
Fix: on degraded start, retry force on the 0.5 s tick (don't gate timer on
verify), and send a corrective "siren degraded" notification; never assert
ALARMING acoustically without a playing-on-built-in read-back.

**P0-6 Default-on non-lid triggers manufacture false alarms. CONFIRMED.**
Scenario: (1) Fresh install defaults: `idleGuardMinutes` defaults **5**
(`Settings.swift:62`) and `checkOnPowerDisconnect` defaults **true** (`:64`).
(2) Owner reads lid-open 5 min, phone in another room — or unplugs AC at desk.
(3) `checkIdleGuard`/`powerSourceChanged` run a check + lock screen + WARNING→siren
(`Engine.swift:142-145,203-212,318`). Repeated → alert fatigue → owner disables Lidvero (A6).
Evidence: neither trigger exists in spec §5/§11 (lid-triggered only); feature-pack additions.
Fix: default both off (or idle guard 0) until soak data justifies; document as §11 decisions.

### P1 — serious

**P1-1 Lid-open during CHECKING is a thief escape hatch. CONFIRMED (spec-mandated).**
Open lid within page window (~5–26 s) → check cancelled, late NOT_FOUND
discarded by generation guard (`Engine.swift:274-282,346`); WARNING never arms.
Fix (keep owner cancel): notify+log loudly on `check_cancelled_lid_open_opened`
(already logged `:280`); optionally confirm-page on next close. Accept residual.

**P1-2 Grab-with-lid-open / grab idle-slept closed Mac: nothing runs. CONFIRMED.**
No lid event → no check; `checkOnLidOpen` defaults off (`Settings.swift:50`,
`Engine.swift:288`). Spec §8 documents it; `checkOnLidOpen=on` only partially covers.
Fix: flip default on in siren mode; accept motion-blindness otherwise.

**P1-3 In-range grab / leave-behind silently FOUNDs. CONFIRMED (documented).**
Owner 5–10 m away, thief walks: page answers through walls, FOUND→sleep
(`Engine.swift:365-367`), RSSI recorded never gated (`Detector.swift:51,60`),
no 60 s re-check (spec §11.2 skipped, `Lidvero-design.md:154`). Log actively misleads.
Fix: weak-RSSI FOUND → notify-only (never siren); optional delayed re-check. Owner decision.

**P1-4 Terminal sleep failure strands Mac awake lid-closed in IDLE. CONFIRMED.**
`finishToSleep`: if `sleepNow()` returns false → `state=.idle` while lid closed

- one retry (`Engine.swift:531-547`); retry failure only logs. `finishToIdle`
  ignores `sleepNow()` result entirely (`:560-565`). No RECOVERING latch exists
  (RECOVERY §5 pending); wake forces `.idle` even lid-closed (`:241-242`),
  contrary to spec §5 "IDLE when lid opens". Mac can sit awake in a bag (idle-sleep backstop only).
  Fix: RECOVERY §5 single cleanup: stay `.recovering`+latched on sleep failure, verify sleep, retry.

**P1-5 Disarm/Snooze mid-episode releases the hold under a live siren. CONFIRMED.**
`snooze()`/`disarmNow()` release selector-12 with no state/generation check
(`Engine.swift:574-582,625-633`) and never cancel the episode. During ALARMING
lid-closed, releasing the hold invites clamshell sleep truncating the siren;
wake then restarts it (`:218-222`) — chaotic, and a kid-sized bypass: tapping
"Turn protection off" (`UI.swift:130,349-352`) during a false siren stops
protection _and_ re-snoozes 60 min (`:628`).
Fix: disarm/snooze during WARNING/ALARMING must route through the same
cleanup as unlock (stop siren, restore audio, latch), not bare release.

**P1-6 Watchdog arithmetic breaks with name-fallback/multi-address; confirm page unbounded. CONFIRMED.**
Watchdog = `retries×timeout+(retries−1)×3+10` (`Engine.swift:322`) budgets one
address, but detector adds a full name-request timeout per address
(`Detector.swift:149-155`) and loops comma-addresses (`:105-122`) — spurious
UNKNOWN (silent sleep) mid-check. Confirm-before-siren page (`Engine.swift:464-483`)
has _no_ watchdog at all: a wedged page holds WARNING indefinitely.
Fix: watchdog = Σ per-address (retries×timeout+gaps+name timeout) + margin;
add confirm watchdog that proceeds on timeout-as-not-found.

**P1-7 Other-user /tmp flock pre-plant kills Lidvero at launch (fail-open lock). CONFIRMED.**
`main.swift:269-274`: lock file `/tmp/com.lidvero.app.lock` mode 0644. Other local
user: (1) creates it 0666-equivalent writable or holds `flock` → owner's
`LOCK_EX|LOCK_NB` fails → `exit(0)`, Lidvero never runs, no log. (2) Or creates it
0644 owned-by-other → owner's `O_RDWR` open fails → fd<0 → guard skipped →
runs unlocked (multi-instance possible). Sticky-/tmp symlink pre-plant also
redirects the lock onto an arbitrary owner file.
Fix: lock inside `~/Library/Logs/Lidvero/` (0700 dir) or `$TMPDIR`; fail _closed_
(log+exit nonzero) if lock acquisition itself errors.

**P1-8 `lidvero selftest` permanently clobbers live settings. CONFIRMED.**
Selftest writes `warningSeconds=1, alarmSeconds=1, retries=1, phoneAddress=AA:BB…`
through the real `com.lidvero.app` suite (`main.swift:135-142`; setters persist
immediately `Settings.swift:42-46`). Anyone running the documented test
silently arms a 1-second siren with a fake phone address.
Fix: injectable in-memory defaults for `dryRun`/selftest (INTEGRATION-NOTES already lists it).

**P1-9 Ad-hoc resign churn silently kills TCC Bluetooth + Keychain grants. CONFIRMED (build) / SPECULATIVE (prompt behaviour).**
`build.sh:15` `codesign --sign -` every build → new cdhash each install →
Bluetooth TCC grant and Keychain ACL (bound to old identity) lost/denied.
`Keychain.fetch` returns nil _silently_ (`Settings.swift:118-130`) → SMTP
dead ("not in Keychain", `Notify.swift:148-149`) with no dashboard cause;
BT denial surfaces as UNKNOWN (`Detector.swift:43-48`) → chime-only sleep.
Fix: stable signing identity (self-signed cert minimum); log fetch-denied
with `status`; surface "Bluetooth permission lost" distinctly from UNKNOWN.

**P1-10 Dual persistence lies: LaunchAgent + SMAppService.mainApp. CONFIRMED.**
Settings toggle registers/unregisters `SMAppService.mainApp` only
(`UI.swift:515,603-618`), but `build.sh install` also installs a
`KeepAlive` LaunchAgent (`build.sh:26-30`, plist `:11-19`) that relaunches
regardless. Toggle OFF → mainApp unregistered, LaunchAgent still resurrects
Lidvero after crash/login; owner believes protection is off. Toggle ON from a
non-/Applications binary fails into a generic catch (`UI.swift:616-618`).
INTEGRATION-NOTES:17-24 already demands single mechanism. Clean Quit is a
_successful_ exit → stays dead by design (`SuccessfulExit:false`) — thief
with session quits Lidvero permanently (`UI.swift:153`); `launchctl bootout`
removes it entirely. SIGTERM (bootout) has no GUI handler (only probe-lid
mode traps signals `main.swift:68-73`) → selector-12 hold + max-volume audio
leak past death until next launch resets the hold (`Engine.swift:69`) — but
never the audio.
Fix: pick SMAppService.agent bundled plist (INTEGRATION-NOTES plan); add
SIGTERM/SIGHUP handler → `shutdown()`; best-effort "Lidvero stopping" notify.

**P1-11 `kIOReturnError` after ≥90% of timeout classified NOT_FOUND. CONFIRMED code / SPECULATIVE misclassification.**
`Detector.swift:78-80`: any generic error returned late = "absent" → siren.
Controller wedges that error near timeout convert UNKNOWN→false siren;
immediate `kIOReturnNotFound/NotResponding` (`:74-75`) likewise never UNKNOWN.
This is the one crack in "UNKNOWN ≠ absent" (spec §2).
Fix: only `kIOReturnTimeout` = NOT_FOUND; treat NotFound/NotResponding/Error
as UNKNOWN unless Gate A data proves otherwise.

### P2 — material

**P2-1 ntfy topic = bearer secret with zero entropy enforcement. CONFIRMED.**
Topic stored plaintext in defaults (`Settings.swift:53`), `save()` accepts
any non-empty string (`UI.swift:598`), sender only checks non-empty +
percent-encodes `/ ? #` (`Notify.swift:104-122`). Owner picks `macbook` →
anyone who guesses POSTs fake "Sentinel: Mac may be unattended" alerts
forever (fatigue→disable) or subscribes and reads alert times. Server field
accepts _any_ https host (`Notify.swift:106-113`) — a pasted/tampered server
URL exfiltrates topic+payload (check ID, timestamps, recent-history suffix
`Engine.swift:390-393`). URLSession follows redirects (downgrade depends on
ATS; no localhost exception in Info.plist) — SPECULATIVE; `%2f`-in-topic
path-normalisation by server — SPECULATIVE.
Fix: generate ≥32-char random topic in-app, store in Keychain, warn on
short/human topics; pin default server, warn loudly on non-ntfy.sh hosts.

**P2-2 Notify queue: no dedupe, no backoff, replay after crash-post-send. CONFIRMED.**
Payload is `{title,body}` only (`Notify.swift:8-11`); `enqueue` appends
unconditionally (`:30-36`); `flush` resends _entire_ queue in parallel on
every start/wake (`Engine.swift:121-123,246-248`) with no attempt cap/backoff;
removal is by full-value equality after success (`Notify.swift:49-50,61-69`)
so crash between server-accept and defaults-persist replays duplicates.
Wake-storms re-attempt SMTP (15 s timeout each, `Notify.swift:173`) unbounded.
RECOVERY §6 (episode-ID dedupe+backoff) pending. Also siren-ended notify
races `sleepNow()` (`Engine.swift:514-547`) — Mac sleeps before send lands;
late completion enqueues outside the generation guard (`:519-522`).
Fix: RECOVERY §6; never enqueue from stale completions; send ended-notify
_before_ sleepNow or accept-and-document loss.

**P2-3 Already-connected = FOUND without paging. CONFIRMED code / SPECULATIVE exploit.**
`Detector.swift:49-54`: any live link to the phone address (stale HFP/A2DP
session) short-circuits the page. Enrollment/test correctly exclude it
(`Engine.swift:639,651-652`) but the real check and confirm-page (`:466`) don't.
Fix: document + warn at enrollment if phone connects to Mac audio; consider
page-anyway when `allowAlreadyConnected` path taken in confirm.

**P2-4 Cloned BD_ADDR silences Lidvero permanently. CONFIRMED (documented spec §8).**
`openConnection(authenticationRequired:false)` (`Detector.swift:55`); address
is enumerable/printed in phone settings. RSSI/name fallback equally spoofable.
No in-constraint fix (needs phone software). Accept, keep documented.

**P2-5 Audio attacks in the gaps. CONFIRMED / SPECULATIVE split.**
CONFIRMED: warning chime never forces built-in/unmute (`Alarm.swift:56-66`)
— muted/headphones WARNING is silent. CONFIRMED: degraded start ⇒ no reapply
timer (P0-5). SPECULATIVE: mid-siren default-output switch to BT/AirPlay
succeeds between 0.5 s reapplies (`Alarm.swift:98-111`; 2.5 s neighbour tick
`:101-107` re-forces) — needs lock-screen session to do it; wired-headphone
reroute on this model unknown. Kill-volume repeatedly: reapply wins at 2 Hz
while running; nothing wins after kill-9 (P0-3).
Fix: force built-in for chime too; keep reapply timer alive on degraded path.

**P2-6 Lock-setting parse is substring voodoo. CONFIRMED.**
`contains("immediate")` (`Engine.swift:131`, enrollment `:648`) with default
`screenLockImmediate=true` (`:27-29`): a failure/odd locale output can read
"immediate" present or absent wrongly; no tri-state. RECOVERY §3 pure-parse pending.
Fix: exact-match parse + unknown state surfaced in UI.

**P2-7 Defaults migration + Keychain legacy resurrection (same-user). CONFIRMED code.**
Migration copies legacy `com.sentinel.app` suite copy-if-absent, leaves legacy
intact, stamps done even if legacy absent (`Settings.swift:26-37`): delete new
suite → stale legacy (phone address, ntfy topic, queue) resurrects. Keychain
`password()` falls back to legacy service and uses it even if copy fails
(`:111-116`): a planted/rotated legacy item becomes the live Gmail password
(oracle to smtp.gmail.com only, thanks to pin — DoS/misdelivery, not exfil).
Same-user attacker is already inside the trust boundary; other-user cannot
write owner's prefs/Keychain — stated plainly so nobody over-claims.
Fix: after successful migration, delete legacy keys; alert (not silent use)
when legacy fallback fires; version-stamp migration per-key.

**P2-8 Selector-12 is unauthenticated system-wide. CONFIRMED mechanism.**
The hold is one unprivileged `IOConnectCallScalarMethod(…,12,…)
(`LidSleep.swift:66-69`) — *any* local process/user can release it; Lidvero's only
defence is 60 s reapply (`Engine.swift:96-98,198-200`). A co-resident process
releasing it just before lid-close wins the race. Other-user _timing_ exploit
SPECULATIVE; same-user trivial. No fix in-constraint (document; 60 s→event-driven
reapply on registry change would narrow).
Contrast if pmset fallback adopted (Insomnia study, open decision — red-teamed
in §3 below).

**P2-9 Smaller confirmed state-machine defects.**
(a) Wake-in-CHECKING mints a _new_ UUID + double-chimes (`Engine.swift:233-237,409`)
— breaks episode identity/dedupe correlation. (b) `finishToSleep` never cancels
`watchdogWork` nor bumps generation (`:507-511`) — safe only via state guards.
(c) Detector `shouldContinue` never wired (`Engine.swift:343-344` passes nil via
3-arg convenience): pages continue after unlock-cancel until loop ends.
(d) `lidClosed()` read-failure fails _open_ (`LidSleep.swift:47-56`) — missed
closures logged once then silently treated open forever.
(e) `EventLog` write/encode failures swallowed (`Settings.swift:158-179`) — audit
trail can vanish silently; `queuedPayloadsLocked` decode-failure drops whole
queue (`Notify.swift:76-81`); `persistLocked` encode failure swallowed (`:86`).
Fix: (a) reuse checkID; (b) single cleanup (RECOVERY §5); (c) wire closure;
(d) fail to UNKNOWN-check on repeated read failure; (e) log-and-surface counters.

### P3 — hygiene / doc drift

- README:113 still says log at `~/Library/Logs/Sentinel/events.jsonl`; code uses
  `Logs/Lidvero` (`Settings.swift:140`). THREAT-MODEL line cites have drifted vs the
  feature pack (e.g. its `Engine.swift:193-206` is now `:253-272`). INTEGRATION-NOTES
  checkboxes all open although snooze/panic/confirm/multi-address/name-fallback/idle-guard
  _are_ on disk — docs lag in both directions; Brain "restore verified"
  overstates `restoreAudioState` (sets, never read-back verifies, `Alarm.swift:206-223`).
- `build.sh` install is non-atomic: bootout → `rm -rf /Applications/Lidvero.app` →
  `cp -R` (`:19-21`); mid-failure leaves no app but a live LaunchAgent pointing
  at air. `sed "s|/Users/USER|$HOME|g"` (`:26`) breaks on `$HOME` containing `|&`.
  Launchd stdout/stderr logs (`com.lidvero.app.plist:24-27`) unrotated — disk-fill
  only via chatty failure loops (same-user). Log-dir symlink attacks require
  same-user write to `~/Library/Logs/Lidvero` (0700 created `Settings.swift:141`,
  but `try?` ignores pre-planted symlink) — same-user only, low value.
- SMTP/nftfy spoof-_content_ fatigue (anyone emails owner a fake
  "Sentinel:…" mail; anyone POSTs to a known ntfy topic) has no cryptographic
  fix in-constraint; mitigation is topic entropy (P2-1) + owner scepticism UX.
- `probe lid` CLI bypasses the single-instance flock (`main.swift:263-274`
  exits before lock) and sets selector-12 globally (`:75-89`) — same-user only;
  a forgotten probe-lid process holds the hold with only signal handlers to clear it.

---

## 3. Selector-12 vs `pmset disablesleep` (Insomnia open decision) — red-team view

Parent-context summary (MIT Insomnia, narrow sudoers, journal-before-set,
5 s settle read-back) is **not** treated as fact; against this codebase:

- Adopting pmset trades a _fail-open_ (selector-12 dies → normal lid sleep →
  no alarm, safe battery) for a _fail-closed_ (disablesleep=1 persists →
  lid-closed Mac awake in bag → battery/heat) plus a root surface. Journal-before-set
  only helps if the journal write is fsynced _before_ the sudo call and reset
  runs at every launch _and_ on SIGTERM — none of which exists today (P1-10).
- A sudoers rule is the whole ballgame: it must be exactly two pinned lines
  (`/usr/bin/pmset -a disablesleep 1` / `… 0`, no wildcards, correct binary
  ownership). Any wildcard (`pmset -a *`, args globs) hands every same-user
  process passwordless root-adjacent pmset (sleep schedules, displaysleep,
  wake cilantro — attacker-controlled persistence). Same-user malware already
  owns Lidvero's settings; sudoers _extends_ it to root pmset. That is a real
  boundary crossing selector-12 does not make.
- 5 s settle read-back via `pmset -g` parsing inherits P2-6-style fragility.
- Verdict: keep selector-12 primary; only revisit pmset if Gate B fails on
  this Mac, and then only with pinned sudoers + root-owned helper or
  fail-closed reset-on-launch/boot default-off (`pmset` disablesleep does not
  survive reboot on stock macOS — verify on target, SPECULATIVE here).
  `Lidvero-design.md:75` / README:65-67 correctly mark it unimplemented proposal;
  probe CLI advice (`main.swift:76`) must not be read as support.

## 4. Spec compliance (§2/§5/§11) — violations on disk

| Spec   | Requirement                                          | Disk status                                                                                                                                                                     |
| ------ | ---------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| §2     | UNKNOWN never reported absent                        | **Violated narrowly** — P1-11 classify (`Detector.swift:74-80`). Elsewhere compliant.                                                                                           |
| §2     | Never awake lid-closed longer than needed            | **Violated** — confirm-page extension (P1-6), sleep-fail strand (P1-4), caps dilated by sleep (P0-4), no idle assertion inverse (P0-1).                                         |
| §2     | BT only for check/enroll; no permanent connection    | Compliant in spirit; test-page/panic/idle/power triggers are extra-checks (P0-6). Already-connected left alone per §3.4.                                                        |
| §5     | RECOVERING → IDLE when lid opens                     | **Violated** — wake forces IDLE lid-closed (`Engine.swift:241-242`); no latch.                                                                                                  |
| §5     | Every check has ID; ignore late results              | Mostly; wake mints new ID (P2-9a).                                                                                                                                              |
| §5     | WARNING/ALARMING: lid-open ≠ cancel, unlock cancels  | Compliant (`:284-285,300-308`) — but precondition (confirmed lock) unenforced (P0-2).                                                                                           |
| §4     | Watchdog force-release+sleep; deadline from settings | Implemented (`:322-334`) but under-budgeted (P1-6).                                                                                                                             |
| §4     | Arm again only when lid opens                        | Mostly; `armNow()` applies hold regardless of lid (`:618-624`) — UI-only path.                                                                                                  |
| §6     | Siren re-apply 0.5 s, restore after                  | **Violated on degraded path** (P0-5); compliant on verified path.                                                                                                               |
| §11    | checkOnLidOpen default recommendation                | Toggle exists, default **off** contrary to spec recommendation (`Lidvero-design.md:153` vs `Settings.swift:50`) — owner decision allowed, flag it.                                  |
| §11    | UNKNOWN chime-only default; re-check skipped         | Compliant defaults.                                                                                                                                                             |
| §9/§10 | Gates before trusting; 1-week chime soak             | **Not evidenced on disk** — selftest SKIPs hardware cases (`main.swift:235-239`); Brain admits Gate A/B pending. README:8 "This app implements it" overclaims until gates pass. |

Done-but-not-done claims: THREAT-MODEL §0/RECOVERY descriptions of assertions/
journal/lock-confirm read as architecture, not code — grep proves absent.
INTEGRATION-NOTES items are unchecked yet partially implemented (inverse drift).

## 5. Exit-path hold trace (every path → cleanup?)

| Path                                             | Stops siren/restores                                  | Cancels timers                        | Releases hold                  | Sleeps/verifies                      | Gap                                   |
| ------------------------------------------------ | ----------------------------------------------------- | ------------------------------------- | ------------------------------ | ------------------------------------ | ------------------------------------- |
| FOUND `finishToSleep` (`:365-367,507-552`)       | ✓                                                     | partial (no watchdog cancel/gen bump) | ✓                              | sleepNow checked, retry×1            | P1-4 strand                           |
| NOT_FOUND→WARNING→cap/floor (`:429-452,454-503`) | ✓                                                     | ✓ alarm-side                          | ✓ via finish                   | ✓ same as above                      | confirm unbounded P1-6                |
| UNKNOWN terminal (`:373-382`)                    | n/a                                                   | via finish                            | ✓                              | ✓                                    | —                                     |
| Watchdog (`:323-334`)                            | n/a                                                   | self                                  | ✓                              | ✓                                    | gen not bumped (state guard saves)    |
| Unlock CHECKING/WARN/ALARM (`:292-308`)          | ✓ (`:303`)                                            | ✓ (+watchdog `:304`)                  | via `finishToIdle`             | **sleepNow result ignored** (`:564`) | confirm global page runs on (guarded) |
| Lid-open CHECKING (`:274-282`)                   | n/a                                                   | watchdog ✓                            | via finishToIdle               | ignored as above                     | —                                     |
| Wake CHECKING (`:225-240`)                       | n/a                                                   | watchdog ✓                            | via finish                     | ✓                                    | new UUID P2-9a                        |
| Wake WARNING/ALARMING (`:218-224`)               | restart if stopped ✓                                  | **none rechecked**                    | **never reapplied**            | n/a                                  | P0-4                                  |
| Power change mid-episode (`:138-148`)            | —                                                     | —                                     | **no-op**                      | —                                    | P0-4                                  |
| Snooze/Disarm (`:574-582,625-633`)               | **✗**                                                 | **✗**                                 | ✓ (dangerously, P1-5)          | ✗                                    | P1-5                                  |
| Quit/`shutdown()` (`:150-171`)                   | ✓                                                     | ✓                                     | ✓ (double release, idempotent) | n/a                                  | no notify; SIGTERM bypasses entirely  |
| kill -9                                          | OS kills player; **audio+hold persist in kernel/HAL** | process death                         | **leaks until next launch**    | n/a                                  | P0-3                                  |

## 6. Top-5 fixes before the owner enables siren

1. **Idle assertion + deadline integrity** (P0-1/P0-4): `PreventUserIdleSystemSleep`
   per episode (RECOVERY §1) + ContinuousClock caps with wake/power recheck and
   hold reapply (RECOVERY §4). Gate: 1-min idle sleep, full-length siren, plug/unplug ×10.
2. **Lock confirmation** (P0-2): tri-state `isScreenLocked()` at WARNING entry,
   lid-open fallback when unconfirmed, exact sysadminctl parse. Gate: 5-min-delay
   vs immediately matrix on hardware.
3. **Episode journal + single cleanup** (P0-3/P1-4/P2-9b): RECOVERY §2+§5 —
   persisted episode/saved-audio/wall-deadline, launch reconcile, idempotent
   cleanup with latch; kill -9 ×3 per state must resume-or-expire correctly with
   audio bit-identical.
4. **Honest siren** (P0-5/P2-5): reapply timer even when verify fails, retry
   force, corrective degraded notification, forced-built-in chime.
5. **Trigger/watchdog hygiene** (P0-6/P1-6/P1-11): idle-guard + power-disconnect
   default OFF; watchdog budgets name-fallback/multi-address; confirm watchdog;
   classify only `kIOReturnTimeout` as NOT_FOUND. Plus the two soak blockers:
   /tmp-flock relocation (P1-7) and selftest settings isolation (P1-8).

## 7. Could NOT verify without hardware/runtime (explicit)

Selector-12 efficacy on macOS 27.2/M1 Pro incl. AC↔battery flips and process-death
survival (Gate B); `DispatchTime`/`Timer` behaviour across system sleep on this
build; actual idle-sleep defaults (`pmset -b sleep`); `displaysleepnow`→lock
timing per delay setting and whether `CGSSessionScreenIsLocked` is readable from
a LaunchAgent session at all; Gate A page reliability (locked/idle-30-min/pocket,
0/20 out-of-range); lid-closed siren loudness and headphone/BT reroute timings;
whether `pmset sleepnow` re-evaluates lid after hold release; TCC/Keychain prompt
vs silent-deny per reinstall; ntfy redirect/percent-normalisation behaviour and
web-push tab-expiry; other-user flock/selector-12 interference in practice (read-only
audit — not tested); Insomnia clone claims (parent summary only, not re-derived here).

_End of audit. Only this file was created._
