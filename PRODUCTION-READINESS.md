# Lidvero — production-readiness tracker

Goal: production-ready, smooth animation, A+ safety, perfect at its one job.
Rule: nothing here is "done" without reproduced evidence (build output, test
count, screenshot, probe).

## In flight (agents)

- [ ] Rename BAT → Lidvero (package, bundle id + migration, UI strings, scripts, CI)
- [ ] Logo via ChatGPT/ego-lite (3 concepts → critique → refine → production vectors)
- [ ] README rewrite + screenshots (ChatGPT via ego-lite) — agent done, lead audit done; commit after rename literals align
- [ ] Motion/animation smoothness audit (specialist)
- [ ] Safety follow-up: verify F1/F5 fixes, specs for F3/F4, memos F6/F7/F9 (security-reviewer)
- [ ] Release-readiness audit (first-run, upgrade, uninstall, crash drills)
- [ ] Debate: Turn 2 verdicts (A running, C pending), then Turn 3 (C proposes)

## Owner-ordered instant siren (2026-12-13, after T1/T2/T3 lands)

- [ ] **Instant-siren mode** (`instantSiren` setting, default ON per owner order): lid-close-attempt episodes (lid_close / lid_angle_close / adopted shut-lid marker) start the siren immediately at episode birth, then verify in the background — FOUND (incl. fusion/confirm) stops it, NOT_FOUND/UNKNOWN keeps it running (owner: "else keep running it" — explicit override of T3 suppress-all for this mode). Ignored in chime-only mode and during unlock-pause. Lock-fallback + battery floor + unlock/Telegram silence all still stop it via existing paths. Accepted cost: ~2s siren burst on innocent desk lid-closes before the page answers. Tests A39 (siren-before-verdict ordering, FOUND-stops, UNKNOWN-keeps, pause/chime-only exclusions). `/set instantsiren 0|1` + Settings switch + RemoteHelp update.

## Debate verdicts (discussion.md, complete 2026-12-13)

- [x] T1 ADD Phase 1 only: `phone_found_weak` log-only measurement (nil-RSSI = unmeasured). Phase 2 recheck: DON'T ADD (needs measured rarity + re-debate)
- [x] T2 ADD: facts-with-ages (`lastCheckDate` ×7 writes incl. UNKNOWN, `check_result` from testPageNow/enroll, dashboard age suffix, CLI status age+screenlock+snooze; no PROVEN)
- [x] T3 ADD: delete `unknownSirens` — suppress-all both confirm paths (:1519/:1542, selftested) + exactly-once migration for stored `true`. A dissented (dead-man escalator ≥3 UNKNOWNs) — rejected as binding (impure UNKNOWN, unjournaled counter); documented upgrade path if BT-stack silence bites

## Safety backlog (from audits)

Security follow-up returned 2026-12-13: F1 **sound** (residuals R1a nil-admit, R1b future-caller guard — add top-of-`handleUnlock` lock==false guard when next touched, needs selftest teardown flips; R1c ordering), F5 **sound** (residual: trigger-string fragility + camera RT3 arm missing). Priority queue:

1. [x] **F9 confirm latch** — shipped (guard + `confirm_already_running` log; peek-flap test: 3 flaps → 1 confirm page).
2. [x] **F4 A+B+C** — shipped: persist-before-execute + synchronize; `togset:` set-to-value keyboards (legacy `tog:` flip-compat parser-side); batch `completed` gating offset-jump; uid≤0 poison dropped in pollOnce.
3. [x] **F3 re-page** — shipped: `recoveredRequiresConfirm`; ALARMING recovery → WARNING + forced confirm; recovered UNKNOWN/watchdog proceed (fail-noisy), classic suppress-all untouched. 5 F3 tests green.
4. [x] **F6 sender binding** — shipped: `from.id` assert (fail-closed) both branches. Tier-C echo alert deferred (owner decision O1);
       F7 only if F6 posture changes.
