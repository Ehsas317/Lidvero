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

/// BAT state machine (spec §5). All transitions on the main actor;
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

    var settings = BATSettings()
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
    private var confirmWork: DispatchWorkItem?
    private var sleepVerifyWork: DispatchWorkItem?

    // Episode identity + recovery state (RECOVERY-DESIGN §§2–5).
    private var episodeID: String?
    private var lastTerminatedEpisodeID: String?
    private var awaitingLidOpenAfterEpisode = false
    private var lockFallbackArmed = false
    private var episodeLockConfirmed: Bool?
    private var episodeSavedAudio: JournalSavedAudio?
    private var episodeTrigger = ""
    private var episodeStartedWall = Date()
    private var lidClosedAtStart = false
    private var episodeDeadlineContinuous: ContinuousClock.Instant?
    private var episodeDeadlineWall: Date?
    private var episodeDurationSeconds: Double?
    private var episodeDeadlineContinuousSeconds: UInt64?

    /// Injectable lock-state seam for selftests; nil provider ⇒ live
    /// `lid.isScreenLocked()` (see `currentLockState()`).
    var lockStateProvider: (() -> Bool?)?

    private func currentLockState() -> Bool? { lockStateProvider?() ?? lid.isScreenLocked() }

    /// Teardown paths mint-and-adopt defensively so cleanup's stale-ID
    /// guard can never strand the engine in CHECKING without an episodeID.
    /// (Unreachable in practice: beginEpisode is the sole CHECKING entry.)
    private func teardownEpisodeID() -> String {
        if let episodeID { return episodeID }
        let id = UUID().uuidString
        episodeID = id
        return id
    }
    private var powerRunLoopSource: CFRunLoopSource?
    private var wasOnAC: Bool?
    private var batteryNotifyBucket = -1
    private var lastInputAt = Date()
    private var observerTokens: [NSObjectProtocol] = []
    private var inputMonitors: [Any] = []

    init(detector: PhoneDetector = BluetoothPageDetector(), dryRun: Bool = false) {
        self.detector = detector
        self.dryRun = dryRun
        lid.assertionsEnabled = !dryRun // refcount still counted under dryRun; no IOPM call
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
        if let source = IOPSNotificationCreateRunLoopSource(batPowerChanged, Unmanaged.passUnretained(self).toOpaque()) {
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
        // Launch reconcile (§2) runs before any fresh-check logic; only a
        // missing/corrupt journal falls through to the branches below.
        if reconcilePersistedEpisodeAtLaunch() {
            refreshArmed()
        } else if lidClosedNow {
            if lid.hasExternalDisplay() {
                // Docked: no check, no sleep — a desktop on an external display
                // must stay up. The hold was already reset above.
                refreshArmed()
                EventLog.log(event: "skipped_docked")
            } else {
                // Launched/restarted with the lid closed and nobody watching:
                // run one bounded check, then cleanup releases + sleeps.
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
            EventLog.log(event: "screenlock_not_immediate", fields: ["detail": "Require password: immediately is not set; BAT arms anyway (spec §11 surface-only)"])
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
        // Mid-episode power change (§4/P0-2): reapply holds + re-derive the
        // remaining cap from the stored deadline (a plug-in can force a
        // brief sleep; the deadline must survive it). Lock recheck belongs
        // to handleWake, which fires separately if the flip slept the Mac.
        if (state == .checking || state == .warning || state == .alarming), let id = episodeID {
            reapplyEpisodeHolds(episodeID: id, event: "power")
            if state == .warning {
                if let r = remainingContinuous(), r <= .zero {
                    warningWork?.cancel()
                    enterAlarmingOrChimeEnd(episodeID: id)
                } else if let r = remainingContinuous() {
                    scheduleWarningWork(episodeID: id, after: r)
                }
            } else if state == .alarming {
                if let r = remainingContinuous(), r <= .zero {
                    EventLog.log(checkID: id, event: "siren_limit_reached")
                    cleanup(episodeID: id, reason: "alarm_limit", destination: .sleep)
                } else if remainingContinuous() != nil {
                    scheduleAlarmLimits(episodeID: id)
                }
            }
            return
        }
        if wasAC == true, nowAC == false, settings.checkOnPowerDisconnect, !snoozed,
           state == .idle, !lidClosedNow, !lid.hasExternalDisplay() {
            runCheck(trigger: "power_disconnect")
            return
        }
        reapplyHoldIfNeeded()
    }

    func shutdown() {
        // NOT cleanup (§5): journal is deliberately retained so the next
        // launch reconciles the interrupted episode (§2).
        alarm.stopSiren()
        lid.forceReleaseIdleAssertions()
        lid.stopObserving()
        lid.releaseHold()
        if let source = powerRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            powerRunLoopSource = nil
        }
        generation += 1
        warningWork?.cancel(); alarmWork?.cancel(); watchdogWork?.cancel(); sleepVerifyWork?.cancel(); confirmWork?.cancel()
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
            // Wake must not silence an active alarm: reapply holds, restart
            // the player only if sleep stopped it, and resume against the
            // original deadline (sleep time counts against the cap, §4).
            if let id = episodeID {
                reapplyEpisodeHolds(episodeID: id, event: "wake")
                if !alarm.isSirenOn { _ = startSirenChecked(episodeID: id) }
                if let r = remainingContinuous(), r <= .zero {
                    EventLog.log(checkID: id, event: "siren_limit_reached")
                    cleanup(episodeID: id, reason: "alarm_limit", destination: .sleep)
                } else {
                    if remainingContinuous() != nil { scheduleAlarmLimits(episodeID: id) }
                    EventLog.log(event: "woke_alarming_kept")
                }
            } else {
                if !alarm.isSirenOn { _ = alarm.startSiren() }
                EventLog.log(event: "woke_alarming_kept")
            }
        case .warning:
            // §4: recheck lock, then remaining time (extends woke_warning_kept).
            guard let id = episodeID else {
                EventLog.log(event: "woke_warning_kept")
                break
            }
            reapplyEpisodeHolds(episodeID: id, event: "wake")
            switch currentLockState() {
            case false:
                // Owner returned while asleep.
                EventLog.log(checkID: id, event: "woke_unlocked")
                cleanup(episodeID: id, reason: "woke_unlocked", destination: .idle)
            case nil:
                episodeLockConfirmed = nil
                lockFallbackArmed = true
                writeJournal(state: "WARNING")
                EventLog.log(checkID: id, event: "lock_unconfirmed_at_warning", fields: ["context": "wake"])
                if let r = remainingContinuous(), r <= .zero {
                    warningWork?.cancel()
                    EventLog.log(event: "woke_warning_kept")
                    enterAlarmingOrChimeEnd(episodeID: id)
                } else {
                    if let r = remainingContinuous() { scheduleWarningWork(episodeID: id, after: r) }
                    EventLog.log(event: "woke_warning_kept")
                }
            case true:
                episodeLockConfirmed = true
                if lockFallbackArmed {
                    lockFallbackArmed = false
                    writeJournal(state: "WARNING")
                    EventLog.log(checkID: id, event: "lock_fallback_disarmed")
                }
                if let r = remainingContinuous(), r <= .zero {
                    warningWork?.cancel()
                    EventLog.log(event: "woke_warning_kept")
                    enterAlarmingOrChimeEnd(episodeID: id)
                } else {
                    if let r = remainingContinuous() { scheduleWarningWork(episodeID: id, after: r) }
                    EventLog.log(event: "woke_warning_kept")
                }
            }
        case .checking:
            // Interrupted by sleep: UNKNOWN (never absent), same episodeID
            // (the old fresh-UUID mint is deleted, §2/§4).
            generation += 1
            watchdogWork?.cancel()
            lastResult = CheckResult.unknown.rawValue
            lastRSSI = "—"
            lastCheckAt = Self.stamp()
            let id = teardownEpisodeID()
            EventLog.log(checkID: id, event: "check_interrupted_by_wake")
            let toWarning = settings.unknownSirens && settings.alarmMode == .siren
            if !toWarning { alarm.playChime() } // enterWarning chimes on the warning path
            sendNotification(episodeID: id, kind: "unknown", enableSiren: toWarning, generation: generation)
            if toWarning {
                reapplyEpisodeHolds(episodeID: id, event: "wake")
                enterWarning(episodeID: id)
            } else {
                cleanup(episodeID: id, reason: "wake_interrupted", destination: .sleep)
            }
        case .idle, .recovering:
            if awaitingLidOpenAfterEpisode && lidClosedNow {
                // Same physical closure as the finished episode: stay
                // latched in RECOVERING instead of re-arming a fresh check.
                EventLog.log(event: "woke_still_closed_latched")
            } else {
                awaitingLidOpenAfterEpisode = false
                state = .idle
                refreshArmed()
                if !lidClosedNow, !lid.hasExternalDisplay(), !snoozed { _ = lid.applyHold(); refreshArmed() }
            }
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
        // One episode per physical closure (§5 latch): a terminal sleep
        // failure / spurious wake must not mint a second episode.
        if awaitingLidOpenAfterEpisode {
            EventLog.log(event: "lid_close_ignored_latched")
            return
        }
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
        // Lid observed open: the physical closure that cleanup latched on
        // has ended (cleanup re-latches only if it ends with the lid shut).
        awaitingLidOpenAfterEpisode = false
        if state == .checking {
            // Reopening during a check cancels it (spec §5/§10).
            EventLog.log(checkID: episodeID, event: "check_cancelled_lid_opened")
            cleanup(episodeID: teardownEpisodeID(), reason: "lid_reopened_during_check", destination: .idle)
            return
        }
        if state == .warning || state == .alarming {
            // Confirmed lock: reopening does NOT cancel — only unlock does
            // (settled rule). Unconfirmed lock (§3 fallback): no unlock
            // event will ever arrive, so lid-open cancels this episode.
            if lockFallbackArmed, let id = episodeID {
                EventLog.log(checkID: id, event: "episode_cancelled_lid_open_lock_unconfirmed")
                cleanup(episodeID: id, reason: "lid_open_lock_unconfirmed", destination: .idle)
            } else {
                EventLog.log(event: "lid_opened_during_episode_ignored")
            }
            return
        }
        if state == .recovering { state = .idle } // latch cleared above; rejoin idle handling
        guard state == .idle else { return }
        if !dryRun, !lid.hasExternalDisplay(), !snoozed { _ = lid.applyHold() }
        refreshArmed()
        if settings.checkOnLidOpen { runCheck(trigger: "lid_open") }
        else { EventLog.log(event: "lid_opened") }
    }

    func handleUnlock() {
        if state == .checking {
            EventLog.log(checkID: episodeID, event: "check_cancelled_unlock")
            cleanup(episodeID: teardownEpisodeID(), reason: "unlocked", destination: .idle)
            return
        }
        guard state == .warning || state == .alarming, let id = episodeID else { return }
        EventLog.log(checkID: id, event: "alarm_cancelled_unlock")
        lastAlarmAt = Self.stamp()
        cleanup(episodeID: id, reason: "unlocked", destination: .idle)
    }

    // MARK: - Check flow

    /// Acquires the idle assertion BEFORE lockScreenNow()/the BT page (§1),
    /// snapshots the pre-episode audio baseline (AlarmPlayer exposes no
    /// snapshot API today, so `episodeSavedAudio` stays nil — see
    /// EpisodeJournal.swift), and writes the CHECKING journal (§2).
    private func beginEpisode(trigger: String, watchdogSeconds: Double) -> String {
        let id = UUID().uuidString
        episodeID = id
        episodeTrigger = trigger
        episodeStartedWall = Date()
        episodeSavedAudio = nil
        episodeLockConfirmed = nil
        lockFallbackArmed = false
        episodeDeadlineContinuous = nil
        episodeDeadlineContinuousSeconds = nil
        lidClosedAtStart = lidClosedNow
        acquireEpisodeAssertion(episodeID: id, state: "CHECKING")
        episodeDeadlineWall = episodeStartedWall.addingTimeInterval(watchdogSeconds)
        episodeDurationSeconds = watchdogSeconds
        writeJournal(state: "CHECKING")
        return id
    }

    private func acquireEpisodeAssertion(episodeID: String, state: String) {
        let before = lid.idleAssertionRefCount
        let ok = lid.acquireIdleAssertion(reason: "BAT episode \(episodeID) \(state)")
        EventLog.log(checkID: episodeID, event: "idle_assertion_acquired", fields: [
            "refCountBefore": before, "refCountAfter": lid.idleAssertionRefCount, "ok": ok,
        ])
    }

    private func writeJournal(state: String) {
        guard let id = episodeID else { return }
        let journal = EpisodeJournal(
            episodeID: id, state: state, trigger: episodeTrigger,
            startedWall: episodeStartedWall, deadlineWall: episodeDeadlineWall,
            durationSeconds: episodeDurationSeconds,
            deadlineContinuousSeconds: episodeDeadlineContinuousSeconds,
            lockConfirmed: episodeLockConfirmed, lockFallbackArmed: lockFallbackArmed,
            savedAudio: episodeSavedAudio, lidClosedAtStart: lidClosedAtStart)
        if EpisodeJournalStore.write(journal) {
            EventLog.log(checkID: id, event: "episode_journal_written", fields: ["state": state])
        } else {
            EventLog.log(checkID: id, event: "episode_journal_write_failed", fields: ["state": state])
        }
    }

    private func runCheck(trigger: String) {
        generation += 1
        let gen = generation
        // Watchdog: retries × page timeout + inter-attempt gaps ((retries-1) × 3 s) + 10 s margin (min 30 s).
        let watchdogSeconds = max(30.0, Double(settings.retries * settings.pageTimeoutSeconds) + Double(max(0, settings.retries - 1) * 3) + 10.0)
        let episodeID = beginEpisode(trigger: trigger, watchdogSeconds: watchdogSeconds)
        state = .checking
        EventLog.log(checkID: episodeID, event: "check_started", fields: ["trigger": trigger])
        if !dryRun, trigger == "lid_close" || trigger == "power_disconnect" || trigger == "idle_guard" { lid.lockScreenNow() }

        watchdogWork?.cancel()
        let wd = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == gen, self.state == .checking, self.episodeID == episodeID else { return }
                EventLog.log(checkID: episodeID, event: "check_watchdog_timeout")
                // A hung check is UNKNOWN, never absent (spec §2/§4).
                self.lastResult = CheckResult.unknown.rawValue
                self.lastRSSI = "—"
                self.lastCheckAt = Self.stamp()
                self.alarm.playChime()
                self.sendNotification(episodeID: episodeID, kind: "unknown", enableSiren: false, generation: gen)
                self.cleanup(episodeID: episodeID, reason: "watchdog", destination: .sleep)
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
                guard self.generation == gen, self.state == .checking, self.episodeID == episodeID else { return } // stale result ignored
                self.watchdogWork?.cancel()
                self.applyOutcome(outcome, episodeID: episodeID)
            }
        }
    }

    private func applyOutcome(_ outcome: CheckOutcome, episodeID: String) {
        lastResult = outcome.result.rawValue
        lastRSSI = outcome.rssi.map { "\($0)" } ?? "—"
        lastCheckAt = Self.stamp()
        recentSummary = computeRecentSummary(including: outcome.result.rawValue)
        EventLog.log(checkID: episodeID, event: "check_result", fields: [
            "result": outcome.result.rawValue, "rssi": outcome.rssi ?? NSNull(),
            "attempts": outcome.attempts, "elapsed": outcome.elapsed, "detail": outcome.detail,
            "recent": recentSummary,
        ])

        switch outcome.result {
        case .found:
            EventLog.log(checkID: episodeID, event: "phone_found")
            cleanup(episodeID: episodeID, reason: "found", destination: .sleep)
        case .notFound:
            // Transition immediately; notification is fire-and-forget in
            // parallel (queued on failure in its own completion).
            sendNotification(episodeID: episodeID, kind: "not_found", enableSiren: settings.alarmMode == .siren, generation: generation)
            enterWarning(episodeID: episodeID)
        case .unknown:
            // UNKNOWN is never "absent" (spec §2): chime, notify, log, sleep.
            // Only siren if the owner explicitly chose that policy (§11.3).
            alarm.playChime()
            sendNotification(episodeID: episodeID, kind: "unknown", enableSiren: settings.unknownSirens && settings.alarmMode == .siren, generation: generation)
            if settings.unknownSirens && settings.alarmMode == .siren {
                enterWarning(episodeID: episodeID)
            } else {
                cleanup(episodeID: episodeID, reason: "unknown", destination: .sleep)
            }
        }
    }

    /// Fire-and-forget: never blocks a state transition. The completion only
    /// records status (if this generation is still current) and queues on
    /// failure.
    private func sendNotification(episodeID: String, kind: String, enableSiren: Bool, generation gen: Int) {
        let recentSuffix = kind == "not_found" ? " Recent checks: \(recentSummary)." : ""
        // NOTE: Payload.episodeID (Notify-wave frozen contract) is not set
        // here yet — title/body construction keeps working either way;
        // pass `episodeID: episodeID` once Notify.swift gains the field.
        let payload = Notifier.Payload(
            title: "BAT: Mac may be unattended",
            body: "[\(kind.uppercased())] BAT check \(episodeID) found no phone beside the Mac (\(kind == "unknown" ? "Bluetooth/controller problem — UNKNOWN, not absent" : "phone did not answer")). Siren \(enableSiren ? "will sound" : "suppressed (chime-only / policy)"). If this is you, unlock the Mac to cancel. Time: \(Self.stamp()).\(recentSuffix)"
        )
        EventLog.log(checkID: episodeID, event: "notify_attempt", fields: ["kind": kind])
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
    /// in cleanup): never blocks a transition; failure enqueues for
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

    // MARK: - Episode deadlines (§4)

    static func durationSecondsValue(_ d: Duration) -> Double {
        Double(d.components.seconds) + Double(d.components.attoseconds) * 1e-18
    }

    private static func makeDuration(seconds: Double) -> Duration {
        .milliseconds(Int(max(0, seconds) * 1000))
    }

    private func setEpisodeDeadline(_ duration: Duration) {
        episodeDeadlineContinuous = ContinuousClock.now + duration
        let secs = Self.durationSecondsValue(duration)
        episodeDurationSeconds = secs
        episodeDeadlineWall = Date().addingTimeInterval(secs)
        let base = mach_continuous_time()
        let ns = UInt64(max(0, duration.components.seconds)) * 1_000_000_000
            + UInt64(max(0, duration.components.attoseconds)) / 1_000_000_000
        episodeDeadlineContinuousSeconds = base &+ ns
    }

    /// In-process authority: ContinuousClock counts across system sleep,
    /// unlike DispatchTime. May be ≤ 0 (deadline genuinely reached).
    private func remainingContinuous() -> Duration? {
        episodeDeadlineContinuous.map { ContinuousClock.now.duration(to: $0) }
    }

    /// Cross-relaunch authority: clamp(wallDeadline − now, 0, duration) so
    /// a backwards wall-clock jump can never extend a cap past its nominal
    /// length; a forwards jump expires it immediately. Both logged.
    private func effectiveRemaining() -> Duration? {
        guard let wall = episodeDeadlineWall else { return remainingContinuous() }
        let raw = wall.timeIntervalSinceNow
        let cap = episodeDurationSeconds ?? raw
        if raw > cap {
            EventLog.log(checkID: episodeID, event: "wall_deadline_clamped", fields: [
                "rawRemaining": raw, "cap": cap,
            ])
        }
        return Self.makeDuration(seconds: min(max(raw, 0), max(cap, 0)))
    }

    private func enterWarning(episodeID: String) {
        state = .warning
        if !dryRun { alarm.playChime() }
        // §3 authoritative lock recheck (synchronous on MainActor; the
        // displaysleepnow from CHECKING entry has had the page duration to
        // settle). Unconfirmed ⇒ lid-open cancels this episode (fallback).
        let locked = currentLockState()
        switch locked {
        case true:
            episodeLockConfirmed = true
            lockFallbackArmed = false
        case false:
            episodeLockConfirmed = false
            lockFallbackArmed = true
        case nil:
            episodeLockConfirmed = nil
            lockFallbackArmed = true
        }
        setEpisodeDeadline(.seconds(settings.warningSeconds))
        EventLog.log(checkID: episodeID, event: "warning_started", fields: [
            "seconds": settings.warningSeconds,
            "lockState": locked.map { $0 ? "locked" : "unlocked" } ?? "unknown",
            "lockFallbackArmed": lockFallbackArmed,
        ])
        if lockFallbackArmed {
            EventLog.log(checkID: episodeID, event: "lock_unconfirmed_at_warning")
        }
        writeJournal(state: "WARNING")
        scheduleWarningWork(episodeID: episodeID, after: .seconds(settings.warningSeconds))
    }

    private func scheduleWarningWork(episodeID: String, after: Duration) {
        warningWork?.cancel()
        let gen = generation
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self, self.episodeID == episodeID, self.state == .warning,
                      self.generation == gen else { return }
                // Early/spurious fire (wake, reschedule race): re-derive
                // from the stored deadline and re-arm, never transition early.
                if let r = self.remainingContinuous(), r > .zero {
                    EventLog.log(checkID: episodeID, event: "deadline_recheck", fields: [
                        "remainingSeconds": Self.durationSecondsValue(r),
                    ])
                    self.scheduleWarningWork(episodeID: episodeID, after: r)
                    return
                }
                self.enterAlarmingOrChimeEnd(episodeID: episodeID)
            }
        }
        warningWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.durationSecondsValue(after), execute: work)
    }

    @discardableResult
    private func startSirenChecked(episodeID: String?) -> Bool {
        let ok = alarm.startSiren()
        if !ok {
            EventLog.log(checkID: episodeID, event: "siren_degraded", fields: ["detail": "startSiren not verified playing on built-in output"])
            alarm.playChime()
        }
        return ok
    }

    /// Cap work is scheduled for the *remaining* duration (stored deadline
    /// is authoritative, §4) and re-checks before acting. Resuming after a
    /// wake/power event just re-calls this — the deadline is never reset.
    private func scheduleAlarmLimits(episodeID: String) {
        alarmWork?.cancel()
        let gen = generation
        let after = remainingContinuous() ?? .seconds(settings.alarmSeconds)
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self, self.episodeID == episodeID, self.state == .alarming,
                      self.generation == gen else { return }
                if let r = self.remainingContinuous(), r > .zero {
                    EventLog.log(checkID: episodeID, event: "deadline_recheck", fields: [
                        "remainingSeconds": Self.durationSecondsValue(r),
                    ])
                    self.scheduleAlarmLimits(episodeID: episodeID)
                    return
                }
                EventLog.log(checkID: episodeID, event: "siren_limit_reached")
                self.cleanup(episodeID: episodeID, reason: "alarm_limit", destination: .sleep)
            }
        }
        alarmWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.durationSecondsValue(after), execute: work)
        batteryTimer?.invalidate()
        if !dryRun {
            batteryTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.episodeID == episodeID, self.state == .alarming else { self?.batteryTimer?.invalidate(); return }
                    if let pct = Self.batteryPercent(), pct < self.settings.batteryFloorPercent, !Self.isOnACPower() {
                        EventLog.log(checkID: episodeID, event: "siren_battery_floor", fields: ["percent": pct])
                        self.cleanup(episodeID: episodeID, reason: "battery_floor", destination: .sleep)
                    }
                }
            }
        } else {
            batteryTimer = nil
        }
    }

    private func enterAlarmingOrChimeEnd(episodeID: String) {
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
                    guard let self, self.generation == gen, self.episodeID == episodeID, self.state == .warning,
                          let workRef, !workRef.isCancelled else { return }
                    self.confirmWork = nil
                    if outcome.result == .found {
                        EventLog.log(checkID: episodeID, event: "confirm_found", fields: ["detail": outcome.detail])
                        self.cleanup(episodeID: episodeID, reason: "confirm_found", destination: .sleep)
                    } else {
                        EventLog.log(checkID: episodeID, event: "confirm_not_found", fields: ["result": outcome.result.rawValue])
                        self.proceedToAlarmOrChimeEnd(episodeID: episodeID)
                    }
                }
            }
            workRef = work
            confirmWork = work
            DispatchQueue.global(qos: .userInitiated).async(execute: work)
            return
        }
        proceedToAlarmOrChimeEnd(episodeID: episodeID)
    }

    private func proceedToAlarmOrChimeEnd(episodeID: String) {
        guard state == .warning else { return }
        if settings.alarmMode == .chimeOnly || dryRun {
            // §9 step 4: chime-only week. Log what would have happened; do not siren.
            EventLog.log(checkID: episodeID, event: "alarm_suppressed_chime_only")
            if !dryRun { alarm.playChime() }
            cleanup(episodeID: episodeID, reason: "chime_only_end", destination: .sleep)
            return
        }
        state = .alarming
        lastAlarmAt = Self.stamp()
        setEpisodeDeadline(.seconds(settings.alarmSeconds))
        // §2 ordering: journal (fsync) BEFORE forcing audio, so a crash
        // between force-volume and journal-write is impossible.
        writeJournal(state: "ALARMING")
        if startSirenChecked(episodeID: episodeID) {
            EventLog.log(checkID: episodeID, event: "siren_started", fields: ["seconds": settings.alarmSeconds])
        }
        scheduleAlarmLimits(episodeID: episodeID)
    }

    // MARK: - Finishing (§5 single idempotent cleanup)

    private enum CleanupDestination { case sleep, idle }

    /// The ONLY exit from an episode. Idempotent and stale-ID safe: a late
    /// completion from a dead episode can never tear down a live one.
    /// Order: guards → cancel timers → audio stop/restore → assertion
    /// release → selector-12/pmset release + read-back → journal clear →
    /// latch + destination. No early returns inside the sequence.
    private func cleanup(episodeID: String, reason: String, destination: CleanupDestination) {
        guard episodeID == self.episodeID else {
            EventLog.log(checkID: episodeID, event: "cleanup_stale_episode", fields: [
                "current": self.episodeID ?? NSNull(),
            ])
            return
        }
        guard lastTerminatedEpisodeID != episodeID else {
            EventLog.log(checkID: episodeID, event: "cleanup_already_done")
            return
        }
        lastTerminatedEpisodeID = episodeID
        generation += 1
        warningWork?.cancel(); warningWork = nil
        alarmWork?.cancel(); alarmWork = nil
        watchdogWork?.cancel(); watchdogWork = nil
        confirmWork?.cancel(); confirmWork = nil
        sleepVerifyWork?.cancel(); sleepVerifyWork = nil
        batteryTimer?.invalidate(); batteryTimer = nil

        // Audio: stop + restore regardless of degraded-siren state
        // (AlarmPlayer restores whenever audio was forced).
        alarm.stopSiren()

        let refBefore = lid.idleAssertionRefCount
        lid.forceReleaseIdleAssertions()
        EventLog.log(checkID: episodeID, event: "idle_assertion_released", fields: [
            "refCountBefore": refBefore, "refCountAfter": lid.idleAssertionRefCount,
        ])

        if !dryRun {
            lid.releaseHold()
            let causesSleep = lid.clamshellCausesSleep()
            EventLog.log(checkID: episodeID, event: "episode_hold_released", fields: [
                "clamshellCausesSleep": causesSleep,
            ])
            if !causesSleep {
                EventLog.log(checkID: episodeID, event: "hold_not_released_after_cleanup")
            }
            refreshArmed()
        }

        // Journal clear: after audio restore (a crash before this just
        // re-restores idempotently at relaunch), before sleep.
        if EpisodeJournalStore.clear(episodeID: episodeID) {
            EventLog.log(checkID: episodeID, event: "episode_journal_cleared")
        } else {
            EventLog.log(checkID: episodeID, event: "episode_journal_clear_skipped")
        }

        // Effective destination: caller asserts, physical lid re-checked.
        var effective = destination
        if destination == .idle, lidClosedNow, !lid.hasExternalDisplay() {
            EventLog.log(checkID: episodeID, event: "cleanup_destination_fallthrough_sleep", fields: ["reason": reason])
            effective = .sleep
        } else if destination == .sleep, !lidClosedNow || lid.hasExternalDisplay() {
            EventLog.log(checkID: episodeID, event: "cleanup_destination_fallthrough_idle", fields: ["reason": reason])
            effective = .idle
        }

        // Latch (§5): one episode per physical closure. A .sleep ending (or
        // any ending with the lid shut) must not re-trigger on spurious
        // wake; handleLidOpened/handleWake clear it once the lid is open.
        awaitingLidOpenAfterEpisode = (effective == .sleep) || lidClosedNow
        self.episodeID = nil
        lockFallbackArmed = false
        episodeLockConfirmed = nil
        episodeSavedAudio = nil
        episodeDeadlineContinuous = nil
        episodeDeadlineWall = nil
        episodeDurationSeconds = nil
        episodeDeadlineContinuousSeconds = nil

        if effective == .sleep {
            state = .recovering
            EventLog.log(checkID: episodeID, event: "recovering_sleep", fields: ["reason": reason])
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
            if dryRun {
                state = .idle
            } else if lid.sleepNow() {
                scheduleSleepVerify(episodeID: episodeID, reason: reason, verifyAfter: Date(), retried: false)
            } else {
                EventLog.log(event: "sleep_failed", fields: ["reason": reason])
                scheduleSleepVerify(episodeID: episodeID, reason: reason, verifyAfter: Date(), retried: false)
            }
            notifyStatus = Notifier.queuedCount > 0 ? "\(Notifier.queuedCount) queued" : notifyStatus
        } else {
            state = .idle
            EventLog.log(event: "idle", fields: ["reason": reason])
            lidClosedNow = lid.lidClosed()
            if !dryRun, !lidClosedNow, !lid.hasExternalDisplay(), !snoozed { _ = lid.applyHold() }
            refreshArmed()
        }
    }

    // MARK: - Sleep verification (§5 Gate B hook, best-effort diagnostic)

    private enum SleepVerifyResult { case observed, notObserved, unavailable }

    /// sleepNow()'s Bool only means pmset launched. At +10 s, scan
    /// `pmset -g log` (off-main) for an Entering Sleep entry at/after the
    /// release; retry sleepNow() once, then give up loudly but stay
    /// latched in RECOVERING (never strand in a fresh IDLE, §5). Any
    /// failure to run/read pmset ⇒ sleep_verify_unavailable. Never fatal.
    private func scheduleSleepVerify(episodeID: String, reason: String, verifyAfter: Date, retried: Bool) {
        sleepVerifyWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            DispatchQueue.global(qos: .utility).async {
                let result = Self.checkSleepObserved(after: verifyAfter)
                Task { @MainActor in
                    guard let self, self.lastTerminatedEpisodeID == episodeID, self.state == .recovering else { return }
                    switch result {
                    case .observed:
                        EventLog.log(checkID: episodeID, event: "sleep_observed_after_release", fields: ["reason": reason])
                    case .unavailable:
                        EventLog.log(checkID: episodeID, event: "sleep_verify_unavailable", fields: ["reason": reason])
                    case .notObserved:
                        if retried {
                            EventLog.log(event: "sleep_retry_failed", fields: ["reason": reason])
                        } else if self.lid.lidClosed(), !self.lid.hasExternalDisplay() {
                            if self.lid.sleepNow() {
                                self.scheduleSleepVerify(episodeID: episodeID, reason: reason, verifyAfter: Date(), retried: true)
                            } else {
                                EventLog.log(event: "sleep_retry_failed", fields: ["reason": reason])
                            }
                        }
                    }
                }
            }
        }
        sleepVerifyWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: work)
    }

    nonisolated private static func checkSleepObserved(after: Date) -> SleepVerifyResult {
        let output = Shell.output("/usr/bin/pmset", ["-g", "log"])
        guard !output.isEmpty else { return .unavailable }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let threshold = after.addingTimeInterval(-2)
        var sawSleepLine = false
        for line in output.split(separator: "\n") where line.contains("Entering Sleep") {
            sawSleepLine = true
            let prefix = String(line.prefix(19))
            if let when = formatter.date(from: prefix), when >= threshold { return .observed }
        }
        return sawSleepLine ? .notObserved : .unavailable
    }

    // MARK: - Episode holds (§4, shared by wake / power / launch-resume)

    private func reapplyEpisodeHolds(episodeID: String, event: String) {
        guard self.episodeID == episodeID else { return }
        let ok = lid.reacquireIdleAssertionAfterWake(reason: "BAT episode \(episodeID) \(state.rawValue)")
        EventLog.log(checkID: episodeID, event: "idle_assertion_refreshed", fields: [
            "event": event, "ok": ok, "refCount": lid.idleAssertionRefCount,
        ])
        if lid.lidClosed(), !lid.hasExternalDisplay() {
            var reapplied = false
            if !dryRun, lid.clamshellCausesSleep() {
                _ = lid.applyHold() // selector-12 re-disable + read-back below
                reapplied = true
            }
            EventLog.log(checkID: episodeID, event: "episode_holds_reapplied", fields: [
                "event": event, "clamshellCausesSleep": lid.clamshellCausesSleep(), "reapplied": reapplied,
            ])
        }
    }

    // MARK: - Launch reconcile (§2)

    private func adoptJournal(_ journal: EpisodeJournal) {
        episodeID = journal.episodeID
        episodeTrigger = journal.trigger
        episodeStartedWall = journal.startedWall
        lidClosedAtStart = journal.lidClosedAtStart
        episodeLockConfirmed = journal.lockConfirmed
        lockFallbackArmed = journal.lockFallbackArmed
        episodeSavedAudio = journal.savedAudio
        episodeDeadlineWall = journal.deadlineWall
        episodeDurationSeconds = journal.durationSeconds
        episodeDeadlineContinuousSeconds = journal.deadlineContinuousSeconds
        if let remaining = effectiveRemaining() {
            episodeDeadlineContinuous = ContinuousClock.now + remaining
        } else {
            episodeDeadlineContinuous = nil
        }
    }

    /// Journal savedAudio cannot be applied: AlarmPlayer has no
    /// snapshot/restore-by-value API today. Logged, never silently dropped.
    private func noteSavedAudioUnavailable(_ journal: EpisodeJournal) {
        guard journal.savedAudio != nil else { return }
        EventLog.log(checkID: journal.episodeID, event: "episode_recovered_audio_restore_unavailable", fields: [
            "detail": "journal savedAudio present but AlarmPlayer exposes no restore-by-value API",
        ])
    }

    /// Returns true when a persisted episode was handled (resumed or
    /// terminated); false ⇒ missing/corrupt journal, caller runs the
    /// existing launch behaviour. CHECKING recovery is terminal UNKNOWN —
    /// never a siren, never a fresh BT page (§2 owner decision).
    func reconcilePersistedEpisodeAtLaunch() -> Bool {
        // §2 step 0: does the selector-12 bit survive process death?
        EventLog.log(event: "clamshellCausesSleepAtLaunch", fields: ["causesSleep": lid.clamshellCausesSleep()])
        let locked = currentLockState()
        EventLog.log(event: "screen_lock_api_available", fields: ["available": locked != nil])
        guard let journal = EpisodeJournalStore.read() else { return false }
        let id = journal.episodeID

        let age = Date().timeIntervalSince(journal.startedWall)
        let watchdogApprox = max(30.0, Double(settings.retries * settings.pageTimeoutSeconds) + Double(max(0, settings.retries - 1) * 3) + 10.0)
        if age > (journal.durationSeconds ?? 0) + watchdogApprox + 600 {
            EventLog.log(checkID: id, event: "episode_journal_stale", fields: ["ageSeconds": age])
        }

        // Docked wins over every resume branch (§2 step 3).
        if lid.hasExternalDisplay() {
            alarm.stopSiren()
            noteSavedAudioUnavailable(journal)
            _ = EpisodeJournalStore.clear(episodeID: id)
            EventLog.log(checkID: id, event: "skipped_docked_recovered")
            return true
        }

        adoptJournal(journal)
        let expired = (effectiveRemaining() ?? .zero) <= .zero

        switch journal.state {
        case "CHECKING":
            lastResult = CheckResult.unknown.rawValue
            lastRSSI = "—"
            lastCheckAt = Self.stamp()
            EventLog.log(checkID: id, event: "episode_recovered_checking_unknown")
            if !dryRun { alarm.playChime() }
            sendNotification(episodeID: id, kind: "unknown", enableSiren: false, generation: generation)
            cleanup(episodeID: id, reason: "recovered_checking_unknown",
                    destination: lidClosedNow ? .sleep : .idle)
        case "WARNING":
            if locked == false {
                EventLog.log(checkID: id, event: "episode_recovered_unlocked")
                alarm.stopSiren()
                noteSavedAudioUnavailable(journal)
                cleanup(episodeID: id, reason: "recovered_unlocked", destination: .idle)
                return true
            }
            acquireEpisodeAssertion(episodeID: id, state: "WARNING")
            if lidClosedNow { reapplyEpisodeHolds(episodeID: id, event: "launch_reconcile") }
            if locked == nil {
                episodeLockConfirmed = nil
                lockFallbackArmed = true
            } else {
                episodeLockConfirmed = true
                lockFallbackArmed = false
            }
            state = .warning
            if expired {
                // Deadline passed while dead: expiry logic, fresh ALARMING
                // deadline if siren mode — never restart WARNING (§2).
                enterAlarmingOrChimeEnd(episodeID: id)
            } else {
                writeJournal(state: "WARNING")
                let rem = remainingContinuous() ?? .zero
                scheduleWarningWork(episodeID: id, after: rem)
                EventLog.log(checkID: id, event: "episode_recovered_warning", fields: [
                    "remainingSeconds": Self.durationSecondsValue(rem),
                ])
            }
        case "ALARMING":
            if locked == false {
                EventLog.log(checkID: id, event: "episode_recovered_unlocked")
                alarm.stopSiren()
                noteSavedAudioUnavailable(journal)
                cleanup(episodeID: id, reason: "recovered_unlocked", destination: .idle)
                return true
            }
            if expired {
                alarm.stopSiren()
                noteSavedAudioUnavailable(journal)
                EventLog.log(checkID: id, event: "episode_recovered_alarm_expired")
                cleanup(episodeID: id, reason: "recovered_alarm_expired",
                        destination: lidClosedNow ? .sleep : .idle)
                return true
            }
            if !lidClosedNow, locked == nil || journal.lockFallbackArmed {
                alarm.stopSiren()
                noteSavedAudioUnavailable(journal)
                EventLog.log(checkID: id, event: "episode_recovered_lid_open_lock_unconfirmed")
                cleanup(episodeID: id, reason: "recovered_lid_open_lock_unconfirmed", destination: .idle)
                return true
            }
            // Resume siren to the ORIGINAL wall deadline (§2): journal
            // rewritten before forcing audio; cap work for remaining.
            acquireEpisodeAssertion(episodeID: id, state: "ALARMING")
            if lidClosedNow { reapplyEpisodeHolds(episodeID: id, event: "launch_reconcile") }
            state = .alarming
            lastAlarmAt = Self.stamp()
            writeJournal(state: "ALARMING")
            noteSavedAudioUnavailable(journal)
            if !dryRun { _ = startSirenChecked(episodeID: id) }
            scheduleAlarmLimits(episodeID: id)
            if let rem = remainingContinuous() {
                EventLog.log(checkID: id, event: "episode_recovered_alarming", fields: [
                    "remainingSeconds": Self.durationSecondsValue(rem),
                ])
            }
        default:
            return false // unreachable: EpisodeJournalStore.read validates state
        }
        return true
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
        // Panic is a manual episode: identity + assertion + journal so
        // cleanup (§5) and launch reconcile (§2) treat it like any ALARMING.
        let id = UUID().uuidString
        episodeID = id
        episodeTrigger = "panic"
        episodeStartedWall = Date()
        episodeSavedAudio = nil
        let locked = currentLockState()
        episodeLockConfirmed = locked
        lockFallbackArmed = locked != true
        lidClosedAtStart = lidClosedNow
        acquireEpisodeAssertion(episodeID: id, state: "ALARMING")
        EventLog.log(checkID: id, event: "panic_started")
        state = .alarming
        lastAlarmAt = Self.stamp()
        setEpisodeDeadline(.seconds(settings.alarmSeconds))
        writeJournal(state: "ALARMING") // fsync before forcing audio (§2 ordering)
        _ = startSirenChecked(episodeID: id)
        sendNotification(episodeID: id, kind: "panic", enableSiren: true, generation: generation)
        scheduleAlarmLimits(episodeID: id)
        changed()
    }

    func sendTestNotification(completion: @escaping (Bool, String) -> Void) {
        guard settings.notifyMethod != .none else {
            notifyStatus = "not configured"
            EventLog.log(event: "notify_test", fields: ["ok": false, "msg": "not configured"])
            completion(false, "not configured")
            return
        }
        let payload = Notifier.Payload(title: "BAT test", body: "BAT test notification. Time: \(Self.stamp()).")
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
              let desc = IOPSGetPowerSourceDescription(sources, first)?.takeUnretainedValue() as? [String: Any],
              let cur = desc[kIOPSCurrentCapacityKey as String] as? Int,
              let max = desc[kIOPSMaxCapacityKey as String] as? Int, max > 0 else { return nil }
        return cur * 100 / max
    }

    nonisolated static func isOnACPower() -> Bool {
        guard let sources = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(sources)?.takeRetainedValue() as? [CFTypeRef],
              let first = list.first,
              let desc = IOPSGetPowerSourceDescription(sources, first)?.takeUnretainedValue() as? [String: Any] else { return false }
        return (desc[kIOPSPowerSourceStateKey as String] as? String) == (kIOPSACPowerValue as String)
    }
}

/// @convention(c) power-source callback (captures nothing).
private func batPowerChanged(_ context: UnsafeMutableRawPointer?) {
    guard let context else { return }
    let engine = Unmanaged<Engine>.fromOpaque(context).takeUnretainedValue()
    Task { @MainActor in engine.powerSourceChanged() }
}
