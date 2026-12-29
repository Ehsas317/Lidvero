# Insomnia Study (completed 2026-12-12, code-explorer ses_d953c777effeu55m1D7ubP80W0)

Local clone `/Users/apple/Insomnia` IS the macOS keep-awake app. License **MIT** — snippets reusable with notice.

## How Insomnia survives lid-close

- **No selector 12, no IOPMAssertion, no caffeinate, no kext.** Mechanism: `sudo -n pmset -a disablesleep 1` via a 2-command sudoers rule (`scripts/install.sh:447-453`), `-a` = AC+battery identical.
- **5s settle + read-back**: after setting, wait 5s, re-read `SleepDisabled` in `pmset -g`; reverted → fail (`SleepGuard.swift:52-104`).
- **Journal-before-set**: session + `sleepDisabledByUs=true` on disk FIRST, arm launchd backstop, then set bit (`SessionManager.swift:1212-1238`).
- **Crash safety**: bit is system-wide, survives process death/reboot → launchd backstop undoes it after deadline; at relaunch, owned bit cleared, foreign bit left alone + warned.
- Lid: IOKit interest notification + 2s debounce. Battery<10%/thermal-critical → end session (release). Real-Mac validated macOS 27 lid-closed AC; battery lid-closed unproven there too.

## Verdict for Lidvero

Adopt Insomnia pattern as candidate replacement for selector-12 (kills AC micro-sleep bypass + idle-sleep P0-1; blocks ALL sleep while held):

1. Installer writes `/etc/sudoers.d/lidvero` with only `pmset -a disablesleep 1|0`.
2. Hold = set-at-arm (lid open) + settle-verify `SleepDisabled 1` + release on every exit + `sleepnow`.
3. Tiny journal flag; launch reconcile owned→clear, foreign→NOT ARMED warning.
4. Gate B redefined against `SleepDisabled` read-back.
   Cost: one-time sudo install; crash strands bit until next launch (bounded episodes + launch reset mitigate); no mid-session watchdog in Insomnia (Lidvero should re-verify during episode).
   Reject: lowpowermode sudoers pair, private display-darkening frameworks (Lidvero's `displaysleepnow` suffices), full Insomnia recovery machinery.

Status: **implemented 2026-12-12 as fallback-only hybrid** (owner blanket approval): selector-12 primary (clamshell-only, idle sleep intact while lid-open armed); pmset path only when selector-12 read-back fails. Code in `LidSleep.swift` (`pmsetHold`, journal `~/Library/Logs/Lidvero/sleepdisabled-owned.json`, `reconcileOwnedPmsetHold()` at init), template `Resources/lidvero.sudoers`, installer step in `build.sh install`. Build+selftest green after. Gate B still decides which path a given Mac actually uses.
