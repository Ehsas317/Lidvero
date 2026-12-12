# BAT rename — Stage 2 (execute AFTER in-flight fixers land)

Stage 1 (done, commits `7f5bbb1`, `a5356d4`) renamed: bundle `BAT.app`,
bundle id / LaunchAgent label `com.bat.app`, `docs/BAT-design.md`,
`Resources/Info.plist` + `Resources/com.bat.app.plist` (modulo `Bat`→`BAT`
case alignment below). Stage 2 renames everything still called Sentinel:
checkout dir, source dir/target/binary, and every `Sentinel`/`sentinel`
string in `Sources/`, plus persisted-data migration (see §3 — this is the
only part that can lose user settings if done wrong).

- Snapshot for the §2 inventory: HEAD `a5356d4`, 2026-12-12. At snapshot
  time `Engine.swift`, `UI.swift`, `main.swift` had **uncommitted in-flight
  edits** and line numbers drifted during inventory (e.g. UI
  `Sentinel.app` string moved 521→526). Re-run the §2 grep at execution
  time and treat that output — not this table — as authoritative.
- Canonical target spellings (Stage 1 already chose caps for display):

  | Old                                                          | New                                                             |
  | ------------------------------------------------------------ | --------------------------------------------------------------- |
  | `Sentinel` (types, UI, titles)                               | `BAT`                                                           |
  | `sentinel` (CLI usage text, identifiers)                     | `bat`                                                           |
  | `com.sentinel.app` (new Keychain service / defaults domain)  | `com.bat.app`                                                   |
  | `com.sentinel.notify.queue` (Notify dispatch label)          | `com.bat.notify.queue`                                          |
  | `sentinel.local` (SMTP EHLO)                                 | `bat.local`                                                     |
  | `sentinel-siren.wav` (temp file)                             | `bat-siren.wav`                                                 |
  | `Logs/Sentinel`, `Logs/Bat`                                  | `Logs/BAT`                                                      |
  | `~/sentinel`, `Sources/Sentinel/`, `.build/release/Sentinel` | `~/bat`, `Sources/BAT/`, `.build/release/BAT`                   |
  | bundle exe `…/MacOS/Bat`                                     | `…/MacOS/BAT` (must match `Info.plist:16` `CFBundleExecutable`) |

## 1. Preconditions / safety snapshot (do first, in this order)

```bash
cd ~/sentinel
git status --short            # MUST be clean: in-flight fixers committed/landed
git switch -c rename/stage2-bat
grep -rnEi 'sentinel' Sources Package.swift build.sh Resources .gitignore
#   ^ execution-time inventory; reconcile against §2 before proceeding

# Stop running instances (menu-bar app + LaunchAgent, old and Stage-1 labels)
launchctl bootout "gui/$(id -u)/com.bat.app"      2>/dev/null || true
launchctl bootout "gui/$(id -u)/com.sentinel.app" 2>/dev/null || true
pkill -x Sentinel 2>/dev/null || true; pkill -x Bat 2>/dev/null || true; pkill -x BAT 2>/dev/null || true

# Back up persisted state (rollback in §5 depends on these; do NOT delete originals yet)
defaults read com.sentinel.app > /tmp/bat-stage2-com.sentinel.app.txt 2>/dev/null || true
defaults read com.bat.app      > /tmp/bat-stage2-com.bat.app.txt      2>/dev/null || true
security find-generic-password -s com.sentinel.app -a smtp-app-password >/dev/null \
  && echo "legacy Keychain item present"   # presence check only; never log the -w secret
cp -R ~/Library/Logs/Sentinel /tmp/bat-stage2-Logs-Sentinel 2>/dev/null || true
cp "$HOME/Library/LaunchAgents/com.sentinel.app.plist" /tmp/ 2>/dev/null || true
cp "$HOME/Library/LaunchAgents/com.bat.app.plist"      /tmp/ 2>/dev/null || true
ls ~/Library/LaunchAgents/ | grep -iE 'sentinel|bat'   # note which plists exist on THIS machine
```

