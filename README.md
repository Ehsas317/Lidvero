# BAT

Mac-only, lid-triggered anti-theft alarm — named BAT after the bat, for its ears:
it listens for your phone before it screams. Native Swift menu-bar app for
MacBook Pro M1 Pro + Samsung Galaxy S24. No Android app, no continuous
scanning, no accounts/analytics/location/camera. Microphone is the one
opt-in exception (incident recording, **off by default** — see the privacy
warning under Setup); Telegram control likewise is bounded (see below).

Design: `docs/BAT-design.md`. This app implements it.

## How it works

1. While the lid is **open**, BAT prevents sleep with
   `pmset -a disablesleep 1` (kernel sleep kill-switch) behind a one-time
   sudoers rule (`bat install-hold`), verified by reading the
   `SleepDisabled` property back and re-asserted every 30 s. This blocks
   _all_ sleep while armed (including idle sleep — quit/snooze BAT to
   let the Mac sleep). The undocumented selector-12 trick is only a
   no-root fallback: on macOS 27 it can report success while the Mac
   still sleeps.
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
   output/volume restored after), until unlock, `/silence`, `/disarm`,
   or the battery floor (default 10%, battery only — on AC power the
   floor does not stop the siren). There is no siren time limit.
4. Docked use (external display connected) skips the check entirely.
   Removing the external display with the lid closed runs the check.

## Build & run

Xcode 27.2 is installed on this Mac, but `xcode-select -p` still points at the
Command Line Tools (switching needs sudo). `build.sh` therefore defaults
`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` when Xcode is
present — an explicit `DEVELOPER_DIR` always wins, and the CLT toolchain is
the fallback when Xcode is absent. Every build prints the toolchain/SDK in
use on one line.

```sh
cd ~/bat
./build.sh            # swift build -c release + assemble/sign BAT.app (see Signing identity below)
./build.sh install    # also copies to /Applications + installs LaunchAgent (KeepAlive)
DEVELOPER_DIR=/Library/Developer/CommandLineTools ./build.sh   # force CLT toolchain
```

Release DMG — rebuilds from current sources, verifies `BAT.app` was assembled
from the current `.build/release/BAT` (via the pre-sign hash stamp `build.sh`
writes, since codesign rewrites the binary), signs app+DMG when an identity
resolves, and prints the exact size + SHA-256:

```sh
./scripts/make-dmg.sh
hdiutil attach dist/BAT.dmg
ls /Volumes/BAT/BAT.app/Contents/MacOS/BAT && codesign -dv /Volumes/BAT/BAT.app
/Volumes/BAT/BAT.app/Contents/MacOS/BAT --help   # read-only CLI check (does not launch the GUI)
hdiutil detach /Volumes/BAT
```

With no signing identity, `make-dmg.sh` still succeeds but warns loudly: the
DMG is **unsigned** (app only ad-hoc signed) and Gatekeeper will block it on
other Macs.

CLI (same binary):

```sh
.build/release/BAT probe aa-bb-cc-dd-ee-ff        # Gate A: can it find the phone? (20 pages)
.build/release/BAT probe aa-bb-cc-dd-ee-ff name   # Gate A via remote name request
.build/release/BAT probe aa-bb-cc-dd-ee-ff lid    # Gate B: close lid, stays awake 60 s?
.build/release/BAT enroll aa-bb-cc-dd-ee-ff       # 5 test pages; saves address if ≥4 answer
.build/release/BAT selftest                       # simulated state-machine tests (§10)
.build/release/BAT status                         # phone / lid / armed / external / mode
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

### Developer ID Application (distribution / notarization)

For a DMG that opens on other Macs without Gatekeeper warnings you need a
Developer ID Application certificate. It must be created interactively by
the owner (paid Apple Developer Program + signed-in Apple ID) — no script
can do it unattended:

1. Xcode → Settings → Accounts → sign in → Manage Certificates → **+** →
   Developer ID Application.
2. Confirm it landed in your keychain:
   `security find-identity -v -p codesigning`
3. Build/sign with it explicitly:
   `BAT_SIGN_IDENTITY="Developer ID Application: <Name> (<TEAMID>)" ./build.sh`
   (Developer ID builds automatically add hardened runtime + secure
   timestamp.) `./scripts/make-dmg.sh` then signs both the app and the DMG.

### Notarization + stapling (opt-in, never automatic)

One-time, owner-run — credentials go to your keychain; never put an Apple
ID, app-specific password, or profile contents in this repo or any script:

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun notarytool \
  store-credentials bat-notary
BAT_SIGN_IDENTITY="Developer ID Application: <Name> (<TEAMID>)" \
BAT_NOTARY_PROFILE=bat-notary ./build.sh --notarize
```

