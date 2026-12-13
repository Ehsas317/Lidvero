import Foundation
import CryptoKit
import AppKit
import IOKit.ps
import CoreAudio
import Network
import SystemConfiguration
import IOBluetooth
import DiskArbitration

// MARK: - Signals

extension Engine {
    /// Per-type HID input counters (work below session routing, so they
    /// still increment for loginwindow-bound events while locked — unlike
    /// NSEvent global monitors, whose keyDown silently needs Accessibility).
    private func inputCounters() -> [String: UInt64] {
        var out: [String: UInt64] = [:]
        for (name, type) in [("key", CGEventType.keyDown), ("click", CGEventType.leftMouseDown), ("scroll", CGEventType.scrollWheel)] {
            out[name] = UInt64(CGEventSource.counterForEventType(.combinedSessionState, eventType: type))
        }
        return out
    }

    func sampleInputCounters() { handleInputCounters(inputCounters()) }

    /// Any counter increase while the screen is confirmed locked = someone
    /// poking the login screen. Idle starts a check (same gate as lid
    /// peek); mid-episode is log evidence only. 10 s cooldown.
    func handleInputCounters(_ counters: [String: UInt64]) { // internal: selftest drives it
        let prev = lastInputCounters
        lastInputCounters = counters
        guard let prev else { return }
        let poked = counters.contains { (k, v) in v > (prev[k] ?? 0) }
        guard poked, currentLockState() == true else { return }
        guard Date().timeIntervalSince(lastPokeAt) > 10 else { return }
        lastPokeAt = Date()
        switch state {
        case .idle:
            guard settings.checkOnLidOpen, !snoozed else {
                EventLog.log(event: "input_poke_ignored", fields: ["state": state.rawValue])
                return
            }
            EventLog.log(event: "input_poke_check", fields: ["detail": "locked input activity"])
            runCheck(trigger: "input_poke")
        default:
            EventLog.log(checkID: episodeID, event: "input_poke_ignored", fields: ["state": state.rawValue])
        }
    }

