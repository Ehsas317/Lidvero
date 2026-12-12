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
    private(set) var state: EngineState = .idle { didSet { changed() } }
    private(set) var armed = false
    private(set) var lidClosedNow = false { didSet { changed() } }
    private(set) var lastResult: String = "—" { didSet { changed() } }
    private(set) var lastRSSI: String = "—" { didSet { changed() } }
    private(set) var lastCheckAt: String = "never" { didSet { changed() } }
    private(set) var lastAlarmAt: String = "never" { didSet { changed() } }
    private(set) var notifyStatus: String = "not sent" { didSet { changed() } }
    private(set) var recentSummary: String = "No checks yet"
    private(set) var screenLockImmediate: Bool = true {
        didSet { if screenLockImmediate != oldValue { changed() } }
    }
    var onChange: (() -> Void)?

    var snoozed: Bool { settings.snoozedUntil.map { $0 > Date() } ?? false }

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
    private var idleTimer: Timer?
    private var sleepRetryWork: DispatchWorkItem?
    private var confirmWork: DispatchWorkItem?
    private var powerRunLoopSource: CFRunLoopSource?
    private var wasOnAC: Bool?
    private var batteryNotifyBucket = -1
    private var lastInputAt = Date()
    private var observerTokens: [NSObjectProtocol] = []
    private var inputMonitors: [Any] = []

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
        wasOnAC = Self.isOnACPower()
        recentSummary = computeRecentSummary()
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
        observerTokens.append(DistributedNotificationCenter.default().addObserver(forName: NSNotification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.handleUnlock() }
        })
        // Re-arm + flush queued notifications after wake / power changes.
        observerTokens.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.handleWake() }
        })
        // Power-source changes can drop the selector-12 hold: re-apply promptly,
        // not just on the 60 s timer (kept as a safety net).
        if let source = IOPSNotificationCreateRunLoopSource(sentinelPowerChanged, Unmanaged.passUnretained(self).toOpaque()) {
            powerRunLoopSource = source.takeRetainedValue()
            CFRunLoopAddSource(CFRunLoopGetMain(), powerRunLoopSource!, .commonModes)
        }
        reapplyTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.reapplyHoldIfNeeded() }
        }
        idleTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkIdleGuard() }
        }
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown, .scrollWheel, .mouseMoved], handler: { [weak self] _ in
            Task { @MainActor in self?.lastInputAt = Date() }
        }) { inputMonitors.append(monitor) }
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
        } else if !lid.hasExternalDisplay(), !snoozed {
            _ = lid.applyHold(); refreshArmed()
        }
        Notifier.flush(settings: settings) { [weak self] ok, msg in
            Task { @MainActor in self?.notifyStatus = ok ? "queued: \(msg)" : "queued send failed: \(msg)" }
        }
        observerTokens.append(NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] (_: Notification) in
            MainActor.assumeIsolated { self?.lid.releaseHold() }
        })
        // Startup heartbeat (owner info, fire-and-forget): once per launch.
        if !dryRun {
            let pctStr = Self.batteryPercent().map { "\($0)%" } ?? "unknown"
            let powerStr = Self.isOnACPower() ? "AC power" : "battery power"
            let enrolledStr = settings.phoneAddress.isEmpty ? "no" : "yes"
            notifyNow(title: "BAT started", body: "BAT started. Armed: \(armed ? "yes" : "no"). Battery: \(pctStr) (\(powerStr)). Phone enrolled: \(enrolledStr). Notify: \(settings.notifyMethod.rawValue).")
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

    func powerSourceChanged() {
        let nowAC = Self.isOnACPower()
        let wasAC = wasOnAC
        wasOnAC = nowAC
        if !dryRun, let wasAC, wasAC != nowAC {
            let pctStr = Self.batteryPercent().map { "\($0)%" } ?? "unknown"
            notifyNow(title: wasAC ? "BAT: Mac unplugged" : "BAT: Mac plugged in", body: "Mac was \(wasAC ? "unplugged" : "plugged in"). Battery is at \(pctStr) (\(wasAC ? "on battery power" : "on AC power")).")
        }
        if wasAC == true, nowAC == false, settings.checkOnPowerDisconnect, !snoozed,
           state == .idle, !lidClosedNow, !lid.hasExternalDisplay() {
            runCheck(trigger: "power_disconnect")
            return
        }
        reapplyHoldIfNeeded()
    }

    func shutdown() {
        alarm.stopSiren()
        lid.stopObserving()
        lid.releaseHold()
        if let source = powerRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            powerRunLoopSource = nil
        }
        generation += 1
        warningWork?.cancel(); alarmWork?.cancel(); watchdogWork?.cancel(); sleepRetryWork?.cancel(); confirmWork?.cancel()
        idleTimer?.invalidate(); idleTimer = nil
        reapplyTimer?.invalidate(); reapplyTimer = nil
        batteryTimer?.invalidate(); batteryTimer = nil
        for token in observerTokens {
            DistributedNotificationCenter.default().removeObserver(token)
            NSWorkspace.shared.notificationCenter.removeObserver(token)
            NotificationCenter.default.removeObserver(token)
        }
        observerTokens.removeAll()
        for monitor in inputMonitors { NSEvent.removeMonitor(monitor) }
        inputMonitors.removeAll()
    }

    private func refreshArmed() { armed = lid.isArmed; changed() }

    func computeRecentSummary(including currentResult: String? = nil) -> String {
        var results = EventLog.checkResults(limit: currentResult == nil ? 10 : 9).map { $0.result }
        if let currentResult { results.append(currentResult) }
        guard !results.isEmpty else { return "No checks yet" }
        let found = results.filter { $0 == CheckResult.found.rawValue }.count
        let notFound = results.filter { $0 == CheckResult.notFound.rawValue }.count
        let unknown = results.filter { $0 == CheckResult.unknown.rawValue }.count
        return "Last \(results.count) checks: \(found) FOUND · \(notFound) NOT_FOUND · \(unknown) UNKNOWN"
    }

    private func reapplyHoldIfNeeded() {
        // Battery-low owner info (edge-triggered; also when snoozed): before any state guards.
        if !dryRun {
            if Self.isOnACPower() {
                batteryNotifyBucket = -1
            } else if let pct = Self.batteryPercent() {
                let floor = settings.batteryFloorPercent
                let thresholds = Array(Set([20, floor])).sorted(by: >)
                // Hysteresis reset: above highest threshold + 5 (i.e. >25% for the 20% warning).
                if pct > (thresholds.first ?? 20) + 5 {
                    batteryNotifyBucket = -1
                } else {
                    let isCritical = pct <= floor
                    let level = isCritical ? 2 : (pct <= 20 ? 1 : 0)
                    if level > 0, batteryNotifyBucket < level {
                        batteryNotifyBucket = level
                        let threshold = isCritical ? floor : 20
                        EventLog.log(event: "battery_low_notified", fields: ["percent": pct, "threshold": threshold, "critical": isCritical])
                        if isCritical {
                            notifyNow(title: "BAT: Mac battery critical", body: "Mac battery is at \(pct)% (unplugged), at or below the \(floor)% floor. BAT protection will sleep at floor; plug in soon.")
                        } else {
                            notifyNow(title: "BAT: Mac battery low", body: "Mac battery is at \(pct)% (unplugged). BAT protection continues; plug in soon.")
                        }
                    }
                }
            }
        }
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
        // Snoozed: never silently re-arm (battery-floor sleep above still allowed).
        guard !snoozed, state == .idle, !lid.lidClosed(), !lid.hasExternalDisplay() else { return }
        if !lid.isArmed { _ = lid.applyHold() }
        refreshArmed()
    }

    private func checkIdleGuard() {
        guard !dryRun, state == .idle, !lidClosedNow, !snoozed,
              settings.idleGuardMinutes > 0, !lid.hasExternalDisplay() else { return }
        // Global NSEvent monitors are permission-gated; if undelivered, lastInputAt
        // goes stale and would false-trigger. CGEventSource HID idle needs no monitor trust.
        let cgIdle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .null)
        let idleSeconds = min(Date().timeIntervalSince(lastInputAt), cgIdle > 0 ? cgIdle : .infinity)
        if idleSeconds > Double(settings.idleGuardMinutes * 60) {
            EventLog.log(event: "idle_guard_triggered", fields: ["idleSeconds": idleSeconds, "minutes": settings.idleGuardMinutes])
            lid.lockScreenNow()
            runCheck(trigger: "idle_guard")
        }
    }

    private func handleWake() {
        EventLog.log(event: "woke")
        lidClosedNow = lid.lidClosed()
        switch state {
        case .alarming:
            // Wake must not silence an active alarm: keep siren + timers,
            // restarting the player only if sleep stopped it.
            if !alarm.isSirenOn { _ = alarm.startSiren() }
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
            if !lidClosedNow, !lid.hasExternalDisplay(), !snoozed { _ = lid.applyHold(); refreshArmed() }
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
        if snoozed {
            if !dryRun { lid.releaseHold() }
            refreshArmed()
            EventLog.log(event: "skipped_snoozed")
            return
        }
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
            EventLog.log(event: "check_cancelled_lid_opened")
            finishToIdle(reason: "lid_reopened_during_check")
            return
        }
        // In WARNING/ALARMING reopening does NOT cancel — only unlock does.
        guard state == .idle else { return }
        if !dryRun, !lid.hasExternalDisplay(), !snoozed { _ = lid.applyHold() }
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
        warningWork?.cancel(); alarmWork?.cancel(); batteryTimer?.invalidate(); confirmWork?.cancel(); confirmWork = nil
        alarm.stopSiren()
        watchdogWork?.cancel()
        EventLog.log(event: "alarm_cancelled_unlock")
        lastAlarmAt = Self.stamp()
        finishToIdle(reason: "unlocked")
    }

    // MARK: - Check flow

    private func runCheck(trigger: String) {
        generation += 1
        let checkID = UUID().uuidString
        let gen = generation
        state = .checking
        EventLog.log(checkID: checkID, event: "check_started", fields: ["trigger": trigger])
        if !dryRun, trigger == "lid_close" || trigger == "power_disconnect" || trigger == "idle_guard" { lid.lockScreenNow() }

        // Watchdog: retries × page timeout + inter-attempt gaps ((retries-1) × 3 s) + 10 s margin (min 30 s).
        watchdogWork?.cancel()
        let watchdogSeconds = max(30.0, Double(settings.retries * settings.pageTimeoutSeconds) + Double(max(0, settings.retries - 1) * 3) + 10.0)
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
                self.applyOutcome(outcome, checkID: checkID)
            }
        }
    }

    private func applyOutcome(_ outcome: CheckOutcome, checkID: String) {
        lastResult = outcome.result.rawValue
        lastRSSI = outcome.rssi.map { "\($0)" } ?? "—"
        lastCheckAt = Self.stamp()
        recentSummary = computeRecentSummary(including: outcome.result.rawValue)
        EventLog.log(checkID: checkID, event: "check_result", fields: [
            "result": outcome.result.rawValue, "rssi": outcome.rssi ?? NSNull(),
            "attempts": outcome.attempts, "elapsed": outcome.elapsed, "detail": outcome.detail,
            "recent": recentSummary,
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
        let recentSuffix = kind == "not_found" ? " Recent checks: \(recentSummary)." : ""
        let payload = Notifier.Payload(
            title: "Sentinel: Mac may be unattended",
            body: "[\(kind.uppercased())] Sentinel check \(checkID) found no phone beside the Mac (\(kind == "unknown" ? "Bluetooth/controller problem — UNKNOWN, not absent" : "phone did not answer")). Siren \(enableSiren ? "will sound" : "suppressed (chime-only / policy)"). If this is you, unlock the Mac to cancel. Time: \(Self.stamp()).\(recentSuffix)"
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

    /// Fire-and-forget owner-info notification (same pattern as "siren ended"
    /// in finishToSleep): never blocks a transition; failure enqueues for
    /// retry. Only the status update is generation-gated, so an informational
    /// alert is not lost if a check starts before the send completes.
    private func notifyNow(title: String, body: String) {
        guard !dryRun else { return }
        let gen = generation
        let payload = Notifier.Payload(title: title, body: body)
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

    @discardableResult
    private func startSirenChecked(checkID: String?) -> Bool {
        let ok = alarm.startSiren()
        if !ok {
            EventLog.log(checkID: checkID, event: "siren_degraded", fields: ["detail": "startSiren not verified playing on built-in output"])
            alarm.playChime()
        }
        return ok
    }

    private func scheduleAlarmLimits(checkID: String) {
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

    private func enterAlarmingOrChimeEnd(checkID: String) {
        guard state == .warning else { return }
        if settings.confirmBeforeSiren {
            // Confirm page in dryRun/chimeOnly too (fake detector in tests);
            // proceeding logic below still suppresses the siren there.
            confirmWork?.cancel()
            let gen = generation
            let address = settings.phoneAddress
            let slots = settings.pageTimeoutSlots
            let detector = self.detector
            var workRef: DispatchWorkItem?
            let work = DispatchWorkItem { [weak self] in
                let outcome = detector.checkOnce(address: address, timeoutSlots: slots, allowAlreadyConnected: true)
                Task { @MainActor in
                    guard let self, self.generation == gen, self.state == .warning,
                          let workRef, !workRef.isCancelled else { return }
                    self.confirmWork = nil
                    if outcome.result == .found {
                        EventLog.log(checkID: checkID, event: "confirm_found", fields: ["detail": outcome.detail])
                        self.finishToSleep(reason: "confirm_found")
                    } else {
                        EventLog.log(checkID: checkID, event: "confirm_not_found", fields: ["result": outcome.result.rawValue])
                        self.proceedToAlarmOrChimeEnd(checkID: checkID)
                    }
                }
            }
            workRef = work
            confirmWork = work
            DispatchQueue.global(qos: .userInitiated).async(execute: work)
            return
        }
        proceedToAlarmOrChimeEnd(checkID: checkID)
    }

    private func proceedToAlarmOrChimeEnd(checkID: String) {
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
        if startSirenChecked(checkID: checkID) {
            EventLog.log(checkID: checkID, event: "siren_started", fields: ["seconds": settings.alarmSeconds])
        }
        scheduleAlarmLimits(checkID: checkID)
    }

    // MARK: - Finishing

    private func finishToSleep(reason: String) {
        // Leaving ALARMING (or any active state) for any reason: stop siren, cancel timers.
        alarm.stopSiren()
        warningWork?.cancel(); alarmWork?.cancel(); batteryTimer?.invalidate(); batteryTimer = nil
        confirmWork?.cancel(); confirmWork = nil
        state = .recovering
        EventLog.log(event: "recovering_sleep", fields: ["reason": reason])
        if !dryRun, reason == "alarm_limit" || reason == "battery_floor" {
            let gen = generation
            let payload = Notifier.Payload(title: "BAT: siren ended", body: "BAT: siren ended (\(reason)), Mac sleeping now")
            Notifier.send(settings: settings, payload: payload) { [weak self] ok, msg in
                Task { @MainActor in
                    guard let self, self.generation == gen else { return }
                    self.notifyStatus = ok ? "sent" : "failed: \(msg) (queued)"
                    if !ok { Notifier.enqueue(payload) }
                }
            }
        }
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
        confirmWork?.cancel(); confirmWork = nil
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
            if !lid.hasExternalDisplay(), !snoozed { _ = lid.applyHold() }
        }
        refreshArmed()
    }

    // MARK: - UI actions

    func snooze(minutes: Int) {
        settings.snoozedUntil = Date().addingTimeInterval(Double(minutes * 60))
        if armed {
            if !dryRun { lid.releaseHold() }
            refreshArmed()
        }
        EventLog.log(event: "snoozed", fields: ["minutes": minutes])
        changed()
    }

    func panicNow() {
        settings.snoozedUntil = nil
        guard state != .warning, state != .alarming else { changed(); return }
        generation += 1
        watchdogWork?.cancel(); warningWork?.cancel(); confirmWork?.cancel(); confirmWork = nil
        EventLog.log(event: "panic_started")
        state = .alarming
        lastAlarmAt = Self.stamp()
        _ = startSirenChecked(checkID: nil)
        let checkID = UUID().uuidString
        sendNotification(checkID: checkID, kind: "panic", enableSiren: true, generation: generation)
        scheduleAlarmLimits(checkID: checkID)
        changed()
    }

    func sendTestNotification(completion: @escaping (Bool, String) -> Void) {
        guard settings.notifyMethod != .none else {
            notifyStatus = "not configured"
            EventLog.log(event: "notify_test", fields: ["ok": false, "msg": "not configured"])
            completion(false, "not configured")
            return
        }
        let payload = Notifier.Payload(title: "BAT test", body: "Sentinel test notification. Time: \(Self.stamp()).")
        Notifier.send(settings: settings, payload: payload) { [weak self] ok, msg in
            Task { @MainActor in
                guard let self else { completion(ok, msg); return }
                if ok { self.settings.lastNotifyTestAt = Date() }
                self.notifyStatus = ok ? "sent" : "failed: \(msg)"
                EventLog.log(event: "notify_test", fields: ["ok": ok, "msg": msg])
                completion(ok, msg)
            }
        }
    }

    func armNow() {
        if snoozed { EventLog.log(event: "snooze_cleared") }
        settings.snoozedUntil = nil
        if !dryRun, !lid.hasExternalDisplay() { _ = lid.applyHold() }
        refreshArmed()
        changed()
    }
    func disarmNow() {
        // Disarm doubles as a 60-min snooze so the 60 s reapply timer cannot
        // silently re-arm within the hour; armNow()/snooze() override it.
        settings.snoozedUntil = Date().addingTimeInterval(60 * 60)
        if !dryRun { lid.releaseHold() }
        refreshArmed()
        EventLog.log(event: "disarmed_snoozed", fields: ["minutes": 60])
        changed()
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
