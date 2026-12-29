# MAC-SIGNALS — every Mac signal Lidvero could use, censused

Synthesis of 6 machine censuses + 6 repo hunts (Dec 2026, this MacBook Pro M1 Pro,
macOS 27.2). Method: read-only probes (ioreg/hidutil/SDK headers) + public
reverse-engineering repos. Permission classes: **NONE** (no TCC, no entitlement) ·
**EXISTING** (rides Lidvero's one-time Bluetooth grant) · **PRIVATE** (undocumented API,
nil-fallback mandatory) · **PROMPT** (rejected by Lidvero's no-new-prompts rule).

Lidvero discipline for every new signal: additive only — a sensor failure degrades to
today's behavior; distributed-notification names corroborate, CGSession/IOKit state
decides; new signals may _check_ or _log_, escalation stays in the existing
check → warning → siren pipeline.

## Already shipped

| Signal                                                    | Route                        | Notes                                                                                                                                            |
| --------------------------------------------------------- | ---------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------ |
| Lid angle `las` (0x20/0x8A, Feature Report 1, LE degrees) | IOHIDManager, validated scan | Peek trigger + spurious-guard refinement + `lidvero lidangle`. Repos: samhenrigold/LidAngleSensor, bordeux/macbook-clamshell-fix, tcsenpai/pybooklid |

## HID sensor hub (VID 0x05AC PID 0x8104, SPU transport)

| Device                                      | Page/Usage              | Measures                                         | Format known?                         | Lidvero use                                                                | Permission                                                             |
| ------------------------------------------- | ----------------------- | ------------------------------------------------ | ------------------------------------- | ---------------------------------------------------------------------- | ---------------------------------------------------------------------- |
| `cma`                                       | 0xFF0C/1, 5B input      | CoreMotion activity (still/moving), SPU-computed | byte4: 1=still 4=moving 2=recent      | **Pickup while locked** — cheapest motion signal, event-driven ~0.4 Hz | NONE (probe needed)                                                    |
| `accel`                                     | 0xFF00/3, 22B           | 3-axis g                                         | i32 LE Q16.16 @6/10/14 ÷65536         | Jolt/lift while awake; gravity-vector deviation                        | NONE per newer repos (olvvier/spank claim sudo — **contested, probe**) |
| `gyro`                                      | 0xFF00/9, 22B           | deg/s                                            | same offsets                          | Rotation/yank grading with accel                                       | same as accel                                                          |
| `als`                                       | 0xFF00/4, 122B          | lux + 5 channels + Kelvin                        | u32×5 @20-39, f32 lux @40, f32 K @69  | Lux spike/plunge corroboration; 0 = shut/bagged                        | NONE                                                                   |
| `als-temp`                                  | 0xFF00/5, 14B           | ALS package temp                                 | unknown                               | —                                                                      | —                                                                      |
| `devmotion6`                                | 0xFF0C/5, 108B          | fused 6-axis attitude (no compass)               | Mac layout unknown                    | redundant if cma+accel work                                            | NONE                                                                   |
| `wakehint`                                  | 0xFF00/255, 1B          | SPU→AP wake hint (guess)                         | unknown                               | wildcard wake trigger — speculative                                    | NONE                                                                   |
| `las` temperature/power siblings (0xFF00/5) | —                       | PMU temp/power service events                    | via IOHIDEventSystem (Stats reader.m) | thermal corroboration only                                             | NONE                                                                   |
| `BTM`                                       | 0xFF00/72, SPMI         | PMU firmware mailbox (2 KB blobs)                | unknown                               | none — don't poll                                                      | —                                                                      |
| Headset buttons                             | 0x000C/1                | PlayPause/Fwd/Rew bits                           | standard HID                          | marginal (person present)                                              | NONE                                                                   |
| Keyboard Backlight                          | 0xFF00/0x0F, PID 0x0343 | brightness feature reps                          | descriptor-defined                    | **output**: flash as visual alarm (gimmick tier); read = ALS proxy     | read NONE / write maybe privileged                                     |
| AirPods devmotion6/accel/gyro               | RemoteHID over BT       | wearer head motion                               | int32LE reports                       | owner-present proxy (Mousepods/airpointer repos)                       | EXISTING (BT)                                                          |

Reference impls: **olvvier/apple-silicon-accelerometer** (canonical formats),
**pirate/mac-hardware-toys** (broadest suite incl. lid magnetic flux raw),
**taigrr/spank** (impact detector STA/LTA+CUSUM, reuse for jolt),
**unixzii/SimRun** (CMMotionManager shim, claims no-root), **Bendable HARDWARE.md**
(lid polling cadence), macmade/IOHIDKit (Swift wrapper), exelban/stats reader.m
(canonical temp/power event-system reader).

## Registry / power ports (all public reads, NONE)

| Signal                                                       | Where                                                                 | Lidvero use                                                                                  |
| ------------------------------------------------------------ | --------------------------------------------------------------------- | ---------------------------------------------------------------------------------------- |
| Per-port USB-C@1-3/MagSafe attach + `Plug Event Count`       | `IOPort` (AppleTCControllerType10/11)                                 | Cable yank on a specific port = grab signal; PD-only cables invisible to USB-device poll |
| Cumulative attach/detach counters                            | `AppleSmartBattery.PortControllerInfo[4]`                             | Tamper-evident: any delta since arm = cable touched even if re-plugged identically       |
| Trusted adapter fingerprint (serial/name/manufacturer/watts) | `AdapterDetails`/`AppleRawAdapterDetails`                             | "_Your_ brick unplugged / foreign brick" vs plain AC loss                                |
| Input power watts + PD role                                  | `PowerDistribution.IPDInputPower`, `FedDetails` (low trust)           | Trickle-vs-real-brick corroboration                                                      |
| Wake/sleep forensics                                         | `IOPMrootDomain`: `Wake Reason`, `Last Sleep Reason`, `SleepWakeUUID` | Wake-source classification; new UUID = real sleep/wake cycle (debounce flaps)            |
| Battery interest notification                                | `AppleSmartBattery` IOGeneralInterest                                 | AC/adapter-change push incl. identity in one callback                                    |
| Thunderbolt switch UID baseline                              | `IOThunderboltSwitchType5` host UIDs                                  | New UID = foreign dock/peer/another Mac                                                  |
| External display HPD                                         | `AppleHDMIPortController`, USB-C `HPDAsserted`                        | Desk-mode false-alarm suppressor                                                         |
| Ambient brightness property                                  | `AppleCLCD2.AmbientBrightness`                                        | Lux-collapse corroboration without HID                                                   |
| SD slot / block storage attach                               | `Port-SD Card@1`, `IOBlockStorageDevice`                              | Data-exfil tamper log                                                                    |
| USB/HID plug push                                            | `IOServiceAddMatchingNotification` (`IOUSBHostDevice`, `IOHIDDevice`) | Instant unknown-device escalate (replaces check-time polling)                            |

Repos: **darrylmorley/whatcable** (9.5k★ — per-port PD identity: PDO lists,
Discover-Identity VDOs, e-marker XID, sub-second notifications — the charger-swap
detector), **whatport** (per-port W in/out + fault counters), **whatbattery**
(deep `AppleSmartBattery` pack fingerprint), dkorunic/iSMC (SMC key tables),
beltex/SMCKit+libsmc, nonpunctual/ezio (scriptable ioreg), kennss/SiliconScope
(sudoless IOReport energy counters + per-chip channel map — work-during-sleep
detection), metaspartan/mactop, ml-energy/zeus (IOReport embed), caseymrm/go-pmset
(assertions introspection), kaeawc/spectra (pmset log history).

## Notifications & session (NONE unless noted)

| Signal                                                                         | Route                                                                                                                                                                                                               | Lidvero use                                                                                                                   |
| ------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------- |
| `com.apple.screenIsLocked` push + immediate CGSession re-read                  | DistributedNotificationCenter (private name, spoofable → corroborate only)                                                                                                                                          | Lock-with-lid-open (Ctrl-Cmd-Q, screensaver password) currently invisible until poll                                      |
| Screensaver didstart/didstop vs lock distinction; `screenLockUIIsShown/Hidden` | Distributed (private names)                                                                                                                                                                                         | Cause of lock; password-delay interval                                                                                    |
| NSWorkspace willSleep / willPowerOff / screensDidSleep/Wake                    | Public                                                                                                                                                                                                              | Pre-sleep journal flush; display-vs-system sleep separation (Lidvero's own lock causes display sleep — must not self-trigger) |
| Session become/resign active, app launch/quit while locked                     | NSWorkspace public                                                                                                                                                                                                  | Console-move/FUS evidence; ARDAgent/sshd-helper launch = remote access                                                    |
| Clock/timezone/locale change trio + libnotify `clock_set`                      | Foundation public + notify.h keys                                                                                                                                                                                   | Time-tamper detected (rollback defeats snooze/code deadlines)                                                             |
| SSH session appearance                                                         | libnotify `com.apple.system.utmpx` → `getutxent()` sweep (public, world-readable)                                                                                                                                   | Remote login while armed+locked — only prompt-free detector                                                               |
| Console user / network entities                                                | SCDynamicStore reads (public)                                                                                                                                                                                       | Who holds console; Location/proxy tamper                                                                                  |
| Power lifecycle messages                                                       | `IORegisterForSystemPower` (CanSystemSleep veto point — observe only)                                                                                                                                               | Sleep-intent/sleep-cancelled evidence; finer than NSWorkspace                                                             |
| Volume mount/unmount richer                                                    | DiskArbitration callbacks (add framework link)                                                                                                                                                                      | Plug evidence with BSD/vendor detail vs NSWorkspace coarse version                                                        |
| Biometry state hash changes                                                    | `LAContext.domainState.biometry.stateHash` poll at checks (public macOS 15+)                                                                                                                                        | Fingerprint enrol/remove or TouchID lockout between checks = tamper breadcrumb                                            |
| Unlock-source attribution (TouchID vs password vs Watch)                       | Unified-log predicates (`APEventTouchIDMatch/NoMatch`, `LWScreenLockAuthentication`, `screensaver_aks`) via child `log stream` — recipes from loginwatcher/danzek annotationis; **redaction/FDA risk, probe first** | Forensics + poke-at-login counting (TouchID failures)                                                                     |

## Radio environment

| Signal                                                                                      | Permission                                      | Lidvero use                                                                    |
| ------------------------------------------------------------------------------------------- | ----------------------------------------------- | -------------------------------------------------------------------------- |
| NWPathMonitor gateway/interface changes + DHCP tuple (router/subnet/DNS) via SCDynamicStore | NONE                                            | Relocation corroboration while locked; home-fingerprint element            |
| Paired-BT connected snapshot diff (`pairedDevices()`/`isConnected()`), new-pair anomaly     | EXISTING (rides paging grant; verify in-bundle) | Secondary presence; pairing-while-locked = strong anomaly                  |
| CWInterface attached props (channel/RSSI/PHY/txRate/security — never SSID)                  | NONE                                            | Fingerprint element, ~free                                                 |
| `bssidDidChange`/`SSIDDidChange` CW events (event-only, never read values)                  | Probably NONE — **unverified on 27.2, probe**   | Roam/relocation trigger                                                    |
| Classic inquiry / BLE scan / SSID reads / Bonjour                                           | PROMPT or throttled/useless                     | **Rejected** (repos: macwifi, BLEUnlock, wifi-unredactor all prompt-gated) |

Repos: toy/blueutil (IOBluetooth enumeration reference), lapfelix/BluetoothConnector,
HsOjo/UnlockerX, fjh658/airportx+get-ssid (prompt-free fingerprint), swicken/gfn-awdl-watcher
(SCDynamicStore watch), rimar/wifi-location-changer (watch half only), mandiant/macos-UnifiedLogs.

## Audio / camera / input / auth / display

| Signal                                               | Route                                                                                                          | Lidvero use                                                                                              |
| ---------------------------------------------------- | -------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------- |
| Default out/in device switches + volume/mute changes | CoreAudio property listeners (HAL already linked)                                                              | Headphone plug / silencing attempt while locked; closes non-sirening blind spot                      |
| Loud-sound trigger                                   | RMS/peak on existing recorder tap (mic opt-in only, siren-gated off)                                           | Corroborator, never sole trigger                                                                     |
| Camera/mic "running somewhere"                       | CMIO/CoreAudio `DeviceIsRunningSomewhere` listeners (OverSight mechanism; **no capture ⇒ no TCC**; probe owed) | Camera live while locked = snooping evidence; Continuity-Camera = phone presence                     |
| Per-type input counters while locked                 | `CGEventSourceCounterForEventType` + seconds-since-last (NONE — fires below session routing)                   | **Login-screen poke detection**; replaces dead `.keyDown` global monitor (needs Accessibility today) |
| HID/USB attach while locked                          | IOService matching notifications (registry route, no open)                                                     | New keyboard plugged at login screen                                                                 |
| Display add/remove/mirror widening                   | Existing `CGDisplayRegisterReconfigurationCallback` (Lidvero handler currently lid-closed-only)                    | Display plugged/mirrored while locked = log/escalate                                                 |
| Screen Sharing session proxy                         | App-launch observer (ARDAgent) — no public session API                                                         | Remote-view evidence, log-only                                                                       |
| TouchID fail count                                   | **No public API** (LAContext own-eval only; authd has no macOS 27 binary/notifications found)                  | Nearest: input counters + log-predicate probe (loginwatcher)                                         |

Repos: objective-see/OverSight (canonical), fellowgeek/in-meeting (modern Swift observers),
FaisalFehad/Guard (poll+SIGSTOP escalation — Lidvero-inappropriate aggression, note only),
RamanaRaj7/loginwatcher (TouchID/pass failure counters via log stream),
Ebullioscopic/Atoll LockScreenManager (screensaver≠lock, 2 Hz CGSession poll fallback),
Studnicky/yamete (USB attach notification pattern).

## Frameworks verdicts

- **SensorKit / CoreMotion**: `API_UNAVAILABLE(macos)` — dead end, confirmed in SDK.
- **IOHIDEventSystem streaming**: private client only; raw IOHIDManager reports are the route.
- **IOReport**: energy counters + AOP report-count heartbeats (accel/gyro/ALS counts = handled-device
  heartbeat); 64-bit magic channel IDs, brittle — probe-only (SiliconScope channel map helps).
- **CoreDisplay SPI**: `Display_GetAmbientBrightnessInNits` + illuminance keys in `.tbd` — cheapest
  lux read if signatures probe clean.
- **SMC**: ASi `AppleSMCKeysEndpoint`/`AppleSMCClient` present; read-only third-party pattern
  (SMCKit/iSMC); ALS/fan/temp keys exist; writes never. Nil-fallback per key.
- **OSLog system store**: admin-gated + redacted — no log-tapping shortcuts (child `log stream`
  inherits redaction; loginwatcher predicates need on-device verification).

## Display/power private routes (repo hunt)

| Repo                                 | Signal                                                                       | Route                                                          | Lidvero note                                                                                                                        |
| ------------------------------------ | ---------------------------------------------------------------------------- | -------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------- |
| Lakr233/Sentry (349★ Swift)          | SkyLight session dict + clamshell + power/network poll → record + alarm      | CGSession / IOPMrootDomain                                     | Closest existing anti-theft blueprint; Lidvero already covers its triggers natively                                                 |
| didriksg/Crisp (2.7k★ Swift)         | Live panel brightness via dlsym `_DisplayServices_GetBrightness`             | DisplayServices private                                        | macOS 26: CoreDisplay brightness is stale (pinned 1.0); DisplayServices is the only live route — display-on telemetry candidate |
| anoyah/SleepGuard + dreness/powerlog | Wake-source forensics                                                        | `pmset -g log/assertions` parsing (no sleep-reason API exists) | Only route to wake cause; Lidvero's journal is richer — borrow the timeline format                                                  |
| caseymrm/go-pmset                    | `IOPMCopyAssertionsStatus` structured                                        | IOPM                                                           | Enumerate who blocks sleep/display-sleep                                                                                        |
| alin23/mac-utils `ALS.swift`         | Ambient lux via IOHIDServiceClientCopyEvent (evt 12) / `CurrentLux` registry | ALS                                                            | Second ALS read route besides HID `als`                                                                                         |
| SlimHUD / lowlight / KeyboardManager | Kb-backlight level/duty                                                      | IORegistry `KeyboardBacklightBrightness`                       | Hands-on-keys proxy in darkness                                                                                                 |
| qiuosier/SleepTight                  | IOPMrootDomain sleep/wake tap                                                | launchd scripts                                                | Template only                                                                                                                   |

Negatives: no AirPlay display-session observers exist; MonitorControl/BetterDisplay
verified DDC/CGDisplay only.

## Implementation roadmap (waves)

- **Wave A — public, prompt-free, S effort each**: CGEventSource poke counters ·
  `screenIsLocked` push+CGSession corroboration · NSWorkspace willSleep/screens/poweroff trio ·
  clock/timezone tamper trio · widen CGDisplay callback · CoreAudio device/volume listeners ·
  NWPathMonitor+DHCP tuple · paired-BT snapshot diff · Settings toggles per signal (default-off
  for noisy ones) + dashboard sensor rows + Log cards. — **SHIPPED**
- **Wave B — registry public reads**: per-port IOPort state + plug counters · adapter fingerprint ·
  IOServiceAddMatchingNotification (USB/HID/block/TB) push · utmpx SSH watch · DiskArbitration ·
  wake-reason forensics. — **SHIPPED**
- **Wave C — private probes (spike each on this machine first)**: `cma` still→moving semantics ·
  accel/gyro wake-without-root + format verify · ALS lux decode · CMIO `gone` readability ·
  CoreDisplay ambient SPI · SMC read-only ALS · log-predicate visibility (TouchID counters). —
  **cma / accel / gyro / als / CMIO SHIPPED** (verified below); CoreDisplay ambient SPI,
  SMC ALS and log-predicate visibility remain open.
- **Wave D — creative outputs**: knock-to-disarm gesture (spank patterns, owner-only calibration) ·
  keyboard-backlight flash alarm channel · fan-rise output · MagSafe-LED state mirroring.
  (Evaluate desirability carefully — Lidvero alarm must stay unlock-stoppable.)
  — **dashboard sensor panel + per-signal switches SHIPPED**; the output ideas remain open.
- **Rejected**: SSID/BSSID reads, BLE/inquiry scans, Bonjour, CoreLocation, CGEventTap,
  Input-Monitoring HID opens, SensorKit/CoreMotion, IOReport-as-foundation.

## Wave C — verified on this machine (2026-12-13)

Live probes (Swift + IOHIDManager / CMIO), MacBookPro18,1, macOS 27.2.1:

| Signal             | Verified                                                                                                                                                                                                                                                                | Lidvero wiring                                                                                                                                                                             |
| ------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `cma` (0xFF0C/1)   | streams **without root**, 16 reports/12 s. 5 bytes; type `0x03` carries the state in byte 4 (1 still, 2 recently moved, 4 moving now); type `0x02` carries a counter, **not** a state; type `0x50` = motion-start                                                       | still→moving while locked+idle → phone check; the first sample only baselines                                                                                                          |
| `accel` (0xFF00/3) | needs the SPU wake props (0 reports before, **201 after**). 22 bytes, i32 LE @6/10/14 ÷65536 → g                                                                                                                                                                        | rest reading (0.008, −0.011, −1.005), \|a\| = 1.0057 g. \|a\|−1 > 0.30 g, or two consecutive > 0.15 g hits → check                                                                     |
| `gyro` (0xFF00/9)  | same wake props (**201 reports**), same layout → deg/s. Noise floor 0.58 deg/s                                                                                                                                                                                          | spin > 40 deg/s → check                                                                                                                                                                |
| `als` (0xFF00/4)   | same wake props (**40 reports**), 122 bytes, u32×5 @20-39, f32 lux @40, f32 K @69. Desk: 56.17 lux, 3978 K                                                                                                                                                              | lit (≥20) → dark (≤2) while locked → check ("covered/bagged")                                                                                                                          |
| SPU wake props     | `AppleSPUHIDDriver`: `SensorPropertyReportingState=1`, `SensorPropertyPowerState=1`, `ReportInterval=20000`                                                                                                                                                             | previous values are captured and restored on stop                                                                                                                                      |
| CMIO               | `kCMIOHardwarePropertyDevices` is an array of **4-byte device IDs** — read the size first and read **exactly** that many bytes (over-reading crashes the process). This Mac exposes ONE device: ID 34, transport `bltn` (built-in mic), `gone=0 goin=0`, UID 47B4B64B-… | `gone && !goin` = another app has the mic open → check. **No camera device is exposed by CMIO on this macOS**, so the camera row reads "Unavailable" instead of pretending to watch it |

New signals are **check-only**: locked + idle + not snoozed → phone check; mid-episode
events are evidence only. All of them sit behind per-signal switches
(`Settings → Extra Mac sensors`), off by default; the shipped Wave-A/B watches stay on.

## Risks

- Private formats drift per macOS/chip — SiliconScope documents macOS 27 IOReport removals;
  every Wave C item needs the nil-fallback discipline shipped with `las`.
- Sensor contention: two pollers starve HID reads (lid-angle gotcha) — one owner per device.
- Distributed-notification names are forgeable by any local process — corroborate-or-ignore only.
- False-positive budget: new signals _check_ first; only lock-confirmed + phone-absent escalates,
  preserving the warning grace that makes Lidvero livable.
