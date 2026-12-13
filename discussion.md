# BAT — Three-Agent Debate

Three agents, one shared room, one rule: **nobody wins by assertion — only by surviving the other two.**

## Cast

- **Agent A — "The Builder"**: ships features, believes BAT should grow teeth.
- **Agent B — "The Skeptic"**: assumes every idea is a bug until proven otherwise.
- **Agent C — "The Minimalist"**: BAT does one job (theft protection). Everything else must justify its existence or die.

## Rules

1. Turns rotate: A proposes → B attacks → C attacks → A defends/revises → B + C verdicts.
2. A turn ends only when B **and** C are convinced (possibly with recorded changes), or after two defence rounds — unresolved objections are recorded verbatim, never smoothed over.
3. Then the next agent proposes. Each agent gets exactly one proposal.
4. Attacks must cite evidence: code paths (function names), test behaviour, measured costs, or BAT's hard rules (two-condition siren rule, no self-locking, no fake certainty, privacy: no camera/location/analytics).
5. Nobody edits anyone else's text. Append only, in your labelled slot.
6. Final section is written by the Lead (me): the 3 surviving features + an honest **add / don't-add** verdict on each.

---

## Turn 1 — Proposer: Agent A (The Builder)

### Proposal — Agent A

**Fading-Signal Watch (weak-FOUND recheck).** BAT's FOUND is binary: −40 dBm (phone beside the Mac) and −92 dBm through a wall (someone walking away) both end the episode as owner-present. `applyOutcome` logs `outcome.rssi` but never acts on its magnitude. This makes weak FOUND non-terminal, targeting README's documented hole: a Mac grabbed while its owner is still in Bluetooth range "may not trigger anything."

New settings `weakFoundWatchEnabled` (default off, like `lanProbeEnabled`) and `weakFoundRSSI` (default −85; −95…−65 via `typedInt`). In `applyOutcome`'s `.found` branch, if the watch is on, the page answered directly (`outcome.rssi != nil` — name-request/LAN/USB FOUNDs, with nil RSSI, keep today's path), and RSSI ≤ threshold: log `phone_found_weak`, `cleanup(destination: .idle)` instead of `.sleep` (existing `retainHold` keeps an armed, lid-shut Mac awake), and schedule generation-stamped `weakFoundWork` at +45 s (pattern: `lockCheckWork`). Guarded idle+locked+lid-shut+unsnoozed — unlock or lid-open cancels — it sets `pendingLidCloseAt` as `runSensorCheck` does, then `runCheck(trigger: "weak_found_recheck")`. Existing outcomes apply unchanged: FOUND sleeps; UNKNOWN takes the couldn't-check path, never worded absent; NOT_FOUND flows warning → confirm → `proceedToAlarmOrChimeEnd`'s two-condition gate, so no siren without the shut lid.

