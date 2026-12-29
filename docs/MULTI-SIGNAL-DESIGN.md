# MULTI-SIGNAL-DESIGN — "is the phone nearby?" corroborating signals

Status: **implemented and wired** — `Sources/Lidvero/PresenceSignals.swift` (probes +
fusion) + 3 settings keys in `Settings.swift` + the Engine check path
(`Engine.performCheck`: probes run off the main thread inside the existing check,
only when enabled, then `fuse(...)` decides the final verdict). Bluetooth Classic
paging stays the **primary** signal; LAN and USB are corroborating only, so a
Bluetooth miss does not by itself become a false theft alarm.

**Live evidence (2026-12-12, owner's S24 physically connected over USB):** the
IOKit USB probe detected the attached Samsung device and, as designed, upgraded a
simulated Bluetooth miss to FOUND during the selftest — which is exactly how the
probe was caught polluting an unrelated test. The LAN probe returned false for the
S24's Wi-Fi IP `172.16.194.188` because **Android does not answer ICMP echo** —
so the LAN probe is not usable with this phone as configured today (the owner's
S24 also has no stable, known IP; DHCP changes it). Both probes remain OFF by
default in the owner's real settings (`com.lidvero.app`: `lanProbeEnabled=0`,
`usbProbeEnabled=0`).

Goal: more independent ways to know the phone is nearby. No accounts, no location,
no continuous Bluetooth scanning, no new permissions, no new dependencies.

---

## 1. Signal table

| Signal                                                            | What it proves                                                                                                                                                                 | False-positive risk                                                                                                                                                                                                                                                          | False-negative risk                                                                                                                                                                                                                                   | Cost                                                                                                                                                     | Privacy                                                                                                                                                              |
| ----------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **Bluetooth Classic page** (primary, existing `Detector.swift`)   | The paired phone answered an L2CAP/SDP page by its known address — the phone's Bluetooth radio responded in range. Tri-state FOUND/NOT_FOUND/UNKNOWN.                          | Very low: answer is cryptographically tied to the paired device address; only the real phone answers.                                                                                                                                                                        | Medium: Bluetooth off/asleep on the phone, page timeout, controller busy, permission hiccups (→ UNKNOWN), interference. This is the gap the other signals cover.                                                                                      | One page per attempt/retry (seconds).                                                                                                                    | No data leaves the Mac; address is the user's own enrolled phone.                                                                                                    |
| **LAN ICMP echo** (`PresenceSignals.phonePresentOnLAN`)           | _Something_ at a known IP answered one ICMPv4 echo on the Mac's current local network within the timeout.                                                                      | Low–medium: proves the **IP** answers, not that the phone owns it today — DHCP reassigns IPs, so a stale learned IP may now belong to another device (router, TV, laptop). If the Mac is stolen but still on the owner's Wi-Fi, a phone left at home still answers (see §5). | Medium–high: phone off the home Wi-Fi / on cellular, Wi-Fi sleep & power-save drops ICMP, IP changed (DHCP lease, left-and-rejoined network), ICMP filtered by AP client isolation.                                                                   | 1 ICMP echo per known IP, sent in parallel; whole probe bounded by the `timeout` budget (default 1 s, hard cap 5 s). Milliseconds of CPU, no subprocess. | No sweep, no port scan, no DNS (IPv4 literals only — nothing resolved, nothing looked up). Packets go only to IP literals the user configured. Nothing logs the IPs. |
| **USB attached** (`PresenceSignals.usbPhoneAttached`)             | A phone-class USB device is plugged into this Mac **right now** (registry entry exists).                                                                                       | Low: requires physical attachment to this Mac. Residual: a non-phone gadget matching the rule — any Samsung/Google-vendor USB device, or any device whose name says iPhone/iPad/Android. Apple-vendor alone does not count (keyboards/mice excluded).                        | High when unplugged: proves nothing when the phone is merely nearby on the desk. Some Android brands (Xiaomi, OnePlus, …) are missed unless their name contains "Android". Phones enumerating behind some hubs/docks may not appear as `IOUSBDevice`. | One read-only IOKit registry walk, typically milliseconds; caller hard-capped at 0.5 s. No device I/O.                                                   | Local registry reads only. No device is opened, talked to, or inspected beyond vendor/product strings.                                                               |
| **Last-seen learning** (`notePhoneSeen` / `secondsSinceLastSeen`) | The phone _was_ confirmed present at that timestamp (by BT or a corroborating positive). **Not** evidence about right now — recency bookkeeping only, not consulted by `fuse`. | n/a (a timestamp, not a presence claim).                                                                                                                                                                                                                                     | n/a.                                                                                                                                                                                                                                                  | One UserDefaults write per confirmed sighting; one read (then cached in memory). No timers.                                                              | One timestamp (`phoneLastSeenAt`) in the app's existing defaults suite. Survives relaunch; never leaves the Mac.                                                     |

