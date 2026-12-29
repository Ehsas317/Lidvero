# CHAOS-MONKEY-3 — Notify/queue/state fuzz (2026-12-12)

Scope: `Notifier` queue, `Payload` JSON, Telegram/SMTP/ntfy guards in
`Sources/Lidvero/Notify.swift` + `Sources/Lidvero/Settings.swift`. Report-only — no repo code changed.

Harness (stays in /tmp): `/tmp/lidvero-chaos3/harness-main.swift`, compiled with repo
`Settings.swift` + `Notify.swift` + `Detector.swift` →
`/tmp/lidvero-chaos3/harness` (raw `harness-out.txt` alongside). Loopback-only listener
inside the harness captured ntfy requests; no external network, no adb/phone/BT.
Every execution carried:

```
LIDVERO_DEFAULTS_SUITE=com.lidvero.chaos3 LIDVERO_LOG_DIR=/tmp/lidvero-chaos3-logs HOME=/tmp/lidvero-chaos3-home
```

## Isolation (verified, incl. correction from pre-fix phase)

- Override verified in source: suite name env `Settings.swift:22`, migration skipped when set
  (`Settings.swift:31`), log dir env (`Settings.swift:169-173`). `swift build` sanity: PASS.
- Preflight P1: sentinel written to chaos3 suite read back OK; same key in real
  `com.lidvero.app` suite = absent. Harness printed `suiteName=com.lidvero.chaos3`,
  `logURL=/tmp/lidvero-chaos3-logs/events.jsonl`.
- Real `~/Library/Preferences/com.lidvero.app.plist` sha256 before all chaos3 runs and after
  cleanup identical: `5048a49b2ed888f2258804caf8ab4e5da9e04ad769743ad6ec60bc0685b63405`;
  parsed-dict diff vs pre-run snapshot: **zero changed keys**; `pendingNotify`
  unchanged (2117 bytes, byte-identical). Cleanup done: `defaults delete com.lidvero.chaos3`,
  `rm -rf /tmp/lidvero-chaos3-logs /tmp/lidvero-chaos3-home`, no processes left.
- **Correction (pre-fix phase, this session):** before the override landed, a $HOME-isolation
  probe wrote `chaos3Canary` into the REAL suite (cfprefsd ignores `$HOME`— Chaos1's
finding, confirmed independently here:`homeDirectoryForCurrentUser`stayed`/Users/apple`).
The key was deleted immediately and dict-equality re-verified; `pendingNotify` was never
  touched by this agent at any point. $HOME alone must never be trusted for suite isolation
  on macOS (see B4).

Keychain posture: telegram token presence probed boolean-only → **absent** (no token printed).
SMTP app-password presence deliberately **not** probed: `Keychain.password()` can _write_
(legacy→new copy, `Settings.swift:88-92`), violating read-only probing (see B5).

## Results — harness: 40 PASS, 0 FAIL, 0 SKIP, exit 0, no timeouts/hangs/crashes

### (a) Queue

| Test                                                              | Verdict | Evidence                                                                                                                                         |
| ----------------------------------------------------------------- | ------- | ------------------------------------------------------------------------------------------------------------------------------------------------ |
| a1 enqueue 200 payloads                                           | PASS    | `queuedCount=200`                                                                                                                                |
| a2 flush with method `.none`                                      | PASS    | `(false, "200 queued (no method configured)")`, count still 200                                                                                  |
| a3 send with `.none`                                              | PASS    | `(true, "not configured")`                                                                                                                       |
| a4 corrupt stored queue bytes on disk                             | PASS    | count→0, garbage preserved verbatim in `pendingNotifyCorrupt` (26 B), queue removed, recovery enqueue works; `notify_queue_decode_failed` logged |
| a5 one bad element (`{"title":123}`) in queue                     | PASS*   | count→0, whole blob (incl. valid entry) quarantined to backup — see B1                                                                           |
| a6 empty `Data` stored                                            | PASS    | count→0, no crash; backup overwritten with 0 B — see B1                                                                                          |
| a7 flush failure retains / success drains (loopback ntfy 500→200) | PASS    | 500: `(false,"0/3 sent")`, retained 3; 200: `(true,"3/3 sent")`, count 0                                                                         |
| a8 duplicate payloads ×3 flush                                    | PASS    | drained to 0 via per-payload `removeOne` first-match (`Notify.swift:64-72`)                                                                      |

