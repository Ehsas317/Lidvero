import Foundation
import IOKit
import IOKit.pwr_mgt
import IOKit.hid
import CoreGraphics

/// Lid state + clamshell-sleep hold (spec §4).
///
/// Primary mechanism: `pmset -a disablesleep 1` (kernel sleep kill-switch,
/// verified via the `SleepDisabled` registry property) behind a one-time
/// sudoers rule — the Insomnia/AlwaysOn pattern (MIT). Selector 12
/// (`IOConnectCallScalarMethod(powerManagement, 12, ...)`) is kept only as a
/// no-root best effort: on macOS 27 it reports success while the Mac still
/// sleeps, and `AppleClamshellCausesSleep` is not a reliable oracle for it.
final class LidController {
    private let powerManagement: io_connect_t
    private let rootDomain: io_service_t
    private var notifyPort: IONotificationPortRef?
    private var notifyObject: io_object_t = 0
    private(set) var holdActive = false

    var onLidClosed: (() -> Void)?
    /// Fired when the 30 s reassert can no longer verify the pmset bit
    /// (rule revoked / foreign clear): Engine must drop its armed belief.
    var onHoldLost: (() -> Void)?
    var onLidOpened: (() -> Void)?
    var onExternalDisplayRemovedWhileClosed: (() -> Void)?
    var onDisplayAdded: (() -> Void)?

    private var lastClosed: Bool?
    private var pollTimer: Timer?
    private var displayCallback: CGDisplayReconfigurationCallBack?
    var onDevicePlugged: ((String) -> Void)?
    private var plugIterators: [io_iterator_t] = []
    private var lidStateReadFailureLogged = false
    // Lid-angle HID sensor (undocumented; additive peek signal only).
    private var lidAngleManager: IOHIDManager?
    private var lidAngleDevice: IOHIDDevice?
    private let lidAngleLock = NSLock()
    /// Last successful HID read, updated by every successful
    /// `lidAngleDegrees()` read; served by `cachedLidAngle(maxAge:)`
    /// so dashboard refreshes never block on the HID lock.
    private var lastLidAngleRead: (value: Int, at: Date)?
    private var stopped = false

    init(reconcileOwnedHold: Bool = true) {
        powerManagement = IOPMFindPowerManagement(kIOMainPortDefault)
        rootDomain = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        // Read-only/transient instances (status, selftest engines) pass
        // false: construction must never clear a live instance's hold.
        if reconcileOwnedHold { reconcileOwnedPmsetHold() }
    }

    deinit {
        stopObserving()
        if notifyObject != 0 { IOObjectRelease(notifyObject) }
        if let port = notifyPort { IONotificationPortDestroy(port) }
        if rootDomain != 0 { IOObjectRelease(rootDomain) }
        if powerManagement != 0 { IOObjectRelease(powerManagement) }
    }

    // MARK: Registry properties

    /// Tri-state lid read: nil = property unreadable (unknown, never
    /// silently "open"). Debounce delivery uses this so an unreadable
    /// registry can never fabricate a lid-open event.
    func lidClosedIfKnown() -> Bool? {
        guard let prop = IORegistryEntryCreateCFProperty(rootDomain, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0) else {
            if !lidStateReadFailureLogged {
                lidStateReadFailureLogged = true
                EventLog.log(event: "lid_state_read_failed", fields: ["property": "AppleClamshellState"])
            }
            return nil
        }
        lidStateReadFailureLogged = false
        return (prop.takeRetainedValue() as? Bool) == true
    }

    /// Documented: unreadable lid state is treated as open (false) for
    /// steady-state queries; event delivery uses `lidClosedIfKnown()`.
    func lidClosed() -> Bool { lidClosedIfKnown() ?? false }

    struct WakeReasonSnapshot {
        var reason: String
        var type: String
        var lastSleep: String
    }

