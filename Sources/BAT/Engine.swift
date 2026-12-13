import Foundation
import CryptoKit
import AppKit
import IOKit.ps
import CoreAudio
import Network
import SystemConfiguration
import IOBluetooth
import DiskArbitration

/// @convention(c) DiskArbitration appeared handler (captures nothing).
private func batDiskAppeared(_ disk: DADisk?, _ context: UnsafeMutableRawPointer?) {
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
private func batDiskDisappeared(_ disk: DADisk?, _ context: UnsafeMutableRawPointer?) {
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
    /// Fired when the microphone recorder starts or stops, so the UI can
    /// announce it and show the live recording state.
    var onRecordingChange: ((Bool) -> Void)?

    var snoozed: Bool { settings.snoozedUntil.map { $0 > Date() } ?? false }

    private func changed() { onChange?() }

    var settings = BATSettings()
    var detector: PhoneDetector
    /// Corroborating presence probes (LAN / USB), run off the main thread once
    /// per check. Injectable so the selftest can drive the fusion rule without
    /// hardware. A positive probe upgrades a Bluetooth miss to FOUND; both
    /// probes are OFF by default (settings.lanProbeEnabled / usbProbeEnabled),
    /// so the default path is unchanged.
    var presenceProbe: @Sendable (Bool, [String], Bool) -> (lan: Bool, usb: Bool) = { lanEnabled, lanIPs, usbEnabled in
        let lan = lanEnabled ? PresenceSignals.phonePresentOnLAN(knownIPs: lanIPs) : false
        let usb = usbEnabled ? PresenceSignals.usbPhoneAttached() : false
        return (lan, usb)
    }
    private let lid: LidController
    private let alarm = AlarmPlayer()
    private let recorder = AudioRecorder()
    private var dryRun = false

    private var generation = 0
    private var warningWork: DispatchWorkItem?
    private var alarmWork: DispatchWorkItem?
    private var watchdogWork: DispatchWorkItem?
    private var reapplyTimer: Timer?
    private var batteryTimer: Timer?
    private var lidAngleTimer: Timer?
    private var lastLidAngle: Int?
    private var lockCheckWork: DispatchWorkItem?
    /// Delay after a lock push before the corroborated lock check fires
    /// (filters lock/unlock flicker). Internal var so selftest can shrink it.
    var screenLockCheckDelay: TimeInterval = 15
    private var lastInputCounters: [String: UInt64]?
    private var lastPokeAt = Date.distantPast
    private var lastClockSample: Date?
    private var audioListenerBlocks: [AudioObjectPropertyListenerBlock] = []
    private var volumeListenerBlocks: [(device: AudioDeviceID, kind: String, block: AudioObjectPropertyListenerBlock)] = []
    private var lastAudioCheckAt = Date.distantPast
    private var pathMonitor: NWPathMonitor?
    private(set) var homeNetworkTuple: NetworkTuple?
    private var lastNetworkCheckAt = Date.distantPast
    /// Injectable network-tuple seam for selftests.
    var networkTupleProvider: (() -> NetworkTuple?)?
    private var pairedBaseline: Set<String>?
    private var connectedBaseline: Set<String>?
    private var lastBTSampleAt = Date.distantPast
    private var lastPortSampleAt = Date.distantPast
    private(set) var portBaseline: [String: PortState]?
    private(set) var adapterBaselineSerial: String?
    private var lastPortCheckAt = Date.distantPast
    private var lastPlugCheckAt = Date.distantPast
    /// Injectable port/adapter seams for selftests.
    var portSnapshotProvider: (() -> [String: PortState])?
    var adapterFingerprintProvider: (() -> String?)?
    private var daSession: DASession?
    private(set) var remoteSessionsBaseline: Set<String>?
    private var lastWakeInfo: WakeInfo?
    private var lastRemoteCheckAt = Date.distantPast
    private var lastDiskCheckAt = Date.distantPast
    private var lastUtmpxSweepAt = Date.distantPast
    /// Injectable utmpx sweep seam for selftests.
    var utmpxProvider: (() -> [UtmpxEntry])?
    /// Injectable paired-BT seam for selftests.
    var pairedBTProvider: (() -> (paired: Set<String>, connected: Set<String>))?
    private var idleTimer: Timer?
    private var confirmWork: DispatchWorkItem?
    private var sleepVerifyWork: DispatchWorkItem?
    private var pollTask: Task<Void, Never>?
    /// Telegram update high-water mark. Persisted so a relaunch does not
    /// re-deliver (and re-execute) commands the owner already sent.
    private var telegramOffset: Int64 {
        get { (BATSettings.store.object(forKey: Self.telegramOffsetKey) as? NSNumber)?.int64Value ?? 0 }
        set { BATSettings.store.set(NSNumber(value: newValue), forKey: Self.telegramOffsetKey) }
    }
    private static let telegramOffsetKey = "telegramUpdateOffset"
    private var lastExecutedUpdateID: Int64 {
        get { (BATSettings.store.object(forKey: Self.lastExecutedKey) as? NSNumber)?.int64Value ?? 0 }
        set { BATSettings.store.set(NSNumber(value: newValue), forKey: Self.lastExecutedKey) }
    }
    private static let lastExecutedKey = "telegramLastExecutedUpdateID"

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
    // Siren rule (owner, 2026-12-13): the AUTOMATIC siren requires phone
    // absent AND a lid-close attempt in the same episode. Recorded here
    // (and in the journal) when the lid is pushed shut; manual panic is
    // exempt — it is the owner deliberately sounding the siren.
    private var episodeLidCloseAttempted = false
    private var pendingLidCloseAt: Date?
    private var unlockPauseUntil: Date?

    /// True while the post-unlock stand-down window is running (owner
    /// unlocked = presence proven; BAT stays quiet even if both siren
    /// conditions later match inside the window).
    private var unlockPauseActive: Bool {
        settings.unlockPauseMinutes > 0 && (unlockPauseUntil.map { $0 > Date() } ?? false)
    }
    private var episodeDeadlineContinuous: ContinuousClock.Instant?
    private var episodeDeadlineWall: Date?
    private var episodeDurationSeconds: Double?
    private var episodeDeadlineContinuousSeconds: UInt64?
    private var recorderMinutes: Int?
    // Remote-control codes: current episode's code + the last episode's
    // code retained briefly after cleanup (see cleanup()).
    // The PLAINTEXT code lives in memory only (it is sent once, to the
    // configured Telegram chat); the journal keeps only its SHA-256 hash,
    // so the credential is never written to disk in the clear.
    private var currentRecordCode: String?
    private var currentRecordCodeHash: String?
    private var currentRecordCodeExpiresAt: Date?
    private var lastRecordCode: String?
    private var lastRecordCodeHash: String?
    private var lastRecordCodeExpiry: Date?
    private var recordCodeFailedAttempts = 0

    // Pending incident recording: captured at incident time into a local
    // file, uploaded only once the incident is confirmed. The upload is
    // deferred so a cancelled episode (phone found / owner unlocked)
    // never exfiltrates audio.
    private var pendingRecordingURL: URL?
    private var pendingRecordingEpisodeID: String?
    private var pendingRecordingUploadApproved = false
    /// Retention for recordings whose upload failed (files that could not
    /// be sent are kept for manual follow-up).
    private let maxRecordings = 10
    private let recordingRetentionDays = 7

    /// Injectable lock-state seam for selftests; nil provider ⇒ live
    /// `lid.isScreenLocked()` (see `currentLockState()`).
    var lockStateProvider: (() -> Bool?)?

    /// Injectable lid-closed seam for selftests; nil provider ⇒ live
    /// `lid.lidClosed()`. Used only by the spurious-open guard in
    /// `handleLidOpened()` so tests can simulate a still-closed lid.
    var lidClosedProvider: (() -> Bool)?

    /// External-display seam (mirrors lidClosedProvider): CI runners expose
    /// a virtual display, which would dock-skip every lid-close test.
    /// Tests pin this false; the live probe is authoritative in production.
    var externalDisplayProvider: (() -> Bool)?

    private func hasExternalDisplay() -> Bool { externalDisplayProvider?() ?? lid.hasExternalDisplay() }

    private func lidIsClosed() -> Bool { lidClosedProvider?() ?? lid.lidClosed() }

    /// Injectable lid-angle seam for selftests; nil provider ⇒ live HID
    /// sensor in real runs, unavailable under dryRun (hermetic suite).
    var lidAngleProvider: (() -> Int?)?

    private func currentLidAngle() -> Int? {
        if let lidAngleProvider { return lidAngleProvider() }
        return dryRun ? nil : lid.lidAngleDegrees()
    }

    private func currentLockState() -> Bool? {
        // A SET provider is authoritative (nil return = unknown); unset
        // provider falls through to the live probe. (Tests rely on this.)
        if let lockStateProvider { return lockStateProvider() }
        return lid.isScreenLocked()
    }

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
    /// Wake-transition guard: lock reads flap (absent key) for seconds
    /// after a wake — battery lid-close / AC-unplug forced sleeps hit this
    /// (production 2026-12-12: siren cancelled as "unlocked" 2 s in).
    private var lastWakeAt: Date = Date.distantPast
    private var wakeRecheckWork: DispatchWorkItem?
    private var confirmWatchdogWork: DispatchWorkItem?
    private var alarmTimerEpisodeID: String?
    private var started = false
    private var isShutdown = false
    /// Test seams (internal; pr-test audit): nil in production paths.
    var watchdogSecondsOverride: Double?
    var batteryPercentProvider: (() -> Int?)?
    var acPowerProvider: (() -> Bool)?
    private(set) var sirenDegraded = false

    /// Selector-12-only hold active without pmset verification (UI caption).
    var holdUnverified: Bool { lid.holdUnverified }

    /// Sudoers rule file present (Settings hold-row enablement).
    var lidRuleInstalledForUI: Bool { lid.pmsetRuleInstalled() }

    var batteryInfoForUI: (percent: Int?, onAC: Bool) {
        (batteryPercentProvider?() ?? Self.batteryPercent(), acPowerProvider?() ?? Self.isOnACPower())
    }

    /// One-time sudoers-rule install from the GUI (off-main; prompt is the
    /// system admin dialog). Completion on main.
    func approveLidHold(completion: @escaping (Bool) -> Void) {
        // installPmsetRule is self-contained/off-main by design (admin prompt).
        nonisolated(unsafe) let lid = self.lid
        DispatchQueue.global(qos: .utility).async {
            let ok = lid.installPmsetRule()
            DispatchQueue.main.async { completion(ok) }
        }
    }

    func plantRecordCodeForTesting(_ code: String) {
        currentRecordCode = code
        currentRecordCodeHash = Self.hashRecordCode(code)
        currentRecordCodeExpiresAt = Date().addingTimeInterval(600)
        recordCodeFailedAttempts = 0
    }
    private var unlockPollStreak = 0
    private var observerTokens: [NSObjectProtocol] = []
    private var inputMonitors: [Any] = []

    init(detector: PhoneDetector = BluetoothPageDetector(), dryRun: Bool = false) {
        self.detector = detector
        self.dryRun = dryRun
        lid = LidController(reconcileOwnedHold: !dryRun)
        lid.assertionsEnabled = !dryRun // refcount still counted under dryRun; no IOPM call
    }

    // MARK: - Lifecycle

    func start() {
        guard !dryRun, !started else { return }
        started = true
        isShutdown = false
        lid.onHoldLost = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.refreshArmed()
                self.notifyNow(title: "BAT: sleep hold lost", body: "BAT couldn't verify its sleep hold, so closing the lid may sleep the Mac before BAT can check the phone. Open Settings → Protection to approve the lid hold.")
            }
        }
        // FIRST in start(): unconditionally clear the selector-12 bit. The
        // pmset SleepDisabled bit is NOT cleared here — reconciled earlier
        // in LidController.init (dead-PID journals only) (comment audit #7).
        _ = lid.setLidSleep(disabled: false)
        wasOnAC = Self.isOnACPower()
        recentSummary = computeRecentSummary()
        // Seed last-check fields from the log so relaunch does not claim
        // "never checked" over real history (audit degraded #1).
        if let last = EventLog.checkResults(limit: 1).first {
            lastResult = last.result
            let iso = ISO8601DateFormatter()
            if let d = iso.date(from: last.ts) {
                lastCheckAt = DateFormatter.localizedString(from: d, dateStyle: .medium, timeStyle: .medium)
            }
        }
        checkScreenLockImmediateSetting()
        if settings.alarmMode == .siren && !settings.hasAnyNotifyMethod {
            EventLog.log(event: "notify_not_configured", fields: ["detail": "siren enabled but no notification method; siren still allowed"])
        }
        lid.onLidClosed = { [weak self] in Task { @MainActor in self?.handleLidClosed() } }
        lid.onLidOpened = { [weak self] in Task { @MainActor in self?.handleLidOpened() } }
        lid.onDisplayAdded = { [weak self] in Task { @MainActor in self?.handleDisplayAdded() } }
        lid.onDevicePlugged = { [weak self] className in Task { @MainActor in self?.handleDevicePlugged(className: className) } }
        lid.onExternalDisplayRemovedWhileClosed = { [weak self] in Task { @MainActor in self?.handleLidClosed() } }
        lid.startObserving()
        lidClosedNow = lid.lidClosed()

        // Unlock cancels CHECKING/WARNING/ALARMING (spec §5). Lid reopening does not.
        observerTokens.append(DistributedNotificationCenter.default().addObserver(forName: NSNotification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.handleUnlock() }
        })
        // Lock push (see handleScreenLockPush): schedules only; CGSession decides.
        observerTokens.append(DistributedNotificationCenter.default().addObserver(forName: NSNotification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.handleScreenLockPush() }
        })
        let wsCenter = NSWorkspace.shared.notificationCenter
        observerTokens.append(wsCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in EventLog.log(event: "system_will_sleep") })
        observerTokens.append(wsCenter.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { _ in EventLog.log(event: "system_will_power_off") })
        observerTokens.append(wsCenter.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { _ in EventLog.log(event: "display_sleep") })
        observerTokens.append(wsCenter.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { _ in EventLog.log(event: "display_wake") })
        observerTokens.append(NotificationCenter.default.addObserver(forName: NSNotification.Name("NSSystemClockDidChangeNotification"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.handleClockChange(now: Date()) }
        })
        observerTokens.append(NotificationCenter.default.addObserver(forName: NSNotification.Name("NSSystemTimeZoneDidChangeNotification"), object: nil, queue: .main) { _ in EventLog.log(event: "timezone_changed") })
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
        let reapply = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.reapplyHoldIfNeeded() }
        }
        reapply.tolerance = 10
        RunLoop.main.add(reapply, forMode: .common)
        reapplyTimer = reapply
        let idle = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkIdleGuard() }
        }
        idle.tolerance = 10
        RunLoop.main.add(idle, forMode: .common)
        idleTimer = idle
        // Watcher tick lives only while armed && !snoozed (reconcileAngleTimer,
        // also called from refreshArmed): zero wakeups while off (energy rule).
        reconcileAngleTimer()
        installAudioListeners()
        startNetworkMonitor()
        startDiskArbitration()
        sweepUtmpx() // baseline (5 s poll sweep below owns change detection)
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown, .scrollWheel], handler: { [weak self] _ in
            Task { @MainActor in self?.lastInputAt = Date() }
        }) { inputMonitors.append(monitor) }
        refreshArmed()
        reconcileSensors() // optional sensor readers follow the per-signal toggles
        EventLog.log(event: "started", fields: ["armed": armed, "lidClosed": lidClosedNow])
        // Launch reconcile (§2) runs before any fresh-check logic; only a
        // missing/corrupt journal falls through to the branches below.
        if reconcilePersistedEpisodeAtLaunch() {
            refreshArmed()
        } else if lidClosedNow {
            if hasExternalDisplay() {
                // Docked: no check, no sleep — a desktop on an external display
                // must stay up. The hold was already reset above.
                refreshArmed()
                EventLog.log(event: "skipped_docked")
            } else {
                // Launched/restarted with the lid closed and nobody watching:
                // run one bounded check, then cleanup releases + sleeps.
                runCheck(trigger: "lid_close")
            }
        } else if !hasExternalDisplay(), !snoozed {
            _ = lid.applyHold(); refreshArmed()
        }
        alarm.setCustomSiren(path: settings.customSirenPath)
        startRecorderIfEnabled()
        startTelegramPollingIfNeeded()
        purgeOldRecordings()
        Notifier.flush(settings: settings) { [weak self] ok, msg in
            Task { @MainActor in self?.notifyStatus = ok ? "queued: \(msg)" : "queued send failed: \(msg)" }
        }
        observerTokens.append(NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] (_: Notification) in
            MainActor.assumeIsolated { self?.lid.releaseHold() }
        })
        // Startup heartbeat (owner info, fire-and-forget): once per launch.
        if !dryRun {
            let pctStr = Self.batteryPercent().map { "\($0)%" } ?? "unknown"
            let activeChannels = settings.notifyMethods.map(\.rawValue).joined(separator: ", ")
            notifyNow(title: "BAT started", body: UICopy.Notifications.startedBody(armed: armed, battery: pctStr, pluggedIn: Self.isOnACPower(), phoneSetUp: !settings.phoneAddress.isEmpty, alertMethods: activeChannels.isEmpty ? "none" : activeChannels))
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
                scheduleAlarmLimits(episodeID: id) // no time cap: siren runs until unlock / remote silence
            }
            return
        }
        if wasAC == true, nowAC == false, settings.checkOnPowerDisconnect, !snoozed,
           state == .idle, !lidClosedNow, !hasExternalDisplay() {
            runCheck(trigger: "power_disconnect")
            return
        }
        reapplyHoldIfNeeded()
    }

    func shutdown() {
        isShutdown = true
        started = false
        // NOT cleanup (§5): journal is deliberately retained so the next
        // launch reconciles the interrupted episode (§2).
        alarm.stopSiren()
        stopRecorder()
        stopTelegramPolling()
        lid.forceReleaseIdleAssertions()
        lid.stopObserving()
        lid.releaseHold()
        if let source = powerRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            powerRunLoopSource = nil
        }
        generation += 1
        warningWork?.cancel(); alarmWork?.cancel(); watchdogWork?.cancel(); sleepVerifyWork?.cancel(); confirmWork?.cancel()
        confirmWatchdogWork?.cancel(); confirmWatchdogWork = nil
        wakeRecheckWork?.cancel(); wakeRecheckWork = nil
        alarmTimerEpisodeID = nil
        idleTimer?.invalidate(); idleTimer = nil
        reapplyTimer?.invalidate(); reapplyTimer = nil
        batteryTimer?.invalidate(); batteryTimer = nil
        lidAngleTimer?.invalidate(); lidAngleTimer = nil
        angleTimerWanted = false
        stopDiskArbitration()
        cmaSensor?.stop(); cmaSensor = nil
        imuSensor?.stop(); imuSensor = nil
        alsSensor?.stop(); alsSensor = nil
        cmioObserver?.stop(); cmioObserver = nil
        for token in observerTokens {
            DistributedNotificationCenter.default().removeObserver(token)
            NSWorkspace.shared.notificationCenter.removeObserver(token)
            NotificationCenter.default.removeObserver(token)
        }
        observerTokens.removeAll()
        for monitor in inputMonitors { NSEvent.removeMonitor(monitor) }
        inputMonitors.removeAll()
    }

    private func refreshArmed() { armed = lid.isArmed; reconcileAngleTimer(); changed() }

    /// Verified-bit truth every 60 s tick (audit F1): the cached belief
    /// follows the kernel bit, never the other way round.

    func computeRecentSummary(including currentResult: String? = nil) -> String {
        var results = EventLog.checkResults(limit: currentResult == nil ? 10 : 9).map { $0.result }
        if let currentResult { results.append(currentResult) }
        guard !results.isEmpty else { return "No checks yet" }
        let found = results.filter { $0 == CheckResult.found.rawValue }.count
        let notFound = results.filter { $0 == CheckResult.notFound.rawValue }.count
        let unknown = results.filter { $0 == CheckResult.unknown.rawValue }.count
        return UICopy.EmptyStates.recentSummary(found: found, didNotAnswer: notFound, couldNotCheck: unknown, total: results.count)
    }

    private func reapplyHoldIfNeeded() {
        refreshArmed()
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
                            notifyNow(title: "BAT: Mac battery critical", body: UICopy.Notifications.batteryCriticalBody(percent: pct, floorPercent: floor))
                        } else {
                            notifyNow(title: "BAT: Mac battery low", body: UICopy.Notifications.batteryLowBody(percent: pct))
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
        guard !snoozed, state == .idle, !lid.lidClosed(), !hasExternalDisplay() else { return }
        // A snooze that has expired must bring the recorder and the remote
        // control back with the lid hold (see resumeProtectionAfterSnooze).
        resumeProtectionAfterSnooze()
    }

    private func checkIdleGuard() {
        guard !dryRun, state == .idle, !lidClosedNow, !snoozed,
              settings.idleGuardMinutes > 0, !hasExternalDisplay() else { return }
        // BAT never locks the screen itself (owner, 2026-12-13): it only
        // re-checks once the owner/macOS already locked it.
        guard currentLockState() == true else { return }
        // Global NSEvent monitors are permission-gated; if undelivered, lastInputAt
        // goes stale and would false-trigger. CGEventSource HID idle needs no monitor trust.
        let cgIdle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .null)
        let idleSeconds = min(Date().timeIntervalSince(lastInputAt), cgIdle > 0 ? cgIdle : .infinity)
        if idleSeconds > Double(settings.idleGuardMinutes * 60) {
            EventLog.log(event: "idle_guard_triggered", fields: ["idleSeconds": idleSeconds, "minutes": settings.idleGuardMinutes])
            runCheck(trigger: "idle_guard")
        }
    }

    func handleWake() { // internal: selftest drives wake matrix (pr-test audit)
        guard !isShutdown else { return }
        lastWakeAt = Date()
        EventLog.log(event: "woke")
        if let info = currentWakeInfo() { handleWakeReason(info) } // wake-cause forensics
        lidClosedNow = lid.lidClosed()
        switch state {
        case .alarming:
            // Wake must not silence an active alarm: reapply holds and
            // restart the player if sleep stopped it. No time cap exists to
            // resume against — the siren runs until unlock / remote silence.
            if let id = episodeID {
                reapplyEpisodeHolds(episodeID: id, event: "wake")
                if !alarm.isSirenOn { _ = startSirenChecked(episodeID: id) }
                scheduleAlarmLimits(episodeID: id)
                EventLog.log(event: "woke_alarming_kept")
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
                // Post-wake lock reads flap absent⇒false: treat as
                // unconfirmed NOW, cancel only on a second unlocked read
                // after the grace window (audit S9#3).
                episodeLockConfirmed = nil
                lockFallbackArmed = true
                writeJournal(state: "WARNING")
                EventLog.log(checkID: id, event: "woke_lock_recheck_scheduled")
                scheduleWakeLockRecheck(episodeID: id)
                if let r = remainingContinuous(), r <= .zero {
                    warningWork?.cancel()
                    enterAlarmingOrChimeEnd(episodeID: id)
                } else {
                    if let r = remainingContinuous() { scheduleWarningWork(episodeID: id, after: r) }
                }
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
            if !endSilentlySingleCondition(episodeID: id) {
                let toWarning = settings.unknownSirens && settings.alarmMode == .siren
                if !toWarning, !dryRun { alarm.playChime() } // enterWarning chimes on the warning path
                sendNotification(episodeID: id, kind: "unknown", enableSiren: toWarning, generation: generation)
                captureIncidentRecordingIfAvailable(episodeID: id)
                if toWarning {
                    reapplyEpisodeHolds(episodeID: id, event: "wake")
                    enterWarning(episodeID: id)
                } else {
                    approveIncidentRecording(episodeID: id)
                    cleanup(episodeID: id, reason: "wake_interrupted", destination: .sleep)
                }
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
                // A wake after a snooze expiry must bring the recorder and
                // the remote control back with the lid hold.
                resumeProtectionAfterSnooze()
            }
        }
        Notifier.flush(settings: settings) { [weak self] ok, msg in
            Task { @MainActor in self?.notifyStatus = ok ? "queued: \(msg)" : "queued send failed: \(msg)" }
        }
    }

    // MARK: - Lid events

    func handleLidClosed() {
        guard !isShutdown else { return }
        lidClosedNow = true
        // Siren rule: record the close attempt BEFORE the debounce guard
        // below, so a lid pushed shut during another trigger's episode
        // counts for that episode; a close while idle is held briefly
        // (pendingLidCloseAt) for beginEpisode to adopt if it mints the
        // lid-close episode in this same call chain.
        if episodeID != nil {
            episodeLidCloseAttempted = true
        } else {
            pendingLidCloseAt = Date()
        }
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
        if hasExternalDisplay() {
            // Docked desk use: skip the check entirely (spec §4).
            if !dryRun { lid.releaseHold() }
            refreshArmed()
            EventLog.log(event: "skipped_docked")
            return
        }
        runCheck(trigger: "lid_close")
    }

    func handleLidOpened() {
        guard !isShutdown else { return }
        // Spurious-open guard: AppleClamshellState can flap during wake /
        // display transitions, and a notification claiming "opened" while a
        // fresh read still says closed must never tear down an episode
        // (production 2026-12-12: siren cancelled ~9 s in this way).
        // Angle refines the binary read at the edges: <=2° is shut even if
        // the binary flipped open; >=10° is genuinely opening even if the
        // binary still reads shut. Between them, the binary decides.
        let angle = currentLidAngle()
        let stillClosed = angle.map { $0 <= 2 } ?? lidIsClosed()
        let genuinelyOpen = angle.map { $0 >= 10 } ?? false
        if stillClosed || (!genuinelyOpen && lidIsClosed()) {
            lidClosedNow = true
            EventLog.log(event: "lid_open_spurious_ignored", fields: ["state": state.rawValue, "angle": angle ?? NSNull()])
            return
        }
        lidClosedNow = false
        // Lid observed open: the physical closure that cleanup latched on
        // has ended (cleanup re-latches only if it ends with the lid shut).
        awaitingLidOpenAfterEpisode = false
        if state == .checking {
            // Locked screen: a lid peek must not cancel the check — only
            // unlock does (same rule as WARNING/ALARMING). Opening the lid
            // on a locked Mac is exactly the thief/peek case; cancelling
            // here defeated it (production 2026-12-12, owner tests).
            if currentLockState() != false || Date().timeIntervalSince(lastWakeAt) < 6 {
                EventLog.log(checkID: episodeID, event: "lid_opened_during_check_locked_ignored")
                return
            }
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
        if !dryRun, !hasExternalDisplay(), !snoozed { _ = lid.applyHold() }
        refreshArmed()
        if settings.checkOnLidOpen { runCheck(trigger: "lid_open") }
        else { EventLog.log(event: "lid_opened") }
    }

    /// Lid-angle peek poll (additive signal; binary clamshell stays
    /// authoritative). Samples only while armed with the lid shut or an
    /// episode live; the read runs off-main under LidController's lock.
    private var angleTimerWanted = false

    /// The 0.25s watcher tick only earns its wakeups while armed and not
    /// snoozed (pollLidAngle early-returns otherwise), so invalidate the
    /// timer itself: zero wakeups and ~zero RAM while off/disarmed, and
    /// the picked-angle watch costs nothing extra until the angle moves.
    private func reconcileAngleTimer() {
        let wanted = !dryRun && armed && !snoozed
        guard wanted != angleTimerWanted else { return }
        angleTimerWanted = wanted
        if wanted {
            guard lidAngleTimer == nil else { return }
            let tick = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.pollLidAngle() }
            }
            tick.tolerance = 0.05
            RunLoop.main.add(tick, forMode: .common)
            lidAngleTimer = tick
        } else {
            lidAngleTimer?.invalidate(); lidAngleTimer = nil
        }
    }

    private func pollLidAngle() {
        guard armed, !snoozed else { return }
        // Paired-BT baseline tracks continuously while armed (pairing
        // happens unlocked); the action is lock-gated in the handler.
        if Date().timeIntervalSince(lastBTSampleAt) > 5 {
            lastBTSampleAt = Date()
            let sample = pairedBTProvider?() ?? currentPairedBT()
            handlePairedBTSample(paired: sample.paired, connected: sample.connected)
        }
        if Date().timeIntervalSince(lastPortSampleAt) > 5 {
            lastPortSampleAt = Date()
            handlePortSnapshot(portSnapshotProvider?() ?? currentPortSnapshot())
            handleAdapterFingerprint(adapterFingerprintProvider?() ?? currentAdapterSerial())
        }
        if Date().timeIntervalSince(lastUtmpxSweepAt) > 5 {
            lastUtmpxSweepAt = Date()
            sweepUtmpx()
        }
        // Angle only matters with the lid shut / episode live, or while a
        // picked close-angle is being watched (lid open + idle); input-poke
        // counters also matter at idle+lid-open+locked (login screen).
        let pokeRelevant = lidClosedNow || state != .idle || currentLockState() == true
        let angleRelevant = lidClosedNow || state != .idle || settings.lidCloseAngleDegrees > 0
        guard pokeRelevant || angleRelevant else { return }
        if pokeRelevant { sampleInputCounters() }
        guard angleRelevant else { return }
        // lidAngleDegrees is lock-serialized inside LidController (its own doc).
        nonisolated(unsafe) let lid = self.lid
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let angle = lid.lidAngleDegrees()
            Task { @MainActor in self?.handleLidAngleSample(angle) }
        }
    }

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

    private func sampleInputCounters() { handleInputCounters(inputCounters()) }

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
    /// BAT until the next trigger.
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

    /// System-clock jumps defeat BAT's Date-based maths (snooze, code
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
        guard let store = SCDynamicStoreCreate(nil, "BAT" as CFString, nil, nil),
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
    private func learnHomeNetworkTuple() {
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

    private func startNetworkMonitor() {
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
    private func installAudioListeners() {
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

    private func currentPairedBT() -> (paired: Set<String>, connected: Set<String>) {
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
    private func currentPortSnapshot() -> [String: PortState] {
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

    private func currentAdapterSerial() -> String? {
        let battery = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard battery != 0 else { return nil }
        defer { IOObjectRelease(battery) }
        guard let prop = IORegistryEntryCreateCFProperty(battery, "AdapterDetails" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSDictionary,
              let serial = prop["SerialString"] as? String, !serial.isEmpty else { return nil }
        return serial
    }

    /// Owner-present evidence (unlock / phone FOUND): ports + adapter are baseline.
    private func learnPortBaseline() {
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

    private func currentWakeInfo() -> WakeInfo? {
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

    private func startDiskArbitration() {
        guard let session = DASessionCreate(kCFAllocatorDefault) else { return }
        daSession = session
        let ref = Unmanaged.passUnretained(self).toOpaque()
        DARegisterDiskAppearedCallback(session, nil, batDiskAppeared, ref)
        DARegisterDiskDisappearedCallback(session, nil, batDiskDisappeared, ref)
        DASessionScheduleWithRunLoop(session, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
    }

    private func stopDiskArbitration() {
        guard let session = daSession else { return }
        // Unscheduling ends callback delivery; the +1 session ref from
        // DASessionCreate is process-lifetime by design (single session).
        DASessionUnscheduleFromRunLoop(session, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        daSession = nil
    }

    func handleLidAngleSample(_ angle: Int?) { // internal: selftest drives crossings directly
        guard let angle else { return }
        let prev = lastLidAngle
        lastLidAngle = angle
        guard let prev else { return }
        // Picked close-angle: falling through it is a close attempt (the
        // siren rule's second condition). Sampled only while watching
        // (gated poller) — zero cost while off/disarmed/snoozed.
        let threshold = settings.lidCloseAngleDegrees
        if threshold > 0, prev > threshold, angle <= threshold {
            handleLidAngleClose(degrees: angle)
        }
        guard prev <= 10, angle > 10 else { return }
        handleLidAnglePeek(degrees: angle)
    }

    /// Lid angle fell through the picked close-angle. Mid-episode it only
    /// marks the siren rule; idle it starts the same check a binary close
    /// would (runCheck locks the screen for this trigger too).
    func handleLidAngleClose(degrees: Int) { // internal: selftest drives crossings directly
        if episodeID != nil {
            episodeLidCloseAttempted = true
            EventLog.log(checkID: episodeID, event: "lid_angle_close_marked", fields: ["angle": degrees, "threshold": settings.lidCloseAngleDegrees])
            return
        }
        guard !snoozed, !awaitingLidOpenAfterEpisode, state == .idle, !hasExternalDisplay() else {
            EventLog.log(event: "lid_angle_close_ignored", fields: ["state": state.rawValue, "angle": degrees])
            return
        }
        EventLog.log(event: "lid_angle_close_check", fields: ["angle": degrees, "threshold": settings.lidCloseAngleDegrees])
        pendingLidCloseAt = Date() // adopted by beginEpisode for the siren rule
        runCheck(trigger: "lid_angle_close")
    }

    /// <=10° -> >10° crossing: someone is physically cracking the lid.
    /// Idle + locked/unknown starts an early check; a lock-confirmed
    /// WARNING escalates through the normal confirm/alarm path now
    /// instead of at warning expiry. Unlocked warning peeks never
    /// escalate (owner likely opening to unlock).
    func handleLidAnglePeek(degrees: Int) { // internal: selftest drives it directly
        switch state {
        case .idle:
            guard settings.checkOnLidOpen, !snoozed, currentLockState() != false else {
                EventLog.log(event: "lid_peek_ignored", fields: ["state": state.rawValue, "angle": degrees])
                return
            }
            if hasExternalDisplay() {
                EventLog.log(event: "lid_peek_ignored", fields: ["state": state.rawValue, "angle": degrees, "detail": "docked"])
                return
            }
            EventLog.log(event: "lid_peek_check", fields: ["angle": degrees])
            runCheck(trigger: "lid_peek")
        case .warning:
            guard let id = episodeID, currentLockState() == true else {
                EventLog.log(event: "lid_peek_ignored", fields: ["state": state.rawValue, "angle": degrees])
                return
            }
            EventLog.log(checkID: id, event: "lid_peek_escalate", fields: ["angle": degrees])
            warningWork?.cancel()
            enterAlarmingOrChimeEnd(episodeID: id)
        case .checking, .alarming, .recovering:
            // Locked peek mid-check must not cancel (same rule as binary
            // lid-open); alarming is already sounding. Evidence only.
            EventLog.log(checkID: episodeID, event: "lid_peek_ignored", fields: ["state": state.rawValue, "angle": degrees])
        }
    }

    // MARK: - Wave C sensors (CMA motion / IMU / ALS)

    private var cmaSensor: CmaSensor?
    private var imuSensor: ImuSensor?
    private var alsSensor: AlsSensor?
    private var cmioObserver: CmioObserver?
    private var lastMotionState: Int?
    private var imuJoltStreak = 0
    private var lastAmbientLux: Double?
    private var lastSensorCheckAt = Date.distantPast

    /// CMA activity state (1 still, 2 recently moved, 4 moving now).
    /// The first sample only establishes a baseline; a fresh "moving" while
    /// the Mac is locked and idle (no owner present) runs a phone check.
    func handleMotionState(_ motionState: Int) { // internal: selftest drives it
        guard settings.isSignalEnabled(.motion) else { return }
        let previous = lastMotionState
        lastMotionState = motionState
        guard previous != nil else { return } // first sample = baseline
        guard motionState == 4, previous != 4 else {
            if motionState == 2 { EventLog.log(event: "motion_recent", fields: [:]) }
            return
        }
        EventLog.log(event: "motion_moving", fields: ["previous": previous ?? -1])
        if lidClosedNow, episodeID != nil { episodeLidCloseAttempted = true } // shut-lid movement counts (siren rule)
        runSensorCheck(trigger: "motion")
    }

    /// IMU sample: a jolt (|a| far from 1 g) or a spin is movement evidence.
    /// A big deviation counts at once; a mild one needs two consecutive hits.
    func handleIMUSample(accel: SIMD3<Double>, gyro: SIMD3<Double>) { // internal: selftest drives it
        guard settings.isSignalEnabled(.imu) else { return }
        let deviation = abs(SPUSensors.magnitude(accel) - 1.0)
        let spin = SPUSensors.magnitude(gyro)
        if deviation > 0.30 || spin > 40 {
            imuJoltStreak = 0
            EventLog.log(event: "imu_jolt", fields: ["deviation": deviation, "spin": spin])
            if lidClosedNow, episodeID != nil { episodeLidCloseAttempted = true } // shut-lid movement counts (siren rule)
            runSensorCheck(trigger: "imu_jolt")
            return
        }
        if deviation > 0.15 {
            imuJoltStreak += 1
            if imuJoltStreak >= 2 {
                imuJoltStreak = 0
                EventLog.log(event: "imu_jolt", fields: ["deviation": deviation, "streak": 2])
                if lidClosedNow, episodeID != nil { episodeLidCloseAttempted = true } // shut-lid movement counts (siren rule)
                runSensorCheck(trigger: "imu_jolt")
            }
        } else {
            imuJoltStreak = 0
        }
    }

    /// Ambient light: a collapse from lit to dark while locked means the Mac
    /// was covered or bagged. The first sample is a baseline.
    func handleAmbientLux(_ lux: Double) { // internal: selftest drives it
        guard settings.isSignalEnabled(.light) else { return }
        let previous = lastAmbientLux
        lastAmbientLux = lux
        guard let previous else { return }
        guard previous >= 20, lux <= 2 else { return }
        EventLog.log(event: "ambient_dark", fields: ["from": previous, "to": lux])
        runSensorCheck(trigger: "light_covered")
    }

    /// Shared escalation for the optional sensor signals: locked + idle
    /// (no owner present) + not snoozed -> run a phone check. Mid-episode
    /// events are evidence only (logged, never escalated). Wake grace keeps
    /// sleep/wake motion from looking like a theft.
    private func runSensorCheck(trigger: String) {
        guard !snoozed, state == .idle, currentLockState() == true else { return }
        guard Date().timeIntervalSince(lastWakeAt) > 6 else { return }
        guard Date().timeIntervalSince(lastSensorCheckAt) > 30 else { return }
        lastSensorCheckAt = Date()
        // Movement while the lid is shut is the close-attempt equivalent
        // for the siren rule (owner, 2026-12-13): adopt via pending.
        if lidClosedNow { pendingLidCloseAt = Date() }
        runCheck(trigger: trigger)
    }

    /// Microphone opened by another process while the Mac is locked.
    func handleMicInUse(_ active: Bool) { // internal: selftest drives it
        guard settings.isSignalEnabled(.microphone) else { return }
        guard active else { EventLog.log(event: "mic_idle", fields: [:]); return }
        EventLog.log(event: "mic_in_use", fields: [:])
        runSensorCheck(trigger: "mic_in_use")
    }

    /// Camera opened by another process while the Mac is locked.
    func handleCameraInUse(_ active: Bool) { // internal: selftest drives it
        guard settings.isSignalEnabled(.camera) else { return }
        guard active else { EventLog.log(event: "camera_idle", fields: [:]); return }
        EventLog.log(event: "camera_in_use", fields: [:])
        runSensorCheck(trigger: "camera_in_use")
    }

    /// Starts/stops the optional sensor readers to match the current
    /// settings. Sensors that fail to open are simply unavailable — every
    /// other signal keeps working exactly as before.
    func reconcileSensors() {
        reconcileAngleTimer() // watcher tick follows arm/snooze/settings
        let wantsMotion = settings.isSignalEnabled(.motion)
        if wantsMotion, cmaSensor == nil {
            let sensor = CmaSensor()
            sensor.onState = { [weak self] motionState in
                Task { @MainActor in self?.handleMotionState(motionState) }
            }
            sensor.start()
            cmaSensor = sensor
        } else if !wantsMotion {
            cmaSensor?.stop()
            cmaSensor = nil
            lastMotionState = nil
        }
        let wantsImu = settings.isSignalEnabled(.imu)
        if wantsImu, imuSensor == nil {
            let sensor = ImuSensor()
            sensor.onSample = { [weak self] accel, gyro in
                Task { @MainActor in self?.handleIMUSample(accel: accel, gyro: gyro) }
            }
            sensor.start()
            imuSensor = sensor
        } else if !wantsImu {
            imuSensor?.stop()
            imuSensor = nil
            imuJoltStreak = 0
        }
        let wantsLight = settings.isSignalEnabled(.light)
        if wantsLight, alsSensor == nil {
            let sensor = AlsSensor()
            sensor.onLux = { [weak self] lux in
                Task { @MainActor in self?.handleAmbientLux(lux) }
            }
            sensor.start()
            alsSensor = sensor
        } else if !wantsLight {
            alsSensor?.stop()
            alsSensor = nil
            lastAmbientLux = nil
        }
        let wantsCMIO = settings.isSignalEnabled(.microphone) || settings.isSignalEnabled(.camera)
        if wantsCMIO, cmioObserver == nil {
            let observer = CmioObserver()
            observer.onMicRunning = { [weak self] active in
                Task { @MainActor in self?.handleMicInUse(active) }
            }
            observer.onCameraRunning = { [weak self] active in
                Task { @MainActor in self?.handleCameraInUse(active) }
            }
            observer.start()
            cmioObserver = observer
        } else if !wantsCMIO {
            cmioObserver?.stop()
            cmioObserver = nil
        }
    }

    /// Live sensor snapshot for the dashboard panel. A nil value means "no
    /// data from that sensor" — the UI shows "unavailable" instead of
    /// guessing. Nothing here is fabricated or cached from an old episode.
    struct SensorState {
        var lidAngle: Int?
        var motionState: Int?
        var motionAvailable = false
        var imuAvailable = false
        var accel: SIMD3<Double>?
        var gyro: SIMD3<Double>?
        var lightAvailable = false
        var lux: Double?
        var kelvin: Double?
        var micInUse: Bool?
        var cameraAvailable = false
        var cameraInUse: Bool?
    }

    func sensorState() -> SensorState {
        var state = SensorState()
        state.lidAngle = currentLidAngle()
        state.motionState = cmaSensor?.currentState
        state.motionAvailable = cmaSensor?.isAvailable ?? false
        state.imuAvailable = imuSensor?.isAvailable ?? false
        state.accel = imuSensor?.lastAccel
        state.gyro = imuSensor?.lastGyro
        state.lightAvailable = alsSensor?.isAvailable ?? false
        state.lux = alsSensor?.currentLux
        state.kelvin = alsSensor?.currentKelvin
        state.micInUse = cmioObserver?.micRunningSomewhere
        state.cameraAvailable = cmioObserver?.cameraAvailable ?? false
        state.cameraInUse = cmioObserver?.cameraRunningSomewhere
        return state
    }

    func handleUnlock() {
        guard !isShutdown else { return }
        lockCheckWork?.cancel(); lockCheckWork = nil // unlock beats the delayed lock-check
        lastInputCounters = nil; lastPokeAt = Date.distantPast // next sample re-baselines
        learnHomeNetworkTuple() // owner present: current network is home
        learnPortBaseline() // owner present: ports/adapter are baseline
        // Unlock pause (owner, 2026-12-13): proving presence starts a
        // stand-down window so the owner can fetch the phone, move the
        // Mac, etc. without a siren. 0 minutes disables.
        if settings.unlockPauseMinutes > 0 {
            unlockPauseUntil = Date().addingTimeInterval(TimeInterval(settings.unlockPauseMinutes * 60))
            EventLog.log(event: "unlock_pause_started", fields: ["minutes": settings.unlockPauseMinutes])
        }
        if state == .checking {
            EventLog.log(checkID: episodeID, event: "check_cancelled_unlock")
            cleanup(episodeID: teardownEpisodeID(), reason: "unlocked", destination: .idle)
            return
        }
        guard state == .warning || state == .alarming, let id = episodeID else { return }
        // Wake grace: lock state flaps right after wake (absent key reads
        // unlocked); a genuine unlock is still caught by the 5 s poll.
        if Date().timeIntervalSince(lastWakeAt) < 6 {
            EventLog.log(checkID: id, event: "unlock_ignored_wake_grace")
            return
        }
        EventLog.log(checkID: id, event: "alarm_cancelled_unlock")
        lastAlarmAt = Self.stamp()
        cleanup(episodeID: id, reason: "unlocked", destination: .idle)
    }

    /// Deferred post-wake lock recheck for WARNING (audit S9#3): cancels
    /// only on a second consecutive unlocked read after the grace window.
    private func scheduleWakeLockRecheck(episodeID: String) {
        wakeRecheckWork?.cancel()
        let gen = generation
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self, self.episodeID == episodeID, self.state == .warning, self.generation == gen else { return }
                if self.currentLockState() == false {
                    EventLog.log(checkID: episodeID, event: "woke_unlocked_confirmed")
                    self.cleanup(episodeID: episodeID, reason: "woke_unlocked", destination: .idle)
                } else if self.currentLockState() == true {
                    self.episodeLockConfirmed = true
                    self.lockFallbackArmed = false
                    self.writeJournal(state: "WARNING")
                    EventLog.log(checkID: episodeID, event: "lock_fallback_disarmed", fields: ["context": "wake_recheck"])
                }
            }
        }
        wakeRecheckWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: work)
    }

    // MARK: - Check flow

    /// Acquires the idle assertion BEFORE the BT page (§1),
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
        // Siren rule: adopt a just-recorded lid-close attempt (the
        // lid-close-triggered path sets it moments before this mint);
        // anything older than 10 s is a stale close from an idle moment
        // (snoozed/docked) and must not leak into this episode.
        if let pending = pendingLidCloseAt, Date().timeIntervalSince(pending) <= 10 {
            episodeLidCloseAttempted = true
        } else {
            episodeLidCloseAttempted = false
        }
        pendingLidCloseAt = nil
        acquireEpisodeAssertion(episodeID: id, state: "CHECKING")
        if !dryRun, !hasExternalDisplay() { _ = lid.applyHold() } // episode-start hold (audit S9#2)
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
            savedAudio: episodeSavedAudio, lidClosedAtStart: lidClosedAtStart,
            recordCodeHash: currentRecordCodeHash,
            recordCodeExpiresAt: currentRecordCodeExpiresAt?.timeIntervalSince1970,
            lidCloseAttempted: episodeLidCloseAttempted)
        if EpisodeJournalStore.write(journal) {
            EventLog.log(checkID: id, event: "episode_journal_written", fields: ["state": state])
        } else {
            EventLog.log(checkID: id, event: "episode_journal_write_failed", fields: ["state": state])
        }
    }

    private func runCheck(trigger: String) {
        generation += 1
        let gen = generation
        // Watchdog: per-address (retries × page + gaps + name-request page)
        // × address count + probes/margin (min 30 s). Must cover the
        // detector's worst case or a genuine absence reads UNKNOWN.
        let addressCount = max(1, settings.phoneAddress.components(separatedBy: CharacterSet(charactersIn: ",;")).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.count)
        let watchdogSeconds = watchdogSecondsOverride ?? max(30.0, Double(addressCount) * (Double(settings.retries * settings.pageTimeoutSeconds) + Double(max(0, settings.retries - 1) * 3) + Double(settings.pageTimeoutSeconds)) + 12.0)
        let episodeID = beginEpisode(trigger: trigger, watchdogSeconds: watchdogSeconds)
        state = .checking
        EventLog.log(checkID: episodeID, event: "check_started", fields: ["trigger": trigger])
        // BAT never locks/displaysleeps the screen itself (owner, 2026-12-13):
        // it only reacts to locks the owner/macOS already made.

        watchdogWork?.cancel()
        let wd = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == gen, self.state == .checking, self.episodeID == episodeID else { return }
                if self.endSilentlySingleCondition(episodeID: episodeID) { return }
                EventLog.log(checkID: episodeID, event: "check_watchdog_timeout")
                // A hung check is UNKNOWN, never absent (spec §2/§4).
                self.lastResult = CheckResult.unknown.rawValue
                self.lastRSSI = "—"
                self.lastCheckAt = Self.stamp()
                if !self.dryRun { self.alarm.playChime() }
                // Watchdog UNKNOWN honours the owner's unknownSirens policy
                // like any other UNKNOWN (audit F2) instead of forcing chime-only.
                let toWarning = self.settings.unknownSirens && self.settings.alarmMode == .siren
                self.sendNotification(episodeID: episodeID, kind: "unknown", enableSiren: toWarning, generation: gen)
                self.captureIncidentRecordingIfAvailable(episodeID: episodeID)
                if toWarning {
                    self.reapplyEpisodeHolds(episodeID: episodeID, event: "watchdog")
                    self.enterWarning(episodeID: episodeID)
                } else {
                    self.approveIncidentRecording(episodeID: episodeID)
                    self.cleanup(episodeID: episodeID, reason: "watchdog", destination: .sleep)
                }
            }
        }
        watchdogWork = wd
        DispatchQueue.main.asyncAfter(deadline: .now() + watchdogSeconds, execute: wd)

        let address = settings.phoneAddress
        let retries = settings.retries
        let slots = settings.pageTimeoutSlots
        let detector = self.detector
        let lanEnabled = settings.lanProbeEnabled
        let usbEnabled = settings.usbProbeEnabled
        let lanIPs = settings.lanKnownIPs.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "\n" }).map(String.init)
        let probe = self.presenceProbe
        DispatchQueue.global(qos: .userInitiated).async {
            var outcome = detector.checkWithRetries(address: address, retries: retries, timeoutSlots: slots)
            // Corroborating signals: a positive LAN/USB result upgrades a
            // Bluetooth miss to FOUND (a miss alone is never proof of absence).
            if outcome.result != .found, lanEnabled || usbEnabled {
                let signals = probe(lanEnabled, lanIPs, usbEnabled)
                let fused = PresenceSignals.fuse(bluetoothFound: false,
                                                bluetoothUnknown: outcome.result == .unknown,
                                                lanPresent: signals.lan,
                                                usbPresent: signals.usb)
                if fused != outcome.result {
                    outcome = CheckOutcome(result: fused, rssi: outcome.rssi, attempts: outcome.attempts,
                                           elapsed: outcome.elapsed,
                                           detail: "\(outcome.detail) +corroborated(lan:\(signals.lan ? 1 : 0),usb:\(signals.usb ? 1 : 0))")
                }
            }
            if outcome.result == .found { PresenceSignals.notePhoneSeen() }
            Task { @MainActor in
                guard self.generation == gen, self.state == .checking, self.episodeID == episodeID else { return } // stale result ignored
                self.watchdogWork?.cancel()
                self.applyOutcome(outcome, episodeID: episodeID)
            }
        }
    }

    /// Grace-off single-condition silence (owner, 2026-12-13): with no
    /// warning window configured and no lid-close attempt this episode,
    /// a failed check ends quietly — no chime, no alert, no warning.
    /// Only the full two-condition match may warn/siren. True = caller
    /// stops (episode already cleaned up).
    @discardableResult
    private func endSilentlySingleCondition(episodeID: String) -> Bool {
        let pauseActive = unlockPauseActive
        guard settings.warningSeconds == 0, !episodeLidCloseAttempted || pauseActive else { return false }
        EventLog.log(checkID: episodeID, event: "siren_suppressed_no_lid_close", fields: ["stage": "check_complete", "pause": pauseActive])
        cleanup(episodeID: episodeID, reason: "no_lid_close_end", destination: .idle)
        return true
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
            learnHomeNetworkTuple() // owner present: current network is home
            learnPortBaseline() // owner present: ports/adapter are baseline
            cleanup(episodeID: episodeID, reason: "found", destination: .sleep)
        case .notFound:
            if endSilentlySingleCondition(episodeID: episodeID) { return }
            // Transition immediately; notification is fire-and-forget in
            // parallel (queued on failure in its own completion).
            sendNotification(episodeID: episodeID, kind: "not_found", enableSiren: settings.alarmMode == .siren, generation: generation)
            captureIncidentRecordingIfAvailable(episodeID: episodeID)
            enterWarning(episodeID: episodeID)
        case .unknown:
            if endSilentlySingleCondition(episodeID: episodeID) { return }
            // UNKNOWN is never "absent" (spec §2): chime, notify, log, sleep.
            // Only siren if the owner explicitly chose that policy (§11.3).
            if !dryRun { alarm.playChime() }
            sendNotification(episodeID: episodeID, kind: "unknown", enableSiren: settings.unknownSirens && settings.alarmMode == .siren, generation: generation)
            captureIncidentRecordingIfAvailable(episodeID: episodeID)
            if settings.unknownSirens && settings.alarmMode == .siren {
                enterWarning(episodeID: episodeID)
            } else {
                // No confirm re-check on this path: the episode ends as an
                // incident, so the captured audio is confirmed for upload.
                approveIncidentRecording(episodeID: episodeID)
                cleanup(episodeID: episodeID, reason: "unknown", destination: .sleep)
            }
        }
    }

    /// Sends the payload on every enabled channel and queues ONLY the channels
    /// that failed, so a partial outage retries the dead leg without re-sending
    /// on the healthy ones (docs/MULTI-NOTIFY-DESIGN.md). Fire-and-forget:
    /// never blocks a state transition.
    private func sendOnChannels(_ payload: Notifier.Payload, generation gen: Int,
                                queueFailures: Bool = true,
                                onResult: ((Bool, String) -> Void)? = nil) {
        Notifier.sendDetailed(settings: settings, payload: payload) { [weak self] outcomes in
            let failed = outcomes.filter { !$0.ok }.map(\.method)
            let summary = Notifier.summaryString(outcomes)
            let anyOK = outcomes.contains { $0.ok }
            Task { @MainActor [weak self] in
                if queueFailures, !failed.isEmpty { Notifier.enqueue(payload, pendingMethods: failed) }
                if let self, self.generation == gen {
                    self.notifyStatus = Self.notifyStatusText(outcomes: outcomes, summary: summary, queued: queueFailures)
                }
                onResult?(anyOK, summary)
            }
        }
    }

    private static func notifyStatusText(outcomes: [Notifier.ChannelOutcome], summary: String, queued: Bool) -> String {
        guard !outcomes.isEmpty else { return "not configured" }
        if outcomes.allSatisfy({ $0.ok }) { return "sent" }
        let partial = outcomes.contains { $0.ok }
        let head = partial ? summary : (summary.hasPrefix("failed: ") ? summary : "failed: \(summary)")
        let suffix = queued ? (partial ? " (failed channels queued)" : " (queued)") : ""
        return head + suffix
    }

    /// Fire-and-forget: never blocks a state transition. The completion only
    /// records status (if this generation is still current) and queues on
    /// failure.
    private func sendNotification(episodeID: String, kind: String, enableSiren: Bool, generation gen: Int) {
        if kind == "not_found" || kind == "unknown" || kind == "panic" {
            mintRecordCodeIfNeeded(episodeID: episodeID, kind: kind)
        }
        let recentSuffix = kind == "not_found" ? UICopy.Notifications.recentChecksSuffix(recentSummary) : ""
        let title: String
        let body: String
        switch kind {
        case "panic":
            title = UICopy.Notifications.panicTitle
            body = UICopy.Notifications.panicBody
        case "unknown":
            title = UICopy.Notifications.alertTitleCouldNotCheck
            body = UICopy.Notifications.alertBodyCouldNotCheck(time: Self.stamp(), sirenWillSound: enableSiren, confirmReCheck: settings.confirmBeforeSiren)
        default:
            title = UICopy.Notifications.alertTitlePhoneDidNotAnswer
            body = UICopy.Notifications.alertBodyPhoneDidNotAnswer(time: Self.stamp(), sirenWillSound: enableSiren, confirmReCheck: settings.confirmBeforeSiren, recent: recentSuffix)
        }
        var payload = Notifier.Payload(title: title, body: body, episodeID: episodeID, kind: kind)
        payload.telegramButtons = Notifier.alarmKeyboard() // one-tap silence/disarm from the alert itself
        EventLog.log(checkID: episodeID, event: "notify_attempt", fields: ["kind": kind])
        sendOnChannels(payload, generation: gen)
        // The remote-control code is a credential: it goes ONLY to the
        // configured Telegram chat (never to ntfy/SMTP) and is never queued.
        if let code = currentRecordCode, let expires = currentRecordCodeExpiresAt, expires > Date() {
            sendControlCodeToTelegram(code: code, expires: expires, episodeID: episodeID)
        }
    }

    /// Sends the episode's remote-control code to the configured Telegram chat
    /// only. Fire-and-forget and deliberately NOT queued: a queued copy would
    /// sit in the on-disk notify queue, and a failed Telegram send means remote
    /// control is impossible anyway (the other channels still get the alert).
    private func sendControlCodeToTelegram(code: String, expires: Date, episodeID: String) {
        guard settings.notifyMethods.contains(.telegram) else { return }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE d MMM HH:mm"
        let payload = Notifier.Payload(
            title: UICopy.Notifications.controlCodeTitle,
            body: UICopy.Notifications.controlCodeBody(code: code, validUntil: formatter.string(from: expires)),
            episodeID: episodeID, kind: "control_code"
        )
        Notifier.sendTelegramOnly(settings: settings, payload: payload) { _, _ in }
    }

    /// Replies to a remote command go ONLY to the configured Telegram chat:
    /// they are the owner's live state, not a broadcast alert.
    private func replyToOwner(_ body: String, buttons: [[Notifier.TelegramButton]]? = nil) {
        guard settings.notifyMethods.contains(.telegram) else { return }
        var payload = Notifier.Payload(title: "BAT", body: body)
        payload.telegramButtons = buttons
        Notifier.sendTelegramOnly(settings: settings, payload: payload) { _, _ in }
    }

    /// Fire-and-forget owner-info notification (same pattern as "siren ended"
    /// in cleanup): never blocks a transition; failure enqueues for
    /// retry. Only the status update is generation-gated, so an informational
    /// alert is not lost if a check starts before the send completes.
    private func notifyNow(title: String, body: String) {
        guard !dryRun else { return }
        let gen = generation
        let payload = Notifier.Payload(title: title, body: body)
        sendOnChannels(payload, generation: gen)
    }

    // MARK: - Incident recording + Telegram remote control

    /// Starts the ring recorder when enabled. Also the settings re-apply
    /// seam (armNow is re-called after a settings save): disabling recording
    /// stops the recorder here so the mic never keeps buffering after opt-out.
    private func startRecorderIfEnabled() {
        guard !dryRun else { return }
        guard settings.recordingEnabled, !snoozed else { stopRecorder(); return }
        if recorderMinutes != settings.recordingMinutes {
            recorder.setMinutes(settings.recordingMinutes)
            recorderMinutes = settings.recordingMinutes
        }
        guard !recorder.isRecording else { return }
        recorder.start(minutes: settings.recordingMinutes)
        onRecordingChange?(recorder.isRecording)
    }

    private func stopRecorder() {
        guard recorder.isRecording else { return }
        recorder.stop()
        onRecordingChange?(false)
    }

    /// Re-arms the pieces that a snooze/disarm switched off: the lid hold,
    /// the recorder and the Telegram poller. Without this, the dashboard
    /// would say ARMED while the mic stayed off and remote control stayed
    /// dead until the owner toggled the arm manually.
    private func resumeProtectionAfterSnooze() {
        guard !dryRun, !snoozed, state == .idle, !lid.lidClosed(), !hasExternalDisplay() else { return }
        if !lid.isArmed { _ = lid.applyHold() }
        startRecorderIfEnabled()
        startTelegramPollingIfNeeded()
        refreshArmed()
    }

    /// Mints the episode remote-control code once per incident (reused
    /// while unexpired, e.g. panicNow pre-mints before its journal write).
    /// The code value itself is never written to the event log, never sent
    /// to a channel other than the configured Telegram chat, and never
    /// written to disk in the clear (only its hash goes to the journal).
    private func mintRecordCodeIfNeeded(episodeID: String, kind: String) {
        if currentRecordCode != nil, let currentRecordCodeExpiresAt, currentRecordCodeExpiresAt > Date() { return }
        let code = String(format: "%06d", Int.random(in: 0..<1_000_000))
        currentRecordCode = code
        currentRecordCodeHash = Self.hashRecordCode(code)
        currentRecordCodeExpiresAt = Date().addingTimeInterval(600)
        lastRecordCode = nil
        lastRecordCodeHash = nil
        lastRecordCodeExpiry = nil
        recordCodeFailedAttempts = 0
        EventLog.log(checkID: episodeID, event: "record_code_minted", fields: ["kind": kind, "validSeconds": 600])
    }

    /// SHA-256 of the code (hex). The journal stores this instead of the
    /// plaintext, so a stolen plist/journal does not hand over the credential.
    private static func hashRecordCode(_ code: String) -> String {
        SHA256.hash(data: Data(code.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Validates a candidate against the current (or last) episode code by
    /// comparing hashes, so it also works after a relaunch restored only the
    /// hash from the journal.
    private func validRecordCode(_ candidate: String) -> Bool {
        let now = Date()
        let hash = Self.hashRecordCode(candidate)
        if let currentRecordCodeHash, let currentRecordCodeExpiresAt, now < currentRecordCodeExpiresAt, hash == currentRecordCodeHash { return true }
        if let lastRecordCodeHash, let lastRecordCodeExpiry, now < lastRecordCodeExpiry, hash == lastRecordCodeHash { return true }
        return false
    }

    /// A successful use consumes the code: a leaked code cannot be replayed
    /// for a second command. The owner can still use /status (no code) and
    /// a fresh incident mints a fresh code.
    private func consumeRecordCode() {
        currentRecordCode = nil
        currentRecordCodeHash = nil
        currentRecordCodeExpiresAt = nil
        lastRecordCode = nil
        lastRecordCodeHash = nil
        lastRecordCodeExpiry = nil
        recordCodeFailedAttempts = 0
    }

    /// Five wrong guesses invalidate the code (stops online guessing and
    /// stops the "invalid code" reply from being usable as an amplifier).
    private func noteFailedRecordCode() {
        recordCodeFailedAttempts += 1
        guard recordCodeFailedAttempts >= 5 else { return }
        currentRecordCode = nil
        currentRecordCodeHash = nil
        currentRecordCodeExpiresAt = nil
        lastRecordCode = nil
        lastRecordCodeHash = nil
        lastRecordCodeExpiry = nil
        EventLog.log(checkID: episodeID, event: "record_code_locked", fields: ["attempts": recordCodeFailedAttempts])
    }

    /// Mirrors EventLog.fileURL's isolation: $BAT_LOG_DIR/recordings under
    /// DEBUG when set, else ~/Library/Logs/BAT/recordings.
    private func recordingsDirectoryURL() -> URL {
#if DEBUG
        if let dirPath = ProcessInfo.processInfo.environment["BAT_LOG_DIR"] {
            return URL(fileURLWithPath: dirPath).appendingPathComponent("recordings", isDirectory: true)
        }
#endif
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        return library.appendingPathComponent("Logs/BAT/recordings", isDirectory: true)
    }

    /// Exports the buffered audio at incident time into a LOCAL file and
    /// uploads it only once the incident is confirmed (see
    /// `approveIncidentRecording`). The capture happens now (so a later
    /// `recorder.stop()` cannot empty the buffer first); the upload is
    /// deliberately deferred so an episode that turns out to be a false
    /// alarm (phone found during the confirm re-check, owner unlocked)
    /// never exfiltrates audio. Never called on the FOUND path.
    private func captureIncidentRecordingIfAvailable(episodeID: String) {
        guard settings.recordingEnabled && recorder.isRecording else { return }
        let dir = recordingsDirectoryURL()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = dir.appendingPathComponent("\(episodeID).m4a")
        pendingRecordingEpisodeID = episodeID
        pendingRecordingUploadApproved = false // new capture, new approval lifecycle (audit C1)
        if let stale = pendingRecordingURL { try? FileManager.default.removeItem(at: stale) }
        pendingRecordingURL = nil // never inherit a prior episode's file (audit S9#7)
        recorder.snapshot(to: url) { [weak self] ok in
            Task { @MainActor in
                guard let self else { return }
                guard ok else {
                    self.pendingRecordingEpisodeID = nil
                    EventLog.log(checkID: episodeID, event: "recording_send_failed", fields: ["episodeID": episodeID, "detail": "snapshot_failed"])
                    return
                }
                guard self.pendingRecordingEpisodeID == episodeID else {
                    // The episode was cancelled (or a newer one started)
                    // while the encoder ran: the audio must not leave this
                    // Mac.
                    try? FileManager.default.removeItem(at: url)
                    return
                }
                self.pendingRecordingURL = url
                if self.pendingRecordingUploadApproved {
                    self.approveIncidentRecording(episodeID: episodeID)
                }
            }
        }
    }

    /// Marks the pending capture as a confirmed incident and uploads it if
    /// the capture has already finished. Called only from paths where the
    /// episode is a real incident (alarm proceeds, panic, or an UNKNOWN
    /// episode that ends without a confirm re-check).
    private func approveIncidentRecording(episodeID: String) {
        guard pendingRecordingEpisodeID == episodeID else { return }
        pendingRecordingUploadApproved = true // latch before URL guard: snapshot may still be encoding (audit E#1)
        guard let url = pendingRecordingURL else { return }
        pendingRecordingURL = nil
        Notifier.sendTelegramAudio(settings: settings, fileURL: url, caption: "BAT incident recording — \(episodeID)") { ok, msg in
            let sanitized = String(msg.filter { $0 != "\r" && $0 != "\n" && !($0.unicodeScalars.contains { $0 < " " || $0 == "\u{7f}" }) }.prefix(200))
            if ok {
                try? FileManager.default.removeItem(at: url)
                EventLog.log(checkID: episodeID, event: "recording_sent", fields: ["episodeID": episodeID, "detail": sanitized])
            } else {
                EventLog.log(checkID: episodeID, event: "recording_send_failed", fields: ["episodeID": episodeID, "detail": sanitized])
            }
        }
    }

    /// Deletes a pending capture without uploading it (the episode was
    /// cancelled: phone found, owner unlocked, or a stale episode).
    private func discardPendingRecording() {
        pendingRecordingUploadApproved = false
        pendingRecordingEpisodeID = nil
        if let url = pendingRecordingURL {
            try? FileManager.default.removeItem(at: url)
        }
        pendingRecordingURL = nil
    }

    /// Retention for recordings whose upload failed: keep the newest
    /// `maxRecordings` files and drop anything older than
    /// `recordingRetentionDays`. Run at launch so the folder cannot grow
    /// without bound. Files are owner-only (0600 in a 0700 directory).
    private func purgeOldRecordings() {
        let dir = recordingsDirectoryURL()
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]) else { return }
        let cutoff = Date().addingTimeInterval(-Double(recordingRetentionDays) * 86_400)
        var kept: [(url: URL, date: Date, size: Int)] = []
        for url in entries {
            guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                  let date = values.contentModificationDate else { continue }
            if date < cutoff {
                try? fm.removeItem(at: url)
                continue
            }
            kept.append((url, date, values.fileSize ?? 0))
        }
        kept.sort { $0.date > $1.date }
        for item in kept.dropFirst(maxRecordings) {
            try? fm.removeItem(at: item.url)
        }
    }

    /// Armed-only Telegram polling: started from start()/armNow(), cancelled
    /// in disarmNow()/snooze()/shutdown(). Also reconciles on settings
    /// re-apply (armNow after a save): a non-Telegram method stops the loop.
    ///
    /// Polling continues while DISARMED as well: `/arm CODE` must be
    /// reachable, otherwise a remote disarm would be irreversible. The
    /// commands themselves stay code-gated (except `/status`), so the
    /// exposure is the same read-only status view the owner already gets.
    private func startTelegramPollingIfNeeded() {
        guard !dryRun, settings.notifyMethods.contains(.telegram) else { stopTelegramPolling(); return }
        guard pollTask == nil else { return }
        // Warm the Keychain cache off-main so no first-read/dialog can
        // stall the main actor during poll/alert paths (audit M7).
        DispatchQueue.global(qos: .utility).async { _ = Keychain.telegramToken() }
        Notifier.registerBotCommands(settings: settings)
        pollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let pollStarted = Date()
                let (newOffset, commands, callbacks, retryAfter) = await Notifier.pollOnce(settings: settings, offset: telegramOffset)
                if Task.isCancelled { return }
                // Commands run in order; offset + executed-id persist AFTER
                // EACH command so a crash replays at most one command, and
                // the executed-id check makes that replay a no-op (audit #7-1).
                for c in commands {
                    if Task.isCancelled { return }
                    if c.updateID > 0, c.updateID <= lastExecutedUpdateID { continue }
                    handleRemoteCommand(c.text)
                    if c.updateID > 0 {
                        lastExecutedUpdateID = c.updateID
                        telegramOffset = c.updateID == Int64.max ? c.updateID : c.updateID &+ 1
                    }
                    if Task.isCancelled { return }
                }
                // Button taps share the same dedupe/offset discipline.
                for cb in callbacks {
                    if Task.isCancelled { return }
                    if cb.updateID > 0, cb.updateID <= lastExecutedUpdateID { continue }
                    handleRemoteCallback(cb)
                    if cb.updateID > 0 {
                        lastExecutedUpdateID = cb.updateID
                        telegramOffset = cb.updateID == Int64.max ? cb.updateID : cb.updateID &+ 1
                    }
                    if Task.isCancelled { return }
                }
                telegramOffset = max(telegramOffset, newOffset)
                // Throttle: 429 retry_after wins; fast paths floor at 2 s.
                let throttle = max(2.0, retryAfter)
                let elapsed = Date().timeIntervalSince(pollStarted)
                if elapsed < throttle, !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: UInt64((throttle - elapsed) * 1_000_000_000))
                }
            }
        }
    }

    private func stopTelegramPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