### (b) Payload JSON round-trip fuzz (direct Codable + via queue store, equality required)

| Test                                                     | Verdict | Evidence                                                                                                                                                              |
| -------------------------------------------------------- | ------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| b1 empty title+body                                      | PASS    | round-trip equal, store 24 B                                                                                                                                          |
| b2/b3 title-only / body-only                             | PASS    | equal                                                                                                                                                                 |
| b4 1 MiB body (1,048,576 chars)                          | PASS    | equal, store 1,048,611 B                                                                                                                                              |
| b5 unicode (emoji/CJK/RTL/combining/ZWJ/flag/U+202E)     | PASS    | equal                                                                                                                                                                 |
| b6 control chars (`\u{0} \u{1} \u{1f} \u{7f} \t ESC`)    | PASS    | equal, no crash                                                                                                                                                       |
| b7 CRLF/SMTP-dot injection strings in title+body         | PASS    | equal                                                                                                                                                                 |
| b8 template/quote/script strings (`${7*7}`, `<script>…`) | PASS    | equal                                                                                                                                                                 |
| b9 `stripCRLF` on ntfy `Title` header (loopback capture) | PASS    | captured header line `Title: AlertBcc: victim@example.comX-Injected: 1End` — CR/LF/`\u{01}`/`\u{7f}` stripped, **no injected header line** (`Notify.swift:96-98,128`) |

### (c) Telegram guards (token absent → all clean `(false, token-missing)`, zero network)

All 10 chat IDs (`""`, `"   "`, `"123 456"`, 65 chars, `@channel`, `123456789`,
`-1001234567890`, 64 chars, `"ab\ncd"`, `"chat id"`) returned exactly
`(false, "Telegram bot token missing/invalid in Keychain")`, no timeout. Caveat: token
validation (`Notify.swift:143-151`) precedes chat validation (`:152-155`), so with no token
the chat predicate is unreachable via `send`; it was verified by an in-harness replica of
`:152-155` — invalid: empty/whitespace/internal-space/65-char/newline; valid-format:
`@channel`, numerics, 64-char (see B6). Valid-format sends were gated on token absence
in-harness (none executed beyond the token gate; no POST possible).

### (d) SMTP guards (gmail+valid-address combo never sent: would Keychain-read + network)

| Test                                                  | Verdict | Exact message                                                                 |
| ----------------------------------------------------- | ------- | ----------------------------------------------------------------------------- |
| d1 `smtp.example.com:465`, valid addrs                | PASS    | `SMTP refused: only smtp.gmail.com:465 is allowed (got smtp.example.com:465)` |
| d2 `smtp.gmail.com:587`                               | PASS    | `SMTP refused: only smtp.gmail.com:465 is allowed (got smtp.gmail.com:587)`   |
| d3 `SMTP.GMAIL.COM:465` (case)                        | PASS    | refused (exact, case-sensitive match; fail-closed)                            |
| d4/d5/d6 gmail:465 empty / space / CRLF-injected user | PASS    | `SMTP user/recipient invalid (CR/LF/control/space/<> not allowed)`            |

Ordering: guard `Notify.swift:193-196` → address check `:197-200` → password fetch `:201`;
d1 has valid addresses, so its refusal proves the host guard fires before the password
branch fires (password presence itself unprobed, B5).

### (e) ntfy guards + encoding (loopback capture; no external sends)