GitHub: **no-op**. `origin` is already `https://github.com/Ehsas317/BAT.git`
(verified at snapshot). Do not touch the remote; push the branch normally.

## 2. String inventory (own grep of current `Sources/`, snapshot above)

49 case-insensitive hits in `Sources/Sentinel/` (`Detector.swift`: none).
Paths below are pre-rename; add `Sources/BAT/` after step 4.2.

| File:line                           | String                                                                           | Action                                                                      |
| ----------------------------------- | -------------------------------------------------------------------------------- | --------------------------------------------------------------------------- |
| `Alarm.swift:21`                    | `"sentinel-siren.wav"` temp siren file                                           | → `bat-siren.wav` (transient; no migration)                                 |
| `Engine.swift:13`                   | `/// Sentinel state machine…` comment                                            | → `BAT`                                                                     |
| `Engine.swift:33`                   | `var settings = SentinelSettings()`                                              | type rename (§3.4 sed covers it)                                            |
| `Engine.swift:81`                   | `sentinelPowerChanged` callback ident                                            | → `batPowerChanged`                                                         |
| `Engine.swift:117`                  | log detail `"…Sentinel arms anyway…"`                                            | → `BAT`                                                                     |
| `Engine.swift:327`                  | notification title `"Sentinel: Mac may be unattended"`                           | → `BAT`                                                                     |
| `Engine.swift:328`                  | notification body `"…Sentinel check … found no phone…"`                          | → `BAT`                                                                     |
| `Engine.swift:513`                  | `private func sentinelPowerChanged`                                              | → `batPowerChanged`                                                         |
| `LidSleep.swift:11`                 | `/// Sentinel then locks…` comment                                               | → `BAT`                                                                     |
| `LidSleep.swift:114,115`            | `sentinelDisplayReconfiguration` (assign + register)                             | → `batDisplayReconfiguration`                                               |
| `LidSleep.swift:170`                | `private func sentinelDisplayReconfiguration`                                    | → `batDisplayReconfiguration`                                               |
| `main.swift:17`                     | `--help` heading `"Sentinel — Mac-only…"`                                        | → `BAT`                                                                     |
| `main.swift:18–22`                  | `--help` usage lines `sentinel …` ×5                                             | → `bat …`                                                                   |
| `main.swift:26`                     | `"…try: sentinel --help"`                                                        | → `bat --help`                                                              |
| `main.swift:37`                     | `"usage: sentinel probe …"`                                                      | → `bat probe …`                                                             |
| `main.swift:94`                     | `"usage: sentinel enroll …"`                                                     | → `bat enroll …`                                                            |
| `main.swift:95,114,137`             | `SentinelSettings()` ×3                                                          | type rename                                                                 |
| `Notify.swift:16`                   | `DispatchQueue(label: "com.sentinel.notify.queue")`                              | → `com.bat.notify.queue` (internal only)                                    |
| `Notify.swift:18,39,95,130,174,181` | `settings: SentinelSettings` ×6                                                  | type rename                                                                 |
| `Notify.swift:190`                  | `"EHLO sentinel.local\r\n"`                                                      | → `bat.local` (test real SMTP auth after; §4)                               |
| `Settings.swift:17`                 | `struct SentinelSettings`                                                        | → `BATSettings` (see §3.4)                                                  |
| `Settings.swift:47`                 | Keychain `service = "com.sentinel.app"`                                          | → `com.bat.app` **+ legacy fallback (§3.2) — do not blanket-sed this away** |
| `Settings.swift:103`                | log dir `"Logs/Sentinel"`                                                        | → `Logs/BAT` (dir migration §3.3)                                           |
| `UI.swift:46`                       | a11y `"Sentinel"` (shield image)                                                 | → `BAT`                                                                     |
| `UI.swift:48`                       | menu-bar `button.title = "Sentinel"`                                             | → `BAT`                                                                     |
| `UI.swift:49`                       | tooltip `"Sentinel — click for dashboard…"`                                      | → `BAT`                                                                     |
| `UI.swift:71`                       | a11y `"Sentinel"` (state image)                                                  | → `BAT`                                                                     |
| `UI.swift:75–79`                    | a11y `"Sentinel, alarming/warning/not enrolled/not armed/armed and watching"` ×5 | → `BAT, …`                                                                  |
| `UI.swift:109`                      | `"Quit Sentinel"`                                                                | → `Quit BAT`                                                                |
| `UI.swift:176`                      | dashboard title `"Sentinel"`                                                     | → `BAT`                                                                     |
| `UI.swift:341`                      | `window.title = "Sentinel Settings"`                                             | → `BAT Settings`                                                            |
| `UI.swift:526`                      | `"(run from Sentinel.app)"`                                                      | → `(run from BAT.app)`                                                      |
| `UI.swift:542`                      | `window.title = "Sentinel — Event Log"`                                          | → `BAT — Event Log`                                                         |