5. [ ] **N1**: forged-wake suppression guard in `handleWake` .checking branch (proceed only if lock != false).

- [ ] F3: recovered ALARMING journal — re-page-confirm before resuming siren (spec pending)
- [ ] F4: persist executed-update-id BEFORE execution + synchronize; toggles idempotent
- [ ] F6: code-gate destructive Telegram `/set` keys or clamp battery floor via Telegram
- [ ] F7: record code — document as speed-bump; lengthen only if it becomes load-bearing
- [ ] F9: cap peek-flap confirm restarts per episode
- [ ] F2 (owner decision): identity-bind LAN/USB fusion or downgrade when lid marker set

## Test backlog (must-fail coverage)

- [ ] Alarming-state seam: battery-floor stop (S3), alarm-limit cap (S8) — extract tick
- [ ] Snapshot: peek-escalate oracle strengthening (S12/S21), snooze-blocks-sensors (S16)
- [ ] Unlocked-negative sweep for Wave-A/B handlers (S30)
- [ ] External-display suppression arms (S22)

## Energy backlog (measured by performance-optimizer)

- [ ] Gate sensor streams by relevance (armed && locked-ish); ALS off while lid shut
- [ ] Adaptive angle poll 1 Hz when stable (state c: ~4.1 → ~1.1 wakes/s)
- [ ] Merge 60 s reapply+idle timers; skip UI refresh/HID read when popover hidden
- [ ] Timer tolerances (hold 30 s tol 5; siren reapply tol 0.1)

## Live hardware evidence

- [x] **Page latency floor measured (2026-12-13)**: `openConnection` elapsed = 15.38s for timeoutSlots 160→12800 (identical) vs fake absent MAC — slots param has NO effect on this stack; `pageTimeoutSeconds` setting is nominal-only (UI copy honesty fix queued). `remoteNameRequest` returns instant false-success on absent devices — never usable as presence proof. Owner delay floor with confirm OFF ≈16s (one page); confirm ON adds a second page (~31s).

- [ ] **Idle guard re-pages every minute while away (found live)**: locked+idle+phone-absent → `idle_guard` check every 60s indefinitely (15:55–15:58Z log series), 15s page each. Spec ready: `idleGuardLatched` bool — set on fire, cleared when a tick observes idle ≤ threshold (activity) or on unlock; + `idleSecondsProvider` seam for deterministic tests (A38: 3 ticks → 1 page; activity → re-arm → next idle fires again). Implement after T1/T2/T3 lands (same files).
- [x] **First real siren (2026-12-13 15:59:07Z)**: friend closed lid while owner away → page 15.4s NOT_FOUND → grace 0 + confirm OFF (owner setting) → siren 15:59:23Z, stopped by owner unlock 15:59:58Z. Both-conditions rule worked exactly as designed; friend indistinguishable from thief (last owner unlock 15:13:59Z, pause long expired).

- [x] **Watchdog reality-floor bug (found live via control drive, fixed `2a9cabb`)**: Engine watchdogs used nominal page seconds (38s) vs detector budget 85s (20s/page floor) → absent-phone episodes could end watchdog-UNKNOWN instead of NOT_FOUND. Both watchdogs now share `effectivePageSeconds` (A36 pinned). Remaining: UI copy honesty — "page timeout" setting still nominal; worst-case lid-close→siren ≈ 60–90s on this hardware.
- [ ] **Live lid-close siren test still pending** (owner action): phone BT off + lid close → siren; BT on + lid close → FOUND + RSSI reading. LAN-fusion variant ready to re-arm on demand (adb BT toggle + lanProbe defaults flip, 30s).

