# INNOVATION Round 3 — Claude Audit

## Provenance

- **Source:** Claude on claude.ai, via ego-browser (NEW task space 19, "BAT innovation round 3 audit", finished `keep: []`).
- **Model shown:** `Sonnet 5.5 Medium` (composer model button / response footer). Plan shown: Free.
- **Chat:** "BAT anti-theft app: round 3 audit" — https://claude.ai/chat/d5f6a0e4-3fb1-430c-9d7c-ecd4a0a3d887
- **Prompt sent:** the parent-supplied DOSSIER R3 (~400 words: BAT rename, DMG, notify hardening, flock/signing, honest-pill UI, chaos results incl. GUI SIGTRAP + O_APPEND fix, in-flight journal/idle-assertion/lock-confirm, Gate A status, siren NO-SHIP), plus an explicit already-covered dedupe list from rounds 1–2, plus the two asks: (1) adversarial AUDIT R3 of NEW risks from these changes + overclaims + evidence demanded; (2) INNOVATION R3 — 5 NEW ideas beyond rounds 1–2, impact÷effort, failure modes, privacy/battery, AppKit/CLT feasibility, constraint relaxations flagged. Composer length verified in-page before Send: 2,950 chars.
- **Local dedupe reads (not pasted to Claude):** `docs/INNOVATION2-CLAUDE.md`, `docs/INNOVATION2-CHATGPT.md`, `docs/INNOVATION2-GROK.md`, `docs/CHAOS-PROCESS.md` (GUI SIGTRAP `Engine.isOnACPower()` over-release + concurrent `events.jsonl` corruption), `docs/CHAOS-CONFIG.md` (9/9), `docs/CHAOS-NOTIFY.md` (40/40; B1 whole-queue quarantine, B2 unbounded queue at time of writing), `docs/REDTEAM-AUDIT.md` top verdicts (siren NO-SHIP P0-1…P0-6; chime-only CONDITIONAL GO).
  Already-covered R2 ideas excluded in the prompt: dead-man server alert (Claude-A); Desk Guard charger-unplug (Claude-B); bounded re-page (Claude-C); recovery preflight (Claude-D); motion tripwire (Claude-E); hash-chained log, battery degradation, watchdog, evidence export, config-integrity audit (ChatGPT 1–5); timed SleepDisabled lease+governor, event-driven clamshell+HCI log, durable notify queue, diagnostic dump, layered audio/visual (Grok 1–5).
- **Extraction:** assistant article `innerText` (6,048 chars incl. UI chrome lines). Blockquoted `VERBATIM` sections below are Claude's wording, line-wrapping/table layout normalised only; the rendered "Read memory, read a file, updated memory" tool-progress lines are UI chrome and are excluded. Claude cited no external sources this round.
- **Edit scope honoured:** this file is the only file written. Code read-only (current tree: `Alarm.swift`, `Detector.swift`, `Engine.swift`, `EpisodeJournal.swift`, `LidSleep.swift`, `main.swift`, `Notify.swift`, `Settings.swift`, `UI.swift` — note `EpisodeJournal.swift` now exists on disk, consistent with "in flight").

> VERBATIM — Claude's opening caveat:
> "I only have the dossier, not the diff, so the audit items are failure hypotheses until the evidence says otherwise. Siren stays NO-SHIP."

---

## 1. AUDIT R3 — ranked (Claude A–H)