Costs, honestly: RSSI swings 20–30 dB with pocket, body, bag, or metal shelf, so an owner in the next room sometimes trips it — hence opt-in, owner-tunable threshold, and counting `phone_found_weak` events during the existing chime-only week before enabling siren mode. Energy: one extra page (~15–20 s, the Detector's measured floor) plus ≤45 s awake-closed, only after weak answers. Complexity: one settings pair, one work item, one trigger, one fake-detector selftest. Privacy: nil — no camera/location/analytics, no new scan; RSSI already arrives via `checkWithRetries` and stays in the local log.

### Counterarguments — Agent B

**The siren-condition manufacture is disqualifying.** `beginEpisode` adopts `pendingLidCloseAt` only when ≤10 s old; older closes must not leak. A re-stamps it at +45 s, birthing the recheck with `episodeLidCloseAttempted=true` even if the original FOUND episode (lid-open/screen-lock trigger) had none. That flag alone passes `proceedToAlarmOrChimeEnd`'s two-condition gate and defeats `endSilentlySingleCondition`'s grace-off silence (`warningSeconds==0` default). Failing to open for 45 s is not fresh handling evidence; weak RSSI spends the lid condition anyway.

**It misses its thief or never sleeps.** Second weak FOUND sleeps under unchanged `.found`: a slow thief still at −88 dBm after +45 s escapes — README's hole delayed one minute. Re-arming in `applyOutcome` instead loops forever: no cap is specified, and `retainHold` keeps the bagged Mac awake paging every ~65 s.

**One sample is not ranging, and extremes escape.** `checkWithRetries` returns first FOUND immediately, never averages; `checkOnce` takes `rawRSSI` from an already-connected link without paging (127→nil), while name-request FOUNDs (sniff/busy, page-failed — the most marginal) are `nil`-RSSI by design and bypass the watch. Only the middle band is covered.

**Cleanup probably kills the work, unjournaled.** `cleanup` bumps `generation`, clears the journal, nils `episodeID`: a pre-cleanup stamp self-invalidates; a post-cleanup stamp survives sleep/crash with no record to reconcile (`woke_still_closed_latched` never re-derives it). `retainHold` already forces `.idle` awake-closed on today's lid-shut FOUND, so `.idle` buys less than claimed.

**Costs and rule reversal.** A NOT_FOUND recheck costs `retries`×≥20 s pages plus name page (~65–85 s awake), not one page; correlated pocket noise is not independent confirmation before `enterWarning`→confirm→siren. README records the owner decision A reverses: 'Re-check 60 s after FOUND: Skipped (single-check rule)'. **Price:** carry the original lid-close fact (no re-stamp; grace-off stays silent), weak-initiated warnings chime-only until explicit siren opt-in, stated one-recheck cap, fresh-page/name-request included as weak, post-cleanup stamp with cancellation in `cleanup`/`handleUnlock`/`snooze` and a journaled pending recheck — plus sleep-gap selftests and measured chime-week rates.

### Counterarguments — Agent C

**Kill-shot: it turns proof of presence into suspicion.** BAT's job is a decisive tri-state: `applyOutcome` `.found` = owner present → `cleanup(destination: .sleep)`; `.notFound` warns/sirens only via `proceedToAlarmOrChimeEnd`'s lid-close gate, grace-off single-condition stays silent (`endSilentlySingleCondition`, `warningSeconds` default 0). A weak-FOUND phone answered. Acting on one unaveraged sample — `checkWithRetries` returns at first FOUND — is fake certainty: A's conceded 20–30 dB pocket/body swing makes "owner next room" the modal trigger. Re-stamping `pendingLidCloseAt` at +45 s manufactures the second condition from a radio gradient, not handling.

**Already covered, honestly.** `cleanup`'s `retainHold` already keeps an armed lid-shut Mac awake after FOUND for movement watches; `handleMotionState`/`runSensorCheck` on fresh movement sets `pendingLidCloseAt` and rechecks immediately. A grabbed Mac moves by definition — genuine handling, the legitimate second condition — while A waits 45 s on RSSI. And `confirmBeforeSiren` (default true) already rechecks before siren in `enterAlarmingOrChimeEnd`. A duplicates both mechanisms with a weaker signal, plus a post-cleanup generation/journal lifecycle BAT has never needed.

**Cost per protection.** Covered window: slow, quiet, lid-shut thief lingering 45–65 s in the page-answered band — nil-RSSI name-requests bypass, a second weak FOUND sleeps anyway, a fast thief is out-of-range and handled today, a lid-open grab fails A's lid-shut guard. Paid for on every benign pocket/next-room FOUND: 65–85 s awake-closed retry (`retries` default 3), false-chime risk, alarm fatigue → snooze/disable, and a new owner-calibrated threshold knob. Owner already settled this: README, 'Re-check 60 s after FOUND: Skipped (single-check rule),' in-range grab an accepted limitation. Privacy is fine; trust is the spent currency.

**Price for conversion:** log-only `phone_found_weak` counts through the chime week — no `.idle`, re-stamp, or recheck. Revisit only on measured rarity plus fresh-movement corroboration; weak-initiated episodes stay chime-only ever, carrying the original lid fact. RSSI alone never creates an episode. **Confidence: high.**

### Defence / Revision — Agent A

Both kill-shots land on the version I wrote, and I withdraw it. **Marker manufacture (B, C): conceded.** Re-stamping `pendingLidCloseAt` at +45s manufactures `episodeLidCloseAttempted`, passes `proceedToAlarmOrChimeEnd`'s two-condition gate, and defeats grace-off silence (`endSilentlySingleCondition`, `warningSeconds==0`). Waiting lid-shut is not handling evidence. The weak path must never write that marker; it may carry only the original lid-close fact, if one pre-dated the weak FOUND. **Evidence weakness: conceded.** `checkWithRetries` returns first FOUND, unaveraged; 20–30 dB pocket/body swing makes next-room owner the modal trigger; nil-RSSI name-request FOUNDs — arguably most marginal — bypass by design; a NOT_FOUND recheck costs `retries`×≥20s pages (~65–85s), not one page; and my `cleanup`/generation/journal lifecycle was underspecified (pre-cleanup stamp self-invalidates, post-cleanup stamp is unjournaled). I also duplicated `retainHold` + `handleMotionState`/`runSensorCheck` for moving grabs, and reversing README's 'Re-check 60s after FOUND: Skipped (single-check rule)' needed evidence I didn't have. **Held, narrowly:** both attackers concede a residual band — slow, quiet, lid-shut grab lingering in page-answered range with owner nearby (README's hole), no motion event, today `applyOutcome` sleeps on any FOUND. I claim only that band; fast thieves, lid-open grabs, and nil-RSSI cases stay uncovered. That justifies measurement, not siren. **Revised design:** Phase 1 is log-only and default-off (`weakFoundWatchEnabled`, `weakFoundRSSI` default −85 via `typedInt`): in `applyOutcome`'s `.found` branch, measured RSSI ≤ threshold logs `phone_found_weak` (nil-RSSI FOUNDs counted separately as unmeasured), then today's `cleanup(destination:.sleep)` unchanged — no `.idle`, work item, marker, or episode; RSSI alone never creates an episode. Owner reviews counts through the chime week. Only if rarity is measured would I re-debate Phase 2: exactly one journaled, generation-stamped recheck after cleanup, cancelled in `cleanup`/`handleUnlock`/`snooze`/lid-open/unlock, no re-arm on a second weak FOUND, and a `weakInitiated` flag forcing chime-only forever — never siren. Phase 1's cost is one local log line on an existing outcome — no scan, camera, location, or analytics — deletable cleanly if counts show next-room owners dominate.

