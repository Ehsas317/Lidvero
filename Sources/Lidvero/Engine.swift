import Foundation
import CryptoKit
import AppKit
import IOKit.ps
import CoreAudio
import Network
import SystemConfiguration
import IOBluetooth
import DiskArbitration

enum EngineState: String {
    case idle = "IDLE"
    case checking = "CHECKING"
    case warning = "WARNING"
    case alarming = "ALARMING"
    case recovering = "RECOVERING"
}

/// Lidvero state machine (spec §5). All transitions on the main actor;
/// Bluetooth paging runs on a background queue (it blocks).
/// Plain class + onChange callback (no SwiftUI macros — CLT has no macro plugin).
@MainActor
final class Engine {
    var state: EngineState = .idle { didSet { changed() } }
    private(set) var armed = false
    private(set) var lidClosedNow = false { didSet { changed() } }
    var lastResult: String = "—" { didSet { changed() } }
    var lastRSSI: String = "—" { didSet { changed() } }
    var lastCheckAt: String = "never" { didSet { changed() } }
    var lastCheckDate: Date?
    var lastAlarmAt: String = "never" { didSet { changed() } }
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

    var settings = LidveroSettings()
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
    let lid: LidController
    let alarm = AlarmPlayer()
    let recorder = AudioRecorder()
    var dryRun = false

    var generation = 0
    var warningWork: DispatchWorkItem?
    private var alarmWork: DispatchWorkItem?
    private var watchdogWork: DispatchWorkItem?
    private var batteryTimer: Timer?
    var lidAngleTimer: Timer?
    var lastLidAngle: Int?
    /// Consecutive unchanged lid-angle samples (adaptive poll, Engine+LidAngle).
    var angleStableCount = 0
    var lockCheckWork: DispatchWorkItem?
    /// Delay after a lock push before the corroborated lock check fires
    /// (filters lock/unlock flicker). Internal var so selftest can shrink it.
    var screenLockCheckDelay: TimeInterval = 15
    var lastInputCounters: [String: UInt64]?
    var lastPokeAt = Date.distantPast
    var lastClockSample: Date?
    var audioListenerBlocks: [AudioObjectPropertyListenerBlock] = []
    var volumeListenerBlocks: [(device: AudioDeviceID, kind: String, block: AudioObjectPropertyListenerBlock)] = []
    var lastAudioCheckAt = Date.distantPast
    var pathMonitor: NWPathMonitor?
    var homeNetworkTuple: NetworkTuple?
    var lastNetworkCheckAt = Date.distantPast
    /// Injectable network-tuple seam for selftests.
    var networkTupleProvider: (() -> NetworkTuple?)?
    var pairedBaseline: Set<String>?
    var connectedBaseline: Set<String>?
    var lastBTSampleAt = Date.distantPast
    var lastPortSampleAt = Date.distantPast
    var portBaseline: [String: PortState]?
    var adapterBaselineSerial: String?
    var lastPortCheckAt = Date.distantPast
    var lastPlugCheckAt = Date.distantPast
    /// Injectable port/adapter seams for selftests.
    var portSnapshotProvider: (() -> [String: PortState])?
    var adapterFingerprintProvider: (() -> String?)?
    var daSession: DASession?
    var remoteSessionsBaseline: Set<String>?
    var lastWakeInfo: WakeInfo?
    var lastRemoteCheckAt = Date.distantPast
    var lastDiskCheckAt = Date.distantPast
    var lastUtmpxSweepAt = Date.distantPast
    /// Injectable utmpx sweep seam for selftests.
    var utmpxProvider: (() -> [UtmpxEntry])?
    /// Injectable paired-BT seam for selftests.
    var pairedBTProvider: (() -> (paired: Set<String>, connected: Set<String>))?
    private var idleTimer: Timer?
    private var confirmWork: DispatchWorkItem?
    private var sleepVerifyWork: DispatchWorkItem?
    var pollTask: Task<Void, Never>?
    /// Telegram update high-water mark. Persisted so a relaunch does not
    /// re-deliver (and re-execute) commands the owner already sent.
    var telegramOffset: Int64 {
        get { (LidveroSettings.store.object(forKey: Self.telegramOffsetKey) as? NSNumber)?.int64Value ?? 0 }
        set { LidveroSettings.store.set(NSNumber(value: newValue), forKey: Self.telegramOffsetKey) }
    }
    private static let telegramOffsetKey = "telegramUpdateOffset"
    var lastExecutedUpdateID: Int64 {
        get { (LidveroSettings.store.object(forKey: Self.lastExecutedKey) as? NSNumber)?.int64Value ?? 0 }
        set { LidveroSettings.store.set(NSNumber(value: newValue), forKey: Self.lastExecutedKey) }
    }
    private static let lastExecutedKey = "telegramLastExecutedUpdateID"

    // Episode identity + recovery state (RECOVERY-DESIGN §§2–5).
    var episodeID: String?
    private var lastTerminatedEpisodeID: String?
    var awaitingLidOpenAfterEpisode = false
    var lockFallbackArmed = false
    var episodeLockConfirmed: Bool?
    var episodeSavedAudio: JournalSavedAudio?
    var episodeTrigger = ""
    var episodeStartedWall = Date()
    var lidClosedAtStart = false
    // Siren rule (owner, 2026-12-13): the AUTOMATIC siren requires phone
    // absent AND a lid-close attempt in the same episode. Recorded here
    // (and in the journal) when the lid is pushed shut; manual panic is
    // exempt — it is the owner deliberately sounding the siren.
    var episodeLidCloseAttempted = false
    /// Owner-ordered instant siren (2026-12-13): true only for an episode
    /// whose siren started at birth under Settings.instantSiren (runCheck).
    /// In this mode NOT_FOUND/UNKNOWN keep the siren running (applyOutcome)
    /// — an explicit owner override of the Turn-3 suppress-all rule that
    /// applies ONLY here; classic episodes are untouched.
    var episodeInstantSiren = false
    /// F3: a launch-recovered WARNING/ALARMING episode must re-page the
    /// phone before any siren, even with confirmBeforeSiren off — a
    /// crafted/recovered journal must never resume the siren unverified.
    /// Set in reconcilePersistedEpisodeAtLaunch; reset in beginEpisode +
    /// cleanup. UNKNOWN/watchdog on a recovered re-page proceed
    /// (fail-noisy) — the documented exception to Turn-3 suppress-all,
    /// which still governs every classic (non-recovered) episode.
    var recoveredRequiresConfirm = false
    var pendingLidCloseAt: Date?
    var unlockPauseUntil: Date? // internal: A33 expiry test sets it directly

