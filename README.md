# BAT

Mac-only, lid-triggered anti-theft alarm — named BAT after the bat, for its ears:
it listens for your phone before it screams. Native Swift menu-bar app for
MacBook Pro M1 Pro + Samsung Galaxy S24. No Android app, no continuous
scanning, no accounts/analytics/location/camera. Microphone is the one
opt-in exception (incident recording, **off by default** — see the privacy
warning under Setup); Telegram control likewise is bounded (see below).

Design: `docs/BAT-design.md`. This app implements it. (The binary/directory
rename lands with the stage-2 commit.)

## How it works

1. While the lid is **open**, BAT disables _clamshell sleep only_
   (undocumented `IOPMrootDomain` selector 12, no root; confirmed via
   `AppleClamshellCausesSleep`). Idle sleep still works.
2. When the lid **closes** (real clamshell event, not display sleep),
   BAT locks the screen and pages your phone's Bluetooth address
   directly (`IOBluetoothDevice.openConnection`, 5 s timeout, up to 3 tries).
   - **FOUND** → log, release the hold, sleep the Mac. Done.
   - **NOT_FOUND** → notify the phone immediately, then a 10 s warning
     chime (**unlocking the Mac cancels**), then the siren.
   - **UNKNOWN** (Mac BT off, permission denied, controller error) →
     chime + notify + log + sleep. Never reported as "absent".
3. The siren loops a generated two-tone tone on the built-in speakers at
   max volume (forced via CoreAudio, re-applied every 0.5 s, previous
   output/volume restored after), until unlock, the time limit
   (default 3 min), or the battery floor (default 10%, battery only —
   on AC power the floor does not stop the siren).
4. Docked use (external display connected) skips the check entirely.
   Removing the external display with the lid closed runs the check.

## Build & run (no Xcode needed)

```sh
cd ~/sentinel
./build.sh            # swift build -c release + assemble BAT.app (see Signing identity below)
./build.sh install    # also copies to /Applications + installs LaunchAgent (KeepAlive)
```

CLI (same binary):

```sh
.build/release/Sentinel probe aa-bb-cc-dd-ee-ff        # Gate A: can it find the phone? (20 pages)
.build/release/Sentinel probe aa-bb-cc-dd-ee-ff name   # Gate A via remote name request
.build/release/Sentinel probe aa-bb-cc-dd-ee-ff lid    # Gate B: close lid, stays awake 60 s?
.build/release/Sentinel enroll aa-bb-cc-dd-ee-ff       # 5 test pages; saves address if ≥4 answer
.build/release/Sentinel selftest                       # simulated state-machine tests (§10)
.build/release/Sentinel status                         # phone / lid / armed / external / mode
```

### Signing identity (one-time setup)

`build.sh` signs with a stable local identity (`BAT Local Signing`, override
with `BAT_SIGN_IDENTITY`) so rebuilds keep the same code identity — ad-hoc
signing churns the cdhash on every rebuild, which resets Bluetooth (TCC)
grants and can re-prompt for Keychain secrets. If the identity is missing,
the build warns and falls back to ad-hoc; if you set `BAT_SIGN_IDENTITY`
explicitly to a missing identity, it refuses to build instead.

Create a self-signed code-signing certificate **outside the repo**:

```sh
mkdir -p ~/.config/bat-signing && chmod 700 ~/.config/bat-signing
openssl req -x509 -newkey rsa:2048 -nodes \
  -keyout ~/.config/bat-signing/bat-signing.key \
  -out ~/.config/bat-signing/bat-signing.crt \
  -days 3650 -subj "/CN=BAT Local Signing" \
  -addext "extendedKeyUsage=codeSigning" \
  -addext "keyUsage=digitalSignature"
chmod 600 ~/.config/bat-signing/bat-signing.key
openssl pkcs12 -export \
  -out ~/.config/bat-signing/bat-signing.p12 \
  -inkey ~/.config/bat-signing/bat-signing.key \
  -in ~/.config/bat-signing/bat-signing.crt \
  -name "BAT Local Signing"
security import ~/.config/bat-signing/bat-signing.p12 \
  -k ~/Library/Keychains/login.keychain-db \
  -T /usr/bin/codesign
security add-trusted-cert -d -r trustRoot -p codeSign \
  ~/.config/bat-signing/bat-signing.crt
security find-identity -v -p codesigning   # must list "BAT Local Signing"
```

Then `./build.sh` (or `./build.sh install`) picks it up automatically; use a
different identity with e.g. `BAT_SIGN_IDENTITY="My Other Identity" ./build.sh`.

> **Backup warning:** the private key in `~/.config/bat-signing/` _is_ BAT's
> identity for TCC/Keychain grants — losing it means re-granting Bluetooth
> and re-saving secrets. Keep an **encrypted** backup only (e.g. an encrypted
> disk image in your backup set), never commit `*.p12`/`*.key`/`bat-signing*`
> (already in `.gitignore`), and never store it in the repo or cloud-synced
> folders unencrypted.

