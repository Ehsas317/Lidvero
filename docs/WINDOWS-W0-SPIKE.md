# Lidvero-Windows W0 spike: can Windows answer "is my phone here?"

Status: **executable spike plan, not yet run.** Run it verbatim on the target
Windows 11 laptop + owner's phone. This fills `WINDOWS-MAPPING.md` §1b/§3-R1/§4-W0.
`[verify]` = asserted from SDK knowledge, **not** confirmed on your machine — the
spike exists to replace `[verify]` with evidence. Paste results into §4 below.

macOS baseline being preserved (`Lidvero-design.md` §3, `Detector.swift:31-66`):
one-shot Classic **page to a fixed BD_ADDR**, no inquiry/scan, no service, no
phone app, no pairing dialog, tri-state `FOUND` (page answered / already
connected) / `NOT_FOUND` (genuine timeout only) / `UNKNOWN` (everything else);
UNKNOWN is never absence. Windows has **no documented page-by-address call** —
that gap is the whole question.

## 0. Prerequisites (5 min, once)

- Windows 11 laptop, normally logged in, Bluetooth radio on. Record build:
  `winver` and in PowerShell: `(Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').DisplayVersion`
- Owner's phone (Galaxy S24 in the macOS design; record exact model/OS) **paired
  to the laptop** via Settings → Bluetooth & devices (pairing may be required by
  some candidates — that itself is a result, see §2).
- .NET SDK: `dotnet --list-sdks`. If none: install .NET 8 SDK.
- Phone BD_ADDR (for notes only): Android Settings → About phone → Status
  info → Bluetooth address. iPhone does not display it (see §2.5).

## 1. The question and the decision rule

**Q: On Windows 11, with no app on the phone, can any user-mode, unelevated,
one-shot (non-scanning) API positively confirm BOTH (a) the paired owner's
phone answered _this_ probe, and (b) it did not answer — distinguishing
"beside me" from "out of range / next room" — with every other failure
(radio off, unpaired, denied, error) mapping to UNKNOWN, never NOT_FOUND?**

| Outcome         | Criteria (all on target hardware)                                                                                                                                                                                                               | Decision it forces                                                                                                                                                  |
| --------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **PASS**        | One mechanism: ≥19/20 FOUND in each of {beside+locked, locked+idle 30 min, pocket/bag}; 0/20 FOUND out-of-range and phone-BT-off; every radio-off/unpaired/permission case = UNKNOWN (never NOT_FOUND); no pairing/auth UI ever; result < ~10 s | Windows feasible. Build that mechanism as the primary detector in W1, behind the verbatim tri-state contract.                                                       |
| **CONDITIONAL** | A mechanism proves _presence_ positively but cannot prove _absence_ (e.g. only "already connected" or cached-list hits), or works only with pairing / only when a link is up                                                                    | No primary detector. Owner chooses fallback (§5): companion-app signal model (re-spec) or ship Windows notify/lock-only. Do **not** relabel its failures NOT_FOUND. |
| **NO-GO**       | No mechanism separates beside vs out-of-range, or every positive requires continuous scanning / phone app / pairing prompt / elevation                                                                                                          | Stop Windows port work. Owner picks §5 fallback or defers Windows. Revisit only if the signal model is re-specified.                                                |

**Single PASS/NO-GO rule: PASS iff one no-app, one-shot mechanism positively
identifies the owner's phone present (19/20 beside) and positively absent
(0/20 out-of-range, BT-off ⇒ UNKNOWN not NOT_FOUND), with no pairing UI.**

## 2. Candidate mechanisms — what each can and cannot prove

Constraints for all: user-session, unelevated, no service/driver (mapping R5);
Lidvero rule "no continuous scanning" (`Lidvero-design.md` §2) — a candidate that only
works as a watcher/scanner fails on rule alone unless owner re-specs it.