    /// True while the post-unlock stand-down window is running (owner
    /// unlocked = presence proven; Lidvero stays quiet even if both siren
    /// conditions later match inside the window).
    var unlockPauseActive: Bool {
        settings.unlockPauseMinutes > 0 && (unlockPauseUntil.map { $0 > Date() } ?? false)
    }
    var episodeDeadlineContinuous: ContinuousClock.Instant?
    var episodeDeadlineWall: Date?
    var episodeDurationSeconds: Double?
    var episodeDeadlineContinuousSeconds: UInt64?
    private var recorderMinutes: Int?
    // Remote-control codes: current episode's code + the last episode's
    // code retained briefly after cleanup (see cleanup()).
    // The PLAINTEXT code lives in memory only (it is sent once, to the
    // configured Telegram chat); the journal keeps only its SHA-256 hash,
    // so the credential is never written to disk in the clear.
    var currentRecordCode: String?
    var currentRecordCodeHash: String?
    var currentRecordCodeExpiresAt: Date?
    private var lastRecordCode: String?
    private var lastRecordCodeHash: String?
    private var lastRecordCodeExpiry: Date?
    var recordCodeFailedAttempts = 0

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

    func hasExternalDisplay() -> Bool { externalDisplayProvider?() ?? lid.hasExternalDisplay() }

    private func lidIsClosed() -> Bool { lidClosedProvider?() ?? lid.lidClosed() }

    /// Injectable lid-angle seam for selftests; nil provider ⇒ live HID
    /// sensor in real runs, unavailable under dryRun (hermetic suite).
    var lidAngleProvider: (() -> Int?)?

    func currentLidAngle() -> Int? {
        if let lidAngleProvider { return lidAngleProvider() }
        return dryRun ? nil : lid.lidAngleDegrees()
    }

    func currentLockState() -> Bool? {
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
    /// Idle-seconds seam for selftest (A40): nil ⇒ live CGEventSource +
    /// lastInputAt computation in checkIdleGuard.
    var idleSecondsProvider: (() -> TimeInterval)?
    /// Idle-guard latch: set on fire, cleared when a tick observes input
    /// activity (idle ≤ threshold) or on unlock — one page per idle
    /// period instead of every 60 s while away (found live 2026-12-13).
    private var idleGuardLatched = false
    /// Wake-transition guard: lock reads flap (absent key) for seconds
    /// after a wake — battery lid-close / AC-unplug forced sleeps hit this
    /// (production 2026-12-12: siren cancelled as "unlocked" 2 s in).
    var lastWakeAt: Date = Date.distantPast
    private var wakeRecheckWork: DispatchWorkItem?
    private var confirmWatchdogWork: DispatchWorkItem?
    private var alarmTimerEpisodeID: String?
    private var started = false
    private var isShutdown = false
    /// Test seams (internal; pr-test audit): nil in production paths.
    var watchdogSecondsOverride: Double?
    var confirmWatchdogSecondsOverride: Double?
    var batteryPercentProvider: (() -> Int?)?
    var acPowerProvider: (() -> Bool)?
    /// Test seam (B4 dashboard test): dryRun can never reach the
    /// selector-12-only state, so tests plant it here. Nil in production.
    var holdUnverifiedOverrideForTesting: Bool?
    private(set) var sirenDegraded = false

    /// Selector-12-only hold active without pmset verification (UI caption).
    var holdUnverified: Bool { holdUnverifiedOverrideForTesting ?? lid.holdUnverified }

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
        plantRecordCodeForTesting(code, expiresAt: Date().addingTimeInterval(600))
    }

    /// Test seam (A33): plant a code with a chosen expiry.
    func plantRecordCodeForTesting(_ code: String, expiresAt: Date) {
        currentRecordCode = code
        currentRecordCodeHash = Self.hashRecordCode(code)
        currentRecordCodeExpiresAt = expiresAt
        recordCodeFailedAttempts = 0
    }
    private var unlockPollStreak = 0
    private var observerTokens: [NSObjectProtocol] = []
    private var inputMonitors: [Any] = []
    /// DEBUG control plane (Engine+Control): observer token + last verb
    /// reported as "lastVerb" in the status file.
    var controlObserverToken: NSObjectProtocol?
    var lastControlVerb = ""

    init(detector: PhoneDetector = BluetoothPageDetector(), dryRun: Bool = false) {
        self.detector = detector
        self.dryRun = dryRun
        lid = LidController(reconcileOwnedHold: !dryRun)
        lid.assertionsEnabled = !dryRun // refcount still counted under dryRun; no IOPM call
    }

    // MARK: - Lifecycle

    /// Seed last-check fields from the newest log check_result (Turn 2):
    /// reuse the ISO-parsed Date for both the stamp and lastCheckDate.
    func seedLastCheckFromLog() {
        if let last = EventLog.checkResults(limit: 1).first {
            lastResult = last.result
            let iso = ISO8601DateFormatter()
            if let d = iso.date(from: last.ts) {
                lastCheckDate = d
                lastCheckAt = DateFormatter.localizedString(from: d, dateStyle: .medium, timeStyle: .medium)
            }
        }
    }