Outside `Sources/` (same rename pass, step 4.3):

| File:line                           | String                                                          | Action                                                              |
| ----------------------------------- | --------------------------------------------------------------- | ------------------------------------------------------------------- |
| `Package.swift:5,9`                 | `name: "Sentinel"` (package + executable target → binary name)  | → `"BAT"`                                                           |
| `build.sh:2`                        | comment `Build Sentinel.app`                                    | → `BAT.app`                                                         |
| `build.sh:7`                        | `BIN=".build/release/Sentinel"`                                 | → `.build/release/BAT`                                              |
| `build.sh:11`                       | `cp "$BIN" "$APP/Contents/MacOS/Bat"` (+ stale stage-2 comment) | → `…/MacOS/BAT` (matches `Info.plist:16`; fixes Stage-1 `Bat` case) |
| `build.sh:19`                       | `mkdir -p "$HOME/Library/Logs/Bat"`                             | → `Logs/BAT` (+ log-dir migration §3.3)                             |
| `build.sh:21`                       | `launchctl bootout …/com.sentinel.app`                          | **keep** (legacy cleanup; extend per §3.3)                          |
| `.gitignore:3`                      | `Sentinel.app/`                                                 | → `BAT.app/`                                                        |
| `Resources/com.bat.app.plist:9`     | `…/MacOS/Bat` in `ProgramArguments`                             | → `…/MacOS/BAT`                                                     |
| `Resources/com.bat.app.plist:23,25` | `Logs/Bat/{stdout,stderr}.log`                                  | → `Logs/BAT/…`                                                      |

Out of scope for Stage 2 (prose only, follow-up if wanted; do not fold into
this commit unreviewed): remaining `Sentinel` prose in `README.md`,
`docs/BAT-design.md` body (file title still says SENTINEL v2),
`docs/probe.swift:1` comment.

## 3. Persisted-state migration implications (read before step 4)

`UserDefaults.standard` (`Settings.swift:18`) binds to the bundle id for a
bundled launch (`~/Library/Preferences/<CFBundleIdentifier>.plist`) but to
the process/executable when run unbundled from `.build/release/…`. Stage 1
already flipped the bundle id to `com.bat.app`, so GUI-launched Stage-1
builds may already read an empty `com.bat.app` domain while CLI builds
read yet another domain. **Stage 2 must not assume a clean single-domain
move — it must migrate explicitly, copy-not-delete:**

1. **Defaults (settings reset?):** Without migration, yes — reset. Lost:
   `phoneAddress` (**forces re-enroll**), `retries`, `pageTimeout`,
   `warningSeconds`, `alarmSeconds`, `batteryFloor`, `alarmMode`,
   `unknownSirens`, `checkOnLidOpen`, `notifyMethod`, `ntfyTopic`,
   `ntfyServer`, `smtpUser`, `smtpTo`, `smtpHost`, `smtpPort`
   (`Settings.swift:20–37`), and the pending-notification queue
   `pendingNotify` (`Notify.swift:14`, read/written at `:72,77,78`).
   Migration: one-time, idempotent copy from the legacy suite
   `UserDefaults(suiteName: "com.sentinel.app")` into the new domain for
   every key above, only where the new key is absent; keep the old domain
   intact (rollback/fallback, §5). Recommended implementation: make the
   new domain explicit — `UserDefaults(suiteName: "com.bat.app") ?? .standard`
   — replacing `.standard` in `BATSettings.d` and in `Notifier`'s three
   queue accesses, so CLI (`bat enroll`) and GUI write the _same_ plist.
   (Pre-existing CLI-vs-GUI domain split; fixing it here is one line and
   makes the verification in §4 deterministic. If deferred, `enroll` via
   CLI will NOT be seen by the GUI app.)