| #   | Mechanism                                                                                                                                                                                       | Proves present?                                                           | Proves absent?                                                                                                        | Positive ID of _owner's_ phone?                                                                            | Phone app?                                | Permissions / Win11 constraints                                                                                                                                                            |
| --- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------- | ----------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| A   | WinRT RFCOMM connect: `BluetoothDevice.FromBluetoothAddressAsync` `[verify name]` → `GetRfcommServicesAsync()` `[verify]` → `RfcommDeviceService`/`StreamSocket.ConnectAsync` (mapping §1b-A/B) | Yes, if connect succeeds                                                  | Weak: connect failure conflates absent / BT-off / phone refusing / service gone `[verify]`                            | Yes **if** paired device object is the enrolled one — response is bound to that BD_ADDR pairing `[verify]` | No (uses OS Classic stack)                | Needs prior pairing `[verify]`; phone must expose a connectable RFCOMM service (SPP/HFP/…) `[verify on your phone]`; possible pairing/auth UI = automatic fail; SDP+connect ≫ page latency |
| B   | WinRT enumeration / paired-list watcher: `DeviceInformation.FindAllAsync` / `DeviceWatcher` with Bluetooth selector `[verify]`; `BluetoothDevice.ConnectionStatus`                              | Presence in _known-devices tree_ only                                     | **No `[verify]`**: paired devices typically stay listed when out of range — list ≠ radio link. This is Step 3b's test | No: cached entry, any nearby paired device lists identically                                               | No                                        | No extra perm usually; `DeviceInformation.Id` is per-machine/per-pairing (re-enrol per PC) `[verify]`                                                                                      |
| C   | Classic Win32 (`bthprops.h`): `BluetoothFindAllDevices`, `BluetoothGetDeviceInfo`, `BluetoothIsConnected` `[verify still shipped/supported]`                                                    | Connected-link only (`IsConnected`)                                       | No: "not connected" ≠ absent (same as macOS fast-path, `Detector.swift:49-54`)                                        | Yes for the connected link (`szName`/address in `BLUETOOTH_DEVICE_INFO`) `[verify completeness]`           | No                                        | Legacy API; may return cached/incomplete info; radio must be on; `[verify]` on Win11 build                                                                                                 |
| D   | Already-connected shortcut only (subset of A/C): `ConnectionStatus == Connected` / `BluetoothIsConnected`                                                                                       | Yes, when audio/stack already holds a link                                | No — disconnected phone looks identical to absent phone                                                               | Yes (live link to enrolled device)                                                                         | No                                        | Zero new connections; insufficient alone (mapping #11) — fast path only                                                                                                                    |
| E   | BLE advertisement watcher: `BluetoothLEAdvertisementWatcher` (BLE **only**)                                                                                                                     | Proximity hint _iff_ an advert with a stable, recognisable ID is received | No: silence = off OR out-of-range OR randomised address OR not advertising when idle                                  | **Generally no** (see §2.5)                                                                                | No — but then usually no stable ID either | Continuous watching = scanning (rule violation unless re-specced); needs Bluetooth capability declared `[verify per packaging]`                                                            |

**2.5 No-app phone reality (state it plainly):** stock iPhone/Android with no
app installed do **not** emit a stable, identifiable BLE advertisement Lidvero
could match: BLE addresses rotate/resolve privately, advertisements (when
present) carry no owner-stable identifier, and an idle/locked phone often
does not advertise at all `[verify with Step 3c on your phone]`. So E without
an app is, expect, unusable for positive ID — Step 3c either confirms that or
surprises us; either way it is evidence, not assumption. iOS additionally
restricts Classic/RFCOMM from the phone side `[verify]`.

## 3. Procedure (run top to bottom; ~1 hour + 30 min idle trial)

Work in `%USERPROFILE%\w0-spike`. Every step logs timestamped lines to
`w0-log.txt` (Step 3d sets this up first; C# snippets append via `Log()`).

### 3d (setup first). Timestamped evidence log

PowerShell:

```powershell
New-Item -ItemType Directory -Force "$env:USERPROFILE\w0-spike" | Out-Null
Set-Location "$env:USERPROFILE\w0-spike"
Start-Transcript -Path ".\w0-log.txt" -Append
"=== W0 run $(Get-Date -Format o) on $env:COMPUTERNAME ==="
dotnet --list-sdks; [System.Environment]::OSVersion.VersionString
Get-PnpDevice -Class Bluetooth | Format-Table Status, FriendlyName, InstanceId -AutoSize
```

### 3a. List paired/known devices — is the phone visible?

```powershell
Get-PnpDevice | Where-Object { $_.InstanceId -like '*BTHENUM*' -or $_.Class -eq 'Bluetooth' } |
  Format-Table Status, Class, FriendlyName, InstanceId -AutoSize
pnputil /enum-devices /class Bluetooth /connected
```

Expected: paired phone appears as a `BTHENUM\...` device. Record its
`InstanceId` + whether a 12-hex BD_ADDR is recoverable from it `[verify]`.

### 3a-C#. Address-object + connection status (candidates A/D probe)

```powershell
dotnet new console -n W0Classic -f net8.0-windows10.0.19041.0
Set-Location .\W0Classic
dotnet add package Microsoft.Windows.SDK.NET.Ref --version 10.0.19041.37
```

`[verify: adjust TFM/version to `dotnet --list-sdks` + installed SDKs.]`
Edit `Program.cs` (replace `ADDR` with phone BD_ADDR as ulong hex, no colons):

```csharp
using Windows.Devices.Bluetooth;
using Windows.Devices.Bluetooth.Rfcomm;
using Windows.Networking.Sockets;
void Log(string m) { var s = $"[{DateTimeOffset.Now:o}] {m}"; Console.WriteLine(s); File.AppendAllText(@"../w0-log.txt", s + "\n"); }
ulong addr = 0xAABBCCDDEEFF; // <-- phone BD_ADDR
var sw = System.Diagnostics.Stopwatch.StartNew();
try {
    var dev = await BluetoothDevice.FromBluetoothAddressAsync(addr); // [verify name: FromHostBluetoothAddressAsync on newer SDKs]
    Log($"device={(dev == null ? "null" : dev.Name)} status={dev?.ConnectionStatus} t={sw.ElapsedMilliseconds}ms");
    if (dev != null) {
        var svc = await dev.GetRfcommServicesAsync();            // [verify]
        Log($"rfcomm services={svc.Services.Count}");
        foreach (var s in svc.Services) Log($"  svc id={s.DeviceId.Id} name={s.Device.Name}");
        // Optional A-connect test (uncomment, expect possible pairing prompt = FAIL):
        // var rs = await svc.Services.FirstOrDefault()?.GetDeviceSelector(); // pick SPP-like service from log above
    }
} catch (Exception e) { Log($"EX {e.GetType().Name}: {e.Message} t={sw.ElapsedMilliseconds}ms"); }
Log("done");
```

Run: `dotnet run`. Repeat per condition in 3b; record prompt-or-not verbatim.

### 3b. Presence-list behaviour: out-of-range vs phone-BT-off (candidates B/C)

These two must be distinguished — Lidvero can only alarm on _proven_ absence.
For each condition, run **both** 3a-PowerShell and 3a-C# and note whether the
phone stays listed / `ConnectionStatus` changes / any error text changes:

| #   | Condition                                      | Expect if B/C are honest detectors                |
| --- | ---------------------------------------------- | ------------------------------------------------- |
| 1   | Phone beside laptop, locked                    | Listed; status Connected if linked                |
| 2   | Phone in next room / 10 m+ through walls       | Listed? ← key: cached lists usually still show it |
| 3   | Phone out of range (other floor / left in car) | Listed? Status?                                   |
| 4   | Phone beside, Bluetooth OFF on phone           | Listed? Any difference vs #3?                     |
| 5   | Phone beside, airplane mode                    | Same as #4?                                       |
| 6   | Laptop Bluetooth OFF (radio)                   | Must be UNKNOWN-class error, never NOT_FOUND      |

**Reading:** if #2/#3/#4 all still list the phone identically, B proves
nothing about presence — record that; it kills B as a detector (mapping R1).
If #4 differs from #3, note exactly how (status? error? timing?) — that
difference is the only usable absence signal B could offer `[verify]`.

### 3c. BLE advertisement + RSSI usability (candidate E)

```powershell
dotnet new console -n W0Ble -f net8.0-windows10.0.19041.0
Set-Location .\W0Ble; dotnet add package Microsoft.Windows.SDK.NET.Ref --version 10.0.19041.37
```

`Program.cs` — watches 30 s, prints every advertisement (truncate list in log):

```csharp
using Windows.Devices.Bluetooth.Advertisement;
void Log(string m) { var s = $"[{DateTimeOffset.Now:o}] {m}"; Console.WriteLine(s); File.AppendAllText(@"../w0-log.txt", s + "\n"); }
var hits = new Dictionary<ulong, List<short>>();
var w = new BluetoothLEAdvertisementWatcher();
w.Received += (_, e) => {
    var a = e.Advertisement.BluetoothAddress; short r = e.RawSignalStrengthInDBm;
    lock (hits) { if (!hits.TryGetValue(a, out var l)) hits[a] = l = new(); l.Add(r); }
    Log($"adv addr={a:X12} rssi={r} name='{e.Advertisement.LocalName}'");
};
w.Start(); await Task.Delay(30000); w.Stop();
foreach (var (a, l) in hits) Log($"summary addr={a:X12} n={l.Count} rssi min={l.Min()} max={l.Max()} avg={l.Average():0.0}");
Log("done");
```

Run `dotnet run` at each distance: beside (0.5 m), same room (3 m), next room.
**Pass for E (unlikely, §2.5):** same stable address + name every run at
beside, RSSI clearly separating beside vs next-room, and _silence_ reliably
only when BT-off/absent. Rotating addresses or no hits beside = E fails
positive-ID; record it, do not tune around it. RSSI is a hint at best
(`Lidvero-design.md` §3: "information only until testing shows otherwise").

### 3b-matrix. Trial counts before judging (mirror Gate A, `Lidvero-design.md` §9)

Candidates A/D: 20 trials each in {beside+locked, beside+idle-30-min,
pocket/bag, next-room, out-of-range, phone-BT-off, laptop-BT-off}, logging
elapsed + exact exception/HRESULT text. Any pairing prompt at any trial =
note time/conditions; one prompt at lid-close-equivalent time fails A.
Stop `Start-Transcript` at the end (`Stop-Transcript`); keep `w0-log.txt`.

## 4. Result template — paste completed copy back into this file / the issue

Machine: ____ Windows build: ____ Laptop model: ____ Phone model+OS: ____ Date: ____

| Mechanism                   | Positive ID? (owner's phone, not any device) | Proves absent? (beside vs out-of-range separated) | BT-off ⇒ UNKNOWN (never NOT_FOUND)? | Pairing UI? | Latency (median/max) | Needs phone app? | Verdict: usable / hint-only / dead |
| --------------------------- | -------------------------------------------- | ------------------------------------------------- | ----------------------------------- | ----------- | -------------------- | ---------------- | ---------------------------------- |
| A RFCOMM connect            |                                              |                                                   |                                     |             |                      |                  |                                    |
| B Enumeration / paired-list |                                              |                                                   |                                     |             |                      |                  |                                    |
| C Win32 bthprops            |                                              |                                                   |                                     |             |                      |                  |                                    |
| D Already-connected only    |                                              |                                                   |                                     |             |                      |                  |                                    |
| E BLE watcher + RSSI        |                                              |                                                   |                                     |             |                      |                  |                                    |

Evidence log (dated; attach `w0-log.txt` excerpt — conditions 1–6 of §3b,
§3c summaries, trial counts):

```
[YYYY-MM-DDTHH:MM:SS offset] <condition> <mechanism> <result + elapsed + error text>
```

GitHub-issue summary to paste back (one per run):

```text
W0 SPIKE RESULT — <PASS|CONDITIONAL|NO-GO>
Machine/build/phone: <…>
Winning mechanism (if any): <A/B/C/D/E + API names that worked>
Beside FOUND: <n>/20 · idle-30 FOUND: <n>/20 · out-of-range FOUND: <n>/20
Phone-BT-off: <UNKNOWN/NOT_FOUND/other> · Laptop-BT-off: <…>
Pairing prompts seen: <none / details>
Latency median/max: <…>
Log attached: w0-log.txt excerpt below
```

## 5. Recommendation

**If PASS:** build Lidvero-Windows on the winning mechanism only (expected A, with
D as fast-path — `[verify]` by spike), behind the verbatim tri-state/freeze
rules of `WINDOWS-MAPPING.md` §2; re-derive the error→`FOUND/NOT_FOUND/UNKNOWN`
table from the logged HRESULTs/exceptions + elapsed (the ≥90%-elapsed rule
ports, the codes do not). Shell language decided from what the probe needed
(WinRT ⇒ C++/WinRT or .NET/WinUI3 `[verify]`).

**If CONDITIONAL/NO-GO (fallback, needs owner re-spec — do not improvise):**
phone presence via an **optional companion app** on the phone doing a signed
challenge–response (laptop sends nonce, phone proves possession of the
enrolled key over an authenticated channel), with BLE/RSSI demoted to a
coarse hint only. That changes the no-app rule (`Lidvero-design.md` §2) and adds
enrolment/key management — a design decision, not a port detail. Interim
fallback per mapping R1(iii): ship Windows as notify/lock-only with no
auto-detection, clearly labelled as such.

## 6. Out of scope for W0 (deliberately)

No production Windows app code, no tray UI, no settings/secrets store, no
sirens/notify, no packaging/MSIX, no lid/power work (that's W1). Why: W0
answers exactly one question — _does a positive-presence signal exist on
Windows at all?_ Every hour spent on shell/UI before that answer is spent on
an app that may have no detector. Probe code above is throwaway evidence
generation; only its logged API names/errors carry forward into W1.

Skipped: live Windows run (no Windows machine in this environment) — every
API name/behaviour above is `[verify]` until §3 is executed on target hardware.
