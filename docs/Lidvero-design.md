# Lidvero v2: Mac-only, lid-triggered anti-theft alarm

Target: MacBook Pro M1 Pro, Samsung Galaxy S24, native Swift menu bar app.

## 0. Verdict

The original goal is **likely achievable**, but not yet proven on this hardware. Two tests decide it (section 9):

- **Gate A:** does the S24 answer a direct Bluetooth Classic page from the Mac while locked and idle?
- **Gate B:** can the Mac stay awake after lid close long enough to check and sound a siren?

Build nothing else until both pass. `probe.swift` runs both.

## 1. What changed from v1

| v1                                                   | Problem                                       | v2                                               |
| ---------------------------------------------------- | --------------------------------------------- | ------------------------------------------------ |
| Find the phone by scanning                           | An idle phone is not discoverable             | Page its known Bluetooth address directly        |
| Race macOS sleep after lid close                     | Fragile, and too short for a siren            | Hold off lid-close sleep _before_ the lid closes |
| "Not detected" means siren, but never assume absence | Out of range and Bluetooth off look identical | Retries, then a warning period, then siren       |
| No way to stop the alarm                             | False alarms cannot be cancelled              | Unlocking the Mac silences it                    |
| ntfy push, with no Android software                  | That normally needs an app                    | Email to Gmail, or ntfy web push in the browser  |
| Every lid close is checked                           | Docked desk use would false-alarm             | Skip when an external display is connected       |

## 2. Fixed requirements

- One macOS app. No Android app or APK.
- No continuous scanning and no permanent connection.
- Bluetooth is used only for a check (and in enrollment).
- Real lid-state detection, not display sleep.
- Local siren, phone notification, event log.
- UNKNOWN is never reported as "absent".
- No accounts, analytics, location or camera. Microphone is a single opt-in, default-OFF exception (§6, §11): a rolling 16 kHz mono ring buffer kept only on this Mac, captured only while `recordingEnabled` is on and macOS mic permission is granted, and sent only on an incident episode (NOT_FOUND, UNKNOWN or panic) — never on FOUND, and snooze/disarm stops it. Denied mic permission means recording is off and the UI says so.
- The Mac is never kept awake with the lid closed longer than a check or an alarm needs.

## 3. Detection: page, don't discover

**Enrollment:** pair the S24 with the Mac and save its Bluetooth address (phone: Settings → About phone → Status information). Run 5 test pages before accepting it.

**Check:**

1. Call `IOBluetoothDevice.openConnection` with a 5 s page timeout and no authentication.
2. On success, read `rawRSSI()` and disconnect immediately.
3. On failure, retry, up to 3 attempts in total (~20 s worst case at defaults: 3 × 5 s pages + spacing between tries). UNKNOWN is not retried.
4. If the phone was already connected, report FOUND and leave the connection alone.

| Method                      | Expected reliability here (to be measured)            | Use      |
| --------------------------- | ----------------------------------------------------- | -------- |
| Classic page by address     | Best candidate; needs no discoverability              | Primary  |
| Classic remote name request | Same radio mechanism, no RSSI                         | Backup   |
| Classic inquiry             | Fails unless the phone is discoverable                | Rejected |
| BLE advertisement scan      | Poor: rotating addresses, may not advertise when idle | Rejected |

**"Nearby" means "answers over Bluetooth".** Treat RSSI as information only until testing shows it can separate "same room" from "next room".

**Corroborating signals (owner-optional, default OFF):** Bluetooth Classic stays the primary signal, but two extra one-shot probes can corroborate a Bluetooth miss so a flaky radio does not produce a false theft alarm (full design: `docs/MULTI-SIGNAL-DESIGN.md`):

| Probe                              | What it proves                                                        | Cost                        | Default                                |
| ---------------------------------- | --------------------------------------------------------------------- | --------------------------- | -------------------------------------- |
| LAN ICMP echo to the phone's IP(s) | something at a configured IPv4 literal answers right now (same Wi-Fi) | one echo per IP, ≤1 s total | OFF (`lanProbeEnabled`, `lanKnownIPs`) |
| USB enumeration (IOKit, read-only) | a phone-class device is plugged into this Mac right now               | one registry walk, ≤0.5 s   | OFF (`usbProbeEnabled`)                |