| Test                                 | Verdict | Evidence                                                                                                  |
| ------------------------------------ | ------- | --------------------------------------------------------------------------------------------------------- |
| e1 `http://ntfy.sh`                  | PASS    | `(false, "ntfy server must use https (localhost excepted)")`                                              |
| e2 `http://192.168.1.10`             | PASS    | same refusal                                                                                              |
| e3 empty topic / e5 whitespace topic | PASS    | `(false, "ntfy topic not set")`                                                                           |
| e4 server `not a url`                | PASS    | `(false, "bad ntfy URL")`                                                                                 |
| e6 topic `a/b?c#d%e f&g`             | PASS    | captured target `/a%2Fb%3Fc%23d%25e%20f&g` — `/ ? # %` encoded, `&` literal-in-path (B7), `ntfy HTTP 200` |
| e7 topic `x\ny`                      | PASS    | `/x%0Ay`                                                                                                  |
| e8 topic `café ☃`                    | PASS    | `/caf%C3%A9%20%E2%98%83`                                                                                  |
| e9 https to plain listener           | PASS    | clean `(false, "ntfy: A TLS error caused the secure connection to fail.")`, no hang                       |

### Lidvero selftest ×3 (`.build/debug/Lidvero selftest`, same env prefix)

3/3 runs exit 0, all 9 simulated checks PASS each run (FOUND/NOT_FOUND→WARNING/UNKNOWN/
unlock & lid cancels; notify-failure-queued: SMTP-invalid queued 0→1→2→3 across runs in
chaos3 suite), 5 hardware SKIPs as designed. Appended `events.jsonl` per run: 34 lines,
all valid JSON; full chaos log 105 lines, 0 invalid, all rows carry `ts`+`event`
(3× `notify_queue_decode_failed` from harness + 102 selftest events).

## Bugs / observations (report-only, nothing fixed)

- **B1 (medium-low) Whole-queue quarantine + backup overwrite** — `Notify.swift:74-84`:
  any decode failure (incl. ONE bad element, a5) drops the _entire_ queue from retry;
  valid payloads survive only inside `pendingNotifyCorrupt`, and the _next_ corruption
  overwrites that backup (`:81`, a6: 0-byte backup replaced prior evidence). No crash/data
  destruction in-process, but quarantined mail is silently never retried and is lost on
  a second corruption. Repro: a5→a6 sequence above.
- **B2 (low) Queue unbounded** — `Notify.swift:33-39`: enqueue appends/persists with no
  count/byte cap (200 payloads and a 1 MiB payload accepted; stored 1,048,611 B in
  defaults). Repeated SMTP-failure queueing (selftest test 6 pattern) grows defaults
  without bound if the method stays broken.
- **B3 (low, static — unreachable in this run) SMTP Subject strip weaker than `stripCRLF`** —
  `Notify.swift:277` filters only `\r`/`\n` from the subject title; other controls
  (`\u{01}`, `\u{7f}`) and raw unicode survive into the `Subject:` header, unlike
  `stripCRLF` (`:96-98`) used for ntfy/Telegram. Needs gmail host + valid addrs + Keychain
  password + network to exercise; not sent here by design.
- **B4 (info, process) $HOME ≠ isolation on macOS** — cfprefsd serves suites by passwd home;
  fixed for chaos work by the `LIDVERO_DEFAULTS_SUITE`/`LIDVERO_LOG_DIR` overrides
  (`Settings.swift:20-31,169-173`). Any future harness not setting both env vars will hit
  the real suite/log.
- **B5 (info) "Read" with write side effect** — `Keychain.password()`
  (`Settings.swift:88-92`) copies legacy→new service on read, i.e. a Keychain write.
  Current SMTP caller reaches it only after host+address guards (`Notify.swift:193-201`), ✓.
- **B6 (info) Telegram chat predicate permissive** — `Notify.swift:152-155` accepts any
  ≤64-char non-whitespace/control string (`@channel` intended; `"!!!"` would also pass).
  Server-side rejection is the backstop; predicate unreachable when token missing.
- **B7 (info) ntfy `&` not percent-encoded** — `Notify.swift:117-121` keeps `&`
  (urlPathAllowed sub-delim) in the topic path segment. No `?`/`#` breakout possible;
  ntfy receives the literal `&` in the topic.
- **B8 (info, static) ntfy base trailing-slash single-drop** — `Notify.swift:122` drops
  exactly one trailing `/`; a base ending `//` yields a `//topic` path.
