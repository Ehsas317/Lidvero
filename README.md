# Lidvero

Lidvero is a macOS menu-bar app that listens for your phone before it
screams. It is a lid-triggered anti-theft alarm: when the lid closes,
Lidvero pages your paired phone over Bluetooth and checks whether the
phone answers.

![Dashboard, protection on, phone answered](docs/images/lidvero-dashboard-armed.png)

_The dashboard popover, protection on. Chime-only is the default alarm
mode, so the status line says the siren sounds only if you sound it
yourself._

Lidvero runs from the menu bar. There is no Android app, no account, and no
continuous Bluetooth scanning: the phone is paged when a check runs, and
not before.

> **Public preview:** tested daily on a MacBook Pro (M1 Pro) paired with a
> Galaxy S24, and looking for testers on other Macs and phones. This project
> was renamed from Lidvero to Lidvero; existing Lidvero installs upgrade in place
> (see Upgrading from Lidvero).

## How the siren rule works

The automatic siren sounds only when **both** conditions hold:

1. The phone doesn't answer the Bluetooth check.
2. There was a lid-close attempt: the lid was closed fully, closed to your
   picked lid angle, or the laptop was moved while shut (motion or jolt
   sensor).

Either condition alone never sounds the siren. With the default warning
time of 0 seconds, a single condition alone ends in complete silence: no
chime, no alert. If you set a warning time above 0, a single condition can
warn and chime during that window, but it still never sirens.

Before the siren, Lidvero checks the phone again. This confirm re-check is on
by default, and if the phone answers it, the siren is cancelled.