> **Honest caveat:** a self-signed cert has no TeamID, and whether macOS
> keeps Keychain partitions/grants stable across rebuilds with it must be
> verified empirically on this Mac: build → save secrets in Settings →
> rebuild → launch while locked → no Keychain prompt = pass. If that gate
> fails, only a Developer ID identity (paid Apple Developer Program) fixes
> it — worth it only if distributing BAT beyond this Mac.

## Setup

1. **Pair the phone**: System Settings → Bluetooth → pair the S24.
   Get its address: phone Settings → About phone → Status information.
2. **Run the gates before trusting it** (spec §9):
   - **Gate A** — `probe <addr>` (20 pages each): phone beside the Mac,
     locked; locked and idle 30+ minutes; in a pocket or bag; next room;
     out of range; Bluetooth off. Want ≥19/20 in the first three and
     0/20 for out of range and Bluetooth off (next room is recorded,
     not pass/fail).
   - **Gate B** — `probe <addr> lid`: on battery, no external display
     (unplug power and displays), close the lid, listen for beeps every
     5 s for 60 s (want: no time gaps, audible). Repeat while plugging
     and unplugging power. Ctrl-C restores lid sleep cleanly.
   - If Gate B fails (selector 12): there is **no implemented
     `pmset disablesleep` fallback** — the app shows NOT ARMED; the
     probe CLI only prints advice to use that fallback.
3. **Allow Bluetooth**: when prompted, allow BAT (or Terminal for CLI
   probes) under System Settings → Privacy & Security → Bluetooth.
4. **Lock immediately**: System Settings → Lock Screen → "Require password:
   Immediately" (so `displaysleepnow` actually locks). Verify with
   `sysadminctl -screenLock status`. If it is not set to Immediately, the
   app logs a `screenlock_not_immediate` warning and arms anyway.
5. **Enroll** from the menu bar (shield icon → Settings → Enroll), or CLI.
6. **Start in chime-only mode** (default). Run a week, count false alarms
   in the log, then enable the siren in Settings.

## Phone notification (no Android app)

Default is **None**: until you choose a method in Settings, no phone
notification is sent (the chime/siren and log still run).

- **ntfy web push**: pick a topic in Settings, open
  `https://ntfy.sh/<topic>` in the phone browser and subscribe. No install.
- **Email**: Gmail SMTP locked to `smtp.gmail.com:465` (implicit TLS) —
  the app refuses any other host/port — with an app password stored in
  Keychain. Use a separate sender account; mail to yourself may not notify.
- Offline? Notifications queue and retry on next wake; the siren is
  never blocked by notification state.

### Telegram bot

1. Open Telegram, message @BotFather, /newbot, choose name+username ending in bot, copy the token.
2. Message your new bot /start once.
3. In a browser open https://api.telegram.org/bot<TOKEN>/getUpdates and read message.chat.id (your numeric chat ID; negative for groups).
4. In BAT Settings: Notification = Telegram bot, paste token (stored in Keychain, never shown again; blank=keep) + chat ID, Save, then dashboard "Test notify".

Note: token is a secret — anyone with it can message as your bot; BAT never logs it. Method default remains None.

### Incident recording + Telegram control

> **Privacy warning — read before enabling.** When incident recording is
> on, audio of your surroundings and of people near the Mac is captured,
> and on an incident it is **sent through Telegram's servers to your
> chat**. Bystander/consent (recording) laws vary by place. BAT stores
> the rolling buffer only on this Mac until an incident occurs, and
> sends nothing on FOUND. **Keep recording OFF unless you accept this.**

Setup:

1. **Enable in Settings** (Settings → recording) and grant the macOS
   microphone permission when prompted (System Settings → Privacy &
   Security → Microphone → BAT). The orange mic indicator shows while
   recording is active. If permission is denied, recording stays off
   and the UI says so.
2. **Set the minutes**: `recordingMinutes` ∈ {1, 2, 3, 5, 10}, default
   **3**. BAT keeps a rolling 16 kHz mono buffer of that many minutes
   on this Mac only.
3. **Test during the chime week**: trigger a test incident (or panic)
   and confirm the audio note arrives in your Telegram chat. Recording
   fires **only** on incident episodes (phone NOT_FOUND or UNKNOWN, or
   panic) — the last N minutes are sent via Telegram `sendAudio` to the
   configured chat with a caption. FOUND (known owner present) records
   and sends nothing; snooze/disarm stops recording. The local file is
   deleted after a successful send; on failure it is kept in
   `~/Library/Logs/BAT/recordings` for retry.

Remote control: while **armed** and the Telegram method is selected, BAT
long-polls Telegram `getUpdates` and accepts commands **only** from the
configured `telegramChatID`.