2. **Keychain:** `service` (§2, `Settings.swift:47`) changes
   `com.sentinel.app` → `com.bat.app`, account `smtp-app-password`
   unchanged. Without fallback the SMTP app password is silently gone
   (re-entry required; sendSMTP fails "password not in Keychain").
   Migration: `password()` tries new service first, falls back to a legacy
   query with literal `com.sentinel.app`; on a legacy hit, best-effort
   copy into the new service (`setPassword`) and return it. `setPassword`
   writes new only. **Do not `SecItemDelete` the legacy item in Stage 2**
   (rollback needs it; ad-hoc re-signing may also prompt for Keychain
   access on first read — accept/verify interactively).
3. **Log dir:** code creates `Logs/BAT` fresh (`Settings.swift:103–104`);
   without a move, `events.jsonl` history stays orphaned in `Logs/Sentinel`
   (and Stage-1 `Logs/Bat/` stdout/stderr). Move in `build.sh install`
   (§4.3 snippet), not in Swift — event log must never block launch.
4. **No migration needed:** DispatchQueue label (in-memory), EHLO hostname
   (per-connection), temp siren filename (recreated per alarm),
   `SMAppService.mainApp` login item (`UI.swift:451,538` — bound to the
   bundle, already `BAT.app`; user may need to toggle launch-at-login
   off/on once after upgrade if it shows stale state).

> ⚠️ Ordering hazard: the blanket `sed` in §4.2 turns
> `com.sentinel.app` → `com.bat.app` everywhere, which would destroy the
> legacy literals §3.1/3.2 need. Therefore: **sed first, then hand-add the
> legacy constants** (`legacyDomain`/`legacyService = "com.sentinel.app"`)
> and the migration code. After §4, a `sentinel` grep must hit ONLY those
> intentional legacy lines in `Settings.swift` (+ `build.sh:21` bootout).

## 4. Ordered checklist

### 4.0 Preconditions — §1 commands, clean tree, on branch `rename/stage2-bat`.

### 4.1 Directory + target rename (`git mv` preserves history)

```bash
git mv Sources/Sentinel Sources/BAT      # still inside ~/sentinel at this point
sed -i '' 's/name: "Sentinel"/name: "BAT"/g' Package.swift   # lines 5 + 9; binary becomes .build/release/BAT
```

### 4.2 Blanket string rename in Sources (BSD `sed`; then hand-edits per §3)

```bash
grep -rlEi 'sentinel' Sources/BAT | xargs sed -i '' -e 's/Sentinel/BAT/g' -e 's/sentinel/bat/g'
grep -rnEi 'sentinel' Sources/BAT   # expect: ONLY Keychain service line (Settings.swift, pre-§3.2-fix)
```

Covers §2 rows: `SentinelSettings`→`BATSettings` (+ all call sites),
`sentinelPowerChanged`/`sentinelDisplayReconfiguration`→`bat…`, all UI/
notification/CLI strings, `com.sentinel.notify.queue`→`com.bat…`,
`EHLO sentinel.local`→`bat.local`, `sentinel-siren.wav`→`bat-siren.wav`,
`Logs/Sentinel`→`Logs/BAT`, Keychain service→`com.bat.app` (**repaired in
4.4**).

### 4.3 Non-Sources files

```bash
sed -i '' 's|Sentinel\.app/|BAT.app/|' .gitignore
sed -i '' 's|/MacOS/Bat|/MacOS/BAT|; s|Logs/Bat|Logs/BAT|g' Resources/com.bat.app.plist
```