- [x] **USB phone test (owner plugged Samsung phone, 2026-12-13)**: live registry entry `SAMSUNG_Android`, idVendor 0x04E8, idProduct 0x6860, bDeviceClass 0 (not mass-storage-excluded) → `isPhoneUSBEntry` matcher verified TRUE against real hardware; phone mounts no disk volume (no disk spam); plug logged (`device_plugged`), zero episodes from plug-in while unlocked; `usbProbeEnabled=0` (default off, nothing changed). Serial captured live — deliberately NOT committed; re-capture via ioreg anytime.
- [ ] F2 fix input ready: bind USB corroboration to (idVendor, idProduct, serial) of the enrolled phone instead of name-substring match

## Copy honesty catches (lead visual audits)

- [ ] `setupHint` (UICopy) still claimed "Lidvero locks the Mac" + warn-first flow — false since no-self-lock/grace-0; replacement text sent to rename agent, verify in its return screenshot
- [ ] Rename log migration gap: Logs/BAT → Logs/Lidvero chain (events.jsonl + episode.json) — flagged to rename agent

## RAM (owner task 2026-12-13)

Measured: fresh launch footprint **19MB**; aged/long-running **49MB** (RSS 62.5MB) — growth is retained panels/caches, not steady-state design. Malloc Small dirty 28MB dominates aged state.

- [x] Recorder: Float32→Int16 ring (11.5→5.8MB @3min; 38→19MB @10min), stop()/failStart() release ring (was retained forever). Live delta blocked by debug-binary mic TCC (honest); encode path standard AVAudioFile Int16→AAC, unverified-live until first mic-authorized incident.
- [ ] Batch B: release Settings/Log panels on close (retain→nil), log-model caps, image-cache discipline — target aged ≈ fresh +few MB.

## Motion backlog (audit returned 2026-12-13, measured)

Batch A (no T-agent collision — dispatched): HID lid-angle TTL cache in LidController + `sensorState()` cached read (509µs median main-thread per refresh today) · SensorPanelView equality early-out · UIIdentity menu-bar image memoisation · transitionState generation guard (re-entrancy pop) · iconSwapIn centre pivot (≈2.4pt corner drift measured).
Batch B (after T1/T2/T3 lands; UIDashboard/UI callers): pill-tint explicit CABasicAnimation + last-colour cache (measured: NSAnimationContext does NOT animate layer.backgroundColor — tint snaps today) · refresh coalescing per runloop turn · layout measurement caching · popover height animate-or-freeze (needs on-screen verify) · delete dead dismissDashboard call · alarm-pulse Reduce-Motion reconcile · Settings visible-only refresh · Log re-present guard + pill rebuild-on-change.

## Release backlog (audit returned 2026-12-13: NO-GO public / GO personal after wording fixes)

- [ ] B2/B3 (README, no code): uninstall section (agent bootout, sudoers×2 + `pmset disablesleep 0`, login item off before delete, suites, Keychain services, logs, both app copies) + "Upgrading from BAT" drag-install cleanup steps
- [ ] B4 honesty: pill/menu-bar must not read "armed" while `holdUnverified` (display-state chain check, like screen-lock case)
- [ ] M1 caption: siren mode + zero notify methods → dashboard warning (copy exists UICopy:278)
- [ ] M2 caption: Alarm-mode popup explains instant-siren default
- [ ] M3: login-toggle save-off surfaces LaunchAgent coexistence note
- [ ] M6: BT-denied/UNKNOWN caption with System Settings path (copy UICopy:61)
- [ ] Minors: battery-floor `<=`→`<` alignment for critical notify; delete dead ReduceTransparency accessor; README `Lidvero.dmg` case; `bat.firstLaunchSeen` removal-after-one-release note
- [ ] M5 (with signing decision): versioned+arch DMG name, refuse `-dirty`, CI publishes DMG+SHA
- [ ] B1 signing: parked by owner (Developer ID + notarize wired in scripts; relabel personal/unsigned until then)

## A11y backlog (audit returned 2026-12-13; implement after motion batch B — same files)