    /// Wake/sleep forensic strings from IOPMrootDomain (free-form Apple
    /// strings, version-fragile — Engine classifies by substring).
    func wakeReasonSnapshot() -> WakeReasonSnapshot? {
        func prop(_ key: String) -> String {
            (IORegistryEntryCreateCFProperty(rootDomain, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String) ?? ""
        }
        let reason = prop("Wake Reason")
        guard !reason.isEmpty else { return nil }
        return WakeReasonSnapshot(reason: reason, type: prop("Wake Type"), lastSleep: prop("Last Sleep Reason"))
    }

    /// Lid angle in degrees (0 = shut, ~130 = fully open) from the hinge
    /// magnetometer HID device (VID 0x05AC, PID 0x8104, page 0x20 usage
    /// 0x8A; Feature Report 1 = little-endian degrees at bytes 1-2).
    /// Undocumented format reverse-engineered by LidAngleSensor/pybooklid;
    /// nil on any failure — callers must treat nil as "no sensor" and fall
    /// back to the binary clamshell state. Serialized: concurrent readers
    /// starve each other, so one poller at a time under this lock.
    func lidAngleDegrees() -> Int? {
        lidAngleLock.lock(); defer { lidAngleLock.unlock() }
        if lidAngleDevice == nil { openLidAngleDeviceLocked() }
        guard let device = lidAngleDevice else { return nil }
        if let deg = readLidAngleLocked(device) {
            lastLidAngleRead = (value: deg, at: Date())
            return deg
        }
        // Stale handle: reset so the next call re-scans.
        IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
        lidAngleDevice = nil
        if let manager = lidAngleManager {
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
            lidAngleManager = nil
        }
        return nil
    }

    /// Last successful read if it is at most `maxAge` old, else nil.
    /// Never touches the HID device (only the lock + timestamp), so it is
    /// safe on the main thread; `lidAngleDegrees()` stays the force-fresh
    /// read for peek/close safety paths.
    func cachedLidAngle(maxAge: TimeInterval) -> Int? {
        lidAngleLock.lock(); defer { lidAngleLock.unlock() }
        guard let last = lastLidAngleRead, Date().timeIntervalSince(last.at) <= maxAge else { return nil }
        return last.value
    }

    private func readLidAngleLocked(_ device: IOHIDDevice) -> Int? {
        var bytes = [UInt8](repeating: 0, count: 8)
        var length = bytes.count
        guard IOHIDDeviceGetReport(device, kIOHIDReportTypeFeature, 1, &bytes, &length) == kIOReturnSuccess,
              length >= 3 else { return nil }
        let degrees = Int(bytes[1]) | Int(bytes[2]) << 8
        guard (0...200).contains(degrees) else { return nil }
        return degrees
    }

    /// Scan matching HID devices; only a successful validated read proves
    /// the readable interface (vendor-page siblings open but never answer).
    private func openLidAngleDeviceLocked() {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let match: [String: Any] = [
            kIOHIDVendorIDKey as String: 0x05AC,
            kIOHIDProductIDKey as String: 0x8104,
            kIOHIDPrimaryUsagePageKey as String: 0x20,
            kIOHIDPrimaryUsageKey as String: 0x8A,
        ]
        IOHIDManagerSetDeviceMatching(manager, match as CFDictionary)
        guard IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess,
              let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> else {
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone)); return
        }
        for device in devices {
            guard IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else { continue }
            if readLidAngleLocked(device) != nil {
                lidAngleManager = manager; lidAngleDevice = device; return
            }
            IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    /// True when clamshell close currently causes sleep (normal state).
    func clamshellCausesSleep() -> Bool {
        guard let prop = IORegistryEntryCreateCFProperty(rootDomain, "AppleClamshellCausesSleep" as CFString, kCFAllocatorDefault, 0) else { return true }
        return (prop.takeRetainedValue() as? Bool) ?? true
    }

    // MARK: Sleep hold — pmset disablesleep primary (Insomnia pattern, MIT), selector 12 best-effort fallback

    private var pmsetHold = false
    private var selectorHold = false
    private var didApplyHold = false
    private var pmsetJournalURL: URL {
        let dest = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Logs/Lidvero/sleepdisabled-owned.json")
        // One-time copy-if-absent of the ownership journal stranded by the
        // rename, so a dead pre-rename instance's pmset bit still reconciles.
        if !FileManager.default.fileExists(atPath: dest.path) {
            let legacy = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Logs/Lidvero/sleepdisabled-owned.json")
            if FileManager.default.fileExists(atPath: legacy.path) {
                try? FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try? FileManager.default.copyItem(at: legacy, to: dest)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dest.path)
            }
        }
        return dest
    }