`build.sh` (hand-edit; current lines 2,7,11,19,21):
`BIN=".build/release/BAT"`; `cp "$BIN" "$APP/Contents/MacOS/BAT"` (drop the
stage-2 comment); comment → `BAT.app`. In the `install` block, replace/
extend the `Logs/Bat` mkdir + bootout lines with:

```bash
  mkdir -p "$HOME/Library/Logs/BAT" "$HOME/Library/LaunchAgents"
  # Stage-2 log migration (copy/move only if target file absent; never clobber newer BAT log)
  [ -f "$HOME/Library/Logs/Sentinel/events.jsonl" ] && [ ! -f "$HOME/Library/Logs/BAT/events.jsonl" ] \
    && mv "$HOME/Library/Logs/Sentinel/events.jsonl" "$HOME/Library/Logs/BAT/events.jsonl" || true
  [ -d "$HOME/Library/Logs/Bat" ] && mv "$HOME/Library/Logs/Bat/stdout.log" "$HOME/Library/Logs/BAT/stdout.log" 2>/dev/null || true
  [ -d "$HOME/Library/Logs/Bat" ] && mv "$HOME/Library/Logs/Bat/stderr.log" "$HOME/Library/Logs/BAT/stderr.log" 2>/dev/null || true
  sed "s|/Users/USER|$HOME|g" Resources/com.bat.app.plist > "$HOME/Library/LaunchAgents/com.bat.app.plist"
  launchctl bootout "gui/$(id -u)/com.sentinel.app" 2>/dev/null || true
  rm -f "$HOME/Library/LaunchAgents/com.sentinel.app.plist"   # installed-machine cleanup: old label/plist must not survive
  launchctl bootstrap "gui/$(id -u)" "$HOME/Library/LaunchAgents/com.bat.app.plist"
```

On every user machine already on Stage 1/pre-Stage-1: `./build.sh install`
performs the bootout-old + delete-old-plist + bootstrap-new above. Verify
no `com.sentinel.app.plist` remains and only one label is loaded (§4.5).

### 4.4 Hand-edits (after sed; the §3 migrations)

In `Sources/BAT/Settings.swift`:

1. Add legacy constants with the old literal intact, e.g.
   `static let legacyService = "com.sentinel.app"` (Keychain enum) and a
   `legacyDomain` for defaults. Add ONE-TIME migration (guard flag key in
   new domain, e.g. `__batMigratedStage2`; copy-only-if-absent for the 16
   keys in §3.1) invoked from `BATSettings.init` **and** from the top of
   `Notifier.queuedPayloadsLocked()` (selftest reads the queue without a
   settings init). If adopting §3.1's explicit suite, point `d` and the
   `Notifier` accesses (`Notify.swift:72,77,78`) at
   `UserDefaults(suiteName: "com.bat.app") ?? .standard`.
2. `Keychain.password()`: query new `service`, else legacy literal service;
   on legacy hit call `setPassword(value)` (best-effort) and return value.
   Do not delete the legacy item.

### 4.5 Build, verify, commit, then move the checkout dir LAST

Run §4.6 in `~/sentinel` first; only after green: commit, then rename dir
(moving it earlier invalidates `.build/` and every absolute path):

```bash
git add -A && git commit -m "Rename Sentinel -> BAT (stage 2: source dir, target/binary, strings, prefs/Keychain migration)"
cd /Users/apple && mv sentinel bat && cd ~/bat
rm -rf .build            # path change invalidates the build dir
swift build -c release   # re-verify at the new location (§4.6 quick pass)
```

### 4.6 Verification (all must pass; note `selftest` mutates settings — run `status` first)