| Command         | Code needed                    | Effect                                                            |
| --------------- | ------------------------------ | ----------------------------------------------------------------- |
| `/status`       | No                             | Replies with state, battery, lid, last result and recording state |
| `/silence CODE` | Yes — current per-episode code | Silences the siren                                                |
| `/siren CODE`   | Yes — current per-episode code | Sounds the siren                                                  |
| `/disarm CODE`  | Yes — current per-episode code | Disarms BAT                                                       |
| `/arm CODE`     | Yes — current per-episode code | Arms BAT                                                          |

Security notes:

- The 6-digit CODE is the per-episode code included in the incident
  notification. It is valid for **10 minutes** (and retained for
  10 minutes after the episode ends); wrong or expired codes are refused.
  `/status` is the only codeless command.
- Commands are accepted only from the configured `telegramChatID`, and
  polling runs only while armed with the Telegram method selected —
  there is no open inbound surface beyond that single chat.
- Anyone with access to your phone **and** that Telegram chat could send
  commands, so keep the code secret; the code limits the window in
  which a chat message can act — it does not make the chat itself safe
  to share.

## Custom siren sound (Settings)

In Settings you can pick your own audio file — mp3, m4a, wav, aiff or
aac, at least 1 second long. BAT copies it to
`~/Library/Application Support/BAT/Sounds/` and plays it looped at forced
built-in-speaker max volume, exactly like the built-in two-tone siren.
If the file is invalid or goes missing, BAT falls back to the built-in
tone and logs an event. **Use built-in** in Settings resets to the
built-in tone.

> **Loudness warning:** loudness depends on the file itself — a quiet
> master recording stays quiet even at max volume. Normalize your file
> (bring its peak up near 0 dB) before importing it, and test it with
> the lid closed.

## Defaults taken on spec §11 (owner decisions, all in Settings)

| Decision                  | Default here                                                           |
| ------------------------- | ---------------------------------------------------------------------- |
| Check on lid open too     | **Off** (toggle exists in Settings)                                    |
| Re-check 60 s after FOUND | **Skipped** (keeps the single-check rule)                              |
| UNKNOWN policy            | **Chime only** (toggle exists)                                         |
| Alarm mode                | **Chime-only** until you explicitly enable the siren                   |
| Incident recording        | **Off** (`recordingEnabled` default OFF; `recordingMinutes` default 3) |

## Limitations (spec §8 — read these)

- Bluetooth range ~10 m, sometimes through walls: a thief who grabs the
  Mac while you're still in range may not trigger anything.
- A closed Mac left behind (lid closed while you were nearby) triggers
  nothing later; a Mac taken with the lid open triggers nothing.
- Phone Bluetooth off / flat battery = false alarm.
- Forcing power-off stops the siren. Nothing runs before login.
- Selector 12 is undocumented; a macOS update could break it (app shows
  NOT ARMED). Keep FileVault + Find My Mac on — BAT doesn't replace them.

## Logs

JSON Lines at `~/Library/Logs/Sentinel/events.jsonl` (event log window in
the menu). Settings in `UserDefaults`; SMTP app password only in Keychain.

## Research notes (web R&D, 2026-12-12) — read before trusting the siren

- **Selector 12 is unverified on macOS 27.2 / M1 Pro.** Atoll PR #677 saw it
  work on macOS 26.5.2/M4 (maintainer still removed the toggle as too
  private); other reports on 26.3 say it covers only the external-display
  path and the Mac still sleeps on battery. `AppleClamshellCausesSleep`
  reading "disabled" is _not_ proof. Gate B (`probe <addr> lid`) on this
  exact Mac is decisive; if it fails, there is no implemented
  `pmset disablesleep` fallback (spec §4 marks it a proposal) — the app
  shows NOT ARMED and the probe CLI only prints that advice. BAT now
  resets selector 12 unconditionally at launch so a crash can't strand
  the hold.
- **Persistence:** the LaunchAgent uses `KeepAlive={SuccessfulExit:false}`
  (relaunch on crash, not on clean Quit) + 10 s throttle. `SMAppService`
  "Launch at login" does NOT relaunch after crashes — don't rely on it alone.
- **ntfy web push pauses** if the browser tab stays unopened ~a week;
  open it monthly or use email. Run a monthly test page.
- **Screen lock check:** `displaysleepnow` only locks if "Require password"
  is _Immediately_ — verify with `sysadminctl -screenLock status`.
- Retry pacing matters: back-to-back pages can fail ~50% even beside the
  phone; BAT spaces attempts ~2–3 s apart.

## Tests

`.build/release/Sentinel selftest` runs the simulated §10 scenarios (FOUND, NOT_FOUND→
warning, UNKNOWN, unlock-cancel, lid-reopen-cancel, notify-failure) with a
fake detector. Hardware scenarios (external display, headphones/muted,
kill-mid-check) are manual — see spec §10.
