# Missed Items (explicit backlog)

## P0 theft-safety
- [ ] Idle-sleep assertion during episodes (PreventUserIdleSystemSleep) — designed in `docs/RECOVERY-DESIGN.md`, code pending (Engine/LidSleep owners).
- [ ] Episode recovery journal (persist state/checkID/deadline/audio) + launch reconcile — design pending code.
- [ ] Lock confirmation fallback: if screen-lock unconfirmed, lid-open cancels WARNING (Claude P0-3).
- [ ] Gate A/B hardware runs on owner M1 Pro + S24 (nothing substitutes).
- [ ] Progressive retry pacing + transient-UNKNOWN retry + grace log-only instrumentation.

## P1 reliability
- [ ] Notify dedupe by episode ID + exponential backoff (queue can duplicate after crash-post-send).
- [ ] Stable signing identity (self-signed cert) — ad-hoc re-sign resets TCC/Keychain grants.
- [ ] ntfy topic → Keychain + entropy guidance.
- [ ] CheckOutcome enum + NotifyOutcome enum (type-design #5/#6).
- [ ] Alarm-ended notification, monthly test-due badge, FileVault/Find My health rows.
- [ ] Detector cancellation wiring (Engine shouldContinue) — detector-side done, Engine pass pending.

## Deferred by design
- pmset disablesleep fallback (build only if Gate B fails).
- SMAppService.agent single-mechanism migration.
- i18n (decouple enum display titles + Optional<Date> first if ever).
- Windows port (later; separate lid/power/BT implementation).