Fusion rule: Bluetooth FOUND wins; a positive probe upgrades a Bluetooth NOT_FOUND **or** UNKNOWN to FOUND; with no positive probe the Bluetooth verdict passes through unchanged (UNKNOWN stays UNKNOWN, NOT_FOUND stays NOT_FOUND). Both probes run only inside an existing check, off the main thread, never on a timer, and touch no account, no location and no new permission.

**Owner-visible tradeoff (why the default is OFF):** a corroborating positive trades a possible false alarm (Bluetooth flakiness) for a possible missed alarm — if the phone is still on the same Wi-Fi as the stolen Mac, or is plugged into it, the probes can mask the theft. Enable them only if the measured Bluetooth false-alarm rate actually demands it.

## 4. Lid and sleep

**Lid:** observe `IOPMrootDomain` for `kIOPMMessageClamshellStateChange` and read `AppleClamshellState`.

**Primary approach:** while the lid is open, disable sleep with `pmset -a disablesleep 1` (kernel user-space sleep kill-switch) behind a one-time, narrowly scoped sudoers rule (`lidvero install-hold`: exactly two commands for the installing user, visudo-checked, installed 0440 root:wheel; runtime uses `sudo -n` and never prompts). Journal-first (`sleepdisabled-owned.json` with owner PID), verified by reading the `SleepDisabled` registry property back, re-asserted every 30 s and on wake/power/display changes, cleared at launch only when the journaled owner PID is dead.

- This blocks _all_ sleep while held (including idle sleep) — the owner quits/snoozes Lidvero, or lets Lidvero sleep the Mac at episode end, to sleep.
- It is the only mechanism verified on macOS 26/27 displayless hardware (Insomnia/AlwaysOn pattern). A macOS update could still break it.
- Re-apply after power-source changes and full wake. Show ARMED only on a verified pmset read-back.

Because lid close no longer sleeps the Mac, Lidvero must:

- Lock the screen at once (`pmset displaysleepnow`, with "Require password: immediately" set).
- Release the flag and run `pmset sleepnow` when the check ends.
- Force release and sleep when the watchdog fires if a check hangs. The watchdog deadline is derived from settings — `max(30 s, retries × page timeout + 10 s margin)` — so clamped values cannot outlive it (30 s at defaults).
- Release on quit, and run under a LaunchAgent with `KeepAlive` to recover from crashes.
- Arm again only when the lid opens.
- If the external display is removed while the lid is closed, treat it as a lid close. Otherwise the Mac could stay awake in a bag.

**Fallback if the pmset path is unavailable:** undocumented `IOPMrootDomain` selector 12 (no root), best-effort only. On macOS 27 it can report success while the Mac still sleeps, and `AppleClamshellCausesSleep` is not a reliable oracle for it, so the app shows NOT ARMED unless the pmset bit verifies. Re-apply after power-source changes and full wake either way.

**Not enough alone:** `caffeinate`, or delaying `kIOMessageSystemWillSleep` (at most about 30 s, so no lasting siren).

## 5. State machine

| State           | Behavior                                                                                     | Next                                            |
| --------------- | -------------------------------------------------------------------------------------------- | ----------------------------------------------- |
| IDLE            | Lid open, armed, no Bluetooth activity                                                       | Lid closes → CHECKING                           |
| CHECKING        | Lock screen, page phone                                                                      | FOUND, NOT_FOUND or UNKNOWN; lid reopens → IDLE |
| PHONE_FOUND     | Log, release flag, sleep                                                                     | RECOVERING                                      |
| PHONE_NOT_FOUND | Send notification, log                                                                       | WARNING                                         |
| UNKNOWN         | Bluetooth off, permission denied, controller error or interrupted. Chime, notify, log, sleep | RECOVERING                                      |
| WARNING         | 10 s quiet chime; unlock cancels                                                             | ALARMING                                        |
| ALARMING        | Siren until unlock, /silence, /disarm or battery floor (no time cap)                          | RECOVERING                                      |
| RECOVERING      | Restore audio; sleep if lid closed                                                           | IDLE when lid opens                             |

