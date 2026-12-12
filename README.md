# BAT

Mac-only, lid-triggered anti-theft alarm — named BAT after the bat, for its ears:
it listens for your phone before it screams. Native Swift menu-bar app for
MacBook Pro M1 Pro + Samsung Galaxy S24. No Android app, no continuous
scanning, no accounts/analytics/location/camera/mic.

Design: `docs/BAT-design.md`. This app implements it. (Renamed from Sentinel;
binary/directory rename lands with the hardening commit.)

## How it works

1. While the lid is **open**, Sentinel disables _clamshell sleep only_
   (undocumented `IOPMrootDomain` selector 12, no root; confirmed via
   `AppleClamshellCausesSleep`). Idle sleep still works.
2. When the lid **closes** (real clamshell event, not display sleep),
   Sentinel locks the screen and pages your phone's Bluetooth address
   directly (`IOBluetoothDevice.openConnection`, 5 s timeout, up to 3 tries).
   - **FOUND** → log, release the hold, sleep the Mac. Done.
   - **NOT_FOUND** → notify the phone immediately, then a 10 s warning
     chime (**unlocking the Mac cancels**), then the siren.
   - **UNKNOWN** (Mac BT off, permission denied, controller error) →
     chime + notify + log + sleep. Never reported as "absent".
3. The siren loops a generated two-tone tone on the built-in speakers at
   max volume (forced via CoreAudio, re-applied every 0.5 s, previous
   output/volume restored after), until unlock, the time limit
   (default 3 min), or the battery floor.
4. Docked use (external display connected) skips the check entirely.
   Removing the external display with the lid closed runs the check.

## Build & run (no Xcode needed)

```sh
cd ~/sentinel
./build.sh            # swift build -c release + assemble Sentinel.app (ad-hoc signed)
./build.sh install    # also copies to /Applications + installs LaunchAgent (KeepAlive)
```

CLI (same binary):

```sh
.build/release/Sentinel probe aa-bb-cc-dd-ee-ff        # Gate A: can it find the phone? (20 pages)
.build/release/Sentinel probe aa-bb-cc-dd-ee-ff name   # Gate A via remote name request
.build/release/Sentinel probe aa-bb-cc-dd-ee-ff lid    # Gate B: close lid, stays awake 60 s?
.build/release/Sentinel enroll aa-bb-cc-dd-ee-ff       # 5 test pages; saves address if ≥4 answer
.build/release/Sentinel selftest                       # simulated state-machine tests (§10)
.build/release/Sentinel status                         # armed / lid / phone / mode
```

## Setup

1. **Pair the phone**: System Settings → Bluetooth → pair the S24.
   Get its address: phone Settings → About phone → Status information.
2. **Run the gates before trusting it** (spec §9):
   `probe <addr>` with the phone locked and idle (want ≥19/20), again with
   phone Bluetooth off (want 0/20). Then `probe <addr> lid`: close the lid,
   listen for beeps every 5 s for 60 s... (wants: no time gaps, audible).
   If Gate B fails (selector 12), the fallback is `pmset disablesleep`
   via a sudoers rule — the app shows NOT ARMED and tells you.
3. **Allow Bluetooth**: when prompted, allow Sentinel (or Terminal for CLI
   probes) under System Settings → Privacy & Security → Bluetooth.
4. **Lock immediately**: System Settings → Lock Screen → "Require password:
   After screen closes" (so `displaysleepnow` actually locks).
5. **Enroll** from the menu bar (shield icon → Settings → Enroll), or CLI.
6. **Start in chime-only mode** (default). Run a week, count false alarms
   in the log, then enable the siren in Settings.

## Phone notification (no Android app)

- **ntfy web push** (default-friendly): pick a topic in Settings, open
  `https://ntfy.sh/<topic>` in the phone browser and subscribe. No install.
- **Email**: Gmail SMTP (port 465, implicit TLS) with an app password
  stored in Keychain. Use a separate sender account; mail to yourself
  may not notify.
- Offline? Notifications queue and retry on next wake; the siren is
  never blocked by notification state.

## Defaults taken on spec §11 (owner decisions, all in Settings)

| Decision                  | Default here                                         |
| ------------------------- | ---------------------------------------------------- |
| Check on lid open too     | **Off** (toggle exists in Settings)                  |
| Re-check 60 s after FOUND | **Skipped** (keeps the single-check rule)            |
| UNKNOWN policy            | **Chime only** (toggle exists)                       |
| Alarm mode                | **Chime-only** until you explicitly enable the siren |

## Limitations (spec §8 — read these)

- Bluetooth range ~10 m, sometimes through walls: a thief who grabs the
  Mac while you're still in range may not trigger anything.
- A closed Mac left behind (lid closed while you were nearby) triggers
  nothing later; a Mac taken with the lid open triggers nothing.
- Phone Bluetooth off / flat battery = false alarm.
- Forcing power-off stops the siren. Nothing runs before login.
- Selector 12 is undocumented; a macOS update could break it (app shows
  NOT ARMED). Keep FileVault + Find My Mac on — Sentinel doesn't replace them.

## Logs

JSON Lines at `~/Library/Logs/Sentinel/events.jsonl` (event log window in
the menu). Settings in `UserDefaults`; SMTP app password only in Keychain.

## Research notes (web R&D, 2026-12-12) — read before trusting the siren

- **Selector 12 is unverified on macOS 27.2 / M1 Pro.** Atoll PR #677 saw it
  work on macOS 26.5.2/M4 (maintainer still removed the toggle as too
  private); other reports on 26.3 say it covers only the external-display
  path and the Mac still sleeps on battery. `AppleClamshellCausesSleep`
  reading "disabled" is _not_ proof. Gate B (`probe <addr> lid`) on this
  exact Mac is decisive; if it fails, the fallback is `pmset disablesleep`
  (see spec §4). Sentinel now resets selector 12 unconditionally at launch
  so a crash can't strand the hold.
- **Persistence:** the LaunchAgent uses `KeepAlive={SuccessfulExit:false}`
  (relaunch on crash, not on clean Quit) + 10 s throttle. `SMAppService`
  "Launch at login" does NOT relaunch after crashes — don't rely on it alone.
- **ntfy web push pauses** if the browser tab stays unopened ~a week;
  open it monthly or use email. Run a monthly test page.
- **Screen lock check:** `displaysleepnow` only locks if "Require password"
  is _Immediately_ — verify with `sysadminctl -screenLock status`.
- Retry pacing matters: back-to-back pages can fail ~50% even beside the
  phone; Sentinel spaces attempts ~2–3 s apart.

## Tests

`sentinel selftest` runs the simulated §10 scenarios (FOUND, NOT_FOUND→
warning, UNKNOWN, unlock-cancel, lid-reopen-cancel, notify-failure) with a
fake detector. Hardware scenarios (external display, headphones/muted,
kill-mid-check) are manual — see spec §10.