/// Telegram help texts, kept beside the dispatch (move to UICopy once the
/// UI/UX pass settles). Plain sentences only, per house copy rules.
enum RemoteHelp {
    static let full = """
        BAT remote control — tap buttons or type commands.

        Protection:
        /arm — protection on
        /disarm — protection off for 1 hour
        /snooze [minutes] — pause protection (default 60 min)
        /silence — stop warning/siren
        /siren — sound the siren now

        Checks:
        /check — check the phone right now
        /status — state, battery, lid, sensors
        /history — recent phone checks

        Sensing & settings:
        /sensors — sensor switches (tap to toggle)
        /settings — switches + values (/set warning 30)
        /log — recent events in plain words
        /test — send a test alert

        When does the siren sound? Only when BOTH: phone doesn't answer AND a lid-close attempt (closing the lid, your picked angle, or the laptop moved while shut). Details: /help siren
        """

    static func topic(_ raw: String) -> String? {
        switch raw.lowercased() {
        case "siren", "alarm": return siren
        case "sensors", "sensor": return sensors
        case "settings", "set": return settings
        case "snooze", "pause": return snooze
        case "check": return check
        case "status": return status
        case "log", "history": return log
        default: return nil
        }
    }

    static let siren = "The siren sounds only when BOTH happen: (1) your phone doesn't answer BAT's Bluetooth check, and (2) someone tries to close the lid — closing it, closing to your picked angle, or moving the laptop while it's shut. Either one alone never sirens. Unlocking the Mac or /silence stops it anytime. Right before the siren, BAT silently pages the phone once more (confirm) so a transient Bluetooth miss can't false-alarm."
    static let sensors = "Extra sensors are opt-in watches: movement, jolt, light, microphone/camera in use, remote logins, disk attach. They only add phone checks — the siren still needs both conditions (/help siren). Tap a sensor in /sensors to turn it on/off. Nothing is recorded or uploaded by sensors; their data never leaves the Mac."
    static let settings = "Tap the switches in /settings, or type /set <key> <value>. Keys: warning (seconds; 0 = no warning), retries, timeout, batteryfloor (%), alarmseconds, idleguard (minutes), recordingminutes, lidangle (degrees; 0 = fully shut), unlockpause (minutes). Values clamp to safe ranges; BAT replies with the stored value."
    static let snooze = "Pause turns protection off for a while without changing your setup. /snooze = 60 minutes; /snooze 30 = 30 minutes (10–720). /arm resumes instantly. Unlocking the Mac also starts a short stand-down (unlock pause, default 5 minutes — /set unlockpause <minutes> changes it, 0 disables)."
    static let check = "/check pages your phone right now and replies with the result (found + signal, didn't answer, or couldn't check). While a check is already running, BAT just says so."
    static let status = "/status shows protection state, battery, lid angle and your picked close angle, last check result/signal/age, recording, and which extra sensors are on. Tap the buttons under it to act without typing."
    static let log = "/log [count] shows the newest BAT events in plain words (default 10, max 25). /history [count] shows recent phone-check results. UNKNOWN always means couldn't check — never 'gone'."
}

    func handleRemoteCommand(_ text: String) { // internal: selftest drives it directly
        let parts = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        // Tolerate "/siren@bat_alerts_374228_bot" (clients append the bot
        // name) and case: normalize to the bare command token.
        let command = parts.first.map { $0.lowercased().split(separator: "@").first.map(String.init) ?? $0.lowercased() }
        guard let command else {
            replyToOwner(RemoteHelp.full, buttons: currentStatusKeyboard())
            return
        }
        switch command {
        case "/start", "/help":
            EventLog.log(checkID: episodeID, event: "remote_command", fields: ["command": command, "ok": true])
            let topicText = parts.dropFirst().first.flatMap { RemoteHelp.topic($0) }
            replyToOwner(topicText ?? RemoteHelp.full, buttons: currentStatusKeyboard())
        case "/status":
            EventLog.log(checkID: episodeID, event: "remote_command", fields: ["command": "/status", "ok": true])
            replyToOwner(buildStatusReply(), buttons: currentStatusKeyboard())
        case "/check":
            EventLog.log(checkID: episodeID, event: "remote_command", fields: ["command": "/check", "ok": true])
            replyToOwner(executeRemoteAction(.check), buttons: currentStatusKeyboard())
        case "/snooze":
            let minutes = Notifier.parseSnoozeMinutes(Array(parts.dropFirst()))
            EventLog.log(checkID: episodeID, event: "remote_command", fields: ["command": "/snooze", "ok": true, "minutes": minutes])
            replyToOwner(executeRemoteAction(.snooze(minutes: minutes)), buttons: currentStatusKeyboard())
        case "/sensors":
            EventLog.log(checkID: episodeID, event: "remote_command", fields: ["command": "/sensors", "ok": true])
            replyToOwner(executeRemoteAction(.sensors), buttons: Notifier.sensorsKeyboard(enabled: settings.enabledSignals))
        case "/settings":
            EventLog.log(checkID: episodeID, event: "remote_command", fields: ["command": "/settings", "ok": true])
            replyToOwner(executeRemoteAction(.settings), buttons: settingsKeyboard())
        case "/set":
            if let cmd = Notifier.parseSetCommand(parts), let reply = applySetCommand(cmd) {
                EventLog.log(checkID: episodeID, event: "remote_command", fields: ["command": "/set", "ok": true])
                replyToOwner(reply)
            } else {
                EventLog.log(checkID: episodeID, event: "remote_command", fields: ["command": "/set", "ok": false])
                replyToOwner(UICopy.Notifications.remoteSettingHint)
            }
        case "/log":
            let logCount = Notifier.parseCountArg(Array(parts.dropFirst()), defaultCount: 10, maxCount: 25)
            EventLog.log(checkID: episodeID, event: "remote_command", fields: ["command": "/log", "ok": true])
            let lines = Notifier.remoteLogLines(fromJSONLines: EventLog.recentLines(limit: 300), limit: logCount)
            replyToOwner(lines.isEmpty ? "No events yet." : "Recent BAT events:\n" + lines.joined(separator: "\n"))
        case "/history":
            let histCount = Notifier.parseCountArg(Array(parts.dropFirst()), defaultCount: 10, maxCount: 25)
            EventLog.log(checkID: episodeID, event: "remote_command", fields: ["command": "/history", "ok": true])
            replyToOwner(Notifier.remoteHistoryText(EventLog.checkResults(limit: histCount)))
        case "/test":
            EventLog.log(checkID: episodeID, event: "remote_command", fields: ["command": "/test", "ok": true])
            sendTestNotification { [weak self] ok, _ in
                Task { @MainActor in
                    self?.replyToOwner(ok ? UICopy.Notifications.remoteTestSent : UICopy.Notifications.remoteTestFailed)
                }
            }
        case "/silence", "/stop", "/siren", "/panic", "/disarm", "/arm":
            // pollOnce only delivers messages from the configured private
            // chat, so that chat IS the credential: codeless commands are
            // accepted (owner requirement, 2026-12-13). A supplied code is
            // still validated (wrong code rejected + counted toward
            // lockout), and a valid one is consumed below as before.
            var suppliedValidCode = false
            if parts.count >= 2 {
                guard validRecordCode(parts[1]) else {
                    EventLog.log(checkID: episodeID, event: "remote_command", fields: ["command": command, "ok": false])
                    noteFailedRecordCode()
                    replyToOwner(UICopy.Notifications.remoteInvalidCode)
                    return
                }
                suppliedValidCode = true
            }
            recordCodeFailedAttempts = 0
            // Consume BEFORE dispatch: panicNow mints/reuses codes, and a
            // code consumed only afterwards would be advertised dead.
            if suppliedValidCode { consumeRecordCode() }
            EventLog.log(checkID: episodeID, event: "remote_command", fields: ["command": command, "ok": true])
            let action: Notifier.RemoteAction
            switch command {
            case "/silence", "/stop": action = .silence
            case "/siren", "/panic": action = .siren
            case "/disarm": action = .disarm
            default: action = .arm // "/arm"
            }
            let reply = executeRemoteAction(action)
            let buttons = action == .siren ? Notifier.alarmKeyboard() : currentStatusKeyboard()
            replyToOwner(reply, buttons: buttons)
            // (Supplied code consumed before dispatch, above.)
        default:
            EventLog.log(checkID: episodeID, event: "remote_command", fields: ["command": "unknown", "ok": false])
            replyToOwner(RemoteHelp.full, buttons: currentStatusKeyboard())
        }
    }

    /// Button tap from the whitelisted chat (pollOnce filtered). Always
    /// answers the callback (stops the client spinner); toggles edit their
    /// panel message in place; other actions get a fresh reply (except
    /// silence — cleanup annotates the alert message itself — and check,
    /// whose completion sends the result). Internal: selftest drives it.
    func handleRemoteCallback(_ callback: Notifier.RemoteCallback) {
        guard let action = Notifier.remoteAction(fromCallbackData: callback.data) else {
            Notifier.answerTelegramCallback(settings: settings, queryID: callback.queryID, text: UICopy.Notifications.remoteCallbackInvalid)
            return
        }
        let reply = executeRemoteAction(action)
        let toast = action == .status ? "Status sent." : reply
        Notifier.answerTelegramCallback(settings: settings, queryID: callback.queryID, text: toast)
        switch action {
        case .toggleSignal, .toggleRecording, .toggleUnknownSirens, .toggleConfirmBeforeSiren,
             .toggleCheckOnPowerDisconnect, .toggleLanProbe, .toggleUsbProbe:
            let (text, buttons) = panelReply(for: action)
            Notifier.editTelegramMessage(settings: settings, messageID: callback.messageID, text: text, buttons: buttons)
        case .silence, .check:
            break // silence: cleanup annotates the alert; check: completion replies
        case .sensors:
            replyToOwner(reply, buttons: Notifier.sensorsKeyboard(enabled: settings.enabledSignals))
        case .settings:
            replyToOwner(reply, buttons: settingsKeyboard())
        default:
            replyToOwner(reply, buttons: currentStatusKeyboard())
        }
    }

    /// Runs one remote action (typed command or button tap) and returns
    /// the short confirmation/reply text. Delivery (toast vs chat reply,
    /// keyboards) is the caller's job. Internal: selftests drive both doors.
    @discardableResult
    func executeRemoteAction(_ action: Notifier.RemoteAction) -> String {
        switch action {
        case .arm:
            armNow()
            return UICopy.Notifications.remoteArmed
        case .disarm:
            disarmNow()
            return UICopy.Notifications.remoteDisarmed
        case .snooze(let minutes):
            snoozeNow(minutes: minutes)
            return UICopy.Notifications.remoteSnoozed(minutes: minutes)
        case .silence:
            if state == .warning || state == .alarming, let id = episodeID {
                let wasWarning = state == .warning
                cleanup(episodeID: id, reason: "remote_silence", destination: .idle)
                return wasWarning ? UICopy.Notifications.remoteWarningSilenced : UICopy.Notifications.remoteSilenced
            }
            return UICopy.Notifications.remoteNoSiren
        case .siren:
            panicNow()
            return UICopy.Notifications.remoteSirenStarted
        case .status:
            return buildStatusReply()
        case .check:
            return runRemoteCheck()
        case .sensors:
            return sensorsPanelText()
        case .settings:
            return settingsPanelText()
        case .toggleSignal(let signal):
            var signals = settings.enabledSignals
            let on: Bool
            if signals.contains(signal) { signals.remove(signal); on = false } else { signals.insert(signal); on = true }
            settings.enabledSignals = signals
            if !dryRun { reconcileSensors() }
            EventLog.log(event: "remote_toggle", fields: ["signal": signal.rawValue, "on": on])
            return UICopy.Notifications.remoteToggled(title: Notifier.sensorSignalTitle(signal), on: on)
        case .toggleRecording:
            settings.recordingEnabled.toggle()
            if !dryRun {
                if settings.recordingEnabled { startRecorderIfEnabled() } else { stopRecorder() }
            }
            EventLog.log(event: "remote_toggle", fields: ["key": "recording", "on": settings.recordingEnabled])
            return UICopy.Notifications.remoteToggled(title: UICopy.Notifications.settingTitleRecording, on: settings.recordingEnabled)
        case .toggleUnknownSirens:
            settings.unknownSirens.toggle()
            EventLog.log(event: "remote_toggle", fields: ["key": "unknownSirens", "on": settings.unknownSirens])
            return UICopy.Notifications.remoteToggled(title: UICopy.Notifications.settingTitleUnknownSirens, on: settings.unknownSirens)
        case .toggleConfirmBeforeSiren:
            settings.confirmBeforeSiren.toggle()
            EventLog.log(event: "remote_toggle", fields: ["key": "confirmBeforeSiren", "on": settings.confirmBeforeSiren])
            return UICopy.Notifications.remoteToggled(title: UICopy.Notifications.settingTitleConfirm, on: settings.confirmBeforeSiren)
        case .toggleCheckOnPowerDisconnect:
            settings.checkOnPowerDisconnect.toggle()
            EventLog.log(event: "remote_toggle", fields: ["key": "checkOnPowerDisconnect", "on": settings.checkOnPowerDisconnect])
            return UICopy.Notifications.remoteToggled(title: UICopy.Notifications.settingTitlePowerDisconnect, on: settings.checkOnPowerDisconnect)
        case .toggleLanProbe:
            settings.lanProbeEnabled.toggle()
            EventLog.log(event: "remote_toggle", fields: ["key": "lanProbe", "on": settings.lanProbeEnabled])
            return UICopy.Notifications.remoteToggled(title: UICopy.Notifications.settingTitleLanProbe, on: settings.lanProbeEnabled)
        case .toggleUsbProbe:
            settings.usbProbeEnabled.toggle()
            EventLog.log(event: "remote_toggle", fields: ["key": "usbProbe", "on": settings.usbProbeEnabled])
            return UICopy.Notifications.remoteToggled(title: UICopy.Notifications.settingTitleUsbProbe, on: settings.usbProbeEnabled)
        }
    }

    /// /check + button: manual phone check with a result reply. Returns
    /// the immediate text; the result goes out from the completion.
    private func runRemoteCheck() -> String {
        guard !settings.phoneAddress.trimmingCharacters(in: .whitespaces).isEmpty else {
            return UICopy.Notifications.remoteCheckNoPhone
        }
        guard state != .checking, state != .warning, state != .alarming else {
            return UICopy.Notifications.remoteCheckBusy
        }
        testPageNow { [weak self] outcome in
            Task { @MainActor in
                guard let self else { return }
                let text: String
                switch outcome.result {
                case .found: text = UICopy.Notifications.remoteCheckFound(rssi: outcome.rssi)
                case .notFound: text = UICopy.Notifications.remoteCheckNotFound
                case .unknown: text = UICopy.Notifications.remoteCheckUnknown
                }
                self.replyToOwner(text, buttons: self.currentStatusKeyboard())
            }
        }
        return UICopy.Notifications.remoteChecking
    }

    /// /status body: the one-line core plus honest extras (snooze
    /// countdown, lid angle + picked angle, signal, check age, sensors).
    private func buildStatusReply() -> String {
        let battery = Self.batteryPercent().map { "\($0)%" } ?? "unknown"
        let recording = settings.recordingEnabled
            ? (recorder.isRecording ? UICopy.Notifications.recordingOnBufferedSeconds(Int(recorder.bufferedSeconds)) : UICopy.Notifications.recordingOnNotRecording)
            : UICopy.Notifications.recordingOff
        let stateWord: String
        switch state {
        case .idle: stateWord = snoozed ? "snoozed (protection off)" : (armed ? "armed" : "not armed")
        case .checking: stateWord = "checking phone"
        case .warning: stateWord = "warning"
        case .alarming: stateWord = "alarming"
        case .recovering: stateWord = "wrapping up"
        }
        let lastWord: String
        switch lastResult {
        case "FOUND": lastWord = "phone found"
        case "NOT_FOUND": lastWord = "phone didn't answer"
        case "UNKNOWN": lastWord = "couldn't check"
        default: lastWord = "no check yet"
        }
        var lines = [UICopy.Notifications.remoteStatus(state: stateWord, armed: armed, battery: battery, lidClosed: lidClosedNow, lastCheck: lastWord, recording: recording)]
        if snoozed, let until = settings.snoozedUntil {
            lines.append("Snoozed: \(Notifier.snoozeRemainingText(until.timeIntervalSinceNow))")
        }
        if unlockPauseActive, let until = unlockPauseUntil {
            lines.append("Unlock pause: \(Notifier.snoozeRemainingText(until.timeIntervalSinceNow))")
        }
        let snapshot = sensorState()
        if let angle = snapshot.lidAngle {
            lines.append("Lid angle: \(angle)°")
        }
        if settings.lidCloseAngleDegrees > 0 {
            lines.append("Lid-close angle: \(settings.lidCloseAngleDegrees)°")
        }
        if lastResult == "FOUND", lastRSSI != "—" {
            lines.append("Phone signal: \(lastRSSI) dBm")
        }
        if let last = EventLog.checkResults(limit: 1).first,
           let date = ISO8601DateFormatter().date(from: last.ts) {
            lines.append("Last checked: \(Notifier.checkAgeText(Date().timeIntervalSince(date)))")
        }
        if let line = Notifier.sensorsStatusLine(settings.enabledSignals) {
            lines.append(line)
        }
        lines.append("Siren needs: phone not answering + lid-close attempt.")
        return lines.joined(separator: "\n")
    }

    private func currentStatusKeyboard() -> [[Notifier.TelegramButton]] {
        Notifier.statusKeyboard(armed: armed, snoozed: snoozed)
    }

    private func settingsKeyboard() -> [[Notifier.TelegramButton]] {
        Notifier.settingsKeyboard(recording: settings.recordingEnabled,
                                  unknownSirens: settings.unknownSirens,
                                  confirmBeforeSiren: settings.confirmBeforeSiren,
                                  checkOnPowerDisconnect: settings.checkOnPowerDisconnect,
                                  lanProbe: settings.lanProbeEnabled,
                                  usbProbe: settings.usbProbeEnabled)
    }

    private func sensorsPanelText() -> String {
        var lines = ["Extra sensors — tap to turn on/off. They only add phone checks; the siren still needs both conditions (/help siren):"]
        for signal in SensorSignal.allCases {
            lines.append("\(Notifier.sensorSignalTitle(signal)): \(settings.isSignalEnabled(signal) ? "on" : "off")")
        }
        return lines.joined(separator: "\n")
    }

    private func settingsPanelText() -> String {
        let s = settings
        return [
            "BAT settings (tap a switch to change it):",
            "Warning time: \(s.warningSeconds)s · retries ×\(s.retries) · wait \(s.pageTimeoutSeconds)s",
            "Battery floor: \(s.batteryFloorPercent)% · alarm: \(s.alarmModeRaw)",
            "Idle guard: \(s.idleGuardMinutes) min · recording: \(s.recordingEnabled ? "on" : "off") (\(s.recordingMinutes) min)",
            "Change numbers with /set warning 30 (see /help).",
        ].joined(separator: "\n")
    }

    /// Fresh panel content for an in-place toggle edit.
    private func panelReply(for action: Notifier.RemoteAction) -> (text: String, buttons: [[Notifier.TelegramButton]]) {
        switch action {
        case .toggleSignal:
            return (sensorsPanelText(), Notifier.sensorsKeyboard(enabled: settings.enabledSignals))
        default:
            return (settingsPanelText(), settingsKeyboard())
        }
    }

    /// Applies a validated /set command. Values clamp in BATSettings'
    /// setters; the confirmation reports what is actually stored.
    private func applySetCommand(_ cmd: Notifier.RemoteSetCommand) -> String? {
        guard let value = Int(cmd.rawValue) else { return nil }
        let label: String
        switch cmd.key {
        case "warning": settings.warningSeconds = value; label = "Warning time"
        case "retries": settings.retries = value; label = "Retries"
        case "timeout": settings.pageTimeoutSeconds = value; label = "Wait per try"
        case "batteryfloor": settings.batteryFloorPercent = value; label = "Battery floor"
        case "alarmseconds": settings.alarmSeconds = value; label = "Alarm length"
        case "idleguard": settings.idleGuardMinutes = value; label = "Idle guard"
        case "recordingminutes": settings.recordingMinutes = value; label = "Recording length"
        case "lidangle": settings.lidCloseAngleDegrees = value; label = "Lid-close angle"
        case "unlockpause": settings.unlockPauseMinutes = value; label = "Unlock pause"
        default: return nil
        }
        EventLog.log(event: "remote_set", fields: ["key": cmd.key, "value": cmd.rawValue])
        let stored: String
        switch cmd.key {
        case "warning": stored = "\(settings.warningSeconds)s"
        case "retries": stored = "\(settings.retries)"
        case "timeout": stored = "\(settings.pageTimeoutSeconds)s"
        case "batteryfloor": stored = "\(settings.batteryFloorPercent)%"
        case "alarmseconds": stored = "\(settings.alarmSeconds)s"
        case "idleguard": stored = "\(settings.idleGuardMinutes) min"
        case "recordingminutes": stored = "\(settings.recordingMinutes) min"
        case "lidangle": stored = "\(settings.lidCloseAngleDegrees)°"
        case "unlockpause": stored = "\(settings.unlockPauseMinutes) min"
        default: stored = cmd.rawValue
        }
        return UICopy.Notifications.remoteSettingSet(label: label, value: stored)
    }

    // MARK: - Episode deadlines (§4)

    static func durationSecondsValue(_ d: Duration) -> Double {
        Double(d.components.seconds) + Double(d.components.attoseconds) * 1e-18
    }

    private static func makeDuration(seconds: Double) -> Duration {
        let clamped = min(max(seconds.isFinite ? seconds : 0, 0), 3600)
        return .milliseconds(Int(clamped * 1000))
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
        if !dryRun, settings.warningSeconds > 0 { alarm.playChime() } // grace off (0s) = no warning at all
        // §3 authoritative lock recheck (synchronous on MainActor; the lid
        // close / auto-lock has had the page duration to settle). Unconfirmed
        // ⇒ lid-open cancels this episode (fallback).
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
        guard !dryRun else { return false } // selftest must never touch audio hardware
        let ok = alarm.startSiren()
        sirenDegraded = !ok && alarm.isSirenOn // audible but unverified route (dashboard surface)
        if !ok {
            EventLog.log(checkID: episodeID, event: "siren_degraded", fields: ["detail": "startSiren not verified playing on built-in output"])
            if !alarm.isSirenOn { alarm.playChime() } // chime only when nothing is sounding
        }
        return ok
    }

    /// The siren has NO time cap (owner requirement 2026-12-13): it sounds
    /// until unlock, /silence, /disarm, or the battery floor. The stored
    /// deadline remains journal metadata only. This 5 s tick is the safety
    /// net: battery floor + a lock poll (the distributed unlock
    /// notification is the primary path; this covers it missing).
    private func scheduleAlarmLimits(episodeID: String) {
        alarmWork?.cancel()
        alarmWork = nil
        if !dryRun, batteryTimer != nil, alarmTimerEpisodeID == episodeID { return } // already ticking for this episode (audit #2.7)
        unlockPollStreak = 0
        batteryTimer?.invalidate()
        if !dryRun {
            alarmTimerEpisodeID = episodeID
            let gen = generation
            let tick = Timer(timeInterval: 5, repeats: true) { [weak self] timer in
                Task { @MainActor in
                    guard let self, self.episodeID == episodeID, self.state == .alarming, self.generation == gen else { timer.invalidate(); return }
                    // Degraded-siren retry (transient HAL failure at entry).
                    if !self.alarm.isSirenOn { _ = self.startSirenChecked(episodeID: episodeID) }
                    // Unlock poll: require lock==false on two consecutive
                    // ticks AND outside the post-wake flap window.
                    if self.currentLockState() == false {
                        self.unlockPollStreak += 1
                        if self.unlockPollStreak >= 2, Date().timeIntervalSince(self.lastWakeAt) > 5 {
                            EventLog.log(checkID: episodeID, event: "alarm_cancelled_unlock_poll")
                            self.cleanup(episodeID: episodeID, reason: "unlocked", destination: .idle)
                            return
                        }
                    } else {
                        self.unlockPollStreak = 0
                    }
                    if let pct = self.batteryPercentProvider?() ?? Self.batteryPercent(), pct < self.settings.batteryFloorPercent, !(self.acPowerProvider?() ?? Self.isOnACPower()) {
                        EventLog.log(checkID: episodeID, event: "siren_battery_floor", fields: ["percent": pct])
                        self.cleanup(episodeID: episodeID, reason: "battery_floor", destination: .sleep)
                    }
                }
            }
            tick.tolerance = 1
            RunLoop.main.add(tick, forMode: .common)
            batteryTimer = tick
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
            let lanEnabled = settings.lanProbeEnabled
            let usbEnabled = settings.usbProbeEnabled
            let lanIPs = settings.lanKnownIPs.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "\n" }).map(String.init)
            let probe = self.presenceProbe
            var workRef: DispatchWorkItem?
            let work = DispatchWorkItem { [weak self] in
                var outcome = detector.checkWithRetries(address: address, retries: 1, timeoutSlots: slots, allowAlreadyConnected: true)
                // The confirm re-check must use the SAME signal fusion as
                // the main check, or an opt-in LAN/USB positive that saved
                // the first check is ignored here and the siren sounds on
                // a false alarm.
                if outcome.result != .found, lanEnabled || usbEnabled {
                    let signals = probe(lanEnabled, lanIPs, usbEnabled)
                    let fused = PresenceSignals.fuse(bluetoothFound: false,
                                                    bluetoothUnknown: outcome.result == .unknown,
                                                    lanPresent: signals.lan,
                                                    usbPresent: signals.usb)
                    if fused != outcome.result {
                        outcome = CheckOutcome(result: fused, rssi: outcome.rssi, attempts: outcome.attempts,
                                               elapsed: outcome.elapsed,
                                               detail: "\(outcome.detail) +corroborated(lan:\(signals.lan ? 1 : 0),usb:\(signals.usb ? 1 : 0))")
                    }
                }
                Task { @MainActor in
                    guard let self, self.generation == gen, self.episodeID == episodeID, self.state == .warning,
                          let workRef, !workRef.isCancelled else { return }
                    self.confirmWork = nil
                    self.confirmWatchdogWork?.cancel(); self.confirmWatchdogWork = nil
                    if outcome.result == .found {
                        EventLog.log(checkID: episodeID, event: "confirm_found", fields: ["detail": outcome.detail])
                        self.cleanup(episodeID: episodeID, reason: "confirm_found", destination: .sleep)
                    } else if outcome.result == .unknown, !(self.settings.unknownSirens && self.settings.alarmMode == .siren) {
                        // UNKNOWN is not confirmed absence (tri-state): with
                        // unknownSirens off, never siren on an inconclusive page.
                        EventLog.log(checkID: episodeID, event: "confirm_unknown_suppressed", fields: ["detail": outcome.detail])
                        self.cleanup(episodeID: episodeID, reason: "confirm_unknown", destination: .sleep)
                    } else {
                        EventLog.log(checkID: episodeID, event: "confirm_not_found", fields: ["result": outcome.result.rawValue])
                        self.proceedToAlarmOrChimeEnd(episodeID: episodeID)
                    }
                }
            }
            workRef = work
            confirmWork = work
            // Confirm watchdog (audit S9#8/F2): a hung page must never strand
            // WARNING forever. On timeout proceed (fail-noisy) or terminate
            // per the unknownSirens policy.
            confirmWatchdogWork?.cancel()
            let confirmBudget = max(15.0, Double(settings.pageTimeoutSeconds) * 2 + 12.0)
            let confirmWD = DispatchWorkItem { [weak self] in
                Task { @MainActor in
                    guard let self, self.generation == gen, self.episodeID == episodeID, self.state == .warning else { return }
                    EventLog.log(checkID: episodeID, event: "confirm_watchdog_timeout")
                    self.confirmWork?.cancel(); self.confirmWork = nil
                    if self.settings.unknownSirens, self.settings.alarmMode == .siren {
                        self.proceedToAlarmOrChimeEnd(episodeID: episodeID)
                    } else {
                        self.cleanup(episodeID: episodeID, reason: "confirm_watchdog", destination: .sleep)
                    }
                }
            }
            confirmWatchdogWork = confirmWD
            DispatchQueue.main.asyncAfter(deadline: .now() + confirmBudget, execute: confirmWD)
            DispatchQueue.global(qos: .userInitiated).async(execute: work)
            return
        }
        proceedToAlarmOrChimeEnd(episodeID: episodeID)
    }

    private func proceedToAlarmOrChimeEnd(episodeID: String) {
        guard state == .warning else { return }
        // The confirm re-check did not find the phone: this is a confirmed
        // incident, so the captured audio may be uploaded.
        approveIncidentRecording(episodeID: episodeID)
        if !episodeLidCloseAttempted || unlockPauseActive {
            // Siren rule: phone absent alone never sounds the siren — this
            // episode saw no lid-close attempt, so it ends like chime-only
            // but stays awake (the lid is open). Manual panic is exempt.
            // Checked BEFORE chime-only/dryRun so the log names the real
            // reason (and dry-run tests can observe the gate firing). The
            // unlock pause suppresses identically (owner present recently).
            EventLog.log(checkID: episodeID, event: "siren_suppressed_no_lid_close", fields: ["pause": unlockPauseActive])
            if !dryRun { alarm.playChime() }
            cleanup(episodeID: episodeID, reason: "no_lid_close_end", destination: .idle)
            return
        }
        if settings.alarmMode == .chimeOnly || dryRun {
            // §9 step 4: chime-only week. Log what would have happened; do not siren.
            EventLog.log(checkID: episodeID, event: "alarm_suppressed_chime_only")
            if !dryRun { alarm.playChime() }
            cleanup(episodeID: episodeID, reason: "chime_only_end", destination: .sleep)
            return
        }
        // Lock recheck at the alarming edge: the owner's lock (lid close /
        // auto-lock) has had the whole warning window to take effect, so a
        // lock confirmed by now disarms the lid-open fallback.
        let lockedNow = currentLockState()
        if lockedNow == true {
            episodeLockConfirmed = true
            if lockFallbackArmed {
                lockFallbackArmed = false
                EventLog.log(checkID: episodeID, event: "lock_fallback_disarmed", fields: ["context": "alarming_entry"])
            }
        } else if lockedNow == false, episodeLockConfirmed == true,
                  Date().timeIntervalSince(lastWakeAt) > 6 {
            // Owner unlocked during WARNING but the notification was missed.
            EventLog.log(checkID: episodeID, event: "alarm_cancelled_unlock_at_entry")
            cleanup(episodeID: episodeID, reason: "unlocked", destination: .idle)
            return
        }
        state = .alarming
        lastAlarmAt = Self.stamp()
        setEpisodeDeadline(.seconds(settings.alarmSeconds)) // journal metadata; NOT enforced as a cap
        // §2 ordering: journal (fsync) BEFORE forcing audio, so a crash
        // between force-volume and journal-write is impossible.
        writeJournal(state: "ALARMING")
        if startSirenChecked(episodeID: episodeID) {
            EventLog.log(checkID: episodeID, event: "siren_started", fields: ["untilUnlockOrRemoteSilence": true])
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
        confirmWatchdogWork?.cancel(); confirmWatchdogWork = nil
        wakeRecheckWork?.cancel(); wakeRecheckWork = nil
        sleepVerifyWork?.cancel(); sleepVerifyWork = nil
        batteryTimer?.invalidate(); batteryTimer = nil
        alarmTimerEpisodeID = nil

        // Incident audio: an episode that ended WITHOUT the alarm path
        // (found / unlock / confirm-found) is a false alarm — the captured
        // audio is deleted, never uploaded. `proceedToAlarmOrChimeEnd`
        // already approved the upload for real incidents.
        if !pendingRecordingUploadApproved {
            discardPendingRecording()
        }

        // Audio: stop + restore regardless of degraded-siren state
        // (AlarmPlayer restores whenever audio was forced).
        alarm.stopSiren()

        let refBefore = lid.idleAssertionRefCount
        lid.forceReleaseIdleAssertions()
        EventLog.log(checkID: episodeID, event: "idle_assertion_released", fields: [
            "refCountBefore": refBefore, "refCountAfter": lid.idleAssertionRefCount,
        ])

        // Armed with the lid shut: keep the sleep hold after the episode
        // ends so movement/info watches keep running while closed (owner,
        // 2026-12-13: closed lid + phone away + laptop gains speed must
        // still siren). Released on unlock/disarm/battery floor as usual.
        let retainHold = armed && !snoozed && lidClosedNow && reason != "battery_floor" && !hasExternalDisplay()
        if !dryRun {
            if retainHold {
                EventLog.log(checkID: episodeID, event: "hold_retained_armed_closed")
            } else {
                lid.releaseHold()
                EventLog.log(checkID: episodeID, event: "episode_hold_released", fields: [
                    "clamshellCausesSleep": lid.clamshellCausesSleep(),
                    "sleepDisabled": lid.sleepDisabledNow() ?? NSNull(),
                ])
                if lid.isArmed {
                    EventLog.log(checkID: episodeID, event: "hold_not_released_after_cleanup")
                }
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
        if destination == .idle, lidClosedNow, !hasExternalDisplay() {
            EventLog.log(checkID: episodeID, event: "cleanup_destination_fallthrough_sleep", fields: ["reason": reason])
            effective = .sleep
        } else if destination == .sleep, !lidClosedNow || hasExternalDisplay() {
            EventLog.log(checkID: episodeID, event: "cleanup_destination_fallthrough_idle", fields: ["reason": reason])
            effective = .idle
        }
        if retainHold { effective = .idle } // stay awake closed, watching (see retainHold above)

        // Latch (§5): one episode per physical closure. A .sleep ending (or
        // any ending with the lid shut) must not re-trigger on spurious
        // wake; handleLidOpened/handleWake clear it once the lid is open.
        awaitingLidOpenAfterEpisode = (effective == .sleep) || lidClosedNow
        // Retain the episode code briefly after cleanup so the owner can
        // still silence/disarm shortly after the episode ended. The code
        // value is never logged. The retention NEVER extends the code's
        // own expiry: a code minted at T expires at T+10 min, so an
        // episode that ran for an hour cannot resurrect it.
        if let hash = currentRecordCodeHash, let expiry = currentRecordCodeExpiresAt {
            lastRecordCodeHash = hash
            lastRecordCode = currentRecordCode
            lastRecordCodeExpiry = min(expiry, Date().addingTimeInterval(600))
            EventLog.log(checkID: episodeID, event: "record_code_retained", fields: ["validSeconds": 600])
        }
        currentRecordCode = nil
        currentRecordCodeHash = nil
        currentRecordCodeExpiresAt = nil
        // Telegram alert lifecycle: annotate the alert message with how
        // the episode ended and strip its buttons (late taps land on the
        // no-op replies, e.g. "the siren is not sounding").
        if let alert = Notifier.takeAlertMessage(episodeID: episodeID) {
            let suffix: String
            switch reason {
            case "remote_silence": suffix = UICopy.Notifications.remoteAlertEndedSilence
            case "unlocked", "woke_unlocked": suffix = UICopy.Notifications.remoteAlertEndedUnlock
            case "found", "confirm_found": suffix = UICopy.Notifications.remoteAlertEndedFound
            case "disarmed": suffix = UICopy.Notifications.remoteAlertEndedDisarmed
            case "battery_floor": suffix = UICopy.Notifications.remoteAlertEndedBattery
            default: suffix = UICopy.Notifications.remoteAlertEndedGeneric
            }
            Notifier.editTelegramMessage(settings: settings, messageID: alert.messageID,
                                         text: alert.text + "\n\n— " + suffix, buttons: [])
        }
        self.episodeID = nil
        lockFallbackArmed = false
        episodeLockConfirmed = nil
        episodeSavedAudio = nil
        episodeDeadlineContinuous = nil
        episodeDeadlineWall = nil
        episodeDurationSeconds = nil
        episodeDeadlineContinuousSeconds = nil
        episodeLidCloseAttempted = false

        if effective == .sleep {
            state = .recovering
            EventLog.log(checkID: episodeID, event: "recovering_sleep", fields: ["reason": reason])
            if !dryRun, reason == "alarm_limit" || reason == "battery_floor" {
                let gen = generation
                let endedBody = reason == "battery_floor" ? UICopy.Notifications.sirenEndedBatteryLimit : UICopy.Notifications.sirenEndedGeneric
                let payload = Notifier.Payload(title: UICopy.Notifications.sirenEndedTitle, body: endedBody, episodeID: episodeID)
                sendOnChannels(payload, generation: gen)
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
            if !dryRun, !lidClosedNow, !hasExternalDisplay(), !snoozed { _ = lid.applyHold() }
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
                        } else if self.lid.lidClosed(), !self.hasExternalDisplay() {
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
        if lid.lidClosed(), !hasExternalDisplay() {
            var reapplied = false
            if !dryRun {
                // Always re-apply: the wake may have cleared the hold even
                // though AppleClamshellCausesSleep still reads "disabled"
                // (bad oracle on macOS 27). applyHold is a registry-read
                // no-op when the pmset bit is already verified ours.
                _ = lid.applyHold()
                reapplied = true
            }
            EventLog.log(checkID: episodeID, event: "episode_holds_reapplied", fields: [
                "event": event, "sleepDisabled": lid.sleepDisabledNow() ?? NSNull(),
                "clamshellCausesSleep": lid.clamshellCausesSleep(), "reapplied": reapplied,
            ])
        }
    }

    // MARK: - Launch reconcile (§2)

    private func adoptJournal(_ journal: EpisodeJournal) {
        episodeID = journal.episodeID
        episodeTrigger = journal.trigger
        episodeStartedWall = journal.startedWall
        lidClosedAtStart = journal.lidClosedAtStart
        // Siren rule: restore the lid-close fact; a journal already in
        // ALARMING legitimately passed the gate before the crash.
        episodeLidCloseAttempted = journal.lidCloseAttempted ?? (journal.state == "ALARMING")
        episodeLockConfirmed = journal.lockConfirmed
        lockFallbackArmed = journal.lockFallbackArmed
        episodeSavedAudio = journal.savedAudio
        // The journal stores only the code's HASH: a relaunch can still
        // validate a candidate (hash comparison) but cannot recover the
        // plaintext code, so it is never written to disk.
        currentRecordCode = nil
        currentRecordCodeHash = journal.recordCodeHash
        currentRecordCodeExpiresAt = journal.recordCodeExpiresAt.map { Date(timeIntervalSince1970: $0) }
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
        if hasExternalDisplay() {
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
            if !endSilentlySingleCondition(episodeID: id) {
                if !dryRun { alarm.playChime() }
                sendNotification(episodeID: id, kind: "unknown", enableSiren: false, generation: generation)
                captureIncidentRecordingIfAvailable(episodeID: id)
                approveIncidentRecording(episodeID: id)
                cleanup(episodeID: id, reason: "recovered_checking_unknown",
                        destination: lidClosedNow ? .sleep : .idle)
            }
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
            // No siren time cap (owner requirement): an expired journal
            // deadline must NOT stop a recovered alarm — resume below.
            if locked == true, journal.lockFallbackArmed {
                // Fresh locked read beats the journaled fallback (audit S9#4).
                lockFallbackArmed = false
                episodeLockConfirmed = true
            }
            if !lidClosedNow, locked == nil, journal.lockFallbackArmed {
                alarm.stopSiren()
                noteSavedAudioUnavailable(journal)
                EventLog.log(checkID: id, event: "episode_recovered_lid_open_lock_unconfirmed")
                cleanup(episodeID: id, reason: "recovered_lid_open_lock_unconfirmed", destination: .idle)
                return true
            }
            // Resume siren (no time cap): journal rewritten before forcing audio.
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
        // Snoozing mid-episode ends the episode first (siren must stop).
        if let id = episodeID, state == .warning || state == .alarming || state == .checking {
            cleanup(episodeID: id, reason: "snoozed", destination: .idle)
        }
        settings.snoozedUntil = Date().addingTimeInterval(Double(minutes * 60))
        stopRecorder()
        if armed {
            if !dryRun { lid.releaseHold() }
            refreshArmed()
        }
        EventLog.log(event: "snoozed", fields: ["minutes": minutes])
        changed()
    }

    func panicNow() {
        settings.snoozedUntil = nil
        if state == .alarming { changed(); return }
        if state == .warning, let id = episodeID {
            // /siren during WARNING: escalate the EXISTING episode now
            // (cancel warning/confirm work) instead of no-oping until the
            // warning expires — an explicit owner command is never vetoed
            // by a confirm page.
            generation += 1
            watchdogWork?.cancel(); warningWork?.cancel(); confirmWork?.cancel(); confirmWork = nil
            confirmWatchdogWork?.cancel(); confirmWatchdogWork = nil
            wakeRecheckWork?.cancel(); wakeRecheckWork = nil
            if !dryRun, !hasExternalDisplay() { _ = lid.applyHold() }
            EventLog.log(checkID: id, event: "panic_escalated_from_warning")
            episodeLidCloseAttempted = true // manual panic: owner-explicit, exempt from the siren rule
            state = .alarming
            lastAlarmAt = Self.stamp()
            setEpisodeDeadline(.seconds(settings.alarmSeconds))
            writeJournal(state: "ALARMING")
            alarm.setCustomSiren(path: settings.customSirenPath)
            _ = startSirenChecked(episodeID: id)
            approveIncidentRecording(episodeID: id)
            scheduleAlarmLimits(episodeID: id)
            changed()
            return
        }
        generation += 1
        watchdogWork?.cancel(); warningWork?.cancel(); confirmWork?.cancel(); confirmWork = nil
        // Panic is a manual episode: identity + assertion + journal so
        // cleanup (§5) and launch reconcile (§2) treat it like any ALARMING.
        let id = UUID().uuidString
        episodeID = id
        episodeTrigger = "panic"
        episodeStartedWall = Date()
        episodeSavedAudio = nil
        episodeLidCloseAttempted = true // manual panic: owner-explicit, exempt from the siren rule
        let locked = currentLockState()
        episodeLockConfirmed = locked
        lockFallbackArmed = locked != true
        lidClosedAtStart = lidClosedNow
        acquireEpisodeAssertion(episodeID: id, state: "ALARMING")
        if !dryRun, !hasExternalDisplay() { _ = lid.applyHold() } // panic episodes hold too (audit S9#2)
        EventLog.log(checkID: id, event: "panic_started")
        state = .alarming
        lastAlarmAt = Self.stamp()
        setEpisodeDeadline(.seconds(settings.alarmSeconds))
        mintRecordCodeIfNeeded(episodeID: id, kind: "panic") // before the journal write so the code is stamped
        writeJournal(state: "ALARMING") // fsync before forcing audio (§2 ordering)
        alarm.setCustomSiren(path: settings.customSirenPath)
        _ = startSirenChecked(episodeID: id)
        sendNotification(episodeID: id, kind: "panic", enableSiren: true, generation: generation)
        captureIncidentRecordingIfAvailable(episodeID: id)
        approveIncidentRecording(episodeID: id)
        scheduleAlarmLimits(episodeID: id)
        changed()
    }

    func sendTestNotification(completion: @escaping (Bool, String) -> Void) {
        guard settings.hasAnyNotifyMethod else {
            notifyStatus = "not configured"
            EventLog.log(event: "notify_test", fields: ["ok": false, "msg": "not configured"])
            completion(false, "not configured")
            return
        }
        let payload = Notifier.Payload(title: "BAT test", body: "BAT test notification. Time: \(Self.stamp()).")
        // A test alert is never queued for retry — only real incidents retry.
        sendOnChannels(payload, generation: generation, queueFailures: false) { [weak self] ok, msg in
            guard let self else { completion(ok, msg); return }
            if ok { self.settings.lastNotifyTestAt = Date() }
            self.notifyStatus = ok ? "sent" : "failed: \(msg)"
            EventLog.log(event: "notify_test", fields: ["ok": ok, "msg": msg])
            completion(ok, msg)
        }
    }

    func armNow() {
        if snoozed { EventLog.log(event: "snooze_cleared") }
        settings.snoozedUntil = nil
        if !dryRun, !hasExternalDisplay() { _ = lid.applyHold() }
        refreshArmed()
        alarm.setCustomSiren(path: settings.customSirenPath)
        startRecorderIfEnabled()
        startTelegramPollingIfNeeded()
        changed()
    }
    /// Pause protection for `minutes` (also ends any live episode).
    /// Polling stays up so /arm remains reachable.
    func snoozeNow(minutes: Int) {
        if let id = episodeID, state == .warning || state == .alarming || state == .checking {
            cleanup(episodeID: id, reason: "disarmed", destination: .idle)
        }
        // The snooze also stops the 60 s reapply timer from silently
        // re-arming within the hour; armNow() overrides it.
        settings.snoozedUntil = Date().addingTimeInterval(TimeInterval(minutes * 60))
        stopRecorder()
        if !dryRun { lid.releaseHold() }
        refreshArmed()
        EventLog.log(event: "disarmed_snoozed", fields: ["minutes": minutes])
        changed()
    }

    func disarmNow() { snoozeNow(minutes: 60) }
    func testPageNow(completion: @escaping (CheckOutcome) -> Void) {
        let address = settings.phoneAddress
        let slots = settings.pageTimeoutSlots
        let detector = self.detector
        DispatchQueue.global(qos: .userInitiated).async {
            let out = detector.checkOnce(address: address, timeoutSlots: slots, allowAlreadyConnected: false)
            Task { @MainActor in
                // Manual checks are real evidence: seed last-result fields
                // so pill/phone line agree (audit onboarding #2).
                self.lastResult = out.result.rawValue
                self.lastRSSI = out.rssi.map { "\($0)" } ?? "—"
                self.lastCheckAt = Self.stamp()
                self.recentSummary = self.computeRecentSummary(including: out.result.rawValue)
                completion(out)
            }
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
                if found >= 4 {
                    self.settings.phoneAddress = address
                    self.lastResult = CheckResult.found.rawValue
                    self.lastCheckAt = Self.stamp()
                }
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