> VERBATIM:
>
> **A. The verified DMG may contain the crashing app.** If the SIGTRAP fix is still in flight, the DMG predates it or includes unreviewed work. Check the usual cause: IOPSCopyPowerSourcesInfo and IOPSCopyPowerSourcesList take takeRetainedValue, while IOPSGetPowerSourceDescription and IOPSGetProvidingPowerSourceType take takeUnretainedValue. Passing builds and selftests evidently never exercised GUI launch.
>
> **B. Keychain read-with-write can silently kill alerts.** If a locked, denied or errored read is treated as "missing", BAT may generate a new ntfy topic. ntfy returns 200 and your phone hears nothing. Only errSecItemNotFound means absent. An ad-hoc rebuild can trigger an ACL prompt behind the lock screen. A synchronous read on the main thread would then stall the siren. Migration must write, read back, and only then delete the old value.
>
> **C. Env overrides in a release binary are a disarm switch.** A leftover launchctl setenv BAT_DEFAULTS_SUITE can load an empty, chime-only config. Compile the hooks in only under -D BAT_TESTHOOKS. Also check whether chaos runs isolated Keychain, queue and lock paths, or only defaults and logs.
>
> **D. The rename is a migration.** An old Sentinel process or login item can run beside BAT, since lock paths may differ. Old defaults may still hold the plaintext topic. A stuck pmset disablesleep 1 may have no owner, and Bluetooth permission may reset.
>
> **E. Flock.** macOS can clean old files from the per-user temp directory. A second launch then locks a new inode. Put the lock in Application Support. Without O_CLOEXEC, a child process can inherit the lock and block restart. Fail-open is reasonable only if the UI says degraded and the extra instance can't touch sleep, siren or queue.
>
> **F. Why were there concurrent log writers?** Either the test bypassed the singleton or the singleton failed. O_APPEND also doesn't make a line atomic if it takes several write() calls. A torn final line can swallow the next event unless you add a newline on open.
>
> **G. Honest pill and FOUND.** "Verified" needs a timestamp and expiry. An already-connected shortcut can report FOUND for a phone that has just left, until the link times out. It isn't Gate A evidence.
>
> **H. Notify.** Dedupe marked at enqueue can suppress a failed send. Drop-oldest at cap 50 loses the first theft alert. Drop-newest lets stale entries block a new one. Queue salvage can replay old alarms. URLError descriptions can include the failing URL, which puts your Telegram bot token or ntfy topic in the JSONL.

### Overclaims now (Claude, VERBATIM table — cells normalised)

| Claim           | What it actually shows                                                                                                             |
| --------------- | ---------------------------------------------------------------------------------------------------------------------------------- |
| DMG verified    | Probably image or signature integrity. Not launch, upgrade or Gatekeeper. Without notarization, a downloaded copy will be blocked. |
| Chaos passes    | Those cases didn't violate their checks. Process chaos failed.                                                                     |
| Queue cap 50    | Bounded count, not preserved priority.                                                                                             |
| Signing support | The script can sign stably, not that the shipped build did.                                                                        |

### Evidence demanded next (Claude, in order)

> VERBATIM:
>
> - Fixed commit SHA, DMG rebuilt from it, 50 GUI launches from /Applications, plus 10,000 power reads under AddressSanitizer.
> - Two successive builds with identical codesign -d -r- output, then a locked, lid-closed notification with no Keychain or Bluetooth prompt.
> - Release binary ignores both env variables.
> - S24 real pages only: at least 100 present (locked, idle 1h+) and 100 absent, plus walk-away trials, with latency distribution and ground truth. Zero failures in 100 still only bounds the rate below about 3%.
> - Upgrade from Sentinel with both launched: one active instance, and pmset -g restored after quit and crash.
> - Offline flood of 60 events: current episode's first alert survives, and no secrets appear in logs.

