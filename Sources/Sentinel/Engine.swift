import Foundation
import AppKit
import IOKit.ps

enum EngineState: String {
    case idle = "IDLE"
    case checking = "CHECKING"
    case warning = "WARNING"
    case alarming = "ALARMING"
    case recovering = "RECOVERING"
}

/// Sentinel state machine (spec §5). All transitions on the main actor;
/// Bluetooth paging runs on a background queue (it blocks).
/// Plain class + onChange callback (no SwiftUI macros — CLT has no macro plugin).
@MainActor
final class Engine {
    private(set) var state: EngineState = .idle
    private(set) var armed = false
    private(set) var lidClosedNow = false
    private(set) var lastResult: String = "—"
    private(set) var lastRSSI: String = "—"
    private(set) var lastCheckAt: String = "never"
    private(set) var lastAlarmAt: String = "never"
    private(set) var notifyStatus: String = "not sent"
    private(set) var screenLockImmediate: Bool = true {
        didSet { if screenLockImmediate != oldValue { changed() } }
    }
    var onChange: (() -> Void)?

    private func changed() { onChange?() }

    var settings = SentinelSettings()
    var detector: PhoneDetector
    private let lid = LidController()
    private let alarm = AlarmPlayer()
    private var dryRun = false

    private var generation = 0
    private var warningWork: DispatchWorkItem?
    private var alarmWork: DispatchWorkItem?
    private var watchdogWork: DispatchWorkItem?
    private var reapplyTimer: Timer?
    private var batteryTimer: Timer?
    private var sleepRetryWork: DispatchWorkItem?
    private var powerRunLoopSource: CFRunLoopSource?

    init(detector: PhoneDetector = BluetoothPageDetector(), dryRun: Bool = false) {
        self.detector = detector
        self.dryRun = dryRun
    }

    // MARK: - Lifecycle

