# Lidvero — Safety methods master inventory (sequenced, deduped)

Definitive register for the owner request "add multiple methods for safety":
every safety method proposed, built, in-flight, or planned for Lidvero
(`/Users/apple/lidvero`), grouped so nothing is forgotten and concurrent
agents (Telegram feature pack in flight at time of writing) do not collide.

Sources read in full for this inventory: `docs/Lidvero-design.md`,
`docs/INNOVATION-GROK.md` (Top-5 + #6/#7), `docs/REDTEAM-AUDIT.md`
(Top-5 + P0-1…P0-6), `docs/RECOVERY-DESIGN.md` (staged S0–S6, cited there as
Stages 0–6), `docs/EXTERNAL-SYNTHESIS.md` §4 Top-10,
`docs/ROADMAP.md` Phase 0.5, `Lidvero-Brain/Tasks.md`, `Lidvero-Brain/Missed Items.md`.

**`docs/INNOVATION-CLAUDE-CHATGPT.md`: PRESENT** at time of run (174 lines,
committed in `f6fe7f7`), so its 15 ranked rows are included below (marked
"CCG-#n"). Had it been absent, CCG-only rows (dead man's switch, correlation
engine, Away mode, login-window contact, hash-chained log, reply buttons)
would have been missing — re-check for it before trusting this file later.

Snapshot basis: refreshed 2026-12-12 against HEAD `9d37d23` plus the dirty
working tree at refresh (recording/control wave: untracked
`AudioRecorder.swift`, uncommitted `Alarm.swift`/`Notify.swift`/`UI.swift`
changes — IN-FLIGHT, never DONE). Telegram, `lidvero ssid`, Waves A–F and the
chaos suites are committed (see table). Line numbers were verified by
grep/read at refresh; agents are editing concurrently, so re-grep before
coding against in-flight rows.

> **Superseded (2026-12-13 audit):** the working tree has since landed the
> recording/control wave, inverted the hold to pmset-primary, removed the
> siren time cap, and made Telegram commands codeless-from-chat. Rows
> below that say otherwise (siren "cap", Telegram "never polls",
> single-enum notify, recording "no wiring", selector-12 "primary") are
> stale — trust `docs/Lidvero-design.md` §4/§6 and the code over this file.

Status vocabulary (as in EXTERNAL-SYNTHESIS): **DONE** = in committed code;
**IN-FLIGHT** = uncommitted working-tree code or built-but-fix-pending;
**BACKLOG** = not yet built; **REJECTED** = settled constraint violated
(constraint cited in §5). Effort: S/M/L. Theft-impact rank: EXTERNAL-SYNTHESIS
§4 Top-10 number where the method maps to one, plus High/Med/Low.

Current verdict carried over, not softened here: **siren mode is NO-SHIP**
until REDTEAM Top-5 + Gates A/B pass on the owner's M1 Pro + S24
(`docs/REDTEAM-AUDIT.md:16-19`); chime-only soak is conditional on the
flock and selftest-clobber fixes. This inventory adds no permission to
enable the siren.

---

## 1. Master table

### 1.1 Detection inputs — what can start or feed a check

| Method                                                                                                                                          | Status                                       | File(s)                                                                                      | Effort | Theft-impact rank                                               |
| ----------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------- | -------------------------------------------------------------------------------------------- | ------ | --------------------------------------------------------------- |
| Lid-close trigger → page check (primary designed-for shape)                                                                                     | DONE                                         | `Engine.swift:256-275` `handleLidClosed`; spec §5                                            | S      | Top10#9 partial · High                                          |
| Fixed-address Bluetooth Classic page (`openConnection`, no auth, 5 s slots)                                                                     | DONE                                         | `Detector.swift:55-65`; `Settings.swift` `pageTimeoutSlots`                                  | S      | Top10#5 · High (unproven, Gate A)                               |
| Name-request fallback after page failure                                                                                                        | DONE                                         | `Detector.swift:145-155`                                                                     | S      | — · Med                                                         |
| Multi-address enrolment (comma list, sequential pages)                                                                                          | DONE                                         | `Detector.swift:105-122` (feature pack `977b28d`)                                            | S      | — · Med                                                         |
| Already-connected = FOUND shortcut (leave connection alone)                                                                                     | DONE                                         | `Detector.swift:49-54`                                                                       | S      | — · Med (caveat P2-3: real check/confirm-page don't exclude it) |
| RSSI recorded per attempt, info-only                                                                                                            | DONE (info-only)                             | `Detector.swift:51,58`; `UI.swift` RSSI row                                                  | S      | — · Low                                                         |
| Lid-open check (`checkOnLidOpen`, spec §11.1 / D1)                                                                                              | DONE, default OFF                            | `Settings.swift:51`; `Engine.swift:291`                                                      | S      | Top10#9 · High if flipped                                       |
| Wake during CHECKING → UNKNOWN, never absent                                                                                                    | DONE*                                        | `Engine.swift:228-243`                                                                       | S      | — · Med (*mints a new UUID, P2-9a fix in §3 step 7)             |
| External-display docked skip; removal-while-closed retriggers as lid close                                                                      | DONE                                         | `LidSleep.swift:163-169`; `Engine.swift:78,267-273`                                          | S      | — · Med                                                         |
| Power-disconnect check (AC→battery while armed, lid open)                                                                                       | IN-FLIGHT (built, default-on contested P0-6) | `Engine.swift:138-145`; `Settings.swift:66` default `true`                                   | S      | Top10#9 partial · Med                                           |
| Idle guard (HID idle ≥ threshold → lock + check)                                                                                                | IN-FLIGHT (built, default-on contested P0-6) | `Engine.swift:203-213`; `Settings.swift:64` default 5 min                                    | S      | Top10#9 partial · Med                                           |
| Manual Arm/Disarm + Panic-now check                                                                                                             | DONE                                         | `Engine.swift:587-633`; `UI.swift:349-354`                                                   | S      | — · Med                                                         |
| Away/Public mode: manual arm for open-lid risk; FOUND still notifies "that was me" (CCG-#4)                                                     | BACKLOG                                      | new toggle near `UI.swift` Arm; `Settings.swift`; `Engine.swift` `applyOutcome` FOUND branch | M      | Top10#9 · High potential                                        |
| Physical-signal correlation engine, observe-only first (sleep/wake/power/display typed log, corroboration only) (CCG-#3)                        | BACKLOG                                      | `Engine.swift` (`handleWake:217`, power cb `:698`); `LidSleep.swift` display cb              | M      | — · Med-High potential                                          |
| Peripheral-topology corroboration: display/dock/USB **class** transitions as context, never a sole siren trigger, no serial inventory (CCG-#10) | BACKLOG                                      | `LidSleep.swift:163,263` display reconfig; feeds correlation row above                       | M      | — · Low-Med                                                     |
| Bluetooth attempt telemetry: IOReturn class, latency, retry divergence (CCG-#9)                                                                 | BACKLOG                                      | `Detector.swift:10` `CheckOutcome`, `:72` `classify`; `Engine.swift:175` summary             | S-M    | — · Med (trust)                                                 |
| Lid-angle HID sensor (0x05AC / page 0x20 / usage 0x8A, undocumented) — spike only (CCG-#14)                                                     | BACKLOG (research)                           | new probe beside `main.swift` `probe`                                                        | M      | — · Uncertain                                                   |

No USB-presence trigger exists or is proposed as a trigger: USB/dock appears
only as corroborating context in the correlation rows above. Display-removal
is the only peripheral transition wired today.

### 1.2 Confirmation — proving absence before any siren

| Method                                                                                     | Status                             | File(s)                                                                                                                           | Effort | Theft-impact rank     |
| ------------------------------------------------------------------------------------------ | ---------------------------------- | --------------------------------------------------------------------------------------------------------------------------------- | ------ | --------------------- |
| Tri-state UNKNOWN ≠ NOT_FOUND classification                                               | IN-FLIGHT (built; one crack P1-11) | `Detector.swift:72-84` `classify` (generic late error ≥90% of timeout → NOT_FOUND; `kIOReturnNotFound/NotResponding` → NOT_FOUND) | S      | Top10#8 · High        |
| Retries (default 3 pages) before declaring NOT_FOUND                                       | DONE                               | `Detector.swift` `checkWithRetries`; `Settings.swift` `retries`                                                                   | S      | Top10#8 · Med         |
| Two-stage WARNING grace (default 10 s chime, unlock cancels)                               | DONE                               | `Engine.swift:410-421` `enterWarning`; `Settings.swift` `warningSeconds`                                                          | S      | Top10#8 · High        |
| Confirm page immediately before siren (`confirmBeforeSiren`, default on)                   | DONE*                              | `Settings.swift:65`; `Engine.swift:462-488` (*no watchdog on confirm page, P1-6)                                                  | S      | Top10#8 · High        |
| Lock confirmation at WARNING entry + lid-open fallback only when unconfirmed (RECOVERY §3) | DONE (`c033392`)                   | `LidSleep.swift` new `isScreenLocked() -> Bool?`; `Engine.swift` poll + `handleLidOpened` branch                                  | M      | Top10#3 · High (P0-2) |
| Arm-time "Require password: immediately" check (surface-only)                              | DONE (fragile parse)               | `Engine.swift:129-136` (`contains("immediate")`); exact pure parse BACKLOG                                                        | S      | — · Med               |
| Progressive retry pacing `[2.5,5,8,8]` + timeout scale (A-02)                              | BACKLOG                            | `Detector.swift` retry loop (still fixed spacing)                                                                                 | S      | Top10#8 · Med         |
| Recent-FOUND grace / cooldown, log-only during trial week (A-06)                           | BACKLOG                            | `Engine.swift` (log-only first, enforce on Gate A data)                                                                           | M      | Top10#8 · Med         |
| Transient-UNKNOWN retry + grace instrumentation (Missed Items P0)                          | BACKLOG                            | `Detector.swift`, `Engine.swift`                                                                                                  | S      | — · Med               |
| Weak-RSSI FOUND → notify-only, never siren (A-13; in-range grab partial)                   | BACKLOG                            | `Engine.swift` `applyOutcome` FOUND branch                                                                                        | S      | Top10#9 partial · Med |
| 60 s re-check after FOUND (spec §11.2 / D2, grab-and-walk)                                 | BACKLOG (default skipped)          | `Engine.swift`                                                                                                                    | S      | Top10#9 partial · Med |
| Snooze (timed auto-disarm, respected by lid-close path)                                    | DONE*                              | `Engine.swift:577-583,261-266`; *mid-episode snooze/disarm hole P1-5 is BACKLOG fix                                               | S      | — · Med               |

### 1.3 Deterrence — first-10-seconds and acoustic

| Method                                                                                  | Status                | File(s)                                                                                                                          | Effort | Theft-impact rank                          |
| --------------------------------------------------------------------------------------- | --------------------- | -------------------------------------------------------------------------------------------------------------------------------- | ------ | ------------------------------------------ |
| Warning chime (Sosumi, 10 s stage)                                                      | DONE*                 | `Alarm.swift:56-66`; `Engine.swift:412` (*never forces built-in/unmute, P2-5)                                                    | S      | — · Med                                    |
| Looping siren, forced built-in max volume + unmute, re-apply 0.5 s, no time cap + battery floor | DONE*                 | `Alarm.swift:69-115,225-252`; `Engine.swift:434-503` (*degraded start kills reapply timer yet notifies "siren will sound", P0-5) | M      | Top10#2 (survival) · High                  |
| Honest degraded-siren path: retry force on tick + corrective notification               | BACKLOG               | `Alarm.swift:92-95`; `Engine.swift` `startSirenChecked:428-436`                                                                  | S      | — · High (trust)                           |
| Pre-confirm max-volume multi-tone burst, toggle, never on UNKNOWN (Grok #4)             | BACKLOG               | `Alarm.swift` burst variant reusing `forceBuiltInSpeakersMaxVolume:225`; call from `Engine.swift:410`                            | S      | — · Med-High                               |
| Wake/lid-open audio burst when NOT_FOUND (Grok #1 audio half)                           | BACKLOG               | `Engine.swift` `handleWake:217` (today only re-arms); needs §11.1 decision                                                       | S      | — · Med                                    |
| Deterrence overlay window over locked screen (Grok #1 visual half)                      | BACKLOG (spike first) | throwaway window in `UI.swift`, triggered from `Engine.swift` `handleWake`                                                       | M      | — · Uncertain (may sit behind lock window) |
| Away-mode spoken first-10-seconds line (`AVSpeechSynthesizer`) (CCG-#6)                 | BACKLOG               | `Alarm.swift` new `speakCheck()`; gated by Away mode (§1.1)                                                                      | S      | — · Med                                    |
| Lid-close health tones: one tone protected, another not-ready (CCG-#4 part)             | BACKLOG               | beside `Alarm.swift:56` `playChime`; cached health facts only                                                                    | S      | — · Med (trust)                            |
| Chime-only ship default; siren opt-in; UNKNOWN chime-only default                       | DONE                  | `Settings.swift:49-50`; `Engine.swift:493` `alarm_suppressed_chime_only`                                                         | S      | — · High (false-alarm control)             |

**In-flight (uncommitted at refresh, not DONE):** custom-siren file +
per-channel max-volume playback in `Alarm.swift` (`setCustomSiren`,
`sirenPlaybackURL`); design in `e09ad0f`, `customSirenPath` key in `9d37d23`.

### 1.4 Alerting — owner notification and local record

| Method                                                                                                        | Status                                                   | File(s)                                                                                            | Effort | Theft-impact rank                 |
| ------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------- | -------------------------------------------------------------------------------------------------- | ------ | --------------------------------- |
| ntfy web-push send                                                                                            | DONE                                                     | `Notify.swift:106-137`                                                                             | S      | Top10#10 partial · Med            |
| Gmail SMTP send (host pinned `smtp.gmail.com:465` before Keychain)                                            | DONE                                                     | `Notify.swift:191+`; `Settings.swift` `Keychain`                                                   | M      | Top10#10 partial · Med            |
| Telegram bot send + bounded polling (configured private chat only, codeless commands, 10-min freshness)                                   | DONE (`720b887`; LIVE on S24, owner-reported 2026-12-12) | `Notify.swift:26-27,141-185`; `Settings.swift:15,60,81-110`; `UI.swift:498-504`                    | S      | — · Med                           |
| Multi-channel send (configure ntfy+SMTP+Telegram together, per-channel retry)                            | BACKLOG                                                  | `Notify.swift:18-28` `send` switch; `Settings.swift` `notifyMethod`                                | M      | Top10#10 · Med-High               |
| Offline queue, flush on start/wake, siren never blocked                                                       | DONE                                                     | `Notify.swift:33-62`; `Engine.swift:121-123,249-251`                                               | S      | Top10#10 · Med                    |
| Episode-ID dedupe + exponential backoff + queued-at stamp (RECOVERY §6)                                       | DONE (`b616fd3`; live `ed1745a`)                         | `Notify.swift` `Payload.episodeID` + dedupe/backoff/salvage logging                                | M      | Top10#10 · Med-High               |
| Honest delivery states + random install/incident IDs (CCG-#12)                                                | BACKLOG                                                  | `Notify.swift` `Payload`; `Settings.swift` install UUID                                            | S      | — · Med-Low                       |
| Server-side dead man's switch: scheduled ntfy "~90 s unconfirmed, Lidvero went silent", cancel on unlock (CCG-#1) | BACKLOG (spike semantics first)                          | `Notify.swift` `sendNtfy`; schedule in `Engine.swift` `sendNotification`, cancel in `handleUnlock` | S      | — · High if ntfy semantics verify |
| ntfy reply buttons / owner challenge with one-time nonce (CCG-#13)                                            | BACKLOG + owner relaxation (one-way → two-way)           | `Notify.swift` actions payload; bounded listener in `Engine.swift` WARNING/ALARMING only           | M      | — · Med                           |
| Test-notification button                                                                                      | DONE                                                     | `Engine.swift:602-621`; `Settings.swift:63` `lastNotifyTestAt`; `UI.swift` Test-notify             | S      | — · Med (trust)                   |
| Siren-ended notification                                                                                      | IN-FLIGHT (path exists, races `sleepNow`, P2-2)          | `Engine.swift:514-547` enqueue site                                                                | S      | — · Low-Med                       |
| Local JSONL event log (`0600` in `0700` dir, 5 MB rotation)                                                   | DONE                                                     | `Settings.swift` `EventLog` (`recentLines:208`, `checkResults:220`)                                | S      | — · Med (evidence base)           |

**In-flight (uncommitted at refresh, not DONE):** incident audio recording
(rolling mic buffer in untracked `AudioRecorder.swift`, recording UI in
`UI.swift`, keys `recordingEnabled`/`recordingMinutes` in `9d37d23`) and
Telegram remote-control scaffolding in `Notify.swift` (`RemoteCommand`);
now wired in `Engine.swift` (capture/approve/discard + remote commands). Design: `e09ad0f`.

### 1.5 Recovery — after the Mac is gone or Lidvero dies

| Method                                                                                                                               | Status                                           | File(s)                                                                                                                       | Effort            | Theft-impact rank      |
| ------------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------ | ----------------------------------------------------------------------------------------------------------------------------- | ----------------- | ---------------------- |
| Episode recovery journal: fsync+rename `episode.json`, saved-audio snapshot before forcing, wall deadlines (RECOVERY §2)             | DONE (`c033392`)                                 | `Sources/Lidvero/EpisodeJournal.swift`; `Alarm.swift` `SavedAudioState`                                                           | M                 | Top10#4 · High (P0-3)  |
| Launch reconcile table (killed CHECKING→UNKNOWN; killed ALARMING resumes to original deadline; docked wins)                          | DONE (`c033392`)                                 | `Engine.swift` `start():107-116`-area                                                                                         | M                 | Top10#4 · High         |
| Persisted saved-audio restore after kill -9 (device/volume/mute)                                                                     | BACKLOG                                          | `Alarm.swift` in-memory only today (`saveAudioState` in `startSiren`)                                                         | S (rides journal) | Top10#10 partial · Med |
| SSID snapshot into journal/notify, opt-in, no coordinates (Grok #3)                                                                  | BACKLOG (probe DONE `720b887`; snapshot pending) | probe `main.swift` `lidvero ssid` (committed `720b887`); production: `Engine.swift` lid/power paths → `EventLog`/`Notify.Payload` | S spike / M prod  | — · Med (recovery)     |
| Recovery-notice generator: serial + last events + SSID + battery, owner-triggered `.txt` only (Grok #6)                              | BACKLOG                                          | `UI.swift` menu action (pattern of `openLog`); `Settings.swift:208` `recentLines`                                             | S                 | — · Med                |
| Hash-chained JSONL (`sequence`, `previous_hash`, `record_hash`) + one-button incident export with manifest (CCG-#8, extends journal) | BACKLOG                                          | `Settings.swift` `EventLog.log:151`-area; `UI.swift` Log window                                                               | M                 | — · Med-High           |
| Login-window recovery contact (`LoginwindowText`, alias only, save/restore) (CCG-#5)                                                 | BACKLOG + owner admin step                       | `UI.swift` Settings preview; `Settings.swift` `Shell.output`                                                                  | S-M               | — · Med-High           |
| Recovery-readiness audit: FileVault active, Activation Lock, auto-login off — verified vs owner-confirmed rows (CCG-#7)              | BACKLOG                                          | read-only checks via `Shell.output`; rows in `UI.swift` dashboard                                                             | S                 | — · Med-High           |
| Off-Mac owner dossier card (serial/invoice kept in phone/password manager, never only on the Mac) (CCG-#7)                           | BACKLOG (owner action)                           | export button only; Lidvero stores checklist state, not the dossier                                                               | S                 | — · Med                |
| Three-line incident summary on unlock + "false alarm" tag feeding tuning (CCG-#11)                                                   | BACKLOG                                          | extends `Engine.swift:175` `computeRecentSummary`; render in `UI.swift`                                                       | S                 | — · Med (trust)        |

FileVault + Find My Mac remain the recovery layer Lidvero does not replace
(spec §8): audit rows make that layer explicit; nothing here tracks location.

### 1.6 Resilience — staying alive, locked, and honest under attack/faults

| Method                                                                                          | Status                                                                               | File(s)                                                                                                      | Effort       | Theft-impact rank                      |
| ----------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------ | ------------ | -------------------------------------- |
| Selector-12 clamshell hold (fallback only, unverified on macOS 27)                                        | DONE (Gate B unproven)                                                               | `LidSleep.swift:72-75,116-120`; `isArmed:159`                                                                | S            | Top10#1 · High (unproven)              |
| `pmset disablesleep` primary hold, journal-before-set + read-back, narrow sudoers                   | DONE-in-code, CONFLICTED (see §2)                                                    | `LidSleep.swift:65-132`; `build.sh` sudoers install; `Resources/lidvero.sudoers`                                 | M            | Top10#1 partial · High if Gate B fails |
| `PreventUserIdleSystemSleep` assertion per episode (RECOVERY §1)                                | DONE (`c033392`)                                                                     | `LidSleep.swift` new assertion API; `Engine.swift` acquire/release in single cleanup                         | M            | Top10#2 · High (P0-1)                  |
| ContinuousClock deadlines; wake/power reapply holds + resume to original deadline (RECOVERY §4) | DONE (`c033392`)                                                                     | `Engine.swift` `episodeDeadlineContinuous` (ContinuousClock) + `episodeDeadlineWall`                         | M            | Top10#6 · High (P0-4)                  |
| Single idempotent `cleanup(episodeID:)` + lid latch + sleep-verify ≤10 s (RECOVERY §5)          | DONE (`c033392`)                                                                     | `Engine.swift` `cleanup(episodeID:reason:destination:)`                                                      | M            | Top10#4 partial · High                 |
| Watchdog force-release+sleep, deadline from settings                                            | DONE*                                                                                | `Engine.swift:325-340` (*under-budgets name-fallback/multi-address; confirm page unbounded, P1-6)            | S fix        | — · Med                                |
| Generation/episode-ID guard on late results                                                     | DONE*                                                                                | `Engine.swift:346` (*wake mints new UUID, P2-9a)                                                             | S            | — · Med                                |
| Detector cancellation wiring (`shouldContinue` from Engine)                                     | BACKLOG (detector side done)                                                         | `Detector.swift:93-94,125,143`; Engine passes nil via existential                                            | S            | — · Low-Med                            |
| Single-instance flock                                                                           | DONE (`c99341d`; AppSupport `47c4578`)                                               | `main.swift` instance lock under `~/Library/Application Support/Lidvero/instance.lock` (O_NOFOLLOW, fstat trust) | S fix        | Top10#4 partial · Med                  |
| Selftest settings isolation (in-memory defaults, never clobber live suite P1-8)                 | IN-FLIGHT (env isolation DEBUG-only `7c714f5`/`47c4578`; in-memory selftest pending) | `main.swift` `runSelftest` writes `warningSeconds=1…AA:BB…` via real settings                                | S            | — · Med (soak blocker)                 |
| Stable signing identity (self-signed cert; ends ad-hoc TCC/Keychain churn P1-9)                 | DONE (support `2e32a5d`; cert creation owner-pending)                                | `build.sh` `LIDVERO_SIGN_IDENTITY` (default `Lidvero Local Signing`); cert creation owner-pending                    | S-M          | Top10#7 partial · Med-High             |
| Keychain fetch-denied surfacing (distinct "Bluetooth permission lost", SMTP cause)              | BACKLOG                                                                              | `Settings.swift:118-130` silent nil today; `Detector.swift:43-48` UNKNOWN today                              | S            | Top10#7 · Med                          |
| Single persistence mechanism: `SMAppService.agent` + SIGTERM handler → `shutdown()` (P1-10)     | BACKLOG                                                                              | `UI.swift:618-629` `mainApp` toggle vs `build.sh` KeepAlive LaunchAgent today                                | M            | — · Med                                |
| Full-address log redaction (last-2-octets/hash; today full address in JSONL, F-04)              | BACKLOG                                                                              | `Detector.swift:41-42` detail string                                                                         | S            | — · Low (privacy)                      |
| Post-OS-update Gate B re-run / arm-time self-test (F-11)                                        | BACKLOG                                                                              | `docs/MANUAL-QA.md`; `main.swift` `probe … lid` exists as manual tool                                        | S (standing) | Top10#1 partial · Med                  |

### 1.7 Owner trust — health, tests, drills

| Method                                                                                                         | Status                                                             | File(s)                                                                                         | Effort       | Theft-impact rank          |
| -------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------ | ----------------------------------------------------------------------------------------------- | ------------ | -------------------------- |
| Menu-bar tint + shield fill + accessibility label (state never colour-only: "Lidvero" text)                        | IN-FLIGHT (partly built, see §2)                                   | `UI.swift:22-32` `statusTintColor`, `:84-97` refresh/a11y                                       | S done part  | Top10#7 · Med              |
| Time-decayed health text: FOUND age <1 h / <24 h, "phone last seen", battery (Grok #2 residue)                 | BACKLOG                                                            | extend `UI.swift` tint fn from `Settings.swift:220` `checkResults` / `Engine.swift:175` summary | S            | Top10#7 · Med-High (trust) |
| Honest 3-tier model ARMED / DEGRADED / UNPROTECTED with age of last verified success per capability (CCG-#2)   | BACKLOG                                                            | compute in `Engine.swift` near `refreshArmed:173`; rows in `UI.swift` dashboard                 | S-M          | Top10#7 · High (trust)     |
| Dashboard: state, lid, enrolled, last check/result/RSSI, last alarm, notify status, mode                       | DONE                                                               | `UI.swift:289-296`                                                                              | S            | — · Med                    |
| Last-10-checks summary (display-only, no suppression learning)                                                 | DONE                                                               | `Engine.swift:175-183` `computeRecentSummary`                                                   | S            | — · Low-Med                |
| One-click test page                                                                                            | DONE                                                               | `Engine.swift:637` `testPageNow`; `UI.swift:340`                                                | S            | — · Med                    |
| Test notification (see §1.4)                                                                                   | DONE                                                               | `Engine.swift:602`; `Settings.swift:63`                                                         | S            | — · Med                    |
| Monthly test-due badge/reminder (Missed Items P1)                                                              | BACKLOG (`lastNotifyTestAt` exists, no badge)                      | `UI.swift` dashboard/status item                                                                | S            | — · Med (trust)            |
| Monthly guided "pretend theft" drill: page→notify→siren timing (CCG-#11)                                       | BACKLOG                                                            | reuses `testPageNow`/`sendTestNotification`                                                     | S            | — · Med (trust)            |
| Gate A (60-trial Claude bar, H-01) + Gate B (10×5-min, 1-min idle, H-02) + chime-only soak ≥50 closures (H-03) | BACKLOG (preliminary Gate A only; see Lidvero-Brain/Hardware Gates.md) | `docs/MANUAL-QA.md`; `ROADMAP.md` Phase 1 adopted bars                                          | L (calendar) | Top10#1, #5 · High         |

---

## 2. Dedupe — honest overlaps with evidence

Stale-doc corrections first; these change sequencing, so they are stated
plainly rather than smoothed over:

- **Grok #5 (dual-signal lid+power escalation) is largely built, not new.**
  `Engine.swift:138-145` already runs a check on AC→battery;
  `checkIdleGuard()` is at `Engine.swift:203-213`;
  `batteryPercent()`/`isOnACPower()` at `:675,685`. Residue worth keeping is
  only "log the (lid, power, last-result-age) triple for one week, then
  maybe shorten confirm" — and both defaults are currently contested by
  REDTEAM P0-6 (manufactured false alarms), so the next step is default-off
  evidence, not escalation. Grok doc itself flags this (`INNOVATION-GROK.md:42,73-75`).
- **Health indicator is partly built.** Tint, shield-fill swap, and
  accessibility label exist (`UI.swift:22-32,84-97`), and the dashboard
  already shows last-check/result/RSSI (`UI.swift:289-296`) plus a last-10
  summary (`Engine.swift:175-183`). What is missing is exactly the novelty:
  time-decayed age text, "phone last seen", a DEGRADED tier, and ages for
  notify/journal/hold successes. Do not re-schedule the built half.
- **Confirm page is built**, contrary to EXTERNAL-SYNTHESIS X-08 ("exists but
  never scheduled", written against an older tree). Today:
  `Settings.swift:65` `confirmBeforeSiren` defaults true and
  `Engine.swift:462-488` runs it at WARNING expiry. Remaining defect is
  REDTEAM P1-6: no watchdog bounds that page.
- **`pmset disablesleep` fallback is built in code**, contrary to
  `Lidvero-design.md:75` ("proposal, not implemented") and EXTERNAL B-08
  ("unbuilt by design"). `LidSleep.swift:85-132` implements journal-before-set
  - read-back via `sudo -n`, and `build.sh` installs the pinned sudoers rule.
    The conflict is policy, not presence: ROADMAP/REDTEAM §3 intend it as
    Gate-B-failure-triggered and verified, but `applyHold()` falls back
    automatically whenever selector-12 read-back fails. Owner ratified
    pmset-primary (2026-12-12/13): the fallback became the hold;
    selector-12 is now the fallback (see §4/§6).
- **SSID probe exists, SSID snapshot does not.** `lidvero ssid`
  (`main.swift`, committed `720b887`) only prints `ssid()`/`bssid()`.
  Nothing snapshots SSID into journal or notify payloads yet, and the probe
  verdict (non-nil under CLT + stable signing + Location grant) is pending
  an owner run.
- **Telegram send is DONE and LIVE; remote control is in-flight.**
  Send-side Telegram landed in `720b887` (token in Keychain, chat ID in
  settings; owner-reported LIVE on the S24 2026-12-12) and still shares the
  single-enum dispatch, so "Telegram done" must not be read as
  "multi-channel done". Telegram _remote control_ (polling/`RemoteCommand`,
  `sendAudio` evidence clips) exists only as uncommitted scaffolding in
  `Notify.swift` at refresh — IN-FLIGHT, with no `Engine.swift` wiring yet.
- **Two-stage WARNING and chime/siren machinery are one system, not four
  methods.** Grok #4 burst, CCG #6 speech, and the existing chime all hang
  off `enterWarning` (`Engine.swift:410`); schedule them as variants of one
  entry point behind toggles, respecting snooze/dry-run exactly as
  `handleLidClosed` does (`Engine.swift:261-266`).
- **Recovery journal is the single carrier for Grok #3/#6 and CCG #8.**
  SSID fields, recovery-notice export, and hash-chaining are passengers on
  RECOVERY §2/§5, not separate journals/channels. Likewise idle assertion
  (RECOVERY §1) must not fork the lock path; it hangs off episode begin and
  the single cleanup.
- **RECOVERY Stages 4+6 (deadlines, notify dedupe) are parallel-safe** once
  Stage 2 freezes `episodeID`; Stage 5 (single cleanup) must wait for a
  quiet Engine tree (`RECOVERY-DESIGN.md:784-786`).

## 3. Recommended implementation sequence (next 10 steps)

Order follows the owner's dependency chain (Telegram merge → multi-notify →
journal+idle → flock → stable signing → health → burst), reconciled with
ROADMAP Phase 0.5 (lock+journal → idle → Gate B) and REDTEAM soak blockers.
`[OWNER]` = owner decision/permission required; `[NO-PERM]` = buildable now.
Selftest evidence never substitutes for a hardware gate (ROADMAP rule 4).

**Refresh note (2026-12-12):** steps 1 (Telegram landed `720b887`), 3–6
(Wave A `c033392`, dedupe `b616fd3`/`ed1745a`) and the flock half of 7
(`c99341d`/`47c4578`) are DONE; step 8 support DONE (`2e32a5d`, cert
creation owner-pending). The table below is retained as the historical
sequence — do not re-schedule landed steps. Recording/control wave is
in-flight uncommitted (see §1.3/§1.4 rows).

| #   | Step                                                                                                                                                                                                                                                           | Depends on                                                                                               | Exit evidence                                                                                                                                                                                                                                                                        |
| --- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| 1   | **Land Telegram merge.** Commit the in-flight Notify/Settings/UI/main diff as its own commit; resolve concurrent-agent overlap by file ownership, not by stacking edits. `[NO-PERM]`                                                                           | —                                                                                                        | Selftest: `swift build` + `lidvero selftest` PASS on merged tree. Hardware: one test-notify delivered to the owner's Telegram chat (phone-side screenshot/timestamp in gate notes).                                                                                                      |
| 2   | **Multi-channel notify.** Replace single-enum dispatch with configured-set send (ntfy+SMTP+Telegram), honest per-channel delivery states. `[NO-PERM]` (existing credentials only)                                                                              | Step 1                                                                                                   | Selftest: fake-sender unit asserts all configured channels attempted, siren path never awaited. Hardware: one NOT_FOUND trial delivers on ≥2 channels; offline-queue flush still works. Known gap until step 6: duplicate risk across crash-replay — accepted, documented in commit. |
| 3   | **Recovery journal + episode identity** (RECOVERY Stages 1–2: leaf APIs, `EpisodeJournalStore`, `beginEpisode`, launch reconcile; idle-assertion API lands here, wiring next). `[NO-PERM]`                                                                     | Frozen Engine/LidSleep/Alarm interfaces (RECOVERY G0 re-grep)                                            | Selftest: journal round-trip, corrupt→quarantine, every reconcile row, refcount balance. Hardware smoke: `kill -9` once per state (CHECKING/WARNING/ALARMING) + relaunch log per MANUAL-QA P0-4.                                                                                     |
| 4   | **Idle assertion wiring + lock-confirm** (RECOVERY Stages 1-wiring + 3: acquire at episode begin, release only in cleanup; tri-state `isScreenLocked()`, WARNING-entry recheck, lid-open fallback when unconfirmed, exact sysadminctl parse). `[NO-PERM]`      | Step 3                                                                                                   | Selftest: provider-driven fallback both directions, disarm-on-confirm, unlock-transition synthesis. Hardware: 1-min idle + full siren with lid closed with no sleep in `pmset -g log`; 5-min password-delay → lid-open cancels, immediate → does not (P0-3/P0-1).                              |
| 5   | **Single cleanup + ContinuousClock deadlines + wake/power reapply** (RECOVERY Stages 4–5; also flips idle-guard/power-disconnect defaults OFF per P0-6 until soak data, and budgets watchdog incl. name-fallback/confirm per P1-6). `[NO-PERM]`                | Steps 3–4 interfaces stable; quiet Engine tree                                                           | Selftest: idempotent/stale-ID cleanup, latch, wake-past-deadline fires. Hardware: expanded Gate B — plug/unplug 2 s/15 s/mid-siren ×10 with hold read-back, asleep ≤10 s after release (P0-2/P0-5). Gate B failure here pulls pmset fallback decision (§6) forward.                  |
| 6   | **Notify dedupe/backoff by episode ID** (RECOVERY Stage 6: payload fields, custom decode, `notify_enqueue_deduped`, backoff table). `[NO-PERM]`                                                                                                                | Step 3 (`episodeID`); parallel with 5                                                                    | Selftest: dedupe count, legacy-JSON fixture, backoff table. Hardware: network-down absent trial → exactly one push on reconnect, none duplicated after kill+relaunch (closes step-2 gap).                                                                                            |
| 7   | **Flock fix + selftest isolation** (lock into `~/Library/Logs/Lidvero/` 0700 or `$TMPDIR` with `O_NOFOLLOW`, fail-closed; injectable in-memory selftest settings). `[NO-PERM]`                                                                                     | Independent of 3–6 (main.swift only) — may run parallel by a different file owner; must land before soak | Selftest: running `lidvero selftest` twice leaves live settings byte-identical (assert in test). Hardware: second-instance launch exits nonzero-logged; other-user pre-plant scenario per P1-7.                                                                                          |
| 8   | **Stable signing identity** in `build.sh` (self-signed cert minimum; log Keychain fetch-denied with status). `[NO-PERM]` to build; owner generates/imports the cert                                                                                            | Step 7 (same build window, saves a TCC re-grant cycle)                                                   | Hardware: rebuild+reinstall, then BT permission and SMTP Keychain survive with no re-prompt; `codesign --verify` output saved. Unblocks step-9 SSID production and ends UNKNOWN-from-revoked-permission ambiguity.                                                                   |
| 9   | **Health text + honest tiers** (Grok #2 residue + CCG #2: age buckets, "phone last seen", ARMED/DEGRADED/UNPROTECTED with per-capability success ages, FileVault/Find My readiness rows, monthly test-due badge from existing `lastNotifyTestAt`). `[NO-PERM]` | Steps 3+8 (stable event fields + stable identity so ages are meaningful)                                 | Selftest: pure health-function fixtures (fresh/stale/never × BT/notify/hold). Hardware: revoke BT permission → dashboard shows DEGRADED with cause, never green ARMED (Top10#7).                                                                                                     |
| 10  | **Burst toggle, then overlay spike decision** (Grok #4 pre-confirm burst behind Settings toggle, never on UNKNOWN; Grok #1 overlay as spike only). `[OWNER]` for overlay + §11.1 lid-open coupling; burst toggle itself `[NO-PERM]`                            | Steps 4–5 (lock/deadline integrity first, or burst fires into a stranded WARNING)                        | Selftest: burst fires only on confirmed NOT_FOUND, suppressed in chime-only/dry-run/snooze. Hardware: Gate B rig loudness lid-closed at 1 m recorded; overlay visible-over-lock Y/N recorded — if N, drop overlay cheaply and keep audio only.                                       |

After step 10, in ranked order (do not start the soak until steps 1–7 land;
any state-machine/BT change restarts it): Gate A 60-trial + Gate B 10×5-min
→ chime-only soak ≥50 closures → (owner decisions §6) → dead man's switch
spike (CCG-#1, highest-value deferred item), SSID production snapshot,
Away mode, recovery notice + hash-chained export, login-window contact.

## 4. Explicit REJECTED list (constraint cited)

All constraints are spec §2 (`Lidvero-design.md:25-34`): one macOS app; BT only
for check/enrolment; no continuous scanning or permanent connection; no
accounts/analytics/location/camera/microphone; UNKNOWN never reported absent;
Mac never held awake lid-closed longer than needed.

| Rejected method                                                                                           | Constraint / evidence                                                                                                                                                                                                                     |
| --------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Continuous BT inquiry / BLE advertisement scanning (incl. RSSI-by-scanning siren)                         | §2 no continuous scanning; spec §3 table (idle phone not discoverable, rotating BLE addresses); Grok + CCG concur                                                                                                                         |
| Camera sensing; microphone only as the opt-in incident-recording exception                                                                  | §2 (mic: opt-in exception, default OFF)                                                                                                                                                                                                                     |
| Location tracking, GPS/coordinate logging or sending; cloud evidence replication                          | §2 no location; Find My already covers location; CCG explicitly rejected for v1                                                                                                                                                           |
| Android companion app / APK (incl. cryptographic phone identity beyond address)                           | §2 "No Android app or APK"; EXTERNAL A-15 accepted risk (cloned BD_ADDR, spec §8). Revisit only if one-way notify proves insufficient (CCG-#15)                                                                                           |
| Permanent BT connection to phone                                                                          | §2; spec §3.4 (found-and-leave-alone only for pre-existing links)                                                                                                                                                                         |
| RSSI hard threshold as siren trigger                                                                      | Spec §3 "RSSI information only until testing shows separation"; EXTERNAL A-12                                                                                                                                                             |
| Siren-on-UNKNOWN as default                                                                               | Spec §11.3/D3: every BT hiccup becomes a full-volume false alarm; toggle exists, default stays chime-only                                                                                                                                 |
| `caffeinate` / delaying `kIOMessageSystemWillSleep` as clamshell hold                                     | Spec §4: at most ~30 s, no lasting siren; EXTERNAL B-10                                                                                                                                                                                   |
| Auto-enabling `pmset disablesleep` as silent fallback (vs the gated, journalled form)                     | Spec §4 + REDTEAM §3: blocks all sleep, persists, hot-Mac-in-bag; only pinned-sudoers + reset-on-launch form is admissible — and current auto-fallback in `LidSleep.swift:116-132` must be owner-ratified or reverted to Gate-B-triggered |
| Privileged root helper/daemon watchdog for v1 (CCG-#15 defer; distinct from the pmset sudoers rule above) | Packaging/signing surface + fail-closed heat/battery risk outweigh tamper gain until correlation logs justify it                                                                                                                          |
| Accelerometer snatch detection for v1                                                                     | Requires root, unconfirmed on M1 Pro (CCG verbatim advice to skip)                                                                                                                                                                        |
| Fake "97% protection" score / colour-only health                                                          | ChatGPT + Grok caveats in CCG/Grok docs: no defensible probability model; colour-blind failure — health text must carry ages in words                                                                                                     |
| Serial number used as a secret; auto-sent recovery notice/dossier                                         | Serial is an identifier, not a credential; notice generated only on explicit owner action (Grok #6), dossier kept off-Mac (CCG-#7)                                                                                                        |

## 5. Owner-decision items vs no-permission-needed work

**Owner decision / permission required** — do not build past the toggle
default without an explicit owner pick recorded in ROADMAP's decision log:

| Item                                                                                                | Decision needed                                                                                                                                                                                        |
| --------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| SSID production snapshot (Grok #3)                                                                  | Relax the Location constraint by exactly one grant: one-time Location Services permission for CoreWLAN SSID only, opt-in default-off, no coordinates ever stored/sent. Also needs step 8 signing first |
| Deterrence overlay (Grok #1)                                                                        | Approve §11.1 check-on-lid-open coupling (D1 flip) plus spike acceptance criteria; overlays may be invisible behind the lock window                                                                    |
| `checkOnLidOpen` default flip (D1), 60 s FOUND re-check (D2), UNKNOWN-siren (D3), siren enable (D4) | ROADMAP decision-log items, each confirmed at its Phase 1/2 gate with its own test pass                                                                                                                |
| Away/Public mode (CCG-#4) + spoken deterrence (CCG-#6)                                              | New manual-arm surface relaxing lid-close-only triggering; opt-in only                                                                                                                                 |
| ntfy reply buttons (CCG-#13)                                                                        | Explicit one-way → two-way relaxation; nonce single-use, never unlocks the Mac                                                                                                                         |
| Login-window contact (CCG-#5)                                                                       | Owner-run admin step for `LoginwindowText`; Lidvero never silences sudo                                                                                                                                    |
| pmset auto-fallback ratification                                                                    | Built code falls back automatically today; owner ratifies auto vs Gate-B-triggered (§2 above)                                                                                                          |
| Dead man's switch (CCG-#1)                                                                          | Accept ntfy server seeing alert timing (random secret topic) + verify scheduled/cancel semantics on the real server before building                                                                    |

**No permission needed** (inside current constraints; build in §3 order):
multi-channel send (step 2; Telegram send landed `720b887`), recovery journal +
launch reconcile, idle assertion, lock-confirm, single cleanup/deadlines,
notify dedupe/backoff, flock relocation, selftest isolation, stable signing
(owner only supplies the cert), health text/tiers, burst toggle, watchdog
and classify fixes, recovery-notice generator, hash-chain/export,
FileVault/Find My audit rows, monthly test-due badge, Gate A/B runs.

Refreshed 2026-12-12 (docs/brain pass only; no source files edited by this refresh).