`--notarize` (or setting `BAT_NOTARY_PROFILE`) zips the signed app, runs
`xcrun notarytool submit --wait --keychain-profile …`, then staples and
validates the ticket on `BAT.app`. It fails before any network call if the
profile is unset or the resolved identity is not Developer ID. Re-signing
or rebuilding after stapling invalidates the ticket — re-notarize the final
app. `make-dmg.sh` preserves an already-stapled app, so `./build.sh
--notarize` followed by `SKIP_BUILD=1 ./scripts/make-dmg.sh` keeps the
ticket. To also notarize the finished DMG: `xcrun notarytool submit --wait
--keychain-profile bat-notary dist/BAT.dmg`, then
`xcrun stapler staple dist/BAT.dmg`.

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
   - Gate B exercises the **real hold** (`LidController.applyHold`:
     pmset-verified, selector-12 fallback). If it fails, run
     `bat install-hold` once (admin prompt) so the pmset path works;
     the app shows NOT ARMED until a verified hold exists.
3. **Allow Bluetooth**: when prompted, allow BAT (or Terminal for CLI
   probes) under System Settings → Privacy & Security → Bluetooth.
4. **Lock immediately**: System Settings → Lock Screen → "Require password:
   Immediately" (so `displaysleepnow` actually locks). Verify with
   `sysadminctl -screenLock status`. If it is not set to Immediately, the
   app logs a `screenlock_not_immediate` warning and arms anyway.
5. **Set up phone** from the menu bar (shield icon → Settings → Set up
   phone), or CLI `bat enroll <addr>`.
   - **Approve the sleep hold once**: `bat install-hold` (one admin
     password prompt; installs a sudoers rule for exactly two pmset
     commands). Verify with `bat status` (`pmset rule: installed`).
     Without it BAT falls back to the unverified selector-12 hold.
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
4. In BAT Settings: Notification = Telegram bot, paste token (stored in Keychain, never shown again; blank=keep) + chat ID, Save, then dashboard "Send test alert".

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

Remote control: while the Telegram method is selected (armed or
disarmed, so `/arm` stays reachable), BAT long-polls Telegram
`getUpdates` and accepts commands **only** from the configured private
`telegramChatID`. BAT registers its command menu with Telegram
(`setMyCommands`) at launch, so the bot's menu button lists them.

| Command         | Code needed                    | Effect                                                            |
| --------------- | ------------------------------ | ----------------------------------------------------------------- |
| `/status`       | No                             | Replies with state, battery, lid, last result and recording state |
| `/silence`      | No (this chat only)            | Silences the siren                                                |
| `/siren`        | No (this chat only)            | Sounds the siren                                                  |
| `/disarm`       | No (this chat only)            | Disarms BAT                                                       |
| `/arm`          | No (this chat only)            | Arms BAT                                                          |

Security notes:

- Commands are accepted **only** from the configured private
  `telegramChatID` — possessing that chat _is_ the credential, so
  anyone who can send from it can run them at any time. A 6-digit
  per-episode code is still sent with incident alerts (valid
  **10 minutes**, retained 10 minutes after the episode ends) and is
  accepted when supplied — single-use when valid; a wrong supplied
  code is refused and counted toward lockout. Commands older than
  ~10 minutes (queued while the Mac was offline) are ignored.
- Anyone with access to your unlocked phone/Telegram session can send
  these commands. Keep the chat private.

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
- The pmset hold needs the one-time sudoers rule (`bat install-hold`);
  without it BAT falls back to the unverified selector-12 trick and
  shows NOT ARMED. Keep FileVault + Find My Mac on — BAT doesn't
  replace them.

## Logs

JSON Lines at `~/Library/Logs/BAT/events.jsonl` (event log window in
the menu). Settings in `UserDefaults`; SMTP app password only in Keychain.

## Research notes (web R&D, 2026-12-12) — read before trusting the siren

- **The shipped hold is pmset, not selector 12.** Selector 12 is
  unverified on macOS 27.2 / M1 Pro (reports on 26.3 say it covers only
  the external-display path and the Mac still sleeps on battery;
  `AppleClamshellCausesSleep` reading "disabled" is _not_ proof). BAT
  therefore holds sleep with `pmset -a disablesleep 1` behind a
  one-time sudoers rule, verified via the `SleepDisabled` property and
  re-asserted every 30 s; selector 12 remains an unverified fallback.
  Gate B (`probe <addr> lid`) exercises the real hold on this Mac. BAT
  clears a stranded pmset bit at launch only when the journaled owner
  PID is dead, so a crash can't strand the hold.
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

`.build/release/BAT selftest` runs the simulated §10 scenarios (FOUND, NOT_FOUND→
warning, UNKNOWN, unlock-cancel, lid-reopen-cancel, notify-failure) with a
fake detector. Hardware scenarios (external display, headphones/muted,
kill-mid-check) are manual — see spec §10.