---

## 2. Frozen API (parent calls exactly this from `Engine.swift`)

```swift
enum PresenceSignals {
    static func phonePresentOnLAN(knownIPs: [String], timeout: TimeInterval = 1.0) -> Bool
    static func usbPhoneAttached() -> Bool
    static func notePhoneSeen()
    static var secondsSinceLastSeen: Double?   // nil = never seen
    static func fuse(bluetoothFound: Bool, bluetoothUnknown: Bool,
                     lanPresent: Bool, usbPresent: Bool) -> CheckResult
}
```

`CheckResult` is the existing tri-state in `Detector.swift` (`.found` / `.notFound` / `.unknown`).

Suggested Engine wiring (not done here — parent owns `Engine.swift`):

1. After the Bluetooth check, **only if the per-signal setting is enabled** and the
   caller is off the main thread (the existing check path already is): parse
   `settings.lanKnownIPs` (comma-split, trim) → `lanPresent = phonePresentOnLAN(...)`;
   `usbPresent = usbPhoneAttached()`. Disabled signal ⇒ pass `false` (exactly the
   "all probes failing" rows of §3, i.e. Bluetooth verdict unchanged).
2. `final = PresenceSignals.fuse(bluetoothFound: bt == .found, bluetoothUnknown: bt == .unknown, lanPresent:…, usbPresent:…)`.
3. If `final == .found`, call `PresenceSignals.notePhoneSeen()` (opportunistic learning).

---

## 3. Fusion rule and exact table

**Rule:** any positive corroborating signal upgrades both NOT_FOUND and UNKNOWN to
FOUND ("phone is nearby but BT failed"). With no corroborating positive, Bluetooth's
verdict passes through unchanged (UNKNOWN stays UNKNOWN; NOT_FOUND stays NOT_FOUND).

`bluetoothFound`/`bluetoothUnknown` encode the BT tri-state (both false = NOT_FOUND).
`anyCorroborating = lanPresent || usbPresent`.

| BT verdict | lan | usb | anyCorroborating | → Final   |
| ---------- | --- | --- | ---------------- | --------- |
| FOUND      | –   | –   | –                | **FOUND** |
| NOT_FOUND  | F   | F   | F                | NOT_FOUND |
| NOT_FOUND  | T   | F   | T                | **FOUND** |
| NOT_FOUND  | F   | T   | T                | **FOUND** |
| NOT_FOUND  | T   | T   | T                | **FOUND** |
| UNKNOWN    | F   | F   | F                | UNKNOWN   |
| UNKNOWN    | T   | F   | T                | **FOUND** |
| UNKNOWN    | F   | T   | T                | **FOUND** |
| UNKNOWN    | T   | T   | T                | **FOUND** |

Full 16-row truth table (`F`=bluetoothFound, `U`=bluetoothUnknown, `L`=lanPresent, `B`=usbPresent):

| F   | U   | L   | B   | →                                                                           |
| --- | --- | --- | --- | --------------------------------------------------------------------------- |
| T   | F   | F   | F   | FOUND                                                                       |
| T   | F   | T   | F   | FOUND                                                                       |
| T   | F   | F   | T   | FOUND                                                                       |
| T   | F   | T   | T   | FOUND                                                                       |
| F   | T   | F   | F   | UNKNOWN                                                                     |
| F   | T   | T   | F   | FOUND                                                                       |
| F   | T   | F   | T   | FOUND                                                                       |
| F   | T   | T   | T   | FOUND                                                                       |
| F   | F   | F   | F   | NOT_FOUND                                                                   |
| F   | F   | T   | F   | FOUND                                                                       |
| F   | F   | F   | T   | FOUND                                                                       |
| F   | F   | T   | T   | FOUND                                                                       |
| T   | T   | *   | *   | FOUND (contradictory input; FOUND wins — unreachable from a real tri-state) |

---

## 4. Detection methods chosen, and why