Critical: C1 dashboard rows 2/3 wrap at large text (only row 1 wraps today) · C2 Log table cells may be VO-silent (confirm via AX dump first, then `A11y.role(cell,.staticText)`) · C3 Settings `A11y.order` replaces AX children — informational captions/sirenValueLabel/etc. dropped from traversal (append all or split order-vs-children) · C4 Dynamic Type frozen at launch (observe text-size change → re-apply fonts+layout; UISensors.rowHeight static→computed).
Major: M1 alarm-pulse RM reconcile (= motion batch B item, verify there) · M2 arm/snooze double/swallowed announcements · M3 focus rescue in Settings (`updateMicAccessUI` hides focused button) · M4 permanent visible labels for placeholder-only fields · M5 per-field AX error help + footer cap 132pt · M6 disabled test-button explanation (announce/help) · M7 context-menu AX reachability [RT] · M8 Log refresh churn under VO focus [RT symptom].
Minor one-liners: bundled template accessibilityDescription · saved-secret label on type ("saved"→"new value not yet saved") · logPath 11pt→scaledFont · status-item width dynamic · Log footer 28pt targets · heading role #available(macOS 26).
Verified sound (keep): triple-coded state everywhere, sensor-panel single-element rows, safe alert defaults, Reduce Motion coverage, Increase Contrast pill.

## UX/animation backlog

- [ ] CI-check: 14 px detail width, pill truncation ellipsis, popover 567→579 pt
- [ ] Apply motion audit fixes (HID-read off refresh path / TTL cache)
- [ ] Settings: unlock-pause row; age beside every last-check verdict (Turn 2 surviving fix)
- [ ] `phone_found_weak` log-only measurement (Turn 1 surviving feature, Phase 1)

## Release mechanics

- [ ] Commit + CI green + DMG from renamed tree; verify checksum/codesign/MenuBar assets
- [ ] README literal alignment (BAT_* env vars, log paths, identity name) post-rename
- [ ] Recapture screenshots showing Lidvero build
- [ ] Uninstall doc (login item, sudoers rule, logs)
- [ ] Signing: parked by owner (scripts ready; Developer ID + notarize when wanted)

## Verification ledger

| Date       | Check                                                       | Result                                                                                                                             |
| ---------- | ----------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------- |
| 2026-12-13 | Release WAE build + selftest (pre-rename HEAD)              | 186 PASS / 0 FAIL, CI green                                                                                                        |
| 2026-12-13 | DMG `dd1daa1f…` checksum/codesign/assets                    | VALID (via copy; Finder mount race)                                                                                                |
| 2026-12-13 | Renamed `Lidvero` binary build + selftest (mid-rename tree) | Build complete; 186 PASS / 0 FAIL                                                                                                  |
| 2026-12-13 | README image links (6) resolve; set size                    | All OK; 564K total                                                                                                                 |
| 2026-12-13 | Rename commit `82bf252` CI (49120957700)                    | success (first CI on renamed tree)                                                                                                 |
| 2026-12-13 | Lidvero DMG from HEAD `fac5cc45…` mount-verify              | codesign OK, 18 templates, in Finder                                                                                               |
| 2026-12-13 | Live migration on owner install                             | pairing + hold + settings intact; sensors firing (motion_moving 14:05:57Z)                                                         |
| 2026-12-13 | Control-plane live drive (DEBUG app, isolated suite)        | status/set/toggle/check/lidclose/unlock verbs verified; FOUND path NOT_FOUND+WARNING after watchdog fix (before: watchdog UNKNOWN) |
| 2026-12-13 | Control+watchdog commit `2a9cabb` CI + DMG `219634c1…`      | CI success; DMG codesign OK, open in Finder                                                                                        |
| 2026-12-13 | T1/T2/T3 audit (lead-run build+selftest+grep)               | Release WAE clean; 207 PASS / 0 FAIL; unknownSirens residuals = migration+tests only (10)                                          |