![Dashboard, warning: the phone didn't answer](docs/images/lidvero-dashboard-warning-dark.png)

_Warning, dark appearance. Unlock the Mac, tap Cancel warning, or send
/silence to stop it._

![Dashboard, alarming: the siren is sounding](docs/images/lidvero-dashboard-alarming-dark.png)

_Alarming, dark appearance. Unlock the Mac, tap Stop siren, or send
/silence to stop it._

Two defaults decide whether the automatic siren can sound at all:

- **Alarm mode defaults to chime-only.** The automatic siren only sounds
  if Alarm mode is set to Siren enabled in Settings. The manual Sound
  siren button and Telegram `/siren` work in either mode.
- **"Couldn't check" is not "didn't answer."** If Bluetooth is off, the
  permission was denied, or the controller errors, the check result is
  UNKNOWN. That path chimes, alerts and sleeps — it never starts a siren
  (the old "also siren if the phone can't be checked" setting was
  removed; couldn't-check is never treated as proof of absence). One
  exception: in instant-siren mode a siren already sounding for a
  lid-close attempt keeps sounding while checks are inconclusive —
  only a found phone, unlocking, or `/silence` stops it.

The siren has no time limit. It stops when you unlock the Mac, tap Stop
siren, or send `/silence` or `/disarm` on Telegram. On battery power only,
it also stops when the battery falls below your battery floor (10% by
default) and the Mac sleeps. On AC power the floor does not stop it.

Lidvero never locks the screen itself. It reacts to locks macOS already made,
so set Require password to Immediately (System Settings → Lock Screen).
If it is not set to Immediately, Lidvero shows a warning in Settings and arms
anyway. Docked use (an external display connected) skips the check
entirely; removing the external display with the lid closed runs the check.

## Features

### Lid-close check, sleep hold, and picked lid angle

While the lid is open and protection is on, Lidvero holds the Mac awake so a
lid close does not put it to sleep before the check runs. The hold uses
`pmset -a disablesleep 1` behind a one-time admin approval (Settings →
Protection → Approve lid hold…, or `lidvero install-hold`), verified by reading
`SleepDisabled` back. Without the approval, Lidvero falls back to an unverified
hold and the dashboard says the sleep hold is unverified. Snoozing or
disarming releases the hold.

The picked lid angle (Settings → Protection, default 0) decides what counts
as a close attempt before the lid is fully shut: 0 means only fully shut
counts. Above 0, closing the lid to that angle also counts, for the check
and for the siren. The angle is watched only while protection is on and not
snoozed.

Other built-in checks: check the phone when the lid opens (off by default),
check when power is unplugged (on by default), and an idle check after a set
number of idle minutes (5 by default, 0 turns it off) that only runs once
the Mac is already locked.

### Extra Mac sensors (optional)

Sensors only add phone checks. They never sound the siren by themselves,
with one exception: motion or a jolt while the lid is shut also counts as
the lid-close attempt. Sensor data never leaves the Mac.

| Sensor            | Default | What it does                                                                                                 |
| ----------------- | ------- | ------------------------------------------------------------------------------------------------------------ |
| Movement          | Off     | The Mac starts moving while locked and idle: Lidvero checks the phone.                                       |
| Jolt              | Off     | A knock or being carried (sudden acceleration or spin) while locked: Lidvero checks the phone.               |
| Light             | Off     | Ambient light collapses from lit to dark (covered or bagged) while locked: Lidvero checks the phone.         |
| Microphone in use | Off     | Another app opens the microphone while locked: Lidvero checks the phone. This sensor records nothing.        |
| Camera in use     | Off     | Another app opens the camera while locked: Lidvero checks the phone. Lidvero captures no images.             |
| Remote logins     | On      | A new remote login (SSH/VNC-style session from another host) appears while locked: Lidvero checks the phone. |
| Disk attach       | On      | A new disk or volume attaches while locked: Lidvero checks the phone.                                        |

Any of the seven can be toggled from Telegram with `/sensors`. The first
five also have switches in Settings → Extra Mac sensors. Some sensors are
not available on every Mac; Lidvero shows those as unavailable instead of
guessing.

![Settings, Extra Mac sensors section](docs/images/lidvero-settings-extra-sensors.png)

_Settings → Extra Mac sensors (optional). The five switches shown default
to off._

### Extra phone checks (optional)

Settings → Extra phone checks can also look for the phone over Wi-Fi (LAN)
or over USB (plugged in). Both default to off. Leave them off unless
Bluetooth checks often fail: if someone took the Mac and your phone is on
the same Wi-Fi, or plugged into the Mac, Lidvero may stay quiet.

### Phone alerts

Phone alerts are optional and default to None. The chime or siren on the
Mac runs either way. Methods: ntfy web push, Email (Gmail SMTP only,
`smtp.gmail.com` port 465, app password stored in Keychain), or a Telegram
bot. If every method fails, Lidvero saves the alert and tries again after the
Mac wakes.

### Telegram control

Setup: create a bot with @BotFather (`/newbot`), message it `/start` once,
then find your chat ID from the bot's `getUpdates` address (it contains
your token, so use a private browser window and close it afterwards). In
Settings → Phone alerts, choose Telegram, paste the bot token (stored in
Keychain, blank means keep) and the chat ID, Save, then tap Send test
alert on the dashboard.

While Telegram is selected, Lidvero polls for commands and accepts them only
from the configured private chat. That chat is the credential: anyone who
can send from it can run the codeless commands at any time. Incident alerts
also carry a 6-digit code (valid 10 minutes, single use). A supplied code
must be valid or the command is refused; repeated wrong codes lock remote
control for a while. Commands older than about 10 minutes are ignored.

The bot's command menu is registered at launch, and Lidvero messages carry
buttons for the common actions. The full command list, verbatim from the
bot's own help text:

```text
Lidvero remote control — tap buttons or type commands.

Protection:
/arm — protection on
/disarm — protection off for 1 hour
/snooze [minutes] — pause protection (default 60 min)
/silence — stop warning/siren
/siren — sound the siren now

Checks:
/check — check the phone right now
/status — state, battery, lid, sensors
/history — recent phone checks

Sensing & settings:
/sensors — sensor switches (tap to toggle)
/settings — switches + values (/set warning 30)
/log — recent events in plain words
/test — send a test alert

When does the siren sound? Only when BOTH: phone doesn't answer AND a lid-close attempt (closing the lid, your picked angle, or the laptop moved while shut). Details: /help siren
```

`/help <topic>` gives detail on siren, sensors, settings, snooze, check,
status, and log/history. `/set` changes numbers, with keys: warning,
retries, timeout, batteryfloor, alarmseconds, idleguard, recordingminutes,
lidangle, unlockpause. `/stop` also silences and `/panic` also sounds the
siren. `/status` is the first stop when something looks wrong; `/log`
shows recent events in plain words.

### Incident recording (optional, off by default)

> Privacy warning, read before enabling: when recording is on, audio of
> your surroundings is captured, and on an incident it is sent through
> Telegram's servers to your chat. Recording and consent laws vary by
> place. Keep recording off unless you accept this.

The Settings toggle is "Record sound while protection is on (sent to
Telegram after a warning or alarm, if Telegram is set up)". Lidvero keeps a
rolling buffer on this Mac only (last 1, 2, 3, 5 or 10 minutes; default 3).
Audio is sent only on incident episodes (a warning, or a manual siren);
if the phone answers, nothing is sent. On a failed send the file is kept
under `~/Library/Logs/Lidvero/recordings`. macOS shows its orange microphone
indicator while recording. This is separate from the microphone-in-use
sensor above, which records nothing.

