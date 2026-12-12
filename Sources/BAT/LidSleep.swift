import Foundation
import IOKit
import IOKit.pwr_mgt
import CoreGraphics

/// Lid state + clamshell-sleep hold (spec §4).
///
/// Primary mechanism: while the lid is open, application code calls
/// `IOConnectCallScalarMethod(powerManagement, 12, disabled=1)` on
/// IOPMrootDomain to disable *clamshell sleep only* (undocumented, no root).
/// BAT then locks the screen and sleeps the Mac itself after a check.
/// If selector 12 fails (Gate B), the fallback is `pmset disablesleep`
/// via a sudoers rule — handled by the operator, surfaced here as NOT ARMED.
final class LidController {
    private let powerManagement: io_connect_t
    private let rootDomain: io_service_t
    private var notifyPort: IONotificationPortRef?
    private var notifyObject: io_object_t = 0
    private(set) var holdActive = false

    var onLidClosed: (() -> Void)?
    var onLidOpened: (() -> Void)?
    var onExternalDisplayRemovedWhileClosed: (() -> Void)?

    private var lastClosed: Bool?
    private var pollTimer: Timer?
    private var displayCallback: CGDisplayReconfigurationCallBack?
    private var lidStateReadFailureLogged = false
    private var stopped = false

    init() {
        powerManagement = IOPMFindPowerManagement(kIOMainPortDefault)
        rootDomain = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        reconcileOwnedPmsetHold() // clear a stranded pmset bit from a dead instance, if any
    }

    deinit {
        stopObserving()
        if notifyObject != 0 { IOObjectRelease(notifyObject) }
        if let port = notifyPort { IONotificationPortDestroy(port) }
        if rootDomain != 0 { IOObjectRelease(rootDomain) }
        if powerManagement != 0 { IOObjectRelease(powerManagement) }
    }

    // MARK: Registry properties

    func lidClosed() -> Bool {
        guard let prop = IORegistryEntryCreateCFProperty(rootDomain, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0) else {
            // Documented: unreadable lid state is treated as open (false).
            if !lidStateReadFailureLogged {
                lidStateReadFailureLogged = true
                EventLog.log(event: "lid_state_read_failed", fields: ["property": "AppleClamshellState"])
            }
            return false
        }
        return (prop.takeRetainedValue() as? Bool) == true
    }

    /// True when clamshell close currently causes sleep (normal state).
    func clamshellCausesSleep() -> Bool {
        guard let prop = IORegistryEntryCreateCFProperty(rootDomain, "AppleClamshellCausesSleep" as CFString, kCFAllocatorDefault, 0) else { return true }
        return (prop.takeRetainedValue() as? Bool) ?? true
    }

    // MARK: Sleep hold — selector 12 primary, pmset disablesleep fallback (Insomnia pattern, MIT)