    func start() {
        guard !dryRun else { return }
        // FIRST, before any evaluation: unconditionally clear a stale hold
        // (e.g. selector-12 fallback / crashed previous instance) so a launch
        // with the lid already closed cannot inherit "armed" blindly.
        _ = lid.setLidSleep(disabled: false)
        checkScreenLockImmediateSetting()
        if settings.alarmMode == .siren && settings.notifyMethod == .none {
            EventLog.log(event: "notify_not_configured", fields: ["detail": "siren enabled but no notification method; siren still allowed"])
        }
        lid.onLidClosed = { [weak self] in Task { @MainActor in self?.handleLidClosed() } }
        lid.onLidOpened = { [weak self] in Task { @MainActor in self?.handleLidOpened() } }
        lid.onExternalDisplayRemovedWhileClosed = { [weak self] in Task { @MainActor in self?.handleLidClosed() } }
        lid.startObserving()
        lidClosedNow = lid.lidClosed()

        // Unlock cancels CHECKING/WARNING/ALARMING (spec §5). Lid reopening does not.
        DistributedNotificationCenter.default().addObserver(forName: NSNotification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.handleUnlock() }
        }
        // Re-arm + flush queued notifications after wake / power changes.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.handleWake() }
        }
        // Power-source changes can drop the selector-12 hold: re-apply promptly,
        // not just on the 60 s timer (kept as a safety net).
        if let source = IOPSNotificationCreateRunLoopSource(sentinelPowerChanged, Unmanaged.passUnretained(self).toOpaque()) {
            powerRunLoopSource = source.takeRetainedValue()
            CFRunLoopAddSource(CFRunLoopGetMain(), powerRunLoopSource!, .commonModes)
        }
        reapplyTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.reapplyHoldIfNeeded() }
        }
        refreshArmed()
        EventLog.log(event: "started", fields: ["armed": armed, "lidClosed": lidClosedNow])
        if lidClosedNow {
            if lid.hasExternalDisplay() {
                // Docked: no check, no sleep — a desktop on an external display
                // must stay up. The hold was already reset above.
                refreshArmed()
                EventLog.log(event: "skipped_docked")
            } else {
                // Launched/restarted with the lid closed and nobody watching:
                // run one bounded check, then finishToSleep releases + sleeps.
                runCheck(trigger: "lid_close")
            }
        } else if !lid.hasExternalDisplay() {
            _ = lid.applyHold(); refreshArmed()
        }
        Notifier.flush(settings: settings) { [weak self] ok, msg in
            Task { @MainActor in self?.notifyStatus = ok ? "queued: \(msg)" : "queued send failed: \(msg)" }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] (_: Notification) in
            MainActor.assumeIsolated { self?.lid.releaseHold() }
        }
    }

    private func checkScreenLockImmediateSetting() {
        let out = Shell.output("/usr/sbin/sysadminctl", ["-screenLock", "status"]).lowercased()
        let immediate = out.contains("immediate")
        screenLockImmediate = immediate
        if !immediate {
            EventLog.log(event: "screenlock_not_immediate", fields: ["detail": "Require password: immediately is not set; Sentinel arms anyway (spec §11 surface-only)"])
        }
    }

    func powerSourceChanged() { reapplyHoldIfNeeded() }

    func shutdown() {
        alarm.stopSiren()
        lid.stopObserving()
        lid.releaseHold()
        if let source = powerRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            powerRunLoopSource = nil
        }
        generation += 1
        warningWork?.cancel(); alarmWork?.cancel(); watchdogWork?.cancel(); sleepRetryWork?.cancel()
    }

    private func refreshArmed() { armed = lid.isArmed; changed() }

    private func reapplyHoldIfNeeded() {
        if lid.lidClosed(), state == .idle || state == .recovering {
            // Lid closed, nothing in progress, battery falling: do not linger
            // awake in a bag — release and sleep now.
            if let pct = Self.batteryPercent(), pct < settings.batteryFloorPercent, !Self.isOnACPower() {
                EventLog.log(event: "battery_floor_sleep", fields: ["percent": pct, "floor": settings.batteryFloorPercent])
                if !dryRun {
                    lid.releaseHold(); refreshArmed(); lid.sleepNow()
                }
            }
            return
        }
        guard state == .idle, !lid.lidClosed(), !lid.hasExternalDisplay() else { return }
        if !lid.isArmed { _ = lid.applyHold() }
        refreshArmed()
    }

    private func handleWake() {
        EventLog.log(event: "woke")
        lidClosedNow = lid.lidClosed()
        switch state {
        case .alarming:
            // Wake must not silence an active alarm: keep siren + timers,
            // restarting the player only if sleep stopped it.
            if !alarm.isSirenOn { alarm.startSiren() }
            EventLog.log(event: "woke_alarming_kept")
        case .warning:
            EventLog.log(event: "woke_warning_kept")
        case .checking:
            // Interrupted by sleep: treat as UNKNOWN (never absent), then finish.
            generation += 1
            watchdogWork?.cancel()
            lastResult = CheckResult.unknown.rawValue
            lastRSSI = "—"
            lastCheckAt = Self.stamp()
            EventLog.log(event: "check_interrupted_by_wake")
            alarm.playChime()
            let wakeCheckID = UUID().uuidString
            sendNotification(checkID: wakeCheckID, kind: "unknown", enableSiren: settings.unknownSirens && settings.alarmMode == .siren, generation: generation)
            if settings.unknownSirens && settings.alarmMode == .siren {
                enterWarning(checkID: wakeCheckID)
            } else {
                finishToSleep(reason: "wake_interrupted")
            }
        case .idle, .recovering:
            state = .idle
            refreshArmed()
            if !lidClosedNow, !lid.hasExternalDisplay() { _ = lid.applyHold(); refreshArmed() }
        }
        Notifier.flush(settings: settings) { [weak self] ok, msg in
            Task { @MainActor in self?.notifyStatus = ok ? "queued: \(msg)" : "queued send failed: \(msg)" }
        }
    }

    // MARK: - Lid events

    func handleLidClosed() {
        lidClosedNow = true
        // Already handling (incl. display-removal while CHECKING): ignore
        // without bumping generation, so the in-flight check stays valid.
        guard state == .idle else { return } // debounce / already handling
        if lid.hasExternalDisplay() {
            // Docked desk use: skip the check entirely (spec §4).
            if !dryRun { lid.releaseHold() }
            refreshArmed()
            EventLog.log(event: "skipped_docked")
            return
        }
        runCheck(trigger: "lid_close")
    }

    func handleLidOpened() {
        lidClosedNow = false
        if state == .checking {
            // Reopening during a check cancels it (spec §5/§10).
            generation += 1
            watchdogWork?.cancel()
            state = .recovering
            EventLog.log(event: "check_cancelled_lid_opened")
            finishToIdle(reason: "lid_reopened_during_check")
            return
        }
        // In WARNING/ALARMING reopening does NOT cancel — only unlock does.
        guard state == .idle else { return }
        if !dryRun, !lid.hasExternalDisplay() { _ = lid.applyHold() }
        refreshArmed()
        if settings.checkOnLidOpen { runCheck(trigger: "lid_open") }
        else { EventLog.log(event: "lid_opened") }
    }

    func handleUnlock() {
        if state == .checking {
            generation += 1
            watchdogWork?.cancel()
            EventLog.log(event: "check_cancelled_unlock")
            finishToIdle(reason: "unlocked")
            return
        }
        guard state == .warning || state == .alarming else { return }
        generation += 1
        warningWork?.cancel(); alarmWork?.cancel(); batteryTimer?.invalidate()
        alarm.stopSiren()
        watchdogWork?.cancel()
        EventLog.log(event: "alarm_cancelled_unlock")
        lastAlarmAt = Self.stamp()
        finishToIdle(reason: "unlocked")
    }

    // MARK: - Check flow

    private enum Trigger { case lidClose, lidOpen }

    private func runCheck(trigger: String) {
        generation += 1
        let checkID = UUID().uuidString
        let gen = generation
        state = .checking
        EventLog.log(checkID: checkID, event: "check_started", fields: ["trigger": trigger])
        if !dryRun, trigger == "lid_close" { lid.lockScreenNow() }

        // Watchdog: retries × page timeout + 10 s margin (min 30 s), derived
        // from settings so clamped values can never outlive the deadline.
        watchdogWork?.cancel()
        let watchdogSeconds = max(30.0, Double(settings.retries * settings.pageTimeoutSeconds) + 10.0)
        let wd = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == gen, self.state == .checking else { return }
                EventLog.log(checkID: checkID, event: "check_watchdog_timeout")
                // A hung check is UNKNOWN, never absent (spec §2/§4).
                self.lastResult = CheckResult.unknown.rawValue
                self.lastRSSI = "—"
                self.lastCheckAt = Self.stamp()
                self.alarm.playChime()
                self.sendNotification(checkID: checkID, kind: "unknown", enableSiren: false, generation: gen)
                self.finishToSleep(reason: "watchdog")
            }
        }
        watchdogWork = wd
        DispatchQueue.main.asyncAfter(deadline: .now() + watchdogSeconds, execute: wd)

        let address = settings.phoneAddress
        let retries = settings.retries
        let slots = settings.pageTimeoutSlots
        let detector = self.detector
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = detector.checkWithRetries(address: address, retries: retries, timeoutSlots: slots)
            Task { @MainActor in
                guard self.generation == gen, self.state == .checking else { return } // stale result ignored
                self.watchdogWork?.cancel()
                self.applyOutcome(outcome, checkID: checkID, trigger: trigger)
            }
        }
    }

    private func applyOutcome(_ outcome: CheckOutcome, checkID: String, trigger: String) {
        lastResult = outcome.result.rawValue
        lastRSSI = outcome.rssi.map { "\($0)" } ?? "—"
        lastCheckAt = Self.stamp()
        EventLog.log(checkID: checkID, event: "check_result", fields: [
            "result": outcome.result.rawValue, "rssi": outcome.rssi ?? NSNull(),
            "attempts": outcome.attempts, "elapsed": outcome.elapsed, "detail": outcome.detail,
        ])

        switch outcome.result {
        case .found:
            EventLog.log(checkID: checkID, event: "phone_found")
            finishToSleep(reason: "found")
        case .notFound:
            // Transition immediately; notification is fire-and-forget in
            // parallel (queued on failure in its own completion).
            sendNotification(checkID: checkID, kind: "not_found", enableSiren: settings.alarmMode == .siren, generation: generation)
            enterWarning(checkID: checkID)
        case .unknown:
            // UNKNOWN is never "absent" (spec §2): chime, notify, log, sleep.
            // Only siren if the owner explicitly chose that policy (§11.3).
            alarm.playChime()
            sendNotification(checkID: checkID, kind: "unknown", enableSiren: settings.unknownSirens && settings.alarmMode == .siren, generation: generation)
            if settings.unknownSirens && settings.alarmMode == .siren {
                enterWarning(checkID: checkID)
            } else {
                finishToSleep(reason: "unknown")
            }
        }
    }

    /// Fire-and-forget: never blocks a state transition. The completion only
    /// records status (if this generation is still current) and queues on
    /// failure.
    private func sendNotification(checkID: String, kind: String, enableSiren: Bool, generation gen: Int) {
        let payload = Notifier.Payload(
            title: "Sentinel: Mac may be unattended",
            body: "[\(kind.uppercased())] Sentinel check \(checkID) found no phone beside the Mac (\(kind == "unknown" ? "Bluetooth/controller problem — UNKNOWN, not absent" : "phone did not answer")). Siren \(enableSiren ? "will sound" : "suppressed (chime-only / policy)"). If this is you, unlock the Mac to cancel. Time: \(Self.stamp())."
        )
        EventLog.log(checkID: checkID, event: "notify_attempt", fields: ["kind": kind])
        Notifier.send(settings: settings, payload: payload) { [weak self] ok, msg in
            Task { @MainActor in
                guard let self else { return }
                if self.generation == gen {
                    self.notifyStatus = ok ? "sent" : "failed: \(msg) (queued)"
                }
                if !ok { Notifier.enqueue(payload) }
            }
        }
    }

    private func enterWarning(checkID: String) {
        state = .warning
        if !dryRun { alarm.playChime() }
        EventLog.log(checkID: checkID, event: "warning_started", fields: ["seconds": settings.warningSeconds])
        warningWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in self?.enterAlarmingOrChimeEnd(checkID: checkID) }
        }
        warningWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(settings.warningSeconds), execute: work)
    }

    private func enterAlarmingOrChimeEnd(checkID: String) {
        guard state == .warning else { return }
        if settings.alarmMode == .chimeOnly || dryRun {
            // §9 step 4: chime-only week. Log what would have happened; do not siren.
            EventLog.log(checkID: checkID, event: "alarm_suppressed_chime_only")
            if !dryRun { alarm.playChime() }
            finishToSleep(reason: "chime_only_end")
            return
        }
        state = .alarming
        lastAlarmAt = Self.stamp()
        alarm.startSiren()
        EventLog.log(checkID: checkID, event: "siren_started", fields: ["seconds": settings.alarmSeconds])
        alarmWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self, self.state == .alarming else { return }
                self.alarm.stopSiren()
                EventLog.log(checkID: checkID, event: "siren_limit_reached")
                self.finishToSleep(reason: "alarm_limit")
            }
        }
        alarmWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(settings.alarmSeconds), execute: work)
        batteryTimer?.invalidate()
        batteryTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.state == .alarming else { self?.batteryTimer?.invalidate(); return }
                if let pct = Self.batteryPercent(), pct < self.settings.batteryFloorPercent, !Self.isOnACPower() {
                    self.alarm.stopSiren()
                    EventLog.log(checkID: checkID, event: "siren_battery_floor", fields: ["percent": pct])
                    self.finishToSleep(reason: "battery_floor")
                }
            }
        }
    }

    // MARK: - Finishing

    private func finishToSleep(reason: String) {
        // Leaving ALARMING (or any active state) for any reason: stop siren, cancel timers.
        alarm.stopSiren()
        warningWork?.cancel(); alarmWork?.cancel(); batteryTimer?.invalidate(); batteryTimer = nil
        state = .recovering
        EventLog.log(event: "recovering_sleep", fields: ["reason": reason])
        if dryRun { state = .idle; return }
        lid.releaseHold()
        refreshArmed()
        // Sleep now so the Mac does not stay awake in a bag (spec §4).
        // If the lid is open (lid-open check), just go idle instead.
        if lidClosedNow {
            if !lid.sleepNow() {
                // Don't strand in RECOVERING: fall back to idle and retry once.
                EventLog.log(event: "sleep_failed", fields: ["reason": reason])
                state = .idle
                sleepRetryWork?.cancel()
                let retry = DispatchWorkItem { [weak self] in
                    Task { @MainActor in
                        guard let self, self.state == .idle, self.lid.lidClosed(), !self.lid.hasExternalDisplay() else { return }
                        self.lidClosedNow = true
                        if !self.lid.sleepNow() {
                            EventLog.log(event: "sleep_retry_failed", fields: ["reason": reason])
                        }
                    }
                }
                sleepRetryWork = retry
                DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: retry)
            }
        } else {
            state = .idle
        }
        notifyStatus = Notifier.queuedCount > 0 ? "\(Notifier.queuedCount) queued" : notifyStatus
    }

    private func finishToIdle(reason: String) {
        state = .idle
        EventLog.log(event: "idle", fields: ["reason": reason])
        lidClosedNow = lid.lidClosed()
        if !dryRun {
            if lidClosedNow {
                // Idle with the lid shut must not linger awake in a bag.
                lid.releaseHold()
                refreshArmed()
                lid.sleepNow()
                return
            }
            if !lid.hasExternalDisplay() { _ = lid.applyHold() }
        }
        refreshArmed()
    }

    // MARK: - UI actions

    func armNow() {
        if !dryRun, !lid.hasExternalDisplay() { _ = lid.applyHold() }
        refreshArmed()
    }
    func disarmNow() {
        if !dryRun { lid.releaseHold() }
        refreshArmed()
    }
    func testPageNow(completion: @escaping (CheckOutcome) -> Void) {
        let address = settings.phoneAddress
        let slots = settings.pageTimeoutSlots
        let detector = self.detector
        DispatchQueue.global(qos: .userInitiated).async {
            let out = detector.checkOnce(address: address, timeoutSlots: slots, allowAlreadyConnected: false)
            Task { @MainActor in completion(out) }
        }
    }
    func enroll(address: String, completion: @escaping (Int, String) -> Void) {
        let slots = settings.pageTimeoutSlots
        let detector = self.detector
        DispatchQueue.global(qos: .userInitiated).async {
            let lockOut = Shell.output("/usr/sbin/sysadminctl", ["-screenLock", "status"]).lowercased()
            let lockImmediate = lockOut.contains("immediate")
            var found = 0
            for _ in 1...5 {
                // Real pages only: the already-connected shortcut must not count.
                if detector.checkOnce(address: address, timeoutSlots: slots, allowAlreadyConnected: false).result == .found { found += 1 }
                Thread.sleep(forTimeInterval: 1)
            }
            Task { @MainActor in
                self.screenLockImmediate = lockImmediate
                if !lockImmediate {
                    EventLog.log(event: "screenlock_not_immediate", fields: ["detail": "Require password: immediately is not set (enrollment)"])
                }
                if found >= 4 { self.settings.phoneAddress = address }
                completion(found, found >= 4 ? "accepted (\(found)/5)" : "rejected (\(found)/5 — need ≥4; check pairing/range)")
            }
        }
    }

    // MARK: - Helpers

    nonisolated static func stamp() -> String {
        DateFormatter.localizedString(from: Date(), dateStyle: .medium, timeStyle: .medium)
    }

    nonisolated static func batteryPercent() -> Int? {
        guard let sources = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(sources)?.takeRetainedValue() as? [CFTypeRef],
              let first = list.first,
              let desc = IOPSGetPowerSourceDescription(sources, first)?.takeRetainedValue() as? [String: Any],
              let cur = desc[kIOPSCurrentCapacityKey as String] as? Int,
              let max = desc[kIOPSMaxCapacityKey as String] as? Int, max > 0 else { return nil }
        return cur * 100 / max
    }

    nonisolated static func isOnACPower() -> Bool {
        guard let sources = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(sources)?.takeRetainedValue() as? [CFTypeRef],
              let first = list.first,
              let desc = IOPSGetPowerSourceDescription(sources, first)?.takeRetainedValue() as? [String: Any] else { return false }
        return (desc[kIOPSPowerSourceStateKey as String] as? String) == (kIOPSACPowerValue as String)
    }
}

/// @convention(c) power-source callback (captures nothing).
private func sentinelPowerChanged(_ context: UnsafeMutableRawPointer?) {
    guard let context else { return }
    let engine = Unmanaged<Engine>.fromOpaque(context).takeUnretainedValue()
    Task { @MainActor in engine.powerSourceChanged() }
}