### Verdicts

**Convinced-with-changes.** The kill-shot is withdrawn, not argued around: no re-stamp means no manufactured `episodeLidCloseAttempted`, grace-off silence survives, and a log-only Phase 1 creates no episode, work item, or siren path — so the disqualifying objection is satisfied, not merely softened. A also exceeds my price on severity (chime-only forever, not until opt-in), states the one-recheck, no-re-arm cap, and carries only the original lid-close fact (weak RSSI alone never arms an episode or warning). Two items bind any Phase 2, which this verdict does not approve: (1) name-request/nil-RSSI FOUNDs must be measurably included as weak — a separate "unmeasured" count suffices for Phase 1 measurement but not for protection; (2) the journaled post-cleanup recheck must keep its named cancellations (`cleanup`/`handleUnlock`/`snooze`/lid-open/unlock) and add sleep-gap selftests before it exists. Phase 1 as revised: ship. Phase 2: re-debate after measured chime-week rarity.
**Convinced-with-changes.** A's revision meets my stated price exactly, so holding out would move the goalposts: Phase 1 is default-off log-only counting — no `.idle`, re-stamp, work item, or recheck; today's `cleanup(destination:.sleep)` unchanged; RSSI alone creates no episode; the marker is never written and grace-off silence survives. Weak-initiated episodes, if ever revisited, are chime-only forever, carrying only a pre-existing lid-close fact. Binding conditions: (1) nil-RSSI FOUNDs are counted separately as unmeasured, never as strong; (2) Phase 2 is not approved now — it requires a fresh debate after measured chime-week rarity plus fresh-movement corroboration, with one journaled, generation-stamped recheck, no re-arm, named cancellations, and sleep-gap selftests; (3) if counts show benign next-room owners dominate, delete the settings/log cleanly rather than tuning the threshold into permanence. Phase 1 measures; nothing more ships yet.

---

## Turn 2 — Proposer: Agent B (The Skeptic)

### Proposal — Agent B

**Proof, not armed — read-only protection-proof snapshot.** The hole: "armed" proves one precondition and implies the rest. `refreshArmed` sets `armed = lid.isArmed` (Engine.swift:510), and `isArmed` is only the verified pmset hold — `pmsetHold && pmsetSleepDisabled()==true` (LidSleep.swift:462; selector-12-only correctly never claims it). Yet `displayState` (UI.swift:29–34) returns armed when merely: address non-empty, `lastCheckAt != "never"`, `lastResult != "UNKNOWN"` — values seeded from the log at launch (Engine.swift:303–309), kept as formatted Strings, with no age bound. A FOUND from 30 days ago, phone since unpaired or Bluetooth grant reset on rebuild (README signing caveat), still passes today. Separately, `screenLockImmediate` defaults `true` (Engine.swift:33) until start/enroll measure it via `contains("immediate")` (Engine.swift:429, 1980); unmeasured reads as proven. And `bat status` (main.swift:132–143) prints registry/bit/rule/external/mode from a transient controller — no last-check age, no screen-lock verdict.