### Custom siren sound

Settings lets you pick your own siren file (mp3, m4a, wav, aiff or aac, at
least 1 second; near-silent files are rejected). Lidvero copies it to
`~/Library/Application Support/Lidvero/Sounds/` and plays it looped like the
built-in two-tone siren. If the file is invalid or goes missing, Lidvero falls
back to the built-in tone and logs an event. Loudness depends on the file:
a quiet master stays quiet even at max volume, so test it with the lid
closed.

### Event log

The log window (dashboard Log…, or Telegram `/log`) renders one
plain-language row per event, filterable by Checks, Alerts, Siren,
Recording and System. "Couldn't check" is never worded as absence. The raw
log is JSON Lines at `~/Library/Logs/Lidvero/events.jsonl`. Settings live in
the app's own defaults suite; secrets (Telegram bot token, Gmail app
password, ntfy topic) live in Keychain and are never shown again.

![Event log window, plain-language rows](docs/images/lidvero-log.png)

_Event log window: plain-language event text with the raw event name
underneath._

## Install

1. Download Lidvero.dmg, open it, and drag Lidvero.app to Applications.
2. First launch: right-click Lidvero.app and choose Open. This build is
   unsigned, so Gatekeeper blocks a plain double-click.
3. Pair your phone over Bluetooth (System Settings → Bluetooth). On
   Android, copy the Bluetooth address from Settings → About phone →
   Status information. On iPhone, pair under Settings → Bluetooth first,
   then enter the address shown for your phone.
4. In Lidvero Settings → Your phone, paste the address and tap Set up phone.
   Lidvero tests the address right away and saves it only if the phone answers
   at least 4 of 5 checks.
5. In Settings → Protection, tap Approve lid hold… and approve the one-time
   admin prompt. `lidvero install-hold` from the command line does the same.
6. Set System Settings → Lock Screen → Require password to Immediately.
   You can confirm with `sysadminctl -screenLock status`.
7. Start in chime-only mode (the default). Run it for a while, count false
   alarms in the log, then enable siren mode in Settings if you trust it.

![Settings, Protection section](docs/images/lidvero-settings-protection.png)

_Settings → Protection, at defaults: chime-only alarm mode, lid-close
angle 0, check on unplug on, confirm-before-siren on._

### Upgrading from Lidvero

If you ran Lidvero before the rename: quit Lidvero, boot out its background
agent, drag Lidvero.app from the DMG into Applications, then delete the
old Lidvero.app and its agent plist. Boot out the old agent before or after
the drag-install — either way it must not survive alongside Lidvero's:

```sh
launchctl bootout "gui/$(id -u)/com.lidvero.app" 2>/dev/null || true
rm -f ~/Library/LaunchAgents/com.lidvero.app.plist
```

Lidvero's in-app migration handles the rest: settings and Keychain
secrets are carried over from the `com.lidvero.app` defaults suite and
Keychain service, and Lidvero logs under `~/Library/Logs/Lidvero` are picked up,
so you should not need to re-pair your phone or re-enter alert secrets.
The pre-rename `/etc/sudoers.d/lidvero` rule is identical to Lidvero's; it
can stay, or be replaced by approving the hold in Settings → Protection.

### Uninstall

Deleting the app alone is not enough: an install can also leave a
background agent, a sudoers rule, settings, Keychain items, and logs
behind. To remove everything:

1. Quit Lidvero from the menu bar (Quit Lidvero). First turn off
   **Launch at login** in Settings → Protection and tap Save (this
   unregisters the Login Item), or turn Lidvero off under System
   Settings → General → Login Items — do this **before** deleting the
   app. Note this does not remove a separately installed LaunchAgent;
   step 2 does.
2. Boot out the background agents and remove their plists:

   ```sh
   launchctl bootout "gui/$(id -u)/com.lidvero.app" 2>/dev/null || true
   launchctl bootout "gui/$(id -u)/com.lidvero.app" 2>/dev/null || true
   rm -f ~/Library/LaunchAgents/com.lidvero.app.plist ~/Library/LaunchAgents/com.lidvero.app.plist
   ```

3. Remove the sleep-hold sudoers rules and make sure sleep is allowed
   again:

   ```sh
   sudo rm -f /etc/sudoers.d/lidvero /etc/sudoers.d/lidvero
   sudo pmset -a disablesleep 0
   ```

4. Delete the settings suites (current, plus the legacy pre-rename
   ones if present):

   ```sh
   defaults delete com.lidvero.app
   defaults delete com.lidvero.app
   defaults delete com.sentinel.app
   ```

5. Delete the Keychain items. Secrets live under the `com.lidvero.app`
   and `com.lidvero.app` services (plus `com.sentinel.app` on an even older
   install), with accounts `smtp-app-password`, `telegram-bot-token`,
   and `ntfy-topic`:

   ```sh
   for svc in com.lidvero.app com.lidvero.app com.sentinel.app; do
     for acct in smtp-app-password telegram-bot-token ntfy-topic; do
       security delete-generic-password -s "$svc" -a "$acct" 2>/dev/null || true
     done
   done
   ```

6. Remove logs and app support (add `~/Library/Logs/Lidvero` as well if a
   pre-rename install left logs there), then delete the apps —
   `/Applications/Lidvero.app` and any stale `/Applications/Lidvero.app`
   from before the rename:

   ```sh
   rm -rf ~/Library/Logs/Lidvero ~/Library/Logs/Lidvero "$HOME/Library/Application Support/Lidvero"
   ```

## Signing

The scripts sign with an identity named by `LIDVERO_SIGN_IDENTITY`, defaulting
to `Lidvero Local Signing` when present (falling back to the pre-rename
`Lidvero Local Signing` if that is what your keychain already holds). If no
identity resolves, the build
falls back to ad-hoc signing and warns loudly; if you set
`LIDVERO_SIGN_IDENTITY` explicitly to a missing identity, the scripts refuse
to build instead. A stable identity matters: ad-hoc signing changes the
code identity on every rebuild, which resets Bluetooth (TCC) grants and
can re-prompt for Keychain secrets.

### Developer ID Application (the Xcode way)

For a build that opens on other Macs without Gatekeeper warnings, you need
a Developer ID Application certificate, created interactively by the owner
(paid Apple Developer Program membership required):