    /// Screen-lock push (distributed name, privately defined and forgeable
    /// by any local process): never trusted alone. Schedules a corroborated
    /// re-check — still locked after the delay + CGSession confirms — then
    /// runs the phone check. Lock-with-lid-open is otherwise invisible to
    /// Lidvero until the next trigger.
    func handleScreenLockPush() { // internal: selftest drives it
        guard currentLockState() == true, state == .idle, !snoozed else { return }
        lockCheckWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self, self.currentLockState() == true, self.state == .idle, !self.snoozed else { return }
                EventLog.log(event: "screen_lock_check", fields: ["detail": "still locked after delay"])
                self.runCheck(trigger: "screen_lock")
            }
        }
        lockCheckWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + screenLockCheckDelay, execute: work)
    }

    /// System-clock jumps defeat Lidvero's Date-based maths (snooze, code
    /// expiry, deadlines). Small NTP slews are ignored; a >120 s jump
    /// while locked+idle runs a check, elsewhere it is logged evidence.
    func handleClockChange(now: Date) { // internal: selftest drives it
        defer { lastClockSample = now }
        guard let prev = lastClockSample else { return }
        let delta = abs(now.timeIntervalSince(prev))
        guard delta > 120 else { return }
        EventLog.log(checkID: episodeID, event: "clock_changed", fields: ["deltaSeconds": delta])
        if !snoozed, state == .idle, currentLockState() == true {
            runCheck(trigger: "clock_change")
        }
    }

    // MARK: - Wave A batch 2 signals (audio route, network tuple, paired BT, display)

    struct NetworkTuple: Equatable {
        var iface: String
        var gateway: String
        var subnet: String
        var dhcpServer: String
    }

    private func readNetworkTuple() -> NetworkTuple? {
        networkTupleProvider?() ?? currentNetworkTuple()
    }

    /// Home tuple via SystemConfiguration (permission-free reads): primary
    /// interface + DHCP router/subnet/server. No SSID (Location-gated).
    private func currentNetworkTuple() -> NetworkTuple? {
        guard let store = SCDynamicStoreCreate(nil, "Lidvero" as CFString, nil, nil),
              let global = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any],
              let iface = global["PrimaryInterface"] as? String else { return nil }
        let gateway = global["Router"] as? String ?? ""
        var subnet = ""
        if let ifaceInfo = SCDynamicStoreCopyValue(store, "State:/Network/Interface/\(iface)/IPv4" as CFString) as? [String: Any],
           let masks = ifaceInfo["SubnetMasks"] as? [String], let first = masks.first {
            subnet = first
        }
        // DHCP server is usually the router on home networks; gateway is
        // the stable half of the tuple either way.
        return NetworkTuple(iface: iface, gateway: gateway, subnet: subnet, dhcpServer: gateway)
    }

    /// Owner-present evidence (unlock / phone FOUND): current network is home.
    func learnHomeNetworkTuple() {
        if let tuple = readNetworkTuple() { homeNetworkTuple = tuple }
    }

    /// First tuple sets the baseline. A different tuple while locked at
    /// idle = the Mac's network path changed under lock (dock, VPN, new
    /// Wi-Fi = possible relocation) — check; mid-episode is evidence only.
    /// A change alone never re-baselines (owner-present paths do that).
    func handleNetworkTuple(_ tuple: NetworkTuple?) { // internal: selftest drives it
        guard let tuple else { return }
        if homeNetworkTuple == nil { homeNetworkTuple = tuple; return }
        guard let home = homeNetworkTuple, tuple != home else { return }
        EventLog.log(checkID: episodeID, event: "network_changed", fields: [
            "from": "\(home.iface)/\(home.gateway)", "to": "\(tuple.iface)/\(tuple.gateway)",
        ])
        guard !snoozed, state == .idle, currentLockState() == true else { return }
        guard Date().timeIntervalSince(lastNetworkCheckAt) > 60 else { return }
        lastNetworkCheckAt = Date()
        runCheck(trigger: "network_change")
    }

    func startNetworkMonitor() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.handleNetworkTuple(self.readNetworkTuple())
            }
        }
        monitor.start(queue: DispatchQueue.global(qos: .utility))
        pathMonitor = monitor
        learnHomeNetworkTuple()
    }

    /// CoreAudio route/volume listeners (HAL, permission-free). Output
    /// device switches also re-register the volume/mute listeners.
    func installAudioListeners() {
        let system = AudioObjectID(kAudioObjectSystemObject)
        let selectors: [(String, AudioObjectPropertySelector)] = [
            ("output", kAudioHardwarePropertyDefaultOutputDevice),
            ("input", kAudioHardwarePropertyDefaultInputDevice),
            ("devices", kAudioHardwarePropertyDevices),
        ]
        for (kind, selector) in selectors {
            var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                Task { @MainActor in self?.handleAudioRouteChange(kind: kind) }
            }
            if AudioObjectAddPropertyListenerBlock(system, &addr, DispatchQueue.main, block) == noErr {
                audioListenerBlocks.append(block)
            }
        }
        installVolumeListenersOnDefaultOutput()
    }

    private func installVolumeListenersOnDefaultOutput() {
        for entry in volumeListenerBlocks {
            var addr = AudioObjectPropertyAddress(
                mSelector: entry.kind == "volume" ? kAudioDevicePropertyVolumeScalar : kAudioDevicePropertyMute,
                mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
            AudioObjectRemovePropertyListenerBlock(entry.device, &addr, DispatchQueue.main, entry.block)
        }
        volumeListenerBlocks.removeAll()
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &deviceID) == noErr, deviceID != 0 else { return }
        for (kind, selector) in [("volume", kAudioDevicePropertyVolumeScalar), ("mute", kAudioDevicePropertyMute)] {
            var vAddr = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                Task { @MainActor in self?.handleAudioRouteChange(kind: kind) }
            }
            if AudioObjectAddPropertyListenerBlock(deviceID, &vAddr, DispatchQueue.main, block) == noErr {
                volumeListenerBlocks.append((deviceID, kind, block))
            }
        }
    }

    /// Route/volume/mute change. Locked + idle = hands on the machine
    /// (headphones plugged, volume silenced at the login screen) — check.
    /// Mid-episode is evidence only (siren output re-forcing already runs).
    func handleAudioRouteChange(kind: String) { // internal: selftest drives it
        EventLog.log(checkID: episodeID, event: "audio_route_changed", fields: ["kind": kind])
        if kind == "output", !dryRun { installVolumeListenersOnDefaultOutput() }
        guard !snoozed, state == .idle, currentLockState() == true else { return }
        guard Date().timeIntervalSince(lastAudioCheckAt) > 10,
              Date().timeIntervalSince(lastWakeAt) > 6 else { return }
        lastAudioCheckAt = Date()
        runCheck(trigger: "audio_change")
    }

    func currentPairedBT() -> (paired: Set<String>, connected: Set<String>) {
        var paired: Set<String> = []
        var connected: Set<String> = []
        for device in (IOBluetoothDevice.pairedDevices() ?? []).compactMap({ $0 as? IOBluetoothDevice }) {
            paired.insert(device.addressString)
            if device.isConnected() { connected.insert(device.addressString) }
        }
        return (paired, connected)
    }

    /// New pairing while locked is a strong anomaly (pairing needs the
    /// unlocked Settings UI) — check. Connect/disconnect churn is logged.
    func handlePairedBTSample(paired: Set<String>, connected: Set<String>) { // internal: selftest drives it
        let prevPaired = pairedBaseline
        let prevConnected = connectedBaseline
        pairedBaseline = paired
        connectedBaseline = connected
        guard let prevPaired, let prevConnected else { return }
        let newPaired = paired.subtracting(prevPaired)
        if !newPaired.isEmpty {
            EventLog.log(event: "bt_new_paired", fields: ["count": newPaired.count])
            if !snoozed, state == .idle, currentLockState() == true {
                runCheck(trigger: "bt_pair")
            }
        }
        let dropped = prevConnected.subtracting(connected)
        let joined = connected.subtracting(prevConnected)
        if !dropped.isEmpty || !joined.isEmpty {
            EventLog.log(event: "bt_connected_changed", fields: ["dropped": dropped.count, "joined": joined.count])
        }
    }

    /// Display plugged in while confirmed locked (wake-storm suppressed):
    /// someone physically connected to view/use this Mac — check now.
    func handleDisplayAdded() { // internal: selftest drives it
        guard Date().timeIntervalSince(lastWakeAt) > 6 else { return }
        guard !snoozed, state == .idle, currentLockState() == true else { return }
        runCheck(trigger: "display_added")
    }

    // MARK: - Wave B batch 1 (per-port charger fingerprint, plug push)

    struct PortState: Equatable {
        var active: Bool
        var plugEvents: Int
    }

    /// Per-port USB-C/MagSafe state from IOPort registry entries (public
    /// reads): catches PD-only cables the USB-device probe cannot see.
    func currentPortSnapshot() -> [String: PortState] {
        var out: [String: PortState] = [:]
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOPort"), &iter) == KERN_SUCCESS else { return out }
        defer { IOObjectRelease(iter) }
        while case let entry = IOIteratorNext(iter), entry != 0 {
            var nameBuf = [CChar](repeating: 0, count: 128)
            IORegistryEntryGetName(entry, &nameBuf)
            let name = String(cString: nameBuf)
            let active = (IORegistryEntryCreateCFProperty(entry, "ConnectionActive" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Bool) ?? false
            let plugs = (IORegistryEntryCreateCFProperty(entry, "Plug Event Count" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber)?.intValue ?? 0
            out[name] = PortState(active: active, plugEvents: plugs)
            IOObjectRelease(entry)
        }
        return out
    }

    func currentAdapterSerial() -> String? {
        let battery = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard battery != 0 else { return nil }
        defer { IOObjectRelease(battery) }
        guard let prop = IORegistryEntryCreateCFProperty(battery, "AdapterDetails" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSDictionary,
              let serial = prop["SerialString"] as? String, !serial.isEmpty else { return nil }
        return serial
    }

    /// Owner-present evidence (unlock / phone FOUND): ports + adapter are baseline.
    func learnPortBaseline() {
        portBaseline = portSnapshotProvider?() ?? currentPortSnapshot()
        if let serial = adapterFingerprintProvider?() ?? currentAdapterSerial() {
            adapterBaselineSerial = serial
        }
    }

    /// Per-port diff: cable yank or plug-counter jump while locked =
    /// physical handling — check. Plug-in alone is logged only.
    func handlePortSnapshot(_ snapshot: [String: PortState]) { // internal: selftest drives it
        guard let baseline = portBaseline else { portBaseline = snapshot; return }
        var yanked: String?
        var counterJumped: String?
        for (name, now) in snapshot {
            guard let was = baseline[name] else { continue }
            if was.active && !now.active { yanked = name }
            if now.plugEvents - was.plugEvents >= 2 { counterJumped = name }
            if !was.active && now.active {
                EventLog.log(event: "port_plugged", fields: ["port": name])
            }
        }
        portBaseline = snapshot
        if let yanked {
            EventLog.log(event: "port_unplugged", fields: ["port": yanked])
        } else if let counterJumped {
            EventLog.log(event: "port_plug_event", fields: ["port": counterJumped])
        }
        let tampered = yanked != nil || counterJumped != nil
        guard tampered, !snoozed, state == .idle, currentLockState() == true else { return }
        guard Date().timeIntervalSince(lastPortCheckAt) > 10 else { return }
        lastPortCheckAt = Date()
        runCheck(trigger: yanked != nil ? "port_unplug" : "port_counter")
    }

    /// Adapter identity (serial) diff: a swap while locked means someone
    /// changed chargers on the unattended Mac — check. One event per swap.
    func handleAdapterFingerprint(_ serial: String?) { // internal: selftest drives it
        guard let serial, !serial.isEmpty else { return }
        guard let baseline = adapterBaselineSerial else { adapterBaselineSerial = serial; return }
        guard serial != baseline else { return }
        EventLog.log(event: "adapter_changed", fields: ["from": baseline, "to": serial])
        adapterBaselineSerial = serial
        guard !snoozed, state == .idle, currentLockState() == true else { return }
        guard Date().timeIntervalSince(lastPortCheckAt) > 10 else { return }
        lastPortCheckAt = Date()
        runCheck(trigger: "adapter_change")
    }

    /// Push from IOService matching (USB/HID/block-storage arrival).
    /// Locked + idle = physical interaction — check now (the check's USB
    /// probe classifies next). Wake-storm suppressed by the grace gate.
    func handleDevicePlugged(className: String) { // internal: selftest drives it
        EventLog.log(checkID: episodeID, event: "device_plugged", fields: ["class": className])
        guard !snoozed, state == .idle, currentLockState() == true else { return }
        guard Date().timeIntervalSince(lastPlugCheckAt) > 10,
              Date().timeIntervalSince(lastWakeAt) > 6 else { return }
        lastPlugCheckAt = Date()
        runCheck(trigger: "device_plug")
    }

    // MARK: - Wave B batch 2 (utmpx remote sessions, DiskArbitration, wake forensics)

    struct UtmpxEntry: Equatable {
        var user: String
        var line: String
        var host: String
        var type: Int32
    }

    struct WakeInfo: Equatable {
        var reason: String
        var type: String
        var lastSleep: String
    }

    /// utmpx sweep via dlsym (libSystem): USER_PROCESS entries only.
    /// Offsets verified against utmpx.h on this machine (struct size 640:
    /// user@0 line@260 type@296 host@320). Read-only, world-readable DB.
    private func currentUtmpxEntries() -> [UtmpxEntry] {
        guard let handle = dlopen("/usr/lib/libSystem.B.dylib", RTLD_NOW),
              let setP = dlsym(handle, "setutxent"),
              let getP = dlsym(handle, "getutxent"),
              let endP = dlsym(handle, "endutxent") else { return [] }
        defer { dlclose(handle) }
        typealias VoidFn = @convention(c) () -> Void
        typealias GetFn = @convention(c) () -> UnsafeMutablePointer<UInt8>?
        let setutxent = unsafeBitCast(setP, to: VoidFn.self)
        let getutxent = unsafeBitCast(getP, to: GetFn.self)
        let endutxent = unsafeBitCast(endP, to: VoidFn.self)
        func cString(at ptr: UnsafeMutablePointer<UInt8>, _ offset: Int, _ max: Int) -> String {
            var bytes: [UInt8] = []
            var i = offset
            while i < offset + max, ptr[i] != 0 { bytes.append(ptr[i]); i += 1 }
            return String(decoding: bytes, as: UTF8.self)
        }
        setutxent()
        var out: [UtmpxEntry] = []
        while let entry = getutxent() {
            let type = Int16(bitPattern: UInt16(entry[296]) | UInt16(entry[297]) << 8)
            guard type == 7 else { continue } // USER_PROCESS
            out.append(UtmpxEntry(
                user: cString(at: entry, 0, 256),
                line: cString(at: entry, 260, 32),
                host: cString(at: entry, 320, 256),
                type: Int32(type)))
        }
        endutxent()
        return out
    }

    func sweepUtmpx() { // internal: darwin-notify callback + start() baseline
        handleUtmpxEntries(utmpxProvider?() ?? currentUtmpxEntries())
    }

    /// New remote (ttys + non-empty host) USER_PROCESS entry = an SSH/VNC
    /// style login appeared. Locked + idle = remote access — check.
    /// Local ttys (host empty) never trigger.
    func handleUtmpxEntries(_ entries: [UtmpxEntry]) { // internal: selftest drives it
        let remote = Set(entries
            .filter { $0.type == 7 && $0.line.hasPrefix("ttys") && !$0.host.isEmpty }
            .map { "\($0.user)@\($0.line)|\($0.host)" })
        guard let baseline = remoteSessionsBaseline else { remoteSessionsBaseline = remote; return }
        let newOnes = remote.subtracting(baseline)
        remoteSessionsBaseline = remote
        guard !newOnes.isEmpty else { return }
        EventLog.log(event: "remote_session", fields: ["hosts": newOnes.sorted().joined(separator: ",")])
        guard !snoozed, state == .idle, currentLockState() == true else { return }
        guard Date().timeIntervalSince(lastRemoteCheckAt) > 60 else { return }
        lastRemoteCheckAt = Date()
        runCheck(trigger: "remote_session")
    }

    /// Wake-cause classification from IOPMrootDomain strings (free-form,
    /// version-fragile — classify by substring, raw string logged alongside).
    func classifyWakeReason(_ reason: String) -> String {
        let r = reason.lowercased()
        if r.contains("lid") { return "lid" }
        if r.contains("rtc") { return "rtc" }
        if r.contains("power button") || r.contains("powerbutton") { return "power_button" }
        if r.contains("network") || r.contains("wakeonlan") || r.contains("wol") { return "network" }
        if r.contains("usb") || r.contains("keyboard") || r.contains("trackpad") { return "input_device" }
        if r.contains("useractivity") || r.contains("assertion") { return "user_activity" }
        return "unknown"
    }

    /// Returns the classification when wake info changed since the last
    /// observation (first observation only baselines). Log evidence.
    @discardableResult
    func handleWakeReason(_ info: WakeInfo) -> String? { // internal: selftest drives it
        let prev = lastWakeInfo
        lastWakeInfo = info
        guard let prev, prev != info else { return nil }
        let classification = classifyWakeReason(info.reason)
        EventLog.log(event: "wake_reason", fields: [
            "classification": classification, "reason": info.reason,
            "type": info.type, "lastSleep": info.lastSleep,
        ])
        return classification
    }

    func currentWakeInfo() -> WakeInfo? {
        lid.wakeReasonSnapshot().map { WakeInfo(reason: $0.reason, type: $0.type, lastSleep: $0.lastSleep) }
    }

    /// DiskArbitration appeared callback (main-thread hop from C callback).
    func handleDiskAppeared(info: [String: String]) { // internal: selftest drives it
        EventLog.log(event: "disk_appeared", fields: info)
        guard !snoozed, state == .idle, currentLockState() == true else { return }
        guard Date().timeIntervalSince(lastDiskCheckAt) > 10,
              Date().timeIntervalSince(lastWakeAt) > 6 else { return }
        lastDiskCheckAt = Date()
        runCheck(trigger: "disk_attach")
    }

    func handleDiskDisappeared(info: [String: String]) { // internal: selftest drives it
        EventLog.log(event: "disk_disappeared", fields: info)
    }

    func startDiskArbitration() {
        guard let session = DASessionCreate(kCFAllocatorDefault) else { return }
        daSession = session
        let ref = Unmanaged.passUnretained(self).toOpaque()
        DARegisterDiskAppearedCallback(session, nil, lidveroDiskAppeared, ref)
        DARegisterDiskDisappearedCallback(session, nil, lidveroDiskDisappeared, ref)
        DASessionScheduleWithRunLoop(session, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
    }

    func stopDiskArbitration() {
        guard let session = daSession else { return }
        // Unscheduling ends callback delivery; the +1 session ref from
        // DASessionCreate is process-lifetime by design (single session).
        DASessionUnscheduleFromRunLoop(session, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        daSession = nil
    }
}

/// @convention(c) DiskArbitration appeared handler (captures nothing).
private func lidveroDiskAppeared(_ disk: DADisk?, _ context: UnsafeMutableRawPointer?) {
    guard let disk, let context else { return }
    let engine = Unmanaged<Engine>.fromOpaque(context).takeUnretainedValue()
    guard let rawDesc = DADiskCopyDescription(disk) else { return }
    let desc = rawDesc as NSDictionary
    var info: [String: String] = [:]
    if let v = desc[kDADiskDescriptionMediaBSDNameKey] as? String { info["bsd"] = v }
    if let v = desc[kDADiskDescriptionVolumeNameKey] as? String { info["volume"] = v }
    if let v = desc["DADevicePath" as CFString] as? String { info["path"] = v }
    DispatchQueue.main.async { [weak engine] in engine?.handleDiskAppeared(info: info) }
}

/// @convention(c) DiskArbitration disappeared handler (captures nothing).
private func lidveroDiskDisappeared(_ disk: DADisk?, _ context: UnsafeMutableRawPointer?) {
    guard let context else { return }
    let engine = Unmanaged<Engine>.fromOpaque(context).takeUnretainedValue()
    var info: [String: String] = [:]
    if let disk, let rawDesc = DADiskCopyDescription(disk) {
        let desc = rawDesc as NSDictionary
        if let v = desc[kDADiskDescriptionMediaBSDNameKey] as? String { info["bsd"] = v }
        if let v = desc[kDADiskDescriptionVolumeNameKey] as? String { info["volume"] = v }
    }
    DispatchQueue.main.async { [weak engine] in engine?.handleDiskDisappeared(info: info) }
}
