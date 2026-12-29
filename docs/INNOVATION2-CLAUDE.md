# INNOVATION Round 2 — Claude Audit

## Provenance

- **Source:** Claude on claude.ai, via ego-browser (new task space, finished `keep: []`).
- **Model shown:** `Sonnet 5.5 Medium` (composer model button and response footer in the chat).
- **Plan shown:** Free plan.
- **Chat:** “Lidvero macOS anti-theft audit and innovation” — https://claude.ai/chat/4cbf09ac-4970-4229-bd07-3f05eecb41f8
- **Prompt sent:** the supplied Lidvero dossier (~350 words, paragraph formatting only adapted) plus the two requested questions: (1) adversarial AUDIT — likely broken/overclaimed/missing, most dangerous planned item, evidence demanded; (2) INNOVATION round 2 — 5 NEW ideas beyond done/planned/in-flight, impact ÷ effort, failure modes, privacy/battery cost, AppKit/CLT feasibility, constraint relaxations flagged. The prompt also requested: ranked audit, innovation table, Top-3, and “do not repeat planned items as innovations.”
- **Method note for this file:** blockquoted sections labelled `VERBATIM` are Claude’s response transcribed from the rendered chat (markdown table cells normalized; wording unchanged). The “first step in Lidvero files” column in §3 is **deliverer-added** (grounded by a read-only file/symbol listing of `Sources/Sentinel/` on 2026-12-12; no code was edited or read in full for this round). Claude’s own footer caution — “Claude is AI and can make mistakes. Please double-check cited sources.” — applies; its web citations were not independently re-verified here.

> VERBATIM — Claude’s opening caveat:
> “I haven’t seen the code, so this audits the design as you’ve described it.”

---

## 1. AUDIT — ranked findings

Most dangerous planned item (Claude’s verdict, synthesizing its items 2–3): **the `pmset disablesleep` fallback** — because it is already implemented, machine-wide, and not tied to Lidvero’s process lifetime. The idle-sleep assertion is dangerous in a different way: it must not be counted as a lid-close sleep hold.

> VERBATIM — Part 1 (findings 1–9, in Claude’s rank order):
>
> 1. The trigger misses likely thefts. As written, Lidvero checks once, at lid close. An open laptop grabbed, or an already-closed one lifted from a desk or bag, produces no event. FOUND only means the phone answered a radio page, possibly through a wall, not that you’re with the Mac. Unless there are re-checks you left out, call it a “walk-away warning”, not anti-theft.
>
> 2. The pmset disablesleep fallback is the most dangerous item, and it’s already implemented. It changes a machine-wide setting that isn’t tied to Lidvero’s process. After a crash or kill -9, assume the Mac can stay awake in a bag, heating and draining. A sudoers rule also lets any process running as you invoke the allowed command. Remove it, or move it into a root-owned LaunchDaemon with a short lease that restores sleep on expiry and at boot. Apply the same crash test to selector-12.
>
> 3. The idle-sleep assertion won’t fix lid close. Apple says no API lets an app prevent forced sleep, including lid-close sleep. It can help against idle sleep, but it mustn’t count as the siren’s sleep hold.
>
> 4. The siren has cheap defeats. Test connected AirPods, mute, volume keys on the lock screen, reopening the lid and a forced power-off. Select the built-in speaker and reassert volume during the siren. Software can’t stop a forced power-off.
>
> 5. UNKNOWN can fail silently. Not treating it as absent is right. But revoked Bluetooth permission, an adapter fault or a rebuild under a changing signature could leave you permanently in UNKNOWN. Show it loudly and drop ARMED. Stable signing is a release blocker.
>
> 6. The confirm page needs a time budget. Chime plus a second page gives a thief time, and the Mac may sleep midway. Define NOT_FOUND → UNKNOWN explicitly, and set a hard deadline from lid close to siren.
>
> 7. Notifications can overclaim. With no channel selected, the UI should say “local alarm only”. Multi-channel sends must run concurrently with timeouts and never delay the siren. A server accepting a message doesn’t prove your phone rang.
>
> 8. Stable signing alone probably won’t fix SSID. Since macOS 14, reading the SSID requires location permission. That breaks your no-location rule, so drop the feature.
>
> 9. Your test evidence is narrow. A simulated selftest proves logic against a fake world. A chime-only week measures nuisance alarms, not missed thefts.

### Evidence Claude would demand before trusting it

> VERBATIM:
>
> - 20 lid-closed runs on battery with no external display, with no unexpected sleep in pmset -g log.
> - Kill, reboot and power-loss tests mid-episode, showing normal sleep is restored.
> - 100 pages to an idle, locked S24, with false NOT_FOUND count and p99 latency.
> - Staged thefts with the phone at 2 m, 10 m and behind a wall.
> - Siren timing with the network off and headphones connected.

**Deliverer read (not Claude):** findings 1, 3, 6 and 9 together reframe the product boundary — a single lid-close page proves radio reachability at one instant, not custody of the machine — and findings 2–3 mean the two sleep-hold mechanisms cannot be treated as interchangeable. Finding 8 directly resolves the open SSID spike against the no-location constraint.

---

## 2/3. INNOVATION round 2 — 5 new ideas

Claude’s table is preserved below; impact/effort are split into their own columns as requested for this deliverable, and the final column is the deliverer’s Lidvero-file grounding.