1. Xcode → Settings → Accounts → sign in with your Apple ID.
2. Manage Certificates → **+** → Developer ID Application.
3. Confirm it landed in your keychain:
   `security find-identity -v -p codesigning`

Then build and sign with it explicitly. One-time, owner-run notarization
setup first (credentials stay in your keychain; never put them in this
repo or any script):

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun notarytool store-credentials lidvero-notary
LIDVERO_SIGN_IDENTITY="Developer ID Application: <Name> (<TEAMID>)" LIDVERO_NOTARY_PROFILE=lidvero-notary ./scripts/make-dmg.sh
```

`make-dmg.sh` signs the app and the DMG and, with `LIDVERO_NOTARY_PROFILE` set,
submits the DMG for notarization and staples the ticket. `./build.sh
--notarize` does the same for the app alone. Re-signing or rebuilding after
stapling invalidates the ticket, so notarize the final artifact last.

### Free local signing identity

The scripts look for an identity named `lidvero Local Signing`. Create a local
self-signed code-signing certificate with that exact common name, import
it into your login keychain, trust it for code signing, and confirm with
`security find-identity -v -p codesigning` that it is listed. `./build.sh`
then picks it up automatically. It has no TeamID, so whether macOS keeps
Bluetooth and Keychain grants stable across rebuilds with it is something
to verify on your own Mac: save secrets, rebuild, relaunch, and check for
prompts. Only a Developer ID identity fixes a failure there.

## Build from source

On a Mac with Xcode installed, `build.sh` prefers the Xcode toolchain via
`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`; an explicit
`DEVELOPER_DIR` always wins, and the Command Line Tools toolchain is the
fallback when Xcode is absent. Every build prints the toolchain and SDK in
use on one line.

```sh
./build.sh                 # release build + assemble/sign Lidvero.app
./build.sh install         # also install to /Applications + LaunchAgent
./scripts/make-dmg.sh      # release DMG (arm64-only, verifies the rebuild, prints SHA-256)
DEVELOPER_DIR=/Library/Developer/CommandLineTools ./build.sh   # force CLT toolchain
```

`swift build` also works for a plain package build without packaging
`Lidvero.app`. The simulated tests run against a fake detector and never touch
audio hardware:

```sh
.build/release/lidvero selftest
```

The same binary is the CLI (`lidvero --help` lists it):

| Command                            | What it does                                                                                                                 |
| ---------------------------------- | ---------------------------------------------------------------------------------------------------------------------------- |
| `lidvero probe <addr> [name\|lid]` | Gate A: 20 pages to test phone reachability. Gate B (`lid`): 60 s lid-hold test.                                             |
| `lidvero enroll <addr>`            | 5 test pages; saves the address if at least 4 answer.                                                                        |
| `lidvero status`                   | Phone, lid, armed state, sleep-hold rule, last check.                                                                        |
| `lidvero selftest`                 | Simulated state-machine tests (found / didn't answer / couldn't check, unlock and lid-reopen cancels, notification failure). |
| `lidvero install-hold`             | One-time admin prompt: installs the sudoers rule for the `pmset` sleep hold.                                                 |
| `lidvero lidangle`                 | Print the current lid angle in degrees.                                                                                      |
| `lidvero uishot <file.png>`        | Render the dashboard offscreen to a PNG, using an isolated test suite.                                                       |

## FAQ

**The siren didn't sound. Why not?**
The automatic siren needs both conditions, siren mode enabled, and a
confirm re-check that still fails. Check `/status` on Telegram (or the
dashboard) and the log for the trigger and result. "Couldn't check" is
UNKNOWN, not absence, and by default it does not siren. Docked use skips
the check, and the minutes right after you unlock are a stand-down
(unlock pause, 5 minutes by default).

**It chimed but never sirened.**
Alarm mode defaults to chime-only. Set Alarm mode to Siren enabled in
Settings → Protection when you are ready for the automatic siren.

**Gatekeeper blocked the app on first launch.**
This build is unsigned. Right-click Lidvero.app and choose Open for the first
launch. To distribute your own build without that step, see Signing.

**Bluetooth permission prompt.**
Allow Lidvero (or Terminal, for CLI probes) under System Settings → Privacy &
Security → Bluetooth. Without it, checks come back as couldn't check.

**Phone not found / won't set up.**
Pair the phone over Bluetooth first, paste the exact address from the
phone's settings, and keep the phone nearby, unlocked and paired while
you tap Set up phone or Check phone. Range is limited: test the spots you
care about with `lidvero probe <addr>` (Gate A) before trusting it.

**The siren stopped and the Mac slept.**
On battery power, the siren stops when the battery falls below your floor
(10% by default) and the Mac sleeps. Plug in to keep watching; on AC power
the floor does not stop the siren.

**The dashboard says the sleep hold is unverified.**
Approve the hold once: Settings → Protection → Approve lid hold…, or
`lidvero install-hold`. `lidvero status` shows whether the `pmset` rule is
installed.

**Recording stays off.**
Recording needs microphone permission. Tap Allow microphone access in
Settings when recording is on, or allow Lidvero under System Settings →
Privacy & Security → Microphone. Until then recording stays off.

## Privacy

Lidvero has no account, no analytics, no location tracking, and no camera
use. Bluetooth is not scanned continuously: your phone is paged by its
paired address only when a check runs. Event logs stay on your Mac under
`~/Library/Logs/Lidvero`.

Two optional features deserve plain words. Incident recording is off by
default; when enabled (and microphone permission granted), audio is
captured only during an incident episode, kept only on this Mac, and never
captured on a FOUND outcome. Telegram remote control (`/silence`,
`/disarm`, `/siren`, `/status`) only answers your bound chat id; messages
from anyone else are ignored, fail-closed.

## Compatibility

- macOS 13 or later, Apple Silicon (the DMG pipeline is arm64-only).
- Tested daily: MacBook Pro (M1 Pro) with a Samsung Galaxy S24 as the
  paired phone.
- Lid angle is read from an undocumented HID sensor (0x05AC, page 0x20,
  usage 0x8A) whose availability varies by model. Run `lidvero lidangle`
  to verify your Mac reports an angle before trusting picked-angle alerts.
- The phone check needs the phone to answer a Bluetooth Classic page by
  address (Gate A in `docs/Lidvero-design.md`). Only Android is tested; run
  `lidvero probe <addr>` on your phone before relying on it. iPhone
  behavior is untested.
- Docked use with an external display connected skips checks by design.

## Credits and prior art

- The keep-awake and sudoers pattern was studied from Insomnia; see the
  selector-12 vs `pmset disablesleep` discussion in
  `docs/REDTEAM-AUDIT.md`.
- Lid-angle sensor references: `samhenrigold/LidAngleSensor`,
  `bordeux/macbook-clamshell-fix`, and `tcsenpai/pybooklid`; see
  `docs/MAC-SIGNALS.md`.

## Status

Lidvero is a personal project, currently unsigned unless you sign and notarize
your own build (see Signing). The DMG pipeline is arm64-only. Requires
macOS 13 or later. Licensed under the MIT License; see [`LICENSE`](LICENSE).
Design notes live in [`docs/Lidvero-design.md`](docs/Lidvero-design.md).

Honest limits: Bluetooth range is short, so a Mac taken while you are
still in range may not trigger anything. A Mac taken with the lid open
triggers nothing unless "check the phone when the lid opens" is on. Phone
Bluetooth off or a flat phone battery reads as "didn't answer". Forcing
power off stops the siren. Keep FileVault and Find My Mac on; Lidvero does not
replace them.

Now public for testing. Bug reports that include your Mac model, macOS
version, phone model, and the output of `lidvero status` are especially
useful. If a picked lid angle or phone check misbehaves on your hardware,
that report is the system working as intended.
