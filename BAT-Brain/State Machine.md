# State Machine

States: IDLE → CHECKING → FOUND / WARNING → ALARMING → RECOVERING → IDLE.

- Lid close (no external display) starts CHECKING; screen locks first.
- FOUND: log, release hold, sleep (or idle if lid open).
- NOT_FOUND: notify immediately, WARNING chime `warningSeconds` (default 10), unlock cancels, confirm page, then ALARMING unless chime-only mode.
- UNKNOWN: chime + notify + log + sleep by default; siren only if UNKNOWN-siren policy on AND siren mode on.
- Lid reopen cancels CHECKING only. Unlock cancels CHECKING/WARNING/ALARMING.
- Wake during CHECKING → UNKNOWN path. Wake during ALARMING keeps siren.
- Watchdog derives from settings: `max(30, retries*timeout + gaps + margin)`.
- Triggers in feature pack: lid_close, lid_open (opt-in), power_disconnect (opt-in), idle_guard, panic.