### LAN — Darwin ICMP ping socket (`SOCK_DGRAM`/`IPPROTO_ICMP`), no subprocess

- **Chosen:** one datagram-ICMP socket per supplied IP, `connect()`ed to that IP,
  one Echo Request (type 8, id/seq chosen per probe, 8-byte payload), then `poll()`
  until the deadline. A reply counts only if source (via `connect` filtering),
  ICMP type/code, id/sequence **and checksum** all match. Easiest reliable
  primitive on macOS without new dependencies — it is the same unprivileged
  mechanism `/sbin/ping` itself uses on macOS, minus the process.
- **Rejected — Network framework `NWConnection`:** it exposes TCP/UDP(/QUIC) only;
  there is no ICMP API to call.
- **Rejected — raw socket (`SOCK_RAW`/`IPPROTO_ICMP`):** requires root
  (`EPERM` for an unprivileged user on macOS; verified locally). Lidvero runs unprivileged.
- **Rejected — `/sbin/ping` subprocess:** unnecessary once the ping socket works;
  would add process spawn/teardown per probe, output plumbing, and IP-in-argv
  exposure for no benefit. (If a future macOS locks ping sockets down, the
  fallback is `ping -c 1 -o -W <ms> -t <s> <ip>` per IP with a hard kill deadline —
  argv-array only, validated literals only, never logged.)
- Input hygiene: dotted-quad IPv4 literals only (validated with `inet_pton`),
  trimmed, deduped. Hostnames are rejected (no DNS lookups — no destinations
  beyond what the user typed), IPv6 literals are ignored (documented shortcut;
  upgrade only if the LAN goes IPv6-only), and unspecified/broadcast/multicast
  addresses are dropped. Empty or all-invalid list ⇒ `false`, zero packets.
- Budget: `timeout` is the **total** budget (all IPs probe in parallel), hard-capped
  at 5 s; `timeout <= 0` ⇒ `false` immediately. Socket errors, send failures and
  timeouts all ⇒ `false`.

### USB — IOKit registry enumeration, no subprocess

- **Chosen:** `IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBDevice"))`
  (matches `IOUSBHostDevice` entries on Apple Silicon and `IOUSBDevice` on Intel),
  reading `idVendor` plus `USB Product Name` / `kUSBProductString` /
  `USB Vendor Name` / `kUSBVendorString` and the registry entry name. Match:
  name contains `iphone`/`ipad`/`android` (any vendor), **or** vendor is Samsung
  `0x04E8` / Google `0x18D1`. Apple `0x05AC` alone is deliberately _not_ enough —
  Apple keyboards, mice and trackpads share that vendor and are not phones;
  a real iPhone/iPad matches via its product name. Iterators/entries are released
  on every path; iterator exhaustion ⇒ `false`.
- **Rejected — `system_profiler SPUSBDataType`:** subprocess + text parsing;
  slower (seconds-class), brittle formatting, easy to break across OS versions.
  The registry gives typed ints/strings directly.
