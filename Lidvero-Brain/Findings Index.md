# Findings Index

Authoritative detail lives in repo docs; this is the map.

- Spec compliance + criticals C1–C8, majors M1–M18: code-reviewer pass → mostly fixed in hardening pass.
- Security H1–H3/M1–M5: hold leak, SMTP host guard, notify gating, injection, clamps.
- Power: ~4 wakeups/s from dual 0.5s polls → UI poll removed (Engine didSet), lid poll fallback-only, alarm device cached.
- Silent failures: audio verify-or-fail, Shell crash fix, release-hold read-back, log seek guard.
- Type design: watchdog gaps, CheckOutcome enum, NotifyOutcome enum, injectable defaults — backlog.
- A11y: announcements, dashboard Arm button, contrast, larger-text — partially done.
- Tests: `selftest` simulated only; XCTest unavailable under CLT; hardware matrix in `docs/TEST-MATRIX.md`.
- Dead code Rank 1 deletions: grep-verified list in INTEGRATION-NOTES.