Give every check an ID and ignore late results from older ones. Debounce lid events. Once in WARNING or ALARMING, opening the lid does not cancel; only unlocking does.

## 6. Alarm and notification

**Siren:** loop with `AVAudioPlayer`, force the built-in speakers, set maximum volume and unmute, re-apply every 0.5 s, restore afterwards. Test how loud it is with the lid closed.

- **Custom siren:** the owner may pick their own audio file (mp3/m4a/wav/aiff/aac, ≥1 s) in Settings; it is copied to `~/Library/Application Support/Lidvero/Sounds/` and played looped at forced built-in max volume, like the built-in two-tone. An invalid or missing file falls back to the built-in tone with a log event; "Use built-in" resets to the built-in tone. Loudness depends on the file itself — a quiet master recording stays quiet even at max volume, so normalize before importing.

**Notification:** send as soon as the result is NOT_FOUND, while Wi-Fi is probably still reachable.

- Default: **None** — no phone notification is sent until you choose a method in Settings.
- Email: Gmail SMTP locked to `smtp.gmail.com:465` (implicit TLS), sent to the Gmail app on the S24, with an app password kept in Keychain; the app refuses any other host/port. Use a separate sender account, since mail to yourself may not notify.
- Alternative: ntfy web push subscribed in the phone's browser.
- **Multi-channel (the owner may enable several at once):** the three channels are independent and may be active simultaneously (settings key `notifyMethods`, a comma-separated list; the legacy single `notifyMethod` key still works and is kept in sync for downgrade safety). Every incident fans out to all enabled channels **in parallel** — one slow or dead channel never delays, blocks or fails another. Delivery is "ANY-succeeds": the alert counts as delivered when at least one channel accepted it, and the status line names exactly which channels worked. **Only the channels that failed are queued for retry**, so a healthy channel is never re-sent for a dead one; a queued item keeps a per-channel retry count with backoff (60/120/240/480 s, dropped after 5 attempts). If every channel fails, the alert is queued once and retried on wake. A _test_ notification is never queued for retry — only real incidents retry.
- Telegram bot (`NotifyMethod` "Telegram bot"): Bot API HTTPS POST to `api.telegram.org/bot<token>/sendMessage` with the `chat_id` user setting; bot token kept in Keychain (account `telegram-bot-token`). The token is a user-created credential in Keychain, not a Lidvero account (§2: no accounts). Same queue/retry/dedupe-backlog semantics as the other channels; fire-and-forget from Engine, never blocking the siren.
  - **Incident recording (opt-in, default OFF):** settings `recordingEnabled` (default OFF) and `recordingMinutes` ∈ {1, 2, 3, 5, 10} (default 3). While enabled and mic permission is granted (macOS orange mic indicator while active; denied = recording off, UI says so), Lidvero keeps a rolling 16 kHz mono ring buffer of the chosen minutes on this Mac only. ONLY on an incident episode — phone NOT_FOUND or UNKNOWN, or panic — Lidvero snapshots the last N minutes and sends it via Telegram `sendAudio` to the configured `telegramChatID` with a caption. The local file is deleted after a successful send; on failure it is kept in `~/Library/Logs/Lidvero/recordings` for retry. FOUND (known owner present) records and sends nothing. Snooze/disarm stops recording.
  - **Remote control (bounded inbound polling):** Lidvero long-polls Telegram `getUpdates` ONLY while armed and the Telegram method is selected, and accepts commands ONLY from the configured `telegramChatID`. `/status` (no code) replies with state, battery, lid, last result and recording state. `/siren`, `/silence`, `/disarm` and `/arm` execute codeless from that chat (the chat is the credential; polling also runs while disarmed so `/arm` stays reachable). A 6-digit per-episode code is still sent with incident alerts (valid 10 minutes, retained 10 minutes after the episode ends, SHA-256-hashed in the journal), is validated when supplied (single-use; wrong codes refused and counted toward lockout), and updates older than ~10 minutes are ignored. This is the bounded amendment to the earlier send-only Telegram rule: inbound polling exists but is single-chat, whitelisted and freshness-checked.
