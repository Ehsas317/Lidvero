# Lidvero Brain

> [!important] One-line mission
> Production-ready, simple aesthetic Mac app that makes a Mac safer against theft — later Windows too.

## Start here

- [[Project Overview]]
- [[Architecture]]
- [[State Machine]]
- [[Decisions]]
- [[Tasks]]
- [[Missed Items]]
- [[Hardware Gates]]
- [[External Reviews]]
- [[Insomnia Study]]
- [[GitHub and Releases]]

## Status snapshot (2026-12-12, HEAD `9d37d23`)

- Rename stage 2 complete (Sentinel → Lidvero, `a525e71`); Waves A–F + chaos suites landed — see [[Missed Items]] Done.
- Telegram LIVE on the owner's S24 (owner-reported; token in Keychain only).
- Gate A **preliminary only** — not passed; Gate B / chime-only week not run. See [[Hardware Gates]].
- Recording/control wave (AudioRecorder, custom/loud siren, Telegram remote control, UI) is **in-flight uncommitted**; design + settings keys landed (`e09ad0f`, `9d37d23`).
- `dist/Lidvero.dmg` is stale (predates Wave A); signing-cert creation still owner-pending. Siren remains NO-SHIP until gates pass.

## Repo facts

- Local: `/Users/apple/lidvero` (rename stage 2 complete, `a525e71`)
- GitHub private: https://github.com/Ehsas317/Lidvero
- Spec: `docs/Lidvero-design.md` | Reviews: `docs/chatgpt-review.txt`, `docs/claude-review.txt`
- Audits: `docs/INTEGRATION-NOTES.md`, `docs/ROADMAP.md`, `docs/TEST-MATRIX.md`, `docs/TEST-PLAN.md`, `docs/MANUAL-QA.md`, `docs/THREAT-MODEL.md`, `docs/RECOVERY-DESIGN.md`