    func setLidSleep(disabled: Bool) -> kern_return_t {
        var value: UInt64 = disabled ? 1 : 0
        return IOConnectCallScalarMethod(powerManagement, 12, &value, 1, nil, nil)
    }

    /// Registry read-back of the pmset bit (AlwaysOn pattern): true/false,
    /// nil when unreadable. This — never `AppleClamshellCausesSleep` — is
    /// the oracle for whether sleep is actually disabled.
    func sleepDisabledNow() -> Bool? {
        guard let value = IORegistryEntryCreateCFProperty(rootDomain, "SleepDisabled" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() else { return nil }
        return (value as? Bool) ?? ((value as? NSNumber)?.boolValue)
    }

    private func pmsetSleepDisabled() -> Bool? {
        if let value = sleepDisabledNow() { return value }
        return Self.parseSleepDisabled(Shell.output("/usr/bin/pmset", ["-g"]))
    }

    /// First `SleepDisabled` line of `pmset -g` output: true for 1, false
    /// for 0, nil when absent/unreadable (Insomnia SleepGuard parser).
    static func parseSleepDisabled(_ output: String) -> Bool? {
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let parts = rawLine.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.first == "SleepDisabled" else { continue }
            switch parts.count > 1 ? String(parts[1]) : "" {
            case "1": return true
            case "0": return false
            default: return nil
            }
        }
        return nil
    }

    private func pmsetSetDisabled(_ disabled: Bool) -> Bool {
        Shell.run("/usr/bin/sudo", ["-n", "/usr/bin/pmset", "-a", "disablesleep", disabled ? "1" : "0"]) == 0
    }

