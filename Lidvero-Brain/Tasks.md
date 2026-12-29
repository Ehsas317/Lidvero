# Tasks — Lidvero (live board, updated 2026-12-12)

Legend: `[ ]` open · `[~]` in progress (agent running) · `[x]` done · `[!]` blocked on owner

## P0 — production safety core

- [x] Episode journal + launch reconcile (`c033392`)
- [x] Idle-sleep assertion refcount + release (`c033392`)
- [x] Lock-confirm fallback + lid-open cancel (`c033392`)
- [x] Unified `cleanup(episodeID:reason:destination:)` exit (`c033392`)
- [x] Notify dedupe/backoff/salvage + ntfy topic → Keychain (`b616fd3`)
- [x] flock hardening (`c99341d`, `47c4578`)
- [x] Event log `O_APPEND` atomic writes (`66b5026`)
- [x] Stable-signing support in `build.sh` (`2e32a5d`)
- [x] Chaos: config 9/9 (`689b647`), notify 40/40 (`e3c71c6`), process bugs fixed
- [x] Rename Sentinel → Lidvero (`a525e71`)
- [x] Telegram live on S24 (`720b887`) — bot created, token in Keychain, chat set, message received
- [x] S24 enrolled `A0:1B:9E:4C:6C:7B`
- [x] Apple-feel motion pass + R3 hardening (`47c4578`)

## P0 — in flight right now (parallel agents, Muse Ember 1.1 free max)

- [~] Engine: recorder lifecycle + episode control code + incident audio → Telegram + `/status /silence /siren /disarm /arm` polling + custom siren apply
- [~] Multi-channel notify: settings `notifyMethods` list, ANY-succeeds fan-out, UI checkboxes
- [~] Xcode toolchain + signing + DMG rebuild (Xcode 27.2 present; `xcode-select` still CLT → `DEVELOPER_DIR`)
- [x] Multi-signal presence (`PresenceSignals.swift`): LAN ICMP probe + USB probe + fusion rule + `docs/MULTI-SIGNAL-DESIGN.md`
- [x] Detector watchdog budget cap (per-address budget, cancellation first)
- [x] Wave A selftests (`main.swift`) — 26 PASS / 0 FAIL, 2 SKIP (cleanup seam private)
- [x] Docs: INNOVATION3-CHATGPT, LOGO-CHATGPT, WINDOWS-W0-SPIKE, brain refresh

## P1 — after the wave lands

- [ ] Build green + env-isolated selftest green on the merged tree
- [ ] Commit + push the wave; re-run both chaos suites against the new code
- [ ] Wire `PresenceSignals` into the Engine check path (fusion: corroborating LAN/USB presence upgrades a Bluetooth miss)
- [ ] UI for the presence probes (enable toggles + known-IP field) — LAN/USB default OFF
- [ ] Logo: winner → `Resources/AppIcon1024.png` → `iconutil` → `Resources/Lidvero.icns`
- [ ] Fresh DMG from current sources + install-from-DMG test
- [!] Owner: Developer ID Application certificate (Xcode → Settings → Accounts → Manage Certificates); `security find-identity` = 0 identities today
- [!] Owner: revoke the old `ehsassethi_bot` token in BotFather
- [!] Owner: probe the screen-lock API in a real locked session (`CGSessionCopyCurrentDictionary` returned nil here → lock-unconfirmed fallback armed)

## P1 — hardware gates (siren stays NO-SHIP until these pass)

- [ ] Gate A strict: screen-off confirmed beside, idle-30, pocket, next-room, 60 trials, 0 invalid "already connected" trials
- [ ] Gate B: lid-closed 5 min on AC + battery, plug/unplug matrix, loudness at 1 m, sleep ≤10 s after release
- [ ] Chime-only week: ≥50 closures + 10 deliberate absent, UNKNOWN ≤2%
- [ ] Gate A/B evidence pasted back into `Lidvero-Brain/Hardware Gates.md`

## P2 — backlog

- [ ] Onboarding window (spec exists, 733 lines, not implemented)
- [ ] Time-decayed health indicator
- [ ] Pre-confirm burst toggle
- [ ] Recovery-notice generator
- [ ] Dead-man switch
- [ ] Tamper-evident log
- [ ] Alarm audio-snapshot API (journal field exists, `savedAudio` still nil)
- [ ] SSID snapshot (needs Location grant + stable signing)
- [ ] Windows: run the W0 Bluetooth spike on a Windows machine (`docs/WINDOWS-W0-SPIKE.md`)

## Known limits (measured, not assumed)

- Android does not answer ICMP echo → the LAN presence probe cannot confirm an S24; the USB probe does work (phone connected over USB was detected by the IOKit walk).
- `CGSessionCopyCurrentDictionary` nil in this session → lock state UNKNOWN → fallback-armed episodes.
- ChatGPT image quota exhausted until 2026-12-13 02:09 → logo via the image tool failed ("User not found"); routed to Figma vector generation.