- If offline, queue, retry on next wake, and show delivery status.

## 7. App

- AppKit menu bar app (no SwiftUI under CLT). No UI work before the gates pass.
- Dashboard: state, armed status, lid, registered phone, last check, result, RSSI, last alarm, notification status.
- Settings: device, retries and timeout, RSSI display, sound, alarm and warning duration, notification, startup.
- Log: JSON Lines, kept on the Mac.

## 8. Known limitations

- Bluetooth can reach about 10 m, sometimes through walls. A thief who takes the Mac while you are that close may not trigger anything.
- A lid closed while you were nearby, then left behind, triggers nothing later.
- A Mac taken with the lid open, or closed after it already idle-slept, triggers nothing.
- Phone Bluetooth off or battery flat causes a false alarm.
- Forcing a power-off stops the siren. Nothing runs before login.
- A cloned Bluetooth address could fool the check (unlikely for an ordinary thief).
- Keep FileVault and Find My Mac on. Lidvero does not replace them.

## 9. Build order

**Gate A, detection.** 20 trials each: phone beside the Mac, locked; locked and idle 30+ minutes; in a pocket or bag; next room; out of range; Bluetooth off.
Pass: at least 19/20 in the first three, 0/20 for out of range and Bluetooth off, usual time under 5 s. Next room is recorded, not pass/fail.

**Gate B, sleep.** On battery, no external display: close the lid and log every second for 60 s with sound.
Pass: no gaps and audible sound. Repeat while plugging and unplugging power.

Then:

1. Engine as a command-line tool: lid events, state machine, log.
2. Siren and notification.
3. Menu bar UI and enrollment.
4. **One week in chime-only mode** to count false alarms before enabling the siren.

## 10. Tests

Run state-machine tests with a fake detector (simulated), separately from these hardware tests:

| Scenario                                                        | Expected                             |
| --------------------------------------------------------------- | ------------------------------------ |
| Phone beside Mac, screen locked or unlocked, BT settings closed | FOUND, sleeps                        |
| Phone out of range or BT off                                    | WARNING, then siren and notification |
| Mac BT off or permission denied                                 | UNKNOWN, no siren                    |
| Unlock during warning or siren                                  | Silent, audio restored               |
| Lid reopened during check                                       | Cancelled                            |
| External display connected                                      | Skipped                              |
| Display unplugged with lid closed                               | Check runs                           |
| Notification service unavailable                                | Siren unaffected, send queued        |
| Muted, or headphones plugged in                                 | Siren on built-in speakers           |
| Scan interrupted by forced sleep                                | UNKNOWN                              |
| App killed mid-check; Mac or Lidvero restarted                      | Recovers to a correct armed state    |
| Lid closed while you are 5 m away                               | FOUND (documents the limit)          |

## 11. Decisions for the owner (not included until approved)

1. **Check on lid open too** (recommended). If the phone is absent and nobody unlocks within 10 s, sound the alarm. This helps when a closed Mac was left behind.
2. **One re-check 60 s after FOUND.** Catches a grab-and-walk, but keeps the Mac awake for that minute and breaks the single-check rule.
3. **UNKNOWN policy:** chime only (default) or siren.
4. **Incident recording:** `recordingEnabled` default **OFF** (opt-in only; rolling on-Mac mic buffer, incident-only Telegram `sendAudio` per §6 — never default-on).
5. **Recording length:** `recordingMinutes` default **3**, one of {1, 2, 3, 5, 10}.

## References

- Name-request presence detection: https://github.com/andrewjfreyer/monitor
- Android advertising caveat: https://github.com/andrewjfreyer/monitor/blob/master/support/README.md
- Selector 12: https://github.com/xeruf/claude-keep-awake and https://github.com/Ebullioscopic/Atoll/pull/677
- Contrary view, `disablesleep` only: https://github.com/Bagilov/clamshell