Phase 1 only: a pure `ProtectionProof` evaluation over existing facts (verified hold / `holdUnverified`, enrolled, last completed real check result + age parsed from `EventLog.checkResults` ISO timestamps, measured screen-lock, pmset rule), each labelled PROVEN / NOT PROVEN / COULDN'T CHECK — UNKNOWN never "absent". `screenLockImmediate` becomes `Bool? = nil`; nil takes the existing orange screen-lock caption at its UI readers. Surfaced in `bat status` and the existing diagnostics row; no other pill change, no episode, no marker writes, no auto-page, no siren/chime change. The owner refreshes proof with the existing Check/Enroll actions. Privacy nil: local log/settings reads only, no camera/location/analytics.

Costs, honestly: the tri-state touches UI/dashboard/settings readers and selftest seams; unreadable `sysadminctl` output conflates error with not-immediate (fail-safe direction, but the label must say "not proven," not a definite fault); a CLI process cannot see the GUI's `pmsetHold`, so its hold verdict rests on kernel bit + journal ownership, foreign bit = NOT PROVEN. No freshness threshold is invented — age is printed verbatim and the owner judges.

### Counterarguments — Agent A

**Not pure over existing facts.** `lastCheckAt` is a locale `String` (`Engine.stamp()`, Engine.swift:1996) written at seven sites (seed 303–309 discards the parsed ISO `Date`; `applyOutcome`:963; `testPageNow`:1961; `enroll`:1987; Engine+Journal:146). Only `applyOutcome` logs `check_result` (965) — manual Check/Enroll, B's stated refresh path, never do, so log-parsed proof misses the refreshes; in-memory proof needs a new `Date` plumbed through every writer, one miss = stale PROVEN.

**CLI hold verdict is new, untestable machinery.** `status()`'s transient `LidController(reconcileOwnedHold: false)` (main.swift:134) always has `pmsetHold == false`, so `isArmed` is useless there. Journal accessors are private (LidSleep.swift:164, 238–245); `reconcileOwnedPmsetHold` can't be reused — it clears dead-owned bits (260), and `status` must stay side-effect-free. PID-alive ≠ same app after reuse. `sleepDisabledNow()` is a concrete registry read with no seam like `detector`/`presenceProbe` (Engine.swift:46, 52): the foreign-bit verdict can't selftest without inventing one.

**Threshold contradiction.** No threshold + PROVEN = a 30-day-old FOUND is "proven" — the exact sin B cites against `displayState` (UI.swift:30). Any cutoff is unnamed invented policy; `NOT_FOUND` yesterday reads NOT PROVEN, conflating a dead phone with unproven BAT. Age already prints where it matters: `checkAgeText` (Notify.swift:1092) via Telegram (381) shows "30 d ago" today.

**`Bool?` churn, stale measurement.** `!screenLockImmediate` breaks at UI.swift:33, UIDashboard.swift:354, UISettings.swift:1040; nil collides with dashboard priority, not-armed > screen-lock (UIDashboard:435). GUI measures only at `start()`/`enroll` (Engine.swift:429, 1980): flip the setting mid-session and PROVEN lies until restart, while CLI measures live — same label, two freshnesses.

**Duplication, then omission.** Dashboard `phoneEvidenceText` (UIDashboard:508), log cards (UILog.swift:1057), Telegram age, CLI hold/rule/external (main.swift:137–140) already surface this. B's five omit snooze, external-display skip, chime-only, sensor availability (`?? false`, Engine+Sensors.swift:185) — green while snoozed repeats "armed implies the rest" one level up.

**Price:** facts, not taxonomy — CLI adds result+age via existing `checkResults`/`checkAgeText`, one `sysadminctl` line, a snooze line (~15 lines, main.swift only). Conversion requires: age adjacent to every phone verdict ("last answered {age}", never bare PROVEN), nil rendering existing orange captions at all three readers with nil pinned in selftest, read-only journal API + PID-reuse caveat + injection seam, snooze/external in scope. Each precondition is another refresh surface to keep honest; BAT already has four.

### Counterarguments — Agent C

**Kill-shot: PROVEN is reassurance theater with a maintenance bill, and zero new protection.** B's Phase 1, by its own terms, changes no episode, marker, page, or siren — a thief tonight meets exactly today's BAT. Only the vocabulary changes, and it lies more confidently than "armed" ever did. BAT's honesty rule is that UNKNOWN is worded "couldn't check", never absent (`humanResult`, UI.swift:12; `phoneEvidenceText`, UIDashboard:514; `/status` `lastWord`, Engine+Telegram:359). PROVEN inverts it: five facts measured at five different times — screen-lock only at `start()`/`enroll` (Engine:429,1980), hold visible only in-GUI while CLI's transient controller always has `pmsetHold==false` — collapse into one present-tense certainty. With no freshness threshold (B refuses to invent one), a 30-day-old FOUND seeded at launch (Engine:303–309) reads PROVEN: the original sin, rebranded.