    /// Turn 3 exactly-once migration: a stored legacy `unknownSirens == true`
    /// is logged + notified once, then the key is removed (removal IS the
    /// once mechanism; absent/false stay silent). The only remaining reader
    /// of that key string — migration site, plus its selftest seeding it.
    func migrateUnknownSirensIfNeeded() {
        let defaults = LidveroSettings.store
        guard defaults.object(forKey: "unknownSirens") != nil else { return }
        let wasTrue: Bool = {
            guard let num = defaults.object(forKey: "unknownSirens") as? NSNumber,
                  CFGetTypeID(num) == CFBooleanGetTypeID() else { return false }
            return num.boolValue
        }()
        defaults.removeObject(forKey: "unknownSirens")
        guard wasTrue else { return }
        EventLog.log(event: "unknownsirens_migrated_off")
        if settings.notifyMethods.contains(.telegram) {
            let payload = Notifier.Payload(
                title: "Lidvero",
                body: "Setting removed: Lidvero no longer sounds the siren when it can't check the phone. A couldn't-check check now chimes/alerts and sleeps, as before — it never sirens.")
            Notifier.sendTelegramOnly(settings: settings, payload: payload) { _, _ in }
        }
    }

    func start() {
        guard !dryRun, !started else { return }
        started = true
        isShutdown = false
        migrateUnknownSirensIfNeeded()
        lid.onHoldLost = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.refreshArmed()
                self.notifyNow(title: "Lidvero: sleep hold lost", body: "Lidvero couldn't verify its sleep hold, so closing the lid may sleep the Mac before Lidvero can check the phone. Open Settings → Protection to approve the lid hold.")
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
        seedLastCheckFromLog()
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

        installControlObserverIfEnabled() // DEBUG-only control plane; no-op in release (Engine+Control)
        // Unlock cancels CHECKING/WARNING/ALARMING (spec §5). Lid reopening does not.
        // The distributed name is forgeable by any local process: corroborate
        // via CGSession before ANY unlock effect (security audit F1) — a forged
        // post while still locked must not cancel, pause, or re-baseline.
        observerTokens.append(DistributedNotificationCenter.default().addObserver(forName: NSNotification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                switch self.currentLockState() {
                case false:
                    self.handleUnlock()
                case true:
                    break // forged while locked: ignore entirely
                case nil:
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                        Task { @MainActor in
                            if self?.currentLockState() == false { self?.handleUnlock() }
                        }
                    }
                }
            }
        })
        // Lock push (see handleScreenLockPush): schedules only; CGSession decides.
        observerTokens.append(DistributedNotificationCenter.default().addObserver(forName: NSNotification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.handleScreenLockPush(); self?.reconcileSensors() } // lock push path: relevant streams start now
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
        if let source = IOPSNotificationCreateRunLoopSource(lidveroPowerChanged, Unmanaged.passUnretained(self).toOpaque()) {
            powerRunLoopSource = source.takeRetainedValue()
            CFRunLoopAddSource(CFRunLoopGetMain(), powerRunLoopSource!, .commonModes)
        }
        // One merged 60 s tick (was idle-guard + reapplyHoldIfNeeded timers):
        // idle guard first, then the reapply body exactly as before.
        let merged = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.checkIdleGuard()
                self.reapplyHoldIfNeeded()
            }
        }
        merged.tolerance = 10
        RunLoop.main.add(merged, forMode: .common)
        idleTimer = merged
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
            notifyNow(title: "Lidvero started", body: UICopy.Notifications.startedBody(armed: armed, battery: pctStr, pluggedIn: Self.isOnACPower(), phoneSetUp: !settings.phoneAddress.isEmpty, alertMethods: activeChannels.isEmpty ? "none" : activeChannels))
        }
    }

    private func checkScreenLockImmediateSetting() {
        let out = Shell.output("/usr/sbin/sysadminctl", ["-screenLock", "status"]).lowercased()
        let immediate = out.contains("immediate")
        screenLockImmediate = immediate
        if !immediate {
            EventLog.log(event: "screenlock_not_immediate", fields: ["detail": "Require password: immediately is not set; Lidvero arms anyway (spec §11 surface-only)"])
        }
    }

    func powerSourceChanged() {
        let nowAC = Self.isOnACPower()
        let wasAC = wasOnAC
        wasOnAC = nowAC
        if !dryRun, let wasAC, wasAC != nowAC {
            let pctStr = Self.batteryPercent().map { "\($0)%" } ?? "unknown"
            notifyNow(title: wasAC ? "Lidvero: Mac unplugged" : "Lidvero: Mac plugged in", body: "Mac was \(wasAC ? "unplugged" : "plugged in"). Battery is at \(pctStr) (\(wasAC ? "on battery power" : "on AC power")).")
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
        removeControlObserver()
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
        idleTimer?.invalidate(); idleTimer = nil // merged 60 s timer (idle guard + reapply)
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

    private func refreshArmed() { armed = lid.isArmed; reconcileSensors(); changed() } // reconcileSensors runs reconcileAngleTimer; must not call back here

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
                    let isCritical = pct < floor // aligned with the tick/sleep sites (pct < floor), not <=
                    let level = isCritical ? 2 : (pct <= 20 ? 1 : 0)
                    if level > 0, batteryNotifyBucket < level {
                        batteryNotifyBucket = level
                        let threshold = isCritical ? floor : 20
                        EventLog.log(event: "battery_low_notified", fields: ["percent": pct, "threshold": threshold, "critical": isCritical])
                        if isCritical {
                            notifyNow(title: "Lidvero: Mac battery critical", body: UICopy.Notifications.batteryCriticalBody(percent: pct, floorPercent: floor))
                        } else {
                            notifyNow(title: "Lidvero: Mac battery low", body: UICopy.Notifications.batteryLowBody(percent: pct))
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

    func checkIdleGuard() { // internal: selftest drives it (A40)
        guard state == .idle, !lidClosedNow, !snoozed,
              settings.idleGuardMinutes > 0, !hasExternalDisplay() else { return }
        // Lidvero never locks the screen itself (owner, 2026-12-13): it only
        // re-checks once the owner/macOS already locked it.
        guard currentLockState() == true else { return }
        // Global NSEvent monitors are permission-gated; if undelivered, lastInputAt
        // goes stale and would false-trigger. CGEventSource HID idle needs no monitor trust.
        let idleSeconds: TimeInterval
        if let idleSecondsProvider {
            idleSeconds = idleSecondsProvider()
        } else {
            let cgIdle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .null)
            idleSeconds = min(Date().timeIntervalSince(lastInputAt), cgIdle > 0 ? cgIdle : .infinity)
        }
        // Latch: one page per idle period. Re-armed only when a tick
        // observes activity (idle ≤ threshold) or on unlock — without
        // this, an away-and-locked Mac re-paged every 60 s forever
        // (live-found 2026-12-13, 15 s radio each time).
        if idleSeconds <= Double(settings.idleGuardMinutes * 60) {
            idleGuardLatched = false
            return
        }
        guard !idleGuardLatched else { return }
        idleGuardLatched = true
        EventLog.log(event: "idle_guard_triggered", fields: ["idleSeconds": idleSeconds, "minutes": settings.idleGuardMinutes])
        runCheck(trigger: "idle_guard")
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
            if episodeInstantSiren {
                // Defensive (runCheck normally moved an instant episode to
                // .alarming synchronously, so its wake lands in .alarming
                // below): treat wake-interrupted like UNKNOWN — keep the
                // siren (owner order, this mode only).
                let id = teardownEpisodeID()
                EventLog.log(checkID: id, event: "siren_kept_unknown", fields: ["stage": "wake_interrupted"])
                state = .alarming
                scheduleAlarmLimits(episodeID: id)
                break
            }
            // Interrupted by sleep: UNKNOWN (never absent), same episodeID
            // (the old fresh-UUID mint is deleted, §2/§4).
            generation += 1
            watchdogWork?.cancel()
            lastResult = CheckResult.unknown.rawValue
            lastRSSI = "—"
            let now = Date(); lastCheckDate = now; lastCheckAt = DateFormatter.localizedString(from: now, dateStyle: .medium, timeStyle: .medium)
            let id = teardownEpisodeID()
            EventLog.log(checkID: id, event: "check_interrupted_by_wake")
            if !endSilentlySingleCondition(episodeID: id) {
                // Turn 3: couldn't-check never enters WARNING (no zero-evidence siren).
                if !dryRun { alarm.playChime() }
                sendNotification(episodeID: id, kind: "unknown", enableSiren: false, generation: generation)
                captureIncidentRecordingIfAvailable(episodeID: id)
                approveIncidentRecording(episodeID: id)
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
    var angleTimerWanted = false

    var cmaSensor: CmaSensor?
    var imuSensor: ImuSensor?
    var alsSensor: AlsSensor?
    var cmioObserver: CmioObserver?
    var lastMotionState: Int?
    var imuJoltStreak = 0
    var lastAmbientLux: Double?
    var ambientPeakLux: Double? // retained lit peak for gradual-collapse detection (RT1)
    var lastSensorCheckAt = Date.distantPast
    /// Per-stream first-irrelevant instant (relevance gating, Engine+Sensors):
    /// a running stream stops only after >30 s continuously irrelevant.
    var sensorIrrelevantSince: [String: Date] = [:]

    func handleUnlock() {
        guard !isShutdown else { return }
        lockCheckWork?.cancel(); lockCheckWork = nil // unlock beats the delayed lock-check
        idleGuardLatched = false // owner present: next idle period may page once
        lastInputCounters = nil; lastPokeAt = Date.distantPast // next sample re-baselines
        // Defense in depth (audit F1): presence effects (baselines, unlock
        // pause) only on a corroborated unlock — never while still locked.
        // Episode cancellation below stays available to trusted internal
        // callers (the distributed entry above already corroborates).
        if currentLockState() != true {
            learnHomeNetworkTuple() // owner present: current network is home
            learnPortBaseline() // owner present: ports/adapter are baseline
            // Unlock pause (owner, 2026-12-13): proving presence starts a
            // stand-down window so the owner can fetch the phone, move the
            // Mac, etc. without a siren. 0 minutes disables.
            if settings.unlockPauseMinutes > 0 {
                unlockPauseUntil = Date().addingTimeInterval(TimeInterval(settings.unlockPauseMinutes * 60))
                EventLog.log(event: "unlock_pause_started", fields: ["minutes": settings.unlockPauseMinutes])
            }
        }
        reconcileSensors() // unlocked: streams become irrelevant (30 s delayed stop inside)
        // Wake grace covers CHECKING too (red-team RT5): lock reads flap
        // right after wake, so an unlock-shaped read inside 6s is ignored
        // for every episode state (genuine unlocks still land via the
        // deferred recheck / 5s poll mechanisms).
        if state == .checking || state == .warning || state == .alarming,
           Date().timeIntervalSince(lastWakeAt) < 6 {
            EventLog.log(checkID: episodeID, event: "unlock_ignored_wake_grace")
            return
        }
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

    /// Effective per-page seconds. The detector budgets a 20 s floor per
    /// page: measured wall-clock on this stack is 15–20 s regardless of the
    /// configured slots (audit #13, detector side). Watchdogs MUST use the
    /// same reality floor — nominal seconds made the watchdog fire
    /// mid-retry (38 s vs the detector's 85 s budget), ending absent-phone
    /// episodes as UNKNOWN instead of NOT_FOUND (live-found 2026-12-13).
    static func effectivePageSeconds(_ pageTimeoutSeconds: Int) -> Double {
        max(Double(pageTimeoutSeconds), 20.0)
    }

    /// Watchdog deadline: per-address (retries × page + gaps + name-request
    /// page) × address count + margin (min 30 s). Always exceeds the
    /// detector's own budget for the same parameters (A36 pins this).
    static func watchdogSeconds(retries: Int, pageTimeoutSeconds: Int, addressCount: Int) -> Double {
        let eff = effectivePageSeconds(pageTimeoutSeconds)
        let r = max(1, retries)
        return max(30.0, Double(max(1, addressCount)) * (Double(r) * eff + Double(max(0, r - 1)) * 3 + eff) + 12.0)
    }

    func runCheck(trigger: String) {
        generation += 1
        let gen = generation
        // Watchdog: per-address (retries × page + gaps + name-request page)
        // × address count + probes/margin (min 30 s). Must cover the
        // detector's worst case or a genuine absence reads UNKNOWN.
        let addressCount = max(1, settings.phoneAddress.components(separatedBy: CharacterSet(charactersIn: ",;")).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.count)
        let watchdogSeconds = watchdogSecondsOverride ?? Self.watchdogSeconds(retries: settings.retries, pageTimeoutSeconds: settings.pageTimeoutSeconds, addressCount: addressCount)
        let episodeID = beginEpisode(trigger: trigger, watchdogSeconds: watchdogSeconds)
        state = .checking
        EventLog.log(checkID: episodeID, event: "check_started", fields: ["trigger": trigger])
        // Lidvero never locks/displaysleeps the screen itself (owner, 2026-12-13):
        // it only reacts to locks the owner/macOS already made.

        // Owner-ordered instant siren (2026-12-13): sound at birth, verify
        // in the background. FOUND (main / fusion / confirm) stops it via
        // the existing cleanup paths; NOT_FOUND / UNKNOWN keep it running
        // (applyOutcome). Exclusions: chime-only, unlock pause, and
        // episodes without a lid-close marker keep the classic flow
        // (snoozed/docked never reach runCheck — trigger guards).
        // In dryRun the audio is suppressed with proceed's chime-only log
        // but the episode still enters .alarming so tests observe the
        // decision (manual-panic precedent). Recording approval stays at
        // proceed-time semantics: NOT approved here.
        if settings.instantSiren, episodeLidCloseAttempted, settings.alarmMode == .siren, !unlockPauseActive {
            episodeInstantSiren = true
            sendNotification(episodeID: episodeID, kind: "instant_siren", enableSiren: true, generation: gen)
            // Lock disposition mirrors enterWarning (the close / auto-lock
            // may not have settled yet).
            switch currentLockState() {
            case true: episodeLockConfirmed = true; lockFallbackArmed = false
            case false: episodeLockConfirmed = false; lockFallbackArmed = true
            case nil: episodeLockConfirmed = nil; lockFallbackArmed = true
            }
            lastAlarmAt = Self.stamp()
            setEpisodeDeadline(.seconds(settings.alarmSeconds)) // journal metadata; NOT enforced as a cap
            writeJournal(state: "ALARMING") // fsync before forcing audio (§2 ordering, as in proceed)
            state = .alarming
            if dryRun {
                EventLog.log(checkID: episodeID, event: "alarm_suppressed_chime_only")
            } else if startSirenChecked(episodeID: episodeID) {
                EventLog.log(checkID: episodeID, event: "siren_started", fields: ["untilUnlockOrRemoteSilence": true])
            }
            scheduleAlarmLimits(episodeID: episodeID) // battery floor ticks during verification
            EventLog.log(checkID: episodeID, event: "siren_instant_started")
        }

        watchdogWork?.cancel()
        let wd = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == gen, self.episodeID == episodeID,
                      self.state == .checking || (self.episodeInstantSiren && self.state == .alarming) else { return }
                if self.episodeInstantSiren && self.state == .alarming {
                    // Owner order (this mode only): a hung check is UNKNOWN,
                    // and UNKNOWN keeps the siren running. Unlock / battery
                    // floor / remote silence still end it via existing paths.
                    EventLog.log(checkID: episodeID, event: "check_watchdog_timeout")
                    EventLog.log(checkID: episodeID, event: "siren_kept_unknown", fields: ["stage": "watchdog"])
                    self.lastResult = CheckResult.unknown.rawValue
                    self.lastRSSI = "—"
                    let now = Date(); self.lastCheckDate = now; self.lastCheckAt = DateFormatter.localizedString(from: now, dateStyle: .medium, timeStyle: .medium)
                    return
                }
                if self.endSilentlySingleCondition(episodeID: episodeID) { return }
                EventLog.log(checkID: episodeID, event: "check_watchdog_timeout")
                // A hung check is UNKNOWN, never absent (spec §2/§4).
                self.lastResult = CheckResult.unknown.rawValue
                self.lastRSSI = "—"
                let now = Date(); self.lastCheckDate = now; self.lastCheckAt = DateFormatter.localizedString(from: now, dateStyle: .medium, timeStyle: .medium)
                if !self.dryRun { self.alarm.playChime() }
                // Turn 3: watchdog UNKNOWN never enters WARNING.
                self.sendNotification(episodeID: episodeID, kind: "unknown", enableSiren: false, generation: gen)
                self.captureIncidentRecordingIfAvailable(episodeID: episodeID)
                self.approveIncidentRecording(episodeID: episodeID)
                self.cleanup(episodeID: episodeID, reason: "watchdog", destination: .sleep)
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
                // Instant episodes sit in .alarming while verifying; classic
                // stale-result protection is otherwise unchanged.
                guard self.generation == gen, self.episodeID == episodeID,
                      self.state == .checking || (self.episodeInstantSiren && self.state == .alarming) else { return } // stale result ignored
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
    func endSilentlySingleCondition(episodeID: String) -> Bool {
        let pauseActive = unlockPauseActive
        guard settings.warningSeconds == 0, !episodeLidCloseAttempted || pauseActive else { return false }
        EventLog.log(checkID: episodeID, event: "siren_suppressed_no_lid_close", fields: ["stage": "check_complete", "pause": pauseActive])
        cleanup(episodeID: episodeID, reason: "no_lid_close_end", destination: .idle)
        return true
    }

    /// Turn 1 Phase 1 (log-only measurement, no behaviour change), shared by
    /// both FOUND paths (applyOutcome + manual testPageNow): weak band
    /// matches LogEventMapper.rssiBand (< -70 = "weak"); nil = unmeasured.
    private func noteFoundEvidence(episodeID: String?, rssi: Int?) {
        if let rssi {
            if rssi < -70 { EventLog.log(checkID: episodeID, event: "phone_found_weak", fields: ["rssi": rssi]) }
        } else {
            EventLog.log(checkID: episodeID, event: "phone_found_unmeasured")
        }
    }

    private func applyOutcome(_ outcome: CheckOutcome, episodeID: String) {
        lastResult = outcome.result.rawValue
        lastRSSI = outcome.rssi.map { "\($0)" } ?? "—"
        let now = Date(); lastCheckDate = now; lastCheckAt = DateFormatter.localizedString(from: now, dateStyle: .medium, timeStyle: .medium)
        recentSummary = computeRecentSummary(including: outcome.result.rawValue)
        EventLog.log(checkID: episodeID, event: "check_result", fields: [
            "result": outcome.result.rawValue, "rssi": outcome.rssi ?? NSNull(),
            "attempts": outcome.attempts, "elapsed": outcome.elapsed, "detail": outcome.detail,
            "recent": recentSummary,
        ])

        switch outcome.result {
        case .found:
            EventLog.log(checkID: episodeID, event: "phone_found")
            noteFoundEvidence(episodeID: episodeID, rssi: outcome.rssi)
            learnHomeNetworkTuple() // owner present: current network is home
            learnPortBaseline() // owner present: ports/adapter are baseline
            if episodeInstantSiren { EventLog.log(checkID: episodeID, event: "siren_stopped_phone_found") }
            cleanup(episodeID: episodeID, reason: "found", destination: .sleep)
        case .notFound:
            if episodeInstantSiren {
                // Siren already sounding since birth; the alert went out
                // with it (instant-start notify). This verdict only picks
                // the confirm below — no WARNING re-entry, no second alert.
                captureIncidentRecordingIfAvailable(episodeID: episodeID)
                if settings.confirmBeforeSiren || recoveredRequiresConfirm {
                    enterAlarmingOrChimeEnd(episodeID: episodeID) // instant-aware confirm handlers keep/stop the siren
                } else {
                    approveIncidentRecording(episodeID: episodeID) // main NOT_FOUND is the proceed equivalent here
                    EventLog.log(checkID: episodeID, event: "siren_kept_after_confirm", fields: ["confirm": false])
                }
                return
            }
            if endSilentlySingleCondition(episodeID: episodeID) { return }
            // Transition immediately; notification is fire-and-forget in
            // parallel (queued on failure in its own completion).
            sendNotification(episodeID: episodeID, kind: "not_found", enableSiren: settings.alarmMode == .siren, generation: generation)
            captureIncidentRecordingIfAvailable(episodeID: episodeID)
            enterWarning(episodeID: episodeID)
        case .unknown:
            if episodeInstantSiren {
                // Owner order (this mode only): couldn't-check keeps the
                // siren running — explicit override of Turn-3 suppress-all.
                // Unlock / battery floor / remote silence still end it.
                // No recording approval: absence was never confirmed.
                EventLog.log(checkID: episodeID, event: "siren_kept_unknown", fields: ["stage": "main_check"])
                captureIncidentRecordingIfAvailable(episodeID: episodeID)
                return
            }
            if endSilentlySingleCondition(episodeID: episodeID) { return }
            // UNKNOWN is never "absent" (spec §2): chime, notify, log, sleep.
            // Turn 3: couldn't-check never enters WARNING / sirens.
            if !dryRun { alarm.playChime() }
            sendNotification(episodeID: episodeID, kind: "unknown", enableSiren: false, generation: generation)
            captureIncidentRecordingIfAvailable(episodeID: episodeID)
            // No confirm re-check on this path: the episode ends as an
            // incident, so the captured audio is confirmed for upload.
            approveIncidentRecording(episodeID: episodeID)
            cleanup(episodeID: episodeID, reason: "unknown", destination: .sleep)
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
    func sendNotification(episodeID: String, kind: String, enableSiren: Bool, generation gen: Int) {
        if kind == "not_found" || kind == "unknown" || kind == "panic" || kind == "instant_siren" {
            mintRecordCodeIfNeeded(episodeID: episodeID, kind: kind)
        }
        let recentSuffix = kind == "not_found" ? UICopy.Notifications.recentChecksSuffix(recentSummary) : ""
        let title: String
        let body: String
        switch kind {
        case "panic":
            title = UICopy.Notifications.panicTitle
            body = UICopy.Notifications.panicBody
        case "instant_siren":
            // Siren sounding while verification runs; absence not yet proven.
            title = UICopy.Notifications.instantSirenTitle
            body = UICopy.Notifications.instantSirenBody(time: Self.stamp())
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
    func replyToOwner(_ body: String, buttons: [[Notifier.TelegramButton]]? = nil) {
        guard settings.notifyMethods.contains(.telegram) else { return }
        var payload = Notifier.Payload(title: "Lidvero", body: body)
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
    func startRecorderIfEnabled() {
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

    func stopRecorder() {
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
    func validRecordCode(_ candidate: String) -> Bool {
        let now = Date()
        let hash = Self.hashRecordCode(candidate)
        if let currentRecordCodeHash, let currentRecordCodeExpiresAt, now < currentRecordCodeExpiresAt, hash == currentRecordCodeHash { return true }
        if let lastRecordCodeHash, let lastRecordCodeExpiry, now < lastRecordCodeExpiry, hash == lastRecordCodeHash { return true }
        return false
    }

    /// A successful use consumes the code: a leaked code cannot be replayed
    /// for a second command. The owner can still use /status (no code) and
    /// a fresh incident mints a fresh code.
    func consumeRecordCode() {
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
    func noteFailedRecordCode() {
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

    /// Mirrors EventLog.fileURL's isolation: $LIDVERO_LOG_DIR/recordings under
    /// DEBUG when set (pre-rename LIDVERO_LOG_DIR honored as alias), else
    /// ~/Library/Logs/Lidvero/recordings.
    private func recordingsDirectoryURL() -> URL {
#if DEBUG
        if let dirPath = ProcessInfo.processInfo.environment["LIDVERO_LOG_DIR"] ?? ProcessInfo.processInfo.environment["LIDVERO_LOG_DIR"] {
            return URL(fileURLWithPath: dirPath).appendingPathComponent("recordings", isDirectory: true)
        }
#endif
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        let dest = library.appendingPathComponent("Logs/Lidvero/recordings", isDirectory: true)
        // One-time copy-if-absent of incident recordings stranded by the rename.
        if !FileManager.default.fileExists(atPath: dest.path) {
            let legacy = library.appendingPathComponent("Logs/Lidvero/recordings", isDirectory: true)
            if FileManager.default.fileExists(atPath: legacy.path) {
                try? FileManager.default.copyItem(at: legacy, to: dest)
            }
        }
        return dest
    }

    /// Exports the buffered audio at incident time into a LOCAL file and
    /// uploads it only once the incident is confirmed (see
    /// `approveIncidentRecording`). The capture happens now (so a later
    /// `recorder.stop()` cannot empty the buffer first); the upload is
    /// deliberately deferred so an episode that turns out to be a false
    /// alarm (phone found during the confirm re-check, owner unlocked)
    /// never exfiltrates audio. Never called on the FOUND path.
    func captureIncidentRecordingIfAvailable(episodeID: String) {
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
    func approveIncidentRecording(episodeID: String) {
        guard pendingRecordingEpisodeID == episodeID else { return }
        pendingRecordingUploadApproved = true // latch before URL guard: snapshot may still be encoding (audit E#1)
        guard let url = pendingRecordingURL else { return }
        pendingRecordingURL = nil
        Notifier.sendTelegramAudio(settings: settings, fileURL: url, caption: "Lidvero incident recording — \(episodeID)") { ok, msg in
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
    func remainingContinuous() -> Duration? {
        episodeDeadlineContinuous.map { ContinuousClock.now.duration(to: $0) }
    }

    /// Cross-relaunch authority: clamp(wallDeadline − now, 0, duration) so
    /// a backwards wall-clock jump can never extend a cap past its nominal
    /// length; a forwards jump expires it immediately. Both logged.
    func effectiveRemaining() -> Duration? {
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

    func scheduleWarningWork(episodeID: String, after: Duration) {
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
    func startSirenChecked(episodeID: String?) -> Bool {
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
    func scheduleAlarmLimits(episodeID: String) {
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

    func enterAlarmingOrChimeEnd(episodeID: String) {
        // Instant episodes enter from .alarming for the confirm-only page;
        // classic episodes enter from .warning exactly as before.
        guard state == .warning || (episodeInstantSiren && state == .alarming) else { return }
        if settings.confirmBeforeSiren || recoveredRequiresConfirm {
            // Confirm page in dryRun/chimeOnly too (fake detector in tests);
            // proceeding logic below still suppresses the siren there.
            // Latch (F9): a peek-flap during an in-flight confirm must not
            // cancel+restart the page indefinitely — first peek starts it,
            // flaps log-only, the in-flight page completes.
            guard confirmWork == nil else {
                EventLog.log(checkID: episodeID, event: "confirm_already_running")
                return
            }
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
                    guard let self, self.generation == gen, self.episodeID == episodeID,
                          self.state == .warning || (self.episodeInstantSiren && self.state == .alarming),
                          let workRef, !workRef.isCancelled else { return }
                    self.confirmWork = nil
                    self.confirmWatchdogWork?.cancel(); self.confirmWatchdogWork = nil
                    if outcome.result == .found {
                        EventLog.log(checkID: episodeID, event: "confirm_found", fields: ["detail": outcome.detail])
                        if self.episodeInstantSiren { EventLog.log(checkID: episodeID, event: "siren_stopped_phone_found", fields: ["stage": "confirm"]) }
                        self.cleanup(episodeID: episodeID, reason: "confirm_found", destination: .sleep)
                    } else if outcome.result == .unknown {
                        if self.episodeInstantSiren {
                            // Owner order (this mode only): UNKNOWN keeps the
                            // already-sounding siren. Turn-3 suppress-all
                            // still governs every classic episode below.
                            EventLog.log(checkID: episodeID, event: "siren_kept_after_confirm", fields: ["confirmResult": "unknown", "detail": outcome.detail])
                        } else if self.recoveredRequiresConfirm {
                            // F3 exception (recovered episodes only): an
                            // inconclusive re-page fails noisy — proceed.
                            // Classic episodes still suppress-all below.
                            EventLog.log(checkID: episodeID, event: "confirm_unknown_recovered_proceed", fields: ["detail": outcome.detail])
                            self.proceedToAlarmOrChimeEnd(episodeID: episodeID)
                        } else {
                            // UNKNOWN is not confirmed absence (tri-state): never
                            // siren on an inconclusive page (Turn 3 suppress-all).
                            EventLog.log(checkID: episodeID, event: "confirm_unknown_suppressed", fields: ["detail": outcome.detail])
                            self.cleanup(episodeID: episodeID, reason: "confirm_unknown", destination: .sleep)
                        }
                    } else {
                        EventLog.log(checkID: episodeID, event: "confirm_not_found", fields: ["result": outcome.result.rawValue])
                        if self.episodeInstantSiren {
                            // Confirmed absence: proceed equivalent — the siren
                            // is already sounding, so approve + keep it.
                            self.approveIncidentRecording(episodeID: episodeID)
                            EventLog.log(checkID: episodeID, event: "siren_kept_after_confirm", fields: ["confirmResult": "not_found"])
                        } else {
                            self.proceedToAlarmOrChimeEnd(episodeID: episodeID)
                        }
                    }
                }
            }
            workRef = work
            confirmWork = work
            // Confirm watchdog (audit S9#8/F2): a hung page must never strand
            // WARNING forever. On timeout always terminate: a hang is less
            // informative than an answered UNKNOWN, so it never proceeds (Turn 3).
            confirmWatchdogWork?.cancel()
            // Same reality floor as the main watchdog (detector confirm
            // budget is eff-page + name allowance; nominal math fired at
            // 22 s vs a 40 s detector budget — live-found 2026-12-13).
            let confirmBudget = confirmWatchdogSecondsOverride ?? Self.watchdogSeconds(retries: 1, pageTimeoutSeconds: settings.pageTimeoutSeconds, addressCount: 1)
            let confirmWD = DispatchWorkItem { [weak self] in
                Task { @MainActor in
                    guard let self, self.generation == gen, self.episodeID == episodeID,
                          self.state == .warning || (self.episodeInstantSiren && self.state == .alarming) else { return }
                    EventLog.log(checkID: episodeID, event: "confirm_watchdog_timeout")
                    self.confirmWork?.cancel(); self.confirmWork = nil
                    if self.episodeInstantSiren && self.state == .alarming {
                        // Owner order (this mode only): a hung confirm page
                        // keeps the siren. Turn-3 suppress-all still governs
                        // the classic cleanup below.
                        EventLog.log(checkID: episodeID, event: "siren_kept_after_confirm", fields: ["stage": "confirm_watchdog"])
                        return
                    }
                    if self.recoveredRequiresConfirm {
                        // F3 exception (recovered episodes only): a hung
                        // re-page fails noisy — proceed, never strand or
                        // silently suppress a recovered ALARMING journal.
                        EventLog.log(checkID: episodeID, event: "confirm_watchdog_recovered_proceed")
                        self.proceedToAlarmOrChimeEnd(episodeID: episodeID)
                        return
                    }
                    self.cleanup(episodeID: episodeID, reason: "confirm_watchdog", destination: .sleep)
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

    enum CleanupDestination { case sleep, idle }

    /// The ONLY exit from an episode. Idempotent and stale-ID safe: a late
    /// completion from a dead episode can never tear down a live one.
    /// Order: guards → cancel timers → audio stop/restore → assertion
    /// release → selector-12/pmset release + read-back → journal clear →
    /// latch + destination. No early returns inside the sequence.
    func cleanup(episodeID: String, reason: String, destination: CleanupDestination) {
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
        episodeInstantSiren = false
        recoveredRequiresConfirm = false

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

    func reapplyEpisodeHolds(episodeID: String, event: String) {
        guard self.episodeID == episodeID else { return }
        let ok = lid.reacquireIdleAssertionAfterWake(reason: "Lidvero episode \(episodeID) \(state.rawValue)")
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
        let payload = Notifier.Payload(title: "Lidvero test", body: "Lidvero test notification. Time: \(Self.stamp()).")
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
                let now = Date(); self.lastCheckDate = now; self.lastCheckAt = DateFormatter.localizedString(from: now, dateStyle: .medium, timeStyle: .medium)
                // Compute-including BEFORE logging (applyOutcome order): the
                // including-append + log-derived list would double-count otherwise.
                self.recentSummary = self.computeRecentSummary(including: out.result.rawValue)
                EventLog.log(event: "check_result", fields: [
                    "result": out.result.rawValue, "rssi": out.rssi ?? NSNull(),
                    "attempts": out.attempts, "elapsed": out.elapsed, "detail": out.detail,
                ])
                if out.result == .found { self.noteFoundEvidence(episodeID: nil, rssi: out.rssi) }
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
            var enrollRSSI: Int?
            var enrollElapsed: TimeInterval = 0
            for _ in 1...5 {
                // Real pages only: the already-connected shortcut must not count.
                let trial = detector.checkOnce(address: address, timeoutSlots: slots, allowAlreadyConnected: false)
                if trial.result == .found { found += 1; enrollRSSI = trial.rssi }
                enrollElapsed += trial.elapsed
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
                    let now = Date(); self.lastCheckDate = now; self.lastCheckAt = DateFormatter.localizedString(from: now, dateStyle: .medium, timeStyle: .medium)
                    // Compute-including before log (no double-count, as above).
                    self.recentSummary = self.computeRecentSummary(including: CheckResult.found.rawValue)
                    EventLog.log(event: "check_result", fields: [
                        "result": CheckResult.found.rawValue, "rssi": enrollRSSI ?? NSNull(),
                        "attempts": 5, "elapsed": enrollElapsed, "detail": "enroll \(found)/5",
                    ])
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
private func lidveroPowerChanged(_ context: UnsafeMutableRawPointer?) {
    guard let context else { return }
    let engine = Unmanaged<Engine>.fromOpaque(context).takeUnretainedValue()
    Task { @MainActor in engine.powerSourceChanged() }
}