- **Rejected — `IOUSBHost` framework enumeration:** would need a new linked
  framework in `Package.swift` (outside this change's owned paths) for the same data.
- **Bounding:** the walk runs on a global queue; the caller waits at most 0.5 s,
  then gets `false` (fail safe). The walk itself is a local registry read —
  normally milliseconds — and opens no device, so no privileges are needed.
  (Still synchronous: prefer calling off the main thread.)

### Learning — timestamp, memory + UserDefaults

`notePhoneSeen()` stamps `Date()` into memory and into Lidvero's existing defaults
suite under `phoneLastSeenAt` (reference-date double, the same pattern as
`snoozedUntil`). `secondsSinceLastSeen` lazily loads that value once, caches it
in memory, and returns `max(0, now − then)`; never-seen or zero/corrupt stored
values ⇒ `nil`, and a future stored timestamp clamps to `0` (never negative).
No timers, no background work.

---

## 5. Known limits (owner-visible)

- **USB requires a cable.** It proves "plugged into this Mac now" and nothing about
  a phone merely in the same room. Most sightings will be BT/LAN.
- **LAN requires the same Wi-Fi and a learned, still-valid IP.** The phone must be
  on the LAN the Mac is currently on, at one of the configured IPs. IP changes when
  the phone leaves/rejoins Wi-Fi, after DHCP lease changes, or on a new network —
  a stale IP both misses the phone and may ping somebody else's device (§1).
  Configure every plausible address (e.g. home + office leases).
- **A phone on the same Wi-Fi as a stolen Mac may still answer.** If the Mac is
  taken somewhere still on the owner's LAN (or the thief is on it), LAN-USB positives
  can suppress the alarm — the fusion rule trusts "on this LAN / plugged into me"
  as "nearby". Since probes use RFC1918/private IPs, a Mac taken _off_ the LAN
  cannot reach them, but the owner should understand the tradeoff: every corroborating
  positive trades a possible false alarm (BT flakiness) for a possible missed alarm
  (phone left behind on the same LAN / plugged in). Keep both probes OFF unless the
  BT false-alarm rate actually demands them.
- **ICMP is best-effort:** Wi-Fi power-save, AP client isolation, ICMP filtering and
  sleepy phones can drop echoes that a real page/connection would survive.
- **Measured on the owner's S24 (2026-12-12): the phone does not answer ICMP.**
  From the Mac (same `/20` Wi-Fi, `172.16.193.219` → phone `172.16.194.188`):
  `ping -c 3` → 100% packet loss, and the address never entered the ARP cache. So
  the LAN probe cannot corroborate _this_ phone today — Android commonly drops
  echo requests. The probe stays available (it is one line of owner config), but
  for the S24 it is not a usable signal unless the phone is found to answer ICMP.
  The USB probe, by contrast, was verified to work on the real device.
- **USB vendor list is intentionally short:** Apple (name-gated), Samsung, Google,
  plus the Android/iPhone/iPad name match. Other Android brands whose product name
  is a bare model number (no "Android" string) will be missed; extend `isPhoneUSBEntry`
  only with observed devices, not guesses.

---

## 6. Settings (defaults: everything OFF)

| Key               | Type   | Default | Meaning                                                                                                                                                      |
| ----------------- | ------ | ------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `lanProbeEnabled` | Bool   | `false` | Master switch for the LAN probe. Off ⇒ Engine passes `lanPresent = false` and no packets are ever sent.                                                      |
| `lanKnownIPs`     | String | `""`    | Comma-separated phone IPs, e.g. `"192.168.1.42,192.168.1.43"`. Empty ⇒ probe returns `false` immediately. Stored as a string so no array encoding is needed. |
| `usbProbeEnabled` | Bool   | `false` | Master switch for the USB probe. Off ⇒ no registry walk.                                                                                                     |

All three follow the existing one-line UserDefaults pattern in `Settings.swift`
(`BATSettings.lanProbeEnabled` / `.lanKnownIPs` / `.usbProbeEnabled`) and were added
to the copy-if-absent legacy-migration list in `migrateIfNeeded()` alongside the
existing keys. Recommended default posture: **both probes OFF**, enabled per-signal
only after observing real Bluetooth false alarms (§5 tradeoff).

---

## 7. Privacy / safety guarantees (what each probe does and does not do)

**Does:** LAN — one ICMPv4 echo to each user-supplied IPv4 literal, wait ≤ budget.
USB — read-only local registry enumeration. Learning — store one timestamp locally.

**Does not:** sweep any subnet; scan any port; resolve any hostname; contact any
host beyond the user's configured IPs; open any USB device; spawn any subprocess;
poll continuously or in the background (probes run only inside a caller-initiated
check — there are no timers in `PresenceSignals.swift`); track location; use any
account; need any new permission/entitlement; log IPs, device names, or serials
(probe failures are silent `false`/`nil`).

**Failure mode:** every error path — socket create/connect/send failure, poll
error/timeout, iterator failure, missing properties, missing/corrupt timestamp —
returns `false`/`nil`. A probe can never crash the check, hang past its budget
(LAN: caller's `timeout`, capped 5 s; USB: 0.5 s), or claim the phone is present
without a matching positive reply/registry entry.

---

## 8. Verification

- `swift build --scratch-path .build-presence` in `/Users/apple/lidvero` (concurrent
  parent edits to other files may transiently break the whole build; the three
  owned files compile clean — see the implementer's report for the exact result).
- Behavioural harness (temporary, outside the repo) linking the real
  `PresenceSignals.swift` + `Settings.swift`: LAN true for `127.0.0.1`, false and
  prompt for unroutable/invalid/broadcast inputs and empty list; USB true with a
  Samsung phone attached (vendor `0x04E8`, product `SAMSUNG_Android`); last-seen
  round-trip and `nil` before first sighting; `fuse` checked against the full
  table in §3.
