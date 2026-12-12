import Foundation
import IOKit
import IOKit.pwr_mgt
import CoreGraphics

/// Lid state + clamshell-sleep hold (spec §4).
///
/// Primary mechanism: while the lid is open, application code calls
/// `IOConnectCallScalarMethod(powerManagement, 12, disabled=1)` on
/// IOPMrootDomain to disable *clamshell sleep only* (undocumented, no root).
/// Sentinel then locks the screen and sleeps the Mac itself after a check.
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

    init() {
        powerManagement = IOPMFindPowerManagement(kIOMainPortDefault)
        rootDomain = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
    }

    deinit {
        if notifyObject != 0 { IOObjectRelease(notifyObject) }
        if let port = notifyPort { IONotificationPortDestroy(port) }
        if rootDomain != 0 { IOObjectRelease(rootDomain) }
        if powerManagement != 0 { IOObjectRelease(powerManagement) }
    }

    // MARK: Registry properties

    func lidClosed() -> Bool {
        guard let prop = IORegistryEntryCreateCFProperty(rootDomain, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0) else { return false }
        return (prop.takeRetainedValue() as? Bool) == true
    }

    /// True when clamshell close currently causes sleep (normal state).
    func clamshellCausesSleep() -> Bool {
        guard let prop = IORegistryEntryCreateCFProperty(rootDomain, "AppleClamshellCausesSleep" as CFString, kCFAllocatorDefault, 0) else { return true }
        return (prop.takeRetainedValue() as? Bool) ?? true
    }

    // MARK: Selector-12 hold

    func setLidSleep(disabled: Bool) -> kern_return_t {
        var value: UInt64 = disabled ? 1 : 0
        return IOConnectCallScalarMethod(powerManagement, 12, &value, 1, nil, nil)
    }

    /// Disable clamshell sleep only. Verified via AppleClamshellCausesSleep.
    @discardableResult
    func applyHold() -> Bool {
        guard setLidSleep(disabled: true) == KERN_SUCCESS else { return false }
        holdActive = true
        return !clamshellCausesSleep()
    }

    func releaseHold() {
        _ = setLidSleep(disabled: false)
        holdActive = false
    }

    /// ARMED when the hold is applied and clamshell close no longer sleeps.
    var isArmed: Bool { holdActive && !clamshellCausesSleep() }

    // MARK: External display (docked desk use must not false-alarm, spec §4/§5)

    func hasExternalDisplay() -> Bool {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == CGError.success, count > 0 else { return false }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == CGError.success else { return false }
        return ids.contains { CGDisplayIsBuiltin($0) == 0 }
    }

    // MARK: Observation

    func startObserving() {
        // Interest notification on IOPMrootDomain: clamshell messages arrive
        // as kIOGeneralInterest with messageType kIOPMMessageClamshellStateChange.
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
                let source = IONotificationPortGetRunLoopSource(port).takeRetainedValue()
                CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            }
        }
        // Poll safety net (spec property read). Debounced in handleClamshellEvent.
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.handleClamshellEvent()
        }
        // External display removed while closed -> surface as a lid close (spec §4).
        // C callback must be @convention(c): route through userInfo pointer.
        displayCallback = sentinelDisplayReconfiguration
        CGDisplayRegisterReconfigurationCallback(sentinelDisplayReconfiguration,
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
        pollTimer?.invalidate()
        pollTimer = nil
        debounceWork?.cancel()
        debounceWork = nil
        if notifyObject != 0 {
            IOObjectRelease(notifyObject)
            notifyObject = 0
        }
        if let port = notifyPort {
            if let source = IONotificationPortGetRunLoopSource(port).takeUnretainedValue() {
                _ = source
                CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            }
            IONotificationPortDestroy(port)
            notifyPort = nil
        }
        if let cb = displayCallback {
            CGDisplayRemoveReconfigurationCallback(cb, Unmanaged.passUnretained(self).toOpaque())
            displayCallback = nil
        }
        releaseHold()
    }

    // MARK: Screen lock / sleep actions

    @discardableResult
    func lockScreenNow() -> Bool { Shell.runAsync("/usr/bin/pmset", ["displaysleepnow"]) }
    @discardableResult
    func sleepNow() -> Bool { Shell.runAsync("/usr/bin/pmset", ["sleepnow"]) }
}


/// @convention(c) display reconfiguration handler (captures nothing).
private func sentinelDisplayReconfiguration(_: CGDirectDisplayID, _: CGDisplayChangeSummaryFlags, userInfo: UnsafeMutableRawPointer?) {
    guard let userInfo else { return }
    let controller = Unmanaged<LidController>.fromOpaque(userInfo).takeUnretainedValue()
    guard controller.lidClosed(), !controller.hasExternalDisplay() else { return }
    DispatchQueue.main.async { controller.onExternalDisplayRemovedWhileClosed?() }
}