**Already surfaced, where owners actually look.** The pill never falls through to ARMED past not-enrolled / never-checked / UNKNOWN / not-armed / screen-lock (`displayState`, UI.swift:25–34; dashboard mirror, UIDashboard:422–450), with captions for screen-lock and `holdUnverified` (461–466) and a phone line, "Phone answered at {stamp}, signal {band}" (508–511). Telegram `/status` is already richer than this snapshot and age-honest: snoozed/not-armed, "couldn't check", snooze countdown, RSSI, and "Last checked: 30 d ago" via the existing `checkResults` + `checkAgeText` path (Engine+Telegram:362–386; Notify:1092). `/log`, and CLI `status` honestly hedged — bit/rule/external/mode, "app must also be running" (main.swift:137–140) — cover the rest. Proof adds a fifth surface that must forever reconcile with pill priority, yet still omits snooze, external-display skip, and chime-only: green while protection is off — "armed implies the rest," one level up.

**Cost:** a verdict struct, `Bool?` churn at three `!screenLockImmediate` readers, a read-only journal API plus injection seam for a CLI hold verdict, selftests per precondition — all to re-say known facts in capitals. Every refresh surface is a new way to be confidently wrong.

**Price:** delete the taxonomy; keep the one missing fact — age. Put age beside every phone verdict (reuse Telegram's ISO parse; the dashboard stamp gains "· 30 d ago"), and give CLI result+age plus one live screen-lock line (~15 lines, main.swift only). No PROVEN unless each fact carries its own timestamp and nothing is aggregated. **Confidence: high** the taxonomy adds theater, not protection; medium-high the age fix suffices.

### Defence / Revision — Agent B

**Conceded — facts were not pure; PROVEN was the sin renamed.** A verified: `lastCheckAt` is a locale `String` (`Engine.swift:29`; `stamp()` 1996–1997), seeded 303–307 by parsing ISO then discarding the `Date`, written at seven sites (307, 666, 894, 963, 1961, 1987, Engine+Journal:146), yet only `applyOutcome` logs `check_result` (965) — manual Check/Enroll refresh silently (1959–1962, 1986–1987). Log-parsed proof misses the refresh path, and threshold-free PROVEN repeats `displayState`'s fault (UI.swift:30, `!= "never"`): a 30-day FOUND reads proven. C's kill-shot stands — taxonomy withdrawn, not softened. Also conceded: CLI hold proof needs new machinery — transient controller (main.swift:134) has `pmsetHold == false` (LidSleep.swift:161), so `isArmed` (462) is vacuous; journal accessors private (238–245), `reconcileOwnedPmsetHold` (251) side-effecting (260), `sleepDisabledNow()` (176) unseamed unlike `detector`/`presenceProbe` (Engine.swift:46, 52). `Bool?` churn at three readers (UI.swift:33, UIDashboard.swift:354, UISettings.swift:1040) dropped too.

**Held, narrowed.** Local surfaces still lack age: `phoneEvidenceText` prints stamp only (UIDashboard.swift:508–515); `bat status` has no result/age/screen-lock (main.swift:135–141); unmeasured `screenLockImmediate` defaults `true` (Engine.swift:33). Telegram's age path (`checkResults`+`checkAgeText`, Engine+Telegram.swift:379–381; Notify.swift:1092) is remote-only — the desk surfaces remain age-blind, and UNKNOWN wording ("couldn't check", UI.swift:12) must stay.

**Revised design:** Phase 1 is facts-not-taxonomy: add `lastCheckDate: Date?` beside all seven `lastCheckAt` writes (seed reusing the discarded ISO `Date`) and log `check_result` in `testPageNow`/successful `enroll` so CLI and GUI ages agree; append `· {checkAgeText}` to every dashboard phone verdict; `bat status` adds last-result+age (Telegram's ISO pattern), one live `sysadminctl` screen-lock line, and a snooze line, keeping existing bit/rule lines — no PROVEN, no `Bool?`, no journal API, no episode/marker/siren change.

### Verdicts

<!-- Agent A verdict placeholder -->
<!-- Agent C verdict placeholder -->

---

## Turn 3 — Proposer: Agent C (The Minimalist)

<!-- pending Turns 1–2 -->

---

## Synthesis — Lead's verdicts

<!-- after all three turns: the 3 features as debated + add / don't-add each, with reasons -->