**Deliverer read (not Claude):** A+G+H are the sharpest R3-specific points — A ties the "DMG verified" claim directly to the still-unfixed GUI crash (a DMG built before the fix ships a crashing app, and selftests never exercised GUI launch); H's last item (secret-bearing URLError strings landing in JSONL) is a NEW leak surface created by logging notify failures. C (`BAT_DEFAULTS_SUITE`/`BAT_LOG_DIR` shipped in release = a silent disarm switch via `launchctl setenv`) and B (read-with-write Keychain migration treating errors as "missing" → silently regenerates the ntfy topic, server 200, phone never hears it) both target mechanisms this round introduced for testing/migration. B's "synchronous Keychain read stalling the siren behind a lock-screen ACL prompt" connects the ad-hoc-signing churn to a siren-path hang. None of A–H is verified against current code here — Claude audited the dossier only; each item needs a code check (in particular: are env hooks compiled into release? does `Keychain.password()`'s legacy→new copy distinguish `errSecItemNotFound`? is the flock file in TMPDIR, and does the child inherit it?).

---

## 2. INNOVATION R3 — 5 new ideas (Claude, ranked by impact÷effort)

Claude's five, with impact/effort split out and the final column deliverer-grounded in current `Sources/BAT/` files. Dedupe honesty: #1 overlaps Grok R2-5 (layered audio: force volume/output) and Claude R2 audit finding 4 (built-in speaker selection) — Claude R3 frames it as an arm+siren-time route guard with later restore, which R2 did not state as a standalone guard. #4 overlaps Claude R2-D (recovery preflight incl. lock-screen message) — R3 narrows it to the return-contact/lock-screen-message check specifically. #2, #3, #5 had no R1–R2 equivalent in the files read.

| #   | Idea (Claude)                                                                                                                                                                                                                                                                                                                                                                                                                                                | Impact                                                             | Effort | Risk — failure modes; privacy / battery (Claude)                                                                                                                                                                                                                                                                                                                                     | First step in BAT files _(deliverer-added)_                                                                                                                                                                                                                                                   |
| --- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------ | ------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 1   | **Audio route guard:** at arm and siren time, force output to built-in speakers, unmute, set volume, restore later — otherwise the siren may play into earbuds. VERBATIM: "Fails if: the device rejects the change or lid-closed speakers are too quiet. Measure it. Cost and feasibility: negligible battery, no new data, CoreAudio works with CLT."                                                                                                       | High                                                               | Low    | Device rejects route change; lid-closed speaker too quiet (measure); no new data; negligible battery; CLT-feasible                                                                                                                                                                                                                                                                   | `Sources/BAT/Alarm.swift` — extend the existing force-and-verify path (`startSiren`) with an arm-time route assert + saved-route restore in `Sources/BAT/Engine.swift` episode cleanup. _Partial overlap: Grok R2-5, Claude R2 audit-4 (see dedupe note above)._                              |
| 2   | **Audible verdict on lid close:** soft tick for FOUND, different two-tone for UNKNOWN, so the owner knows before walking away. VERBATIM: "Fails if: noise masks it, you habituate, or a thief learns the tones. UNKNOWN must never sound like the siren. Cost and feasibility: trivial with NSSound."                                                                                                                                                        | Medium                                                             | Low    | Masking/habituation; tone leakage to a thief; UNKNOWN tone must never read as siren; negligible battery; no new data                                                                                                                                                                                                                                                                 | `Sources/BAT/Engine.swift` — play short NSSound cue on the `Detector.swift` check-result branch (FOUND vs UNKNOWN) before/alongside the existing warning chime in `Alarm.swift` (new cue sounds only; do not touch siren gating).                                                             |
| 3   | **Proof expiry:** store a fingerprint with each passed real drill — app cdhash, OS build, phone address, permissions, channels; any change removes "verified". VERBATIM: "Fails if: something changes outside the fingerprint. Add a maximum age. Cost and feasibility: local metadata only, easy."                                                                                                                                                          | Medium–High                                                        | Low    | Change outside fingerprint slips through (mitigate: max age + manual re-attestation); local-only metadata; negligible battery                                                                                                                                                                                                                                                        | `Sources/BAT/Settings.swift` — add a drill-fingerprint record (cdhash/OS build/address-hash/permissions/channel set + timestamp) written on Gate-A pass; `Sources/BAT/UI.swift` — honest pill reads expiry from it instead of a bare boolean.                                                 |
| 4   | **Lock-screen return contact check:** preflight whether macOS has a lock-screen message, guide the owner to set one. VERBATIM: "Fails if: the setting is unreadable (show unknown) or the finder ignores it. Cost and feasibility: it exposes a contact detail, so use a secondary one. No battery cost, easy."                                                                                                                                              | Medium                                                             | Low    | Setting unreadable → must show UNKNOWN, not pass; finder may ignore message; exposes a contact detail (use a secondary one); no battery cost                                                                                                                                                                                                                                         | `Sources/BAT/UI.swift` preflight + `Sources/BAT/Settings.swift` attestation flag (check itself via system settings read; honest UNKNOWN state). _Partial overlap: Claude R2-D recovery preflight._                                                                                            |
| 5   | **Telegram commands during an episode only:** `/status`, `/silence`, `/siren` over the existing bot. VERBATIM: "Fails if: there's no network, old updates replay, or your Telegram account or token is compromised. Require your chat ID, an episode nonce and expiry. Cost and feasibility: polling costs battery, and Telegram sees the commands. URLSession is enough. Flag: this adds inbound remote control, a new trust boundary. Ship /status first." | Medium (High if /silence works with no network path to the Mac UI) | Medium | No-network → dead; replayed old updates; account/token compromise = remote siren control; polling battery; Telegram sees commands. **Constraint flag: inbound remote control is a NEW trust boundary** (not in the prohibited list — no scan/camera/mic/location/accounts/Android app — but it must be episode-scoped: chat-ID check + episode nonce + expiry; ship `/status` first) | `Sources/BAT/Notify.swift` — inbound poll alongside the existing Telegram sender (token already Keychain-held via `Settings.swift`); gate every command on episode nonce/expiry in `Sources/BAT/Engine.swift`; `/status` read-only first, `/silence`/`/siren` only after nonce+expiry proven. |

> VERBATIM — Claude's closing line on the five:
> "The audio route guard is the first new feature I'd build after these." [i.e. after the Top-3 fixes below]

---

## 3. Top-3 (Claude)

> VERBATIM:
>
> 1. Fix the crash, rebuild the DMG, and prove GUI launch and single-instance upgrade.
> 2. Lock down identity and secrets: stable signing, tri-state Keychain reads, no release env hooks, no tokens in logs.
> 3. Run S24 Gate A with real present, absent and walk-away trials.
>
> The audio route guard is the first new feature I'd build after these.

---

## 4. Deliverer notes / limits of this round

- Not blocked. One chat completed on claude.ai; full rendered response captured before finishing space 19 with `keep: []`.
- Claude audited the dossier text only ("I haven't seen the code" / "failure hypotheses until the evidence says otherwise"); every audit item needs a code check before acting. Highest-value checks this round: (a) DMG build date/commit vs the SIGTRAP fix — does the shipped DMG contain the crashing `isOnACPower()`? (b) env hooks in the release binary; (c) Keychain tri-state (`errSecItemNotFound` vs other errors) in the migration path; (d) URLError strings written to JSONL (token/topic leak); (e) flock location (TMPDIR vs Application Support) + `O_CLOEXEC`.
- Dedupe caveat on novelty: R3 ideas #1 and #4 partially overlap R2 items (Grok R2-5 / Claude R2 audit-4; Claude R2-D respectively), flagged in the table rather than silently re-counted as new. #2 (audible FOUND/UNKNOWN verdict), #3 (proof-expiry fingerprint), #5 (episode-scoped Telegram commands) are new against the R1–R2 files read. #5 is the only one introducing a new trust boundary; Claude flags it explicitly and recommends shipping `/status` first.
- Siren remains NO-SHIP on Claude's verdict too, pending the Top-3 + journal/idle-assertion/lock-confirm landing and Gate A real-page evidence.

_Skipped: code verification of A–H (read-only constraint, concurrent Wave A/phone agents), independent re-verification of Claude's platform claims (IOPS takeRetained/takeUnretained pairing, TMPDIR cleaning, ntfy 200-on-wrong-topic). Risk: A and B hinge on implementation details Claude only hypothesised from the dossier — confirm against `Sources/BAT/Engine.swift` (power-source read), `Sources/BAT/Settings.swift` (Keychain), `Sources/BAT/Notify.swift` (error logging) before scheduling fixes._