    private var pmsetHold = false
    private var pmsetJournalURL: URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Logs/BAT/sleepdisabled-owned.json")
    }

    func setLidSleep(disabled: Bool) -> kern_return_t {
        var value: UInt64 = disabled ? 1 : 0
        return IOConnectCallScalarMethod(powerManagement, 12, &value, 1, nil, nil)
    }

    private func pmsetSleepDisabled() -> Bool? {
        for line in Shell.output("/usr/bin/pmset", ["-g"]).split(separator: "\n") {
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            if parts.first == "SleepDisabled" { return parts.count > 1 ? parts[1] == "1" : nil }
        }
        return nil
    }

    private func pmsetSetDisabled(_ disabled: Bool) -> Bool {
        Shell.run("/usr/bin/sudo", ["-n", "/usr/bin/pmset", "-a", "disablesleep", disabled ? "1" : "0"]) == 0
    }

    private func writePmsetJournal() {
        let url = pmsetJournalURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data("{\"sleepDisabledByUs\":true}".utf8).write(to: url, options: .atomic)
    }

    private func clearPmsetJournal() { try? FileManager.default.removeItem(at: pmsetJournalURL) }
    private func pmsetJournalExists() -> Bool { FileManager.default.fileExists(atPath: pmsetJournalURL.path) }

    /// Clear a pmset bit a dead previous instance owned (journal written before set).
    func reconcileOwnedPmsetHold() {
        guard pmsetJournalExists() else { return }
        if pmsetSetDisabled(false), pmsetSleepDisabled() != true {
            clearPmsetJournal()
            pmsetHold = false
            EventLog.log(event: "pmset_hold_reconciled_clear")
        } else {
            EventLog.log(event: "pmset_hold_reconcile_failed", fields: ["reason": "bit may still be set; check pmset -g"])
        }
    }

    /// Disable clamshell sleep. Selector 12 verified first (clamshell-only,
    /// no root, idle sleep intact). Only if that fails: Insomnia-style
    /// `sudo -n pmset -a disablesleep 1` (needs installer sudoers rule),
    /// journal-before-set + read-back verified. Note pmset blocks ALL
    /// sleep while held, hence fallback-only.
    @discardableResult
    func applyHold() -> Bool {
        if setLidSleep(disabled: true) == KERN_SUCCESS {
            holdActive = true
            if !clamshellCausesSleep() { return true }
        }
        writePmsetJournal()
        let setOK = pmsetSetDisabled(true)
        let read = pmsetSleepDisabled()
        if setOK, read == true {
            pmsetHold = true
            holdActive = true
            EventLog.log(event: "pmset_hold_applied", fields: ["reason": "selector12 unverified"])
            return true
        }
        if !setOK || read == true { clearPmsetJournal() } // foreign bit or not set; setOK+unreadable keeps journal for reconcile
        return false
    }

    func releaseHold() {
        if pmsetHold || pmsetJournalExists() {
            if pmsetSetDisabled(false), pmsetSleepDisabled() != true {
                clearPmsetJournal()
                pmsetHold = false
                holdActive = false
                _ = setLidSleep(disabled: false)
                return
            }
            EventLog.log(event: "release_hold_failed", fields: ["reason": "pmset_clear_failed"])
            return // keep holdActive == true so a retry / launch reconcile can clear it
        }
        let code = setLidSleep(disabled: false)
        guard code == KERN_SUCCESS else {
            EventLog.log(event: "release_hold_failed", fields: ["code": code])
            return // keep holdActive == true so a retry can succeed
        }
        guard clamshellCausesSleep() else {
            EventLog.log(event: "release_hold_failed", fields: ["code": code, "reason": "clamshell_still_disabled"])
            return // keep holdActive == true
        }
        holdActive = false
    }

    /// ARMED when a verified hold is active (pmset read-back at apply, or clamshell no longer sleeps).
    var isArmed: Bool { pmsetHold || (holdActive && !clamshellCausesSleep()) }

    // MARK: External display (docked desk use must not false-alarm, spec §4/§5)

    func hasExternalDisplay() -> Bool {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == CGError.success, count > 0 else { return false }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == CGError.success else { return false }
        return ids.prefix(Int(count)).contains { CGDisplayIsBuiltin($0) == 0 }
    }

    // MARK: Observation

    func startObserving() {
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
            pollTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                self?.handleClamshellEvent()
            }
        }
        // External display removed while closed -> surface as a lid close (spec §4).
        // C callback must be @convention(c): route through userInfo pointer.
        displayCallback = batDisplayReconfiguration
        CGDisplayRegisterReconfigurationCallback(batDisplayReconfiguration,
                                                   Unmanaged.passUnretained(self).toOpaque())
        lastClosed = lidClosed()
    }

    private var debounceWork: DispatchWorkItem?
    private func handleClamshellEvent() {
        let closed = lidClosed()
        guard closed != lastClosed else { return }
        lastClosed = closed
        debounceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            MainActor.assumeIsolated {
                if closed { self.onLidClosed?() } else { self.onLidOpened?() }
            }
        }
        debounceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    func stopObserving() {
        guard !stopped else { return } // idempotent: deinit may follow an explicit stop
        stopped = true
        pollTimer?.invalidate()
        pollTimer = nil
        debounceWork?.cancel()
        debounceWork = nil
        if notifyObject != 0 {
            IOObjectRelease(notifyObject)
            notifyObject = 0
        }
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

    /// Tri-state: true locked, false unlocked, nil unknown (API unavailable
    /// in this session). Callers must treat nil as unconfirmed, never locked.
    func isScreenLocked() -> Bool? {
        guard let dict = CGSessionCopyCurrentDictionary() as NSDictionary? else { return nil }
        guard let value = dict["CGSSessionScreenIsLocked"] as? NSNumber else { return nil }
        return value.boolValue
    }

    @discardableResult
    func lockScreenNow() -> Bool { Shell.runAsync("/usr/bin/pmset", ["displaysleepnow"]) }
    @discardableResult
    func sleepNow() -> Bool { Shell.runAsync("/usr/bin/pmset", ["sleepnow"]) }
}


/// @convention(c) display reconfiguration handler (captures nothing).
private func batDisplayReconfiguration(_: CGDirectDisplayID, _: CGDisplayChangeSummaryFlags, userInfo: UnsafeMutableRawPointer?) {
    guard let userInfo else { return }
    let controller = Unmanaged<LidController>.fromOpaque(userInfo).takeUnretainedValue()
    guard controller.lidClosed(), !controller.hasExternalDisplay() else { return }
    DispatchQueue.main.async { controller.onExternalDisplayRemovedWhileClosed?() }
}