    @discardableResult
    private func writePmsetJournal() -> Bool {
        let url = pmsetJournalURL
        let dir = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            EventLog.log(event: "pmset_journal_write_failed", fields: ["reason": "mkdir_failed"])
            return false
        }
        let body = "{\"sleepDisabledByUs\":true,\"pid\":\(getpid())}"
        do {
            try Data(body.utf8).write(to: url, options: .atomic)
            return true
        } catch {
            EventLog.log(event: "pmset_journal_write_failed", fields: ["reason": "write_failed"])
            return false
        }
    }

    @discardableResult
    private func clearPmsetJournal() -> Bool {
        do {
            try FileManager.default.removeItem(at: pmsetJournalURL)
            return true
        } catch CocoaError.fileNoSuchFile {
            return true
        } catch {
            EventLog.log(event: "pmset_journal_clear_failed")
            return false
        }
    }

    private func pmsetJournalExists() -> Bool { FileManager.default.fileExists(atPath: pmsetJournalURL.path) }

    private func pmsetJournalPID() -> Int32? {
        guard let data = try? Data(contentsOf: pmsetJournalURL),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let pid = obj["pid"] as? NSNumber else { return nil }
        return pid.int32Value
    }

    /// Clear a pmset bit a dead previous instance owned (journal written
    /// before set). A journal whose PID is still alive belongs to a live
    /// instance (e.g. the running app when a transient controller is
    /// constructed) and is never cleared here.
    func reconcileOwnedPmsetHold() {
        guard pmsetJournalExists() else { return }
        if let pid = pmsetJournalPID(), pid != getpid() {
            let ownerAlive = kill(pid, 0) == 0 || errno == EPERM
            if ownerAlive {
                EventLog.log(event: "pmset_hold_reconcile_skipped_live", fields: ["pid": pid])
                return
            }
        }
        if pmsetSetDisabled(false), pmsetSleepDisabled() == false {
            _ = clearPmsetJournal()
            pmsetHold = false
            EventLog.log(event: "pmset_hold_reconciled_clear")
        } else {
            EventLog.log(event: "pmset_hold_reconcile_failed", fields: ["reason": "bit may still be set or unreadable; check pmset -g"])
        }
    }

    /// One-time sudoers rule presence (installed by `installPmsetRule()` /
    /// `lidvero install-hold`). Presence of the visudo-checked file is the
    /// signal; runtime code never prompts (`sudo -n` only). The pre-rename
    /// /etc/sudoers.d/lidvero path also counts: its rule is identical, so an
    /// existing install never re-prompts just because of the rename.
    func pmsetRuleInstalled() -> Bool {
        FileManager.default.fileExists(atPath: "/etc/sudoers.d/lidvero")
            || FileManager.default.fileExists(atPath: "/etc/sudoers.d/lidvero")
    }

    /// Install /etc/sudoers.d/lidvero behind ONE admin prompt (AlwaysOn pattern,
    /// MIT): exactly two passwordless commands for this user —
    /// `pmset -a disablesleep 1|0` — visudo-checked, mode 0440 root:wheel.
    /// Trade-off (documented by Insomnia/AlwaysOn): any process running as
    /// this user may run those two commands. Verified by toggling the bit.
    @discardableResult
    func installPmsetRule() -> Bool {
        // Snapshot the prior bit: verification must restore the PREVIOUS
        // state, never unconditionally clear to 0 (could drop a live hold).
        let priorHeld = pmsetSleepDisabled() == true
        func verifySudo() -> Bool {
            if !priorHeld { _ = writePmsetJournal() }
            defer { if !priorHeld { _ = clearPmsetJournal() } }
            guard pmsetSetDisabled(true) else { return false }
            for _ in 0..<8 where pmsetSleepDisabled() != true { Thread.sleep(forTimeInterval: 0.25) }
            guard pmsetSleepDisabled() == true else { return false }
            if priorHeld { return true }
            let cleared = pmsetSetDisabled(false) && pmsetSleepDisabled() == false
            if !cleared {
                EventLog.log(event: "pmset_rule_restore_failed", fields: ["reason": "SleepDisabled may still be 1; clear with: sudo pmset -a disablesleep 0"])
            }
            return cleared
        }
        if pmsetRuleInstalled(), verifySudo() {
            EventLog.log(event: "pmset_rule_installed", fields: ["reason": "already present, verified"])
            return true
        }
        let user = NSUserName()
        guard user.range(of: "^[A-Za-z0-9_.-]+$", options: .regularExpression) != nil else {
            EventLog.log(event: "pmset_rule_install_failed", fields: ["reason": "invalid username"])
            return false
        }
        let rule = "\(user) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0"
        let shell = "t=$(/usr/bin/mktemp) && /usr/bin/printf '%s\\n' '\(rule)' > $t && /usr/sbin/visudo -cf $t >/dev/null && /usr/bin/install -m 0440 -o root -g wheel $t /etc/sudoers.d/lidvero; s=$?; /bin/rm -f $t; exit $s"
        let prompt = "Lidvero needs your password once to prevent sleep with the lid closed. It installs a rule allowing only two exact pmset commands."
        let escaped = shell.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let source = "do shell script \"\(escaped)\" with prompt \"\(prompt)\" with administrator privileges"
        guard Shell.run("/usr/bin/osascript", ["-e", source]) == 0, pmsetRuleInstalled() else {
            EventLog.log(event: "pmset_rule_install_failed", fields: ["reason": "admin_install_failed"])
            return false
        }
        guard verifySudo() else {
            EventLog.log(event: "pmset_rule_install_failed", fields: ["reason": "rule_installed_but_unverified"])
            return false
        }
        EventLog.log(event: "pmset_rule_installed")
        return true
    }

    private var holdTimer: Timer?
    private var holdTimerGeneration = 0
    /// Bumped by releaseHold; applyHold commits revalidate against it so a
    /// release landing mid-apply can never be resurrected (audit F3).
    private var holdGeneration = 0

    private func startHoldTimer() {
        guard holdTimer == nil else { return }
        holdTimerGeneration += 1
        let gen = holdTimerGeneration
        // Main-runloop scheduling (a timer on a runloop-less thread never
        // fires); generation guards the async hop + in-flight ticks.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.holdTimerGeneration == gen, self.holdTimer == nil else { return }
            self.holdTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
                guard let self, self.holdTimerGeneration == gen else { return }
                guard self.pmsetHold, self.holdActive else { self.stopHoldTimer(); return }
                guard self.pmsetSleepDisabled() != true else { return }
                EventLog.log(event: "pmset_hold_reasserting", fields: ["reason": "SleepDisabled read not-1 while held"])
                guard self.pmsetHold, self.holdActive, self.holdTimerGeneration == gen else { return }
                if self.pmsetSetDisabled(true), self.pmsetSleepDisabled() == true {
                    _ = self.writePmsetJournal() // refresh ownership journal
                    EventLog.log(event: "pmset_hold_reasserted")
                } else {
                    // Verified bit is gone and cannot be restored: drop the
                    // belief (isArmed re-reads the bit) and tell Engine, or
                    // "armed" lies forever (audit S9#1/F1).
                    self.pmsetHold = false
                    EventLog.log(event: "pmset_hold_reassert_failed", fields: ["reason": "check sudoers rule: lidvero install-hold"])
                    self.onHoldLost?()
                }
            }
        }
    }

    private func stopHoldTimer() {
        holdTimerGeneration += 1
        holdTimer?.invalidate()
        holdTimer = nil
    }

    /// Disable sleep. Primary: journal-first `sudo -n pmset -a disablesleep 1`
    /// verified by reading `SleepDisabled` back (≤2 s poll; a foreign tool can
    /// flip it back — Insomnia waits 5 s, Lidvero re-asserts every 30 s instead
    /// of blocking the lid path). Fallback: selector 12, unverified.
    @discardableResult
    func applyHold() -> Bool {
        let holdGen = holdGeneration
        let preRead = pmsetSleepDisabled()
        let journalOwned = pmsetJournalExists()
        if journalOwned, preRead == true {
            guard holdGen == holdGeneration else { return pmsetHold || selectorHold }
            pmsetHold = true
            holdActive = true
            didApplyHold = true
            if setLidSleep(disabled: true) == KERN_SUCCESS { selectorHold = true }
            EventLog.log(event: "pmset_hold_claimed_existing")
            startHoldTimer()
            return true
        }
        // Foreign bit held by someone else and not journaled as ours:
        // never claim or clear it — selector-12 best effort only.
        let foreignHeld = preRead == true && !journalOwned
        var journalOK = false
        if !foreignHeld {
            journalOK = writePmsetJournal()
        }
        if journalOK, pmsetSetDisabled(true) {
            for _ in 0..<8 where pmsetSleepDisabled() != true { Thread.sleep(forTimeInterval: 0.25) }
            if pmsetSleepDisabled() == true {
                guard holdGen == holdGeneration else { return pmsetHold || selectorHold }
                pmsetHold = true
                holdActive = true
                didApplyHold = true
                if setLidSleep(disabled: true) == KERN_SUCCESS { selectorHold = true }
                EventLog.log(event: "pmset_hold_applied", fields: ["reason": "SleepDisabled 1 verified"])
                startHoldTimer()
                return true
            }
            EventLog.log(event: "pmset_hold_unverified", fields: ["reason": "SleepDisabled did not read 1 within 2s"])
        }
        if setLidSleep(disabled: true) == KERN_SUCCESS {
            guard holdGen == holdGeneration else { return pmsetHold || selectorHold }
            selectorHold = true
            holdActive = true
            didApplyHold = true
            EventLog.log(event: "hold_applied_selector12_unverified", fields: ["reason": foreignHeld ? "foreign SleepDisabled bit held; not claimed" : "pmset path unavailable (rule missing?); selector 12 has no reliable read-back on macOS 27"])
            return true
        }
        if journalOK { _ = clearPmsetJournal() }
        return false
    }

    func releaseHold() {
        holdGeneration += 1 // invalidate any in-flight applyHold commits (audit F3)
        // Never-applied instances (status/selftest/transient controllers)
        // must be side-effect-free: construction/deinit released nothing.
        guard didApplyHold || pmsetHold || selectorHold else { return }
        if lidClosed() {
            EventLog.log(event: "release_hold_while_lid_closed")
        }
        // Each mechanism is released independently: a pmset-clear failure
        // must never skip the selector-12 release (audit C1 trap).
        if pmsetHold {
            stopHoldTimer() // before the attempt: the tick must never resurrect a release (audit F2)
            var cleared = false
            if pmsetSetDisabled(false) {
                // Poll-for-false with the same budget as apply (propagation lag).
                for _ in 0..<8 where pmsetSleepDisabled() != false { Thread.sleep(forTimeInterval: 0.25) }
                cleared = pmsetSleepDisabled() == false
            }
            if cleared {
                _ = clearPmsetJournal()
                pmsetHold = false
                EventLog.log(event: "pmset_hold_released")
            } else {
                EventLog.log(event: "release_hold_failed", fields: ["reason": pmsetSleepDisabled() == nil ? "pmset_clear_unverified" : "pmset_clear_failed"])
            }
        }
        if selectorHold {
            if setLidSleep(disabled: false) == KERN_SUCCESS {
                selectorHold = false
            } else {
                EventLog.log(event: "release_hold_failed", fields: ["reason": "selector12_release_failed"])
            }
        }
        holdActive = pmsetHold || selectorHold
        if !holdActive {
            didApplyHold = false
            stopHoldTimer()
        }
    }

    /// ARMED only on a VERIFIED pmset hold: belief AND kernel bit agree
    /// (re-read every query — never a cached belief, audit F1/S9#1).
    /// Selector-12-only holds are unverified on macOS 27 and never claim
    /// armed; the UI surfaces them via the hold-applied log only.
    var isArmed: Bool { pmsetHold && pmsetSleepDisabled() == true }

    /// Selector-12 hold active without pmset verification (UI caption).
    var holdUnverified: Bool { selectorHold && !pmsetHold }

    // MARK: External display (docked desk use must not false-alarm, spec §4/§5)

    private var externalRemovalDelivered = false

    func hasExternalDisplay() -> Bool {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == CGError.success, count > 0 else { return false }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == CGError.success else { return false }
        let external = ids.prefix(Int(count)).contains { CGDisplayIsBuiltin($0) == 0 }
        if external { externalRemovalDelivered = false }
        return external
    }

    /// Widened display-reconfiguration delivery (Wave A): every add/remove
    /// is journaled; removal-while-closed keeps its latched delivery, adds
    /// notify Engine (plug-in while locked is physical interaction).
    func handleDisplayReconfiguration(flags: CGDisplayChangeSummaryFlags) {
        if flags.contains(.addFlag) {
            EventLog.log(event: "display_added")
            onDisplayAdded?()
        } else if flags.contains(.removeFlag) {
            EventLog.log(event: "display_removed")
            deliverExternalDisplayRemoved()
        } else if flags.contains(.mirrorFlag) || flags.contains(.unMirrorFlag) || flags.contains(.setModeFlag) {
            EventLog.log(event: "display_reconfigured", fields: ["flags": Int(flags.rawValue)])
        }
    }

    /// Display-removal delivery with recheck + latch (audit F4/F5).
    func deliverExternalDisplayRemoved() {
        guard !stopped, lidClosedIfKnown() == true, !hasExternalDisplay(), !externalRemovalDelivered else { return }
        externalRemovalDelivered = true
        onExternalDisplayRemovedWhileClosed?()
    }

    // MARK: Observation

    private var observing = false
    private var lastDeliveredClosed: Bool?

    /// Plug notifications (Wave B): matched-notification push for USB/HID/
    /// block-storage arrivals. Registration priming drains synchronously
    /// so already-present devices don't fire; later matches deliver.
    private func registerPlugNotifications() {
        guard let port = notifyPort else { return }
        let ref = Unmanaged.passUnretained(self).toOpaque()
        for className in ["IOUSBHostDevice", "IOUSBDevice", "IOHIDDevice", "IOBlockStorageDevice"] {
            var iter: io_iterator_t = 0
            let result = IOServiceAddMatchingNotification(port, kIOFirstMatchNotification, IOServiceMatching(className), lidveroDeviceMatched, ref, &iter)
            guard result == KERN_SUCCESS else { continue }
            plugIterators.append(iter)
            while case let entry = IOIteratorNext(iter), entry != 0 {
                IOObjectRelease(entry)
            }
        }
    }

    fileprivate func deliverDevicePlugged(_ className: String) {
        onDevicePlugged?(className)
    }

    func startObserving() {
        guard !observing else { return }
        observing = true
        stopped = false
        // Interest notification on IOPMrootDomain: clamshell messages arrive
        // as kIOGeneralInterest with messageType kIOPMMessageClamshellStateChange.
        var notifyOK = false
        if let port = IONotificationPortCreate(kIOMainPortDefault) {
            notifyPort = port
            // kIOPMMessageClamshellStateChange is a C macro (not Swift-imported);
            // any general-interest message triggers a property re-read instead.
            let callback: IOServiceInterestCallback = { refCon, _, _, _ in
                guard let refCon else { return }
                let controller = Unmanaged<LidController>.fromOpaque(refCon).takeUnretainedValue()
                controller.handleClamshellEvent()
            }
            let ref = Unmanaged.passUnretained(self).toOpaque()
            let result = IOServiceAddInterestNotification(port, rootDomain, kIOGeneralInterest, callback, ref, &notifyObject)
            if result == KERN_SUCCESS {
                notifyOK = true
                let source = IONotificationPortGetRunLoopSource(port).takeUnretainedValue()
                CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            } else {
                EventLog.log(event: "lid_notify_failed", fields: ["code": result])
            }
        } else {
            EventLog.log(event: "lid_notify_failed", fields: ["reason": "port_create_failed"])
        }
        // Poll only as fallback when interest notification is unavailable.
        if !notifyOK {
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.stopped, self.pollTimer == nil else { return }
                self.pollTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                    self?.handleClamshellEvent()
                }
            }
        }
        // External display removed while closed -> surface as a lid close (spec §4).
        // C callback must be @convention(c): route through userInfo pointer.
        displayCallback = lidveroDisplayReconfiguration
        CGDisplayRegisterReconfigurationCallback(lidveroDisplayReconfiguration,
                                                   Unmanaged.passUnretained(self).toOpaque())
        registerPlugNotifications()
        lastClosed = lidClosedIfKnown()
        lastDeliveredClosed = lastClosed
        if pmsetHold { startHoldTimer() } // restart watchdog after stop/start (audit F2)
    }

    private var debounceWork: DispatchWorkItem?
    private func handleClamshellEvent() {
        guard !stopped, let closed = lidClosedIfKnown() else { return }
        guard closed != lastClosed else { return }
        lastClosed = closed
        debounceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            MainActor.assumeIsolated {
                // Re-read at fire time (Insomnia settle): a flap inside the
                // debounce window must not deliver the stale captured value.
                // Unknown reads deliver nothing; delivered-state tracking
                // prevents duplicate open/close events after a flap.
                guard let nowClosed = self.lidClosedIfKnown() else {
                    self.lastClosed = nil // un-latch: retry shortly, never lose the transition (audit F1)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.handleClamshellEvent() }
                    return
                }
                self.lastClosed = nowClosed
                guard nowClosed != self.lastDeliveredClosed else { return }
                self.lastDeliveredClosed = nowClosed
                if nowClosed { self.onLidClosed?() } else { self.onLidOpened?() }
            }
        }
        debounceWork = work
        // 2 s debounce (Insomnia LidObserver value; was 0.3 s — too twitchy
        // across wake/display transitions, which fed spurious lid-opens).
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: work)
    }

    func stopObserving() {
        guard !stopped else { return } // idempotent: deinit may follow an explicit stop
        stopped = true
        observing = false
        pollTimer?.invalidate()
        pollTimer = nil
        debounceWork?.cancel()
        debounceWork = nil
        if notifyObject != 0 {
            IOObjectRelease(notifyObject)
            notifyObject = 0
        }
        for iter in plugIterators { IOObjectRelease(iter) }
        plugIterators.removeAll()
        if let port = notifyPort {
            let source = IONotificationPortGetRunLoopSource(port).takeUnretainedValue()
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            IONotificationPortDestroy(port)
            notifyPort = nil
        }
        if let cb = displayCallback {
            CGDisplayRemoveReconfigurationCallback(cb, Unmanaged.passUnretained(self).toOpaque())
            displayCallback = nil
        }
        stopHoldTimer()
        releaseHold()
    }

    // MARK: Idle-sleep assertion (RECOVERY-DESIGN §1)

    /// Engine(dryRun:) sets false: refcount still counted, no IOPM call made.
    var assertionsEnabled = true
    private(set) var idleAssertionRefCount = 0
    var idleAssertionHeld: Bool { idleAssertionID != nil }
    private var idleAssertionID: IOPMAssertionID?

    private func createIdleAssertion(reason: String) -> Bool {
        var id: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleSystemSleep as CFString,
                                                  IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                  reason as CFString, &id)
        guard result == KERN_SUCCESS else { return false }
        idleAssertionID = id
        return true
    }

    private func releaseHeldAssertion() {
        guard let id = idleAssertionID else { return }
        idleAssertionID = nil
        _ = IOPMAssertionRelease(id)
    }

    /// Refcounted. Returns false only if creation failed (refcount still
    /// incremented so release stays symmetric).
    @discardableResult
    func acquireIdleAssertion(reason: String) -> Bool {
        idleAssertionRefCount += 1
        guard assertionsEnabled, idleAssertionID == nil else { return true }
        return createIdleAssertion(reason: reason)
    }

    func releaseIdleAssertion() {
        guard idleAssertionRefCount > 0 else { return }
        idleAssertionRefCount -= 1
        if idleAssertionRefCount == 0 { releaseHeldAssertion() }
    }

    func forceReleaseIdleAssertions() {
        idleAssertionRefCount = 0
        releaseHeldAssertion()
    }

    /// Wake/power paths: never trust an assertion created before a sleep.
    @discardableResult
    func reacquireIdleAssertionAfterWake(reason: String) -> Bool {
        forceReleaseIdleAssertions()
        idleAssertionRefCount = 1
        guard assertionsEnabled else { return true }
        return createIdleAssertion(reason: reason)
    }

    // MARK: Screen lock / sleep actions

    /// Tri-state: true locked, false unlocked, nil unknown (no session
    /// dictionary). Probe-verified on macOS 27.2.1 with a bundled ad-hoc
    /// app: `CGSSessionScreenIsLocked` is present (=1) only while locked
    /// and ABSENT while unlocked — absent-key therefore means unlocked,
    /// NOT unknown. (Treating absent as unknown armed the lid-open-cancel
    /// fallback on every episode; production 2026-12-12.)
    func isScreenLocked() -> Bool? {
        guard let dict = CGSessionCopyCurrentDictionary() as NSDictionary? else { return nil }
        guard let value = dict["CGSSessionScreenIsLocked"] as? NSNumber else { return false }
        return value.boolValue
    }

    @discardableResult
    func sleepNow() -> Bool { Shell.runAsync("/usr/bin/pmset", ["sleepnow"]) }
}


/// @convention(c) plug matched callback (captures nothing).
private func lidveroDeviceMatched(_ userInfo: UnsafeMutableRawPointer?, _ iterator: io_iterator_t) {
    guard let userInfo else { return }
    let controller = Unmanaged<LidController>.fromOpaque(userInfo).takeUnretainedValue()
    var entry = IOIteratorNext(iterator)
    while entry != 0 {
        var nameBuf = [CChar](repeating: 0, count: 128)
        _ = IOObjectGetClass(entry, &nameBuf)
        let className = String(cString: nameBuf)
        IOObjectRelease(entry)
        DispatchQueue.main.async { [weak controller] in controller?.deliverDevicePlugged(className) }
        entry = IOIteratorNext(iterator)
    }
}

/// @convention(c) display reconfiguration handler (captures nothing).
private func lidveroDisplayReconfiguration(_: CGDirectDisplayID, flags: CGDisplayChangeSummaryFlags, userInfo: UnsafeMutableRawPointer?) {
    guard let userInfo else { return }
    let controller = Unmanaged<LidController>.fromOpaque(userInfo).takeUnretainedValue()
    DispatchQueue.main.async { [weak controller] in controller?.handleDisplayReconfiguration(flags: flags) }
}