```bash
swift build -c release && ls -l .build/release/BAT          # new binary name; no .build/release/Sentinel
.build/release/BAT --help                                   # expect "BAT — …", "bat probe/enroll/…"
.build/release/BAT status                                   # phone/mode preserved from migration (not "(not enrolled)" if enrolled before)
.build/release/BAT selftest                                 # expect all PASS / "SELFTEST: all simulated checks passed"
./build.sh && plutil -lint Resources/Info.plist Resources/com.bat.app.plist BAT.app/Contents/Info.plist
codesign -dv BAT.app 2>&1 | head -3
grep -rnEi 'sentinel' Sources Package.swift build.sh .gitignore Resources
#   expect ONLY: Settings.swift legacy constants (§4.4) + build.sh legacy bootout/rm lines
defaults read com.bat.app | grep -E 'phoneAddress|alarmMode|notifyMethod'   # migrated keys present
./build.sh install                                          # or after dir move: cd ~/bat && ./build.sh install
launchctl print "gui/$(id -u)/com.bat.app" | head -20       # loaded, program = /Applications/BAT.app/Contents/MacOS/BAT
ls ~/Library/LaunchAgents/ | grep -i sentinel               # expect: (nothing)
ls -l ~/Library/Logs/BAT/events.jsonl && tail -3 ~/Library/Logs/BAT/events.jsonl
open /Applications/BAT.app                                  # menu bar shows BAT; Settings window "BAT Settings"; Quit BAT
```

Migration spot-checks (do on a machine/test account with legacy state):
(a) legacy-only defaults (`defaults write com.sentinel.app phoneAddress …`
before upgrade) → after first launch, `status` shows it and
`defaults read com.bat.app` contains it, CLI `enroll` visible to GUI;
(b) legacy-only Keychain item → Settings password field shows the
"stored in Keychain" placeholder without retyping, and
`security find-generic-password -s com.bat.app -a smtp-app-password`
succeeds afterwards; (c) real SMTP test send succeeds with
`EHLO bat.local`; (d) `probe`/`enroll` still work via
`.build/release/BAT` (Gate A/B unchanged functionally).

## 5. Rollback

Migration is copy-not-delete (§3), so rollback is safe at any point:

- **Before commit:** `git restore . && git switch -` (back to `main`);
  `git mv` renames revert with the tree. Nothing persisted was deleted.
- **After commit/dir-move:** `git revert <stage2-commit>` (or reset the
  branch), `mv ~/bat ~/sentinel`, `rm -rf .build`, rebuild old binary.
- **Installed machines:** `launchctl bootout gui/$(id -u)/com.bat.app`,
  `rm ~/Library/LaunchAgents/com.bat.app.plist`, restore the §1 backup
  plist (`com.sentinel.app.plist` and/or Stage-1 `com.bat.app.plist`) to
  `~/Library/LaunchAgents/`, `launchctl bootstrap …` it, reinstall the
  previous app build. Move `~/Library/Logs/BAT/events.jsonl` back to
  `Logs/Sentinel/` if the install script moved it.
- **Data:** old defaults domain, legacy Keychain item, and (unmoved) logs
  are untouched, so the old binary reads its original state; new-domain
  copies are harmless leftovers. Emergency restore if needed:
  `defaults import com.sentinel.app /tmp/<exported>.plist` (re-export
  binary first: `defaults export com.sentinel.app /tmp/x.plist`).
- **Do not** delete the legacy defaults domain or Keychain item until one
  post-Stage-2 release has soaked; that deletion is a separate, later step.

## 6. Risks / open items at execution time

- In-flight fixer edits (Engine/UI/main dirty at snapshot) shift §2 line
  numbers — re-grep (§4.0) is a hard gate; a stale line table must not be
  sed'ed blindly (the §4.2 grep-driven sed is line-number-independent by
  design; the §4.4 hand-edits are not — re-read `Settings.swift`/`Notify.swift`).
- `Bat` vs `BAT` case: APFS is usually case-insensitive, so Stage-1
  `MacOS/Bat` staging "worked"; Stage 2 aligns everything to `BAT` to
  match `CFBundleExecutable` exactly (also fixes `Logs/Bat` → `Logs/BAT`).
- Ad-hoc re-signing after the rename may re-prompt for Bluetooth (TCC) and
  Keychain access — expected on first launch; grant and re-verify.
- If §3.1's explicit-suite recommendation is deferred, accept and document
  the known CLI/GUI defaults split; do not claim CLI enroll reaches the GUI.