| Idea                                                                                                 | Impact | Effort | Risk — failure modes; privacy / battery (Claude)                                                                                | First step in Lidvero files _(deliverer-added)_                                                                                                                                                                                                                                                                                                                                   |
| ---------------------------------------------------------------------------------------------------- | ------ | ------ | ------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **A. Server-held dead-man alert:** schedule “lost contact”, keep postponing it, cancel on safe end   | High   | Low    | False alerts on Wi-Fi loss or missed cancel; server sees timing; small drain. Feasibility: URLSession; no relaxation.           | Spike in `Sources/Sentinel/Notify.swift` (`Notifier`): delayed/cancellable ntfy message keyed per episode; cancel call from the episode-end path in `Sources/Sentinel/Engine.swift`. Topic handling must wait for the planned Keychain move (`Settings.swift` has `Keychain` + `NotifyMethod` today).                                                                         |
| **B. Desk Guard:** charger unplug while locked with lid open triggers a page                         | High   | Low    | Misses battery-only use; power cuts false-trigger; no new data; negligible drain. Feasibility: IOKit power notifications; none. | Add an IOKit power-source observer alongside `LidController` in `Sources/Sentinel/LidSleep.swift`; on unplug-while-locked, enter the same episode path as lid-close in `Engine.swift`, reusing `BluetoothPageDetector` in `Sources/Sentinel/Detector.swift`.                                                                                                                  |
| **C. Bounded re-page:** after FOUND, recheck every 60–90 s for 15 minutes                            | High   | Medium | Nearby thief still reads FOUND; needs sleep hold; moderate drain. **Relaxes event-only paging.**                                | Repeat-page loop in `Engine.swift` (episode state/timers) calling `BluetoothPageDetector` in `Detector.swift`; gated on a proven sleep hold in `LidSleep.swift` — do not ship before AUDIT finding 2/3 evidence exists.                                                                                                                                                       |
| **D. Recovery preflight:** check FileVault, auto-login, lock-screen message; confirm Find My by hand | Medium | Low    | Settings drift; manual check goes stale; local only; negligible drain. Feasibility: AppKit plus system checks; none.            | Preflight checklist surfaced by `UIController` in `Sources/Sentinel/UI.swift`, with check definitions/settings in `Sources/Sentinel/Settings.swift` (`SentinelSettings`); Find My remains an explicit manual attestation, not an API claim.                                                                                                                                   |
| **E. Motion tripwire:** movement while armed triggers a page                                         | High   | High   | Table bumps; private sensor may break; motion stays local; continuous drain. **Needs root and undocumented API.**               | **No file in the current tree** (`Sources/Sentinel/`: `Alarm.swift`, `Detector.swift`, `Engine.swift`, `LidSleep.swift`, `main.swift`, `Notify.swift`, `Settings.swift`, `UI.swift`). First step is an out-of-app spike only, explicitly flagged as a constraint relaxation (root-owned helper + private sensor API); do not add to the app until the other four are decided. |

> VERBATIM — Claude’s supporting notes:
>
> For A, ntfy supports delays from 10 seconds to 3 days, and a scheduled message can be cancelled by its sequence ID. Use an access-controlled topic.
>
> For E, a third-party project reports the sensor on 14" and 16" M1 Pro models, but not the 13" M1. Reading it requires root.

**Constraint-relaxation flags (Claude):** C relaxes event-only paging; E requires root + undocumented API. A discloses episode timing to the server (no listed constraint relaxed, but it is a new privacy surface). B and D require no relaxation.

---

## 4. Top-3 (Claude)

> VERBATIM:
>
> 1. Fix the sleep hold first: remove the pmset fallback or give it a root-owned lease, then prove lid-closed behavior on your hardware.
> 2. Build the dead-man alert (A): it can still reach you after the Mac is powered off or loses network, provided it was scheduled beforehand.
> 3. Build Desk Guard (B): it closes part of the open-laptop gap without root or continuous scanning.
>
> Keep the siren at NO-SHIP. Chime-only is fine for your own testing if the UI never implies protection it hasn’t verified.

---

## 5. Deliverer notes / limits of this round

- Not blocked. One chat was completed on claude.ai and its full rendered response captured before finishing the browser space with `keep: []`.
- Claude audited the dossier text only (“I haven’t seen the code”); every finding needs checking against the code and the pending hardware Gates A/B before acting. In particular, verify the `pmset`/sudoers and selector-12 implementations in `Sources/Sentinel/LidSleep.swift`, the confirm-page/timing logic in `Sources/Sentinel/Engine.swift`, and the UNKNOWN handling in `Sources/Sentinel/Detector.swift`.
- The `first step in Lidvero files` column names current files/symbols only (`LidController`, `BluetoothPageDetector`, `CheckResult`/`CheckOutcome`, `Notifier`, `AlarmPlayer`, `SentinelSettings`/`NotifyMethod`/`Keychain`, `UIController`, `Engine`/`EngineState`) — it is a landing-zone map, not a design for any of the five ideas.

_Skipped: independent verification of Claude’s web citations and deeper code reading (read-only constraint, concurrent editors). Risk: findings 3 and 8 hinge on Apple platform claims that should be confirmed on the target OS before dropping or redesigning those features._
