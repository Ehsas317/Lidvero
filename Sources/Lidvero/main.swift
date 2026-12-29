import AppKit
import CoreWLAN
import IOBluetooth
import IOKit
import IOKit.pwr_mgt

// MARK: - CLI (probe / enroll / selftest / status) — checked before the app launches

enum CLI {
    static func run(_ args: [String]) -> Never {
        switch args.first {
        case "probe": probe(args)
        case "enroll": enroll(args)
        case "selftest": selftest()
        case "status": status()
        case "ssid": ssid()
        case "lidangle": lidAngleCLI()
        case "uishot":
            MainActor.assumeIsolated { uishot(args) }
        case "install-hold": installHold()
        case "control": control(args)
        case "-h", "--help", "help":
            print("""
            Lidvero — Mac-only lid-triggered anti-theft alarm (see README.md)
              lidvero                                        run menu bar app
              lidvero probe <addr> [name|lid]                Gate A (20 pages) / Gate B (60 s lid test)
              lidvero enroll <addr>                          5 test pages; saves address if ≥4 answer
              lidvero selftest                               simulated state-machine tests (§10)
              lidvero status                                 armed / lid / phone / last check
              lidvero ssid                                   current Wi-Fi SSID/BSSID probe (spike)
              lidvero install-hold                             one-time admin prompt: sudoers rule for pmset disablesleep (lid-closed hold)
              lidvero lidangle                               print lid angle in degrees (sensor probe)
              lidvero control <verb> [--wait <seconds>]      DEBUG control plane: post verb to a running DEBUG Lidvero (LIDVERO_CONTROL=1); verbs: status/check/arm/disarm/silence/snooze:<mins>/toggle:<signal>/set:<key>=<value>/lidclose/lidopen/unlock/siren
              lidvero uishot <file.png>                      render the dashboard popover offscreen (UI check)
            """)
            exit(0)
        default:
            fputs("unknown command '\(args.first ?? "")' — try: lidvero --help\n", stderr)
            exit(2)
        }
    }

    // MARK: Gate A/B probes (same logic as probe.swift, spec §9)

    private static func log(_ msg: String) { print(ISO8601DateFormatter().string(from: Date()), msg) }

    private static var gateBSignalSources: [DispatchSourceSignal] = []

    /// Mutating CLI commands (probe/selftest/install-hold) must not run
    /// against a live GUI instance's holds/journal (audit M10). Fails open
    /// like the GUI lock if the lock itself is unavailable.
    private static func requireNoLiveInstance() {
        let lockPath = NSHomeDirectory() + "/Library/Application Support/Lidvero/instance.lock"
        let fd = Darwin.open(lockPath, Darwin.O_CREAT | Darwin.O_RDWR | Darwin.O_NOFOLLOW | Darwin.O_CLOEXEC, 0o600)
        guard fd >= 0 else { return }
        if flock(fd, LOCK_EX | LOCK_NB) != 0, errno == EWOULDBLOCK {
            fputs("Lidvero already running — quit it before running this command\n", stderr)
            exit(2)
        }
        // fd intentionally never closed: flock held for process lifetime.
        // Also probe the pre-rename lock so a still-running old GUI instance
        // (mid-upgrade overlap) is never missed. Probe-only: no creation.
        let legacyPath = NSHomeDirectory() + "/Library/Application Support/Lidvero/instance.lock"
        let legacyFD = Darwin.open(legacyPath, Darwin.O_RDWR | Darwin.O_NOFOLLOW | Darwin.O_CLOEXEC, 0o600)
        if legacyFD >= 0, flock(legacyFD, LOCK_EX | LOCK_NB) != 0, errno == EWOULDBLOCK {
            fputs("Lidvero already running — quit it before running this command\n", stderr)
            exit(2)
        }
    }

    private static func probe(_ args: [String]) -> Never {
        guard args.count > 1, let phone = IOBluetoothDevice(addressString: args[1]) else {
            print("usage: lidvero probe <phone-bluetooth-address> [name|lid]"); exit(1)
        }
        let mode = args.count > 2 ? args[2] : "page"
        guard ["page", "name", "lid"].contains(mode) else { print("usage: lidvero probe <addr> [page|name|lid]"); exit(2) }
        requireNoLiveInstance() // after usage validation (chaos F8): usage stays reachable while the GUI runs
        func check() -> Bool {
            if phone.isConnected() { log("FOUND (already connected; disconnect it for a fair test — not counted)"); return false }
            let start = Date()
            let result = mode == "name"
                ? phone.remoteNameRequest(nil, withPageTimeout: 8000)
                : phone.openConnection(nil, withPageTimeout: 8000, authenticationRequired: false)
            let found = result == kIOReturnSuccess
            var rssi = "-"
            if found && phone.isConnected() { rssi = "\(phone.rawRSSI())"; phone.closeConnection() }
            log("\(found ? "FOUND" : "NO ANSWER")  time=\(String(format: "%.2f", Date().timeIntervalSince(start)))s  rssi=\(rssi)  code=\(result)")
            return found
        }
        if mode != "lid" {
            var hits = 0
            for _ in 1...20 { if check() { hits += 1 }; Thread.sleep(forTimeInterval: 3) }
            log("RESULT: \(hits)/20 found"); exit(hits > 0 ? 0 : 1)
        }
        // Gate B — exercises the REAL hold (LidController.applyHold:
        // pmset-verified primary, selector-12 fallback), not selector 12 alone.
        let lid = LidController(reconcileOwnedHold: false)
        for sig in [SIGINT, SIGTERM, SIGHUP, SIGQUIT] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .global())
            src.setEventHandler { lid.releaseHold(); exit(1) }
            src.resume(); gateBSignalSources.append(src)
        }
        guard lid.applyHold() else { log("Hold failed (pmset unverified and selector 12 failed). Run: lidvero install-hold, then retry."); exit(1) }
        log("Hold applied (\(lid.isArmed ? "pmset verified" : "selector-12 UNVERIFIED")). Unplug power and displays, then close the lid.")
        while !lid.lidClosed() { Thread.sleep(forTimeInterval: 0.2) }
        log("LID CLOSED")
        Shell.run("/usr/bin/pmset", ["displaysleepnow"])
        for attempt in 1...3 { log("attempt \(attempt)"); if check() { break } }
        for second in 1...60 {
            log("awake \(second)s  lidClosed=\(lid.lidClosed())")
            if second % 5 == 1 { Shell.run("/usr/bin/afplay", ["/System/Library/Sounds/Sosumi.aiff"]) }
            Thread.sleep(forTimeInterval: 1)
        }
        lid.releaseHold()
        log("Done. Lid sleep restored. PASS = no time gaps above and you heard the sounds.")
        if lid.lidClosed() { Shell.run("/usr/bin/pmset", ["sleepnow"]) }
        exit(0)
    }

    private static func enroll(_ args: [String]) -> Never {
        guard args.count > 1 else { print("usage: lidvero enroll <addr>"); exit(1) }
        requireNoLiveInstance() // concurrent BT paging vs the GUI (chaos F8)
        var settings = LidveroSettings()
        let detector = BluetoothPageDetector()
        var found = 0
        var enrollRSSI: Int?
        var enrollElapsed: TimeInterval = 0
        for i in 1...5 {
            let out = detector.checkOnce(address: args[1], timeoutSlots: settings.pageTimeoutSlots, allowAlreadyConnected: false)
            print("trial \(i): \(out.result.rawValue) \(out.detail) (\(String(format: "%.2f", out.elapsed))s)")
            if out.result == .found { found += 1; enrollRSSI = out.rssi }
            enrollElapsed += out.elapsed
            if i < 5 { Thread.sleep(forTimeInterval: 1) }
        }
        if found >= 4 {
            settings.phoneAddress = args[1]
            EventLog.log(event: "check_result", fields: [
                "result": CheckResult.found.rawValue, "rssi": enrollRSSI ?? NSNull(),
                "attempts": 5, "elapsed": enrollElapsed, "detail": "enroll \(found)/5",
            ])
            print("RESULT: accepted (\(found)/5) — saved to settings")
        } else {
            print("RESULT: rejected (\(found)/5) — need ≥4. Pair the phone, keep Bluetooth on, move closer.")
        }
        exit(found >= 4 ? 0 : 1)
    }

    private static func status() -> Never {
        let s = LidveroSettings()
        let lid = LidController(reconcileOwnedHold: false)
        print("Phone added: \(s.phoneAddress.isEmpty ? "(not enrolled)" : s.phoneAddress)")
        print("lid:      \(lid.lidClosed() ? "closed" : "open")")
        print("Protection hold: \(!lid.clamshellCausesSleep() ? "applied" : "clear (registry — app must also be running)")")
        print("sleepDisabled: \(lid.sleepDisabledNow().map { $0 ? "1 (HELD)" : "0" } ?? "unreadable") (pmset bit)")
        print("pmset rule:   \(lid.pmsetRuleInstalled() ? "installed (/etc/sudoers.d/lidvero)" : "NOT installed — run: lidvero install-hold")")
        print("external: \(lid.hasExternalDisplay() ? "connected (checks skipped)" : "none")")
        print("mode:     \(s.alarmMode.rawValue)")
        if let last = EventLog.checkResults(limit: 1).first,
           let d = ISO8601DateFormatter().date(from: last.ts) {
            let word: String
            switch last.result {
            case "FOUND": word = "phone found"
            case "NOT_FOUND": word = "phone didn't answer"
            // UNKNOWN is "couldn't check", never absent (Turn 2).
            default: word = UICopy.TestResults.couldNotCheck.lowercased()
            }
            print("last check: \(word) (\(last.result)) · \(Notifier.checkAgeText(Date().timeIntervalSince(d)))")
        } else {
            print("last check: couldn't check (no result in log)")
        }
        let lockOut = Shell.output("/usr/sbin/sysadminctl", ["-screenLock", "status"]).lowercased()
        if lockOut.isEmpty {
            print("screen lock: couldn't check")
        } else {
            print("screen lock: \(lockOut.contains("immediate") ? "immediate" : "not immediate")")
        }
        if let until = s.snoozedUntil, until > Date() {
            print("snoozed:    until \(ISO8601DateFormatter().string(from: until)) (\(Notifier.snoozeRemainingText(until.timeIntervalSinceNow)))")
        }
        exit(lid.sleepDisabledNow() == nil ? 1 : 0)
    }

    /// One-time: install the scoped sudoers rule so `sudo -n pmset -a
    /// disablesleep 0|1` works with no runtime prompt (Insomnia/AlwaysOn
    /// pattern). This is the ONLY password Lidvero ever asks for.
    private static func installHold() -> Never {
        requireNoLiveInstance()
        let lid = LidController(reconcileOwnedHold: false)
        if lid.installPmsetRule() {
            print("OK — /etc/sudoers.d/lidvero installed and verified (sudo -n pmset works). Lidvero will never ask for a password again.")
            print("Remove it any time with: sudo rm /etc/sudoers.d/lidvero && sudo pmset -a disablesleep 0 (a pre-rename /etc/sudoers.d/lidvero rule, if present, is identical and may be left or removed the same way)")
            exit(0)
        }
        print("FAILED — rule not installed or unverified (cancelled at the prompt?). Check with: lidvero status — the sudoers file may exist even when verification failed.")
        exit(1)
    }

    // Spike: production use needs Location grant + stable signing (spike verdict pending owner run).
    private static func ssid() -> Never {
        let iface = CWWiFiClient.shared().interface()
        let nilNote = "nil (Location permission / signing may redact — see README)"
        let ssidValue = iface?.ssid()
        print("SSID: \(ssidValue?.isEmpty == false ? ssidValue! : nilNote)")
        let bssidValue = iface?.bssid()
        print("BSSID: \(bssidValue?.isEmpty == false ? bssidValue! : nilNote)")
        if let name = iface?.interfaceName, !name.isEmpty {
            print("Interface: \(name)")
        }
        exit(iface?.ssid() != nil || iface?.bssid() != nil ? 0 : 1)
    }

    private static func lidAngleCLI() -> Never {
        let lid = LidController(reconcileOwnedHold: false)
        let angle = lid.lidAngleDegrees()
        let closed = lid.lidClosed()
        if let angle {
            print("Lid angle: \(angle)°  clamshell: \(closed ? "closed" : "open")")
            exit(0)
        }
        print("Lid angle sensor unavailable on this Mac (clamshell: \(closed ? "closed" : "open"))")
        exit(1)
    }

    /// DEBUG control-plane poster. Works in ANY build — it only POSTs the
    /// notification; a release app has no listener, so nothing happens there.
    /// With --wait, polls the status file until its timestamp changes (or
    /// timeout), prints the file, exits 0 on update / 1 on timeout. Deliberately
    /// NOT gated on requireNoLiveInstance — a live DEBUG instance is the point.
    private static func control(_ args: [String]) -> Never {
        guard args.count > 1, !args[1].hasPrefix("--") else {
            fputs("usage: lidvero control <verb> [--wait <seconds>]\n", stderr); exit(2)
        }
        let verb = args[1]
        var waitSeconds: Double?
        if let i = args.firstIndex(of: "--wait") {
            guard i + 1 < args.count, let secs = Double(args[i + 1]) else {
                fputs("usage: lidvero control <verb> [--wait <seconds>]\n", stderr); exit(2)
            }
            waitSeconds = max(0, secs)
        }
        let statusURL = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("Lidvero", isDirectory: true)
            .appendingPathComponent("control-status.json")
        func statusTimestamp() -> String? {
            guard let data = try? Data(contentsOf: statusURL),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            return obj["timestamp"] as? String
        }
        let baseline = statusTimestamp()
        DistributedNotificationCenter.default().postNotificationName(
            NSNotification.Name("com.lidvero.control"), object: nil,
            userInfo: ["command": verb], deliverImmediately: true)
        guard let waitSeconds else { exit(0) }
        let deadline = Date().addingTimeInterval(waitSeconds)
        while Date() < deadline {
            if let ts = statusTimestamp(), ts != baseline { break }
            Thread.sleep(forTimeInterval: 0.1)
        }
        let changed = statusTimestamp().map { $0 != baseline } ?? false
        let text = (try? Data(contentsOf: statusURL)).flatMap { String(data: $0, encoding: .utf8) }
        if changed {
            if let text { print(text) }
            exit(0)
        }
        fputs("control: no status update within \(waitSeconds)s — is a DEBUG Lidvero with LIDVERO_CONTROL=1 running?\n", stderr)
        if let text { print(text) } // stale snapshot, for diagnosis
        exit(1)
    }

    /// Renders the dashboard popover offscreen to a PNG so the UI can be
    /// checked without clicking the menu bar item. Read-only: the optional
    /// sensors are started (they only read hardware) and the settings go to
    /// an isolated defaults suite, so the owner's configuration is untouched.
    @MainActor
    private static func uishot(_ args: [String]) -> Never {
        guard args.count > 1 else {
            fputs("usage: lidvero uishot <file.png>\n", stderr)
            exit(2)
        }
        let path = args[1]
        LidveroSettings.forcedSuiteName = "com.lidvero.app.uitest"
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        let engine = Engine(detector: FakeDetector([]), dryRun: false)
        var settings = LidveroSettings()
        settings.enabledSignals = [.motion, .imu, .light, .microphone, .camera]
        engine.settings = settings
        engine.reconcileSensors()

        let controller = DashboardPanelViewController.make(engine: engine,
                                                          onOpenSettings: {},
                                                          onOpenLog: {})
        controller.loadView()
        controller.viewDidLoad()
        // Let the sensors deliver a first reading (CMA ~1/s, ALS ~10/s).
        let deadline = Date().addingTimeInterval(2.5)
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        controller.refresh()
        let view = controller.view
        let size = NSSize(width: 320, height: controller.preferredContentSize.height)

        // Capture through a REAL window: bitmap-caching a windowless view
        // drops button titles and pill text (cells only fully draw in a
        // display pass), which made the first harness shots lie.
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled], backing: .buffered, defer: false)
        // A hand-rolled NSApp that never ran defaults windows to Aqua even
        // on a Dark system (labels would draw black-on-black). Match the
        // system's real appearance from the global defaults instead.
        let systemDark = UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
        window.appearance = NSAppearance(named: systemDark ? .darkAqua : .aqua)
        window.backgroundColor = .windowBackgroundColor
        window.contentView = view
        // The popover draws its own material in production; the harness
        // captures only the content view, so give it a background or
        // light-mode labels vanish against transparency.
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        view.frame = NSRect(origin: .zero, size: size)
        window.orderFront(nil)
        // Spin the run loop so the window gets a genuine display pass and
        // any cross-fade from refresh() completes before the capture.
        let displayDeadline = Date().addingTimeInterval(0.6)
        while Date() < displayDeadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        view.displayIfNeeded()
        for label in [controller.protectionLabel, controller.captionLabel, controller.phoneLabel, controller.alertsLabel] {
            print("frame=\(label.frame) lines=\(label.stringValue.components(separatedBy: "\n").count) text=\(label.stringValue.prefix(40))")
        }
        print("sensorPanel frame=\(controller.sensorPanel.frame) intrinsic=\(controller.sensorPanel.intrinsicContentSize)")
        print("armButton title=\(controller.armButton.title) frame=\(controller.armButton.frame)")

        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            fputs("could not create a bitmap for the dashboard view\n", stderr)
            exit(1)
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        window.close()
        guard let data = rep.representation(using: .png, properties: [:]) else {
            fputs("could not encode the dashboard view as PNG\n", stderr)
            exit(1)
        }
        do {
            try data.write(to: URL(fileURLWithPath: path))
            print("Dashboard PNG: \(path) (\(Int(size.width))x\(Int(size.height)))")
            exit(0)
        } catch {
            fputs("could not write \(path): \(error)\n", stderr)
            exit(1)
        }
    }

    // MARK: Simulated state-machine tests (spec §10) — fake detector, no hardware touched

    @MainActor
    private static func runSelftest() async -> Int32 {
        var failures = 0
        // Whole-suite hermeticity (audit H1/H2): journal + event log point
        // at per-run temp files for EVERY section, never the real ones.
        let journalOverrideURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("lidvero-selftest-\(UUID().uuidString)/episode.json")
        let eventLogOverrideURL = journalOverrideURL.deletingLastPathComponent().appendingPathComponent("events.jsonl")
        EpisodeJournalStore.fileURLOverride = journalOverrideURL
        EventLog.fileURLOverride = eventLogOverrideURL
        defer {
            EpisodeJournalStore.fileURLOverride = journalOverrideURL
            EventLog.fileURLOverride = nil
            try? FileManager.default.removeItem(at: journalOverrideURL.deletingLastPathComponent())
        }
        func expect(_ name: String, _ cond: Bool, _ detail: String = "") {
            print("\(cond ? "PASS" : "FAIL")  \(name)\(detail.isEmpty ? "" : " — \(detail)")")
            if !cond { failures += 1 }
        }
        func outcome(_ r: CheckResult) -> CheckOutcome { .init(result: r, rssi: r == .found ? -50 : nil, attempts: 1, elapsed: 0.05, detail: "fake") }

        func makeEngine(_ script: [CheckOutcome]) -> Engine {
            let e = Engine(detector: FakeDetector(script), dryRun: true)
            var s = LidveroSettings()
            s.warningSeconds = 1; s.alarmSeconds = 1; s.retries = 1
            s.phoneAddress = "AA:BB:CC:DD:EE:FF"
            s.notifyMethodRaw = NotifyMethod.none.rawValue
            // Hermetic: the corroborating probes are hardware-dependent (the
            // owner's plugged-in phone would otherwise upgrade a BT miss), so
            // every engine starts with them OFF unless a test enables one.
            s.lanProbeEnabled = false; s.usbProbeEnabled = false; s.lanKnownIPs = ""
            // Hermetic: optional sensor signals follow the defaults unless a
            // test enables one (the suite shares one defaults domain).
            s.enabledSignals = LidveroSettings.defaultEnabledSignals
            s.lidCloseAngleDegrees = 0
            s.quietMenuBar = false // hermetic: A41 round-trip must not leak into later engines
            s.unlockPauseMinutes = 5
            s.alarmModeRaw = AlarmMode.chimeOnly.rawValue
            s.confirmBeforeSiren = true
            s.instantSiren = false // hermetic: existing tests keep classic semantics; A39 opts in per-engine
            s.snoozedUntil = nil // shared suite: an earlier test's snooze must not skip later episodes
            e.settings = s
            // Hermetic lock state: tests must not depend on the host screen
            // being locked/unlocked (2026-12-12 flake when run locked).
            // Tests that care override lockStateProvider after makeEngine.
            e.lockStateProvider = { false }
            e.externalDisplayProvider = { false }
            return e
        }
        func poll(_ engine: Engine, until pred: @escaping (EngineState) -> Bool, timeout: Double = 5) async -> Bool {
            let end = Date().addingTimeInterval(timeout)
            while Date() < end {
                if pred(engine.state) { return true }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            return pred(engine.state)
        }
        // DispatchSemaphore.wait is unavailable from async contexts (Swift 6);
        // wait on a GCD worker (non-async context) and bridge back, same timeout.
        func waitSem(_ sem: DispatchSemaphore, seconds: Double) async -> Bool {
            await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                DispatchQueue.global().async {
                    cont.resume(returning: sem.wait(timeout: .now() + seconds) == .success)
                }
            }
        }
        /// Occurrences of one event name in the (temp) event log — how
        /// dry-run tests observe siren-gate decisions (no real siren in tests).
        func logEventCount(_ event: String) -> Int {
            EventLog.recentLines(limit: 2000).filter { $0.contains("\"event\":\"\(event)\"") }.count
        }

        // 1. FOUND -> sleeps (dry-run: back to idle), no warning.
        let e1 = makeEngine([outcome(.found)])
        e1.handleLidClosed()
        var history1: [EngineState] = []
        do {
            let end1 = Date().addingTimeInterval(5)
            while Date() < end1 {
                if history1.last != e1.state { history1.append(e1.state) }
                if e1.state == .idle { break }
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
        }
        expect("FOUND beside Mac, locked, no WARNING", e1.state == .idle && !history1.contains(.warning), "state=\(e1.state.rawValue) result=\(e1.lastResult) history=\(history1.map { $0.rawValue })")
        expect("FOUND records RSSI", e1.lastRSSI != "—")

        // 2. NOT_FOUND -> WARNING -> (chime-only) suppressed -> idle.
        // Poll with state history so WARNING must be *observed* before idle,
        // not merely inferred from the final state.
        let e2 = makeEngine([outcome(.notFound)])
        e2.handleLidClosed()
        var history: [EngineState] = []
        do {
            let end = Date().addingTimeInterval(5)
            while Date() < end {
                if history.last != e2.state { history.append(e2.state) }
                if e2.state == .idle && history.contains(.warning) { break }
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
        }
        expect("NOT_FOUND enters WARNING", history.contains(.warning) && e2.lastResult == "NOT_FOUND", "history=\(history.map { $0.rawValue })")
        _ = await poll(e2) { $0 == .idle }

        // 3. UNKNOWN -> chime only, never reported absent.
        let e3 = makeEngine([outcome(.unknown)])
        e3.handleLidClosed()
        var history3: [EngineState] = []
        do {
            let end3 = Date().addingTimeInterval(5)
            while Date() < end3 {
                if history3.last != e3.state { history3.append(e3.state) }
                if e3.state == .idle { break }
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
        }
        expect("UNKNOWN stays UNKNOWN (no siren, no warning)", e3.state == .idle && e3.lastResult == "UNKNOWN" && !history3.contains(.warning), "state=\(e3.state.rawValue) result=\(e3.lastResult) history=\(history3.map { $0.rawValue })")

        // 4. Unlock during WARNING cancels.
        let e4 = makeEngine([outcome(.notFound)])
        e4.handleLidClosed()
        let sawWarning4 = await poll(e4) { $0 == .warning }
        e4.handleUnlock()
        expect("Unlock during warning cancels", sawWarning4 && e4.state == .idle, "sawWarning=\(sawWarning4) state=\(e4.state.rawValue)")

        // 5. Lid reopened during CHECKING cancels; late result ignored.
        final class SlowFake: PhoneDetector, Sendable {
            let done = DispatchSemaphore(value: 0)
            func checkOnce(address: String, timeoutSlots: UInt16, allowAlreadyConnected: Bool) -> CheckOutcome {
                Thread.sleep(forTimeInterval: 0.8)
                done.signal()
                return .init(result: .found, rssi: -40, attempts: 1, elapsed: 0.8, detail: "slow fake")
            }
            func checkWithRetries(address: String, retries: Int, timeoutSlots: UInt16, allowAlreadyConnected: Bool) -> CheckOutcome {
                checkOnce(address: address, timeoutSlots: timeoutSlots, allowAlreadyConnected: allowAlreadyConnected)
            }
        }
        let slow5 = SlowFake()
        let e5 = makeEngine([])
        e5.lidClosedProvider = { false }
        e5.detector = slow5
        e5.handleLidClosed()
        try? await Task.sleep(nanoseconds: 200_000_000)
        let wasChecking5 = e5.state == .checking
        e5.handleLidOpened()
        _ = await waitSem(slow5.done, seconds: 3)
        try? await Task.sleep(nanoseconds: 300_000_000)
        expect("Lid reopen cancels check, late result ignored", wasChecking5 && e5.state == .idle && e5.lastResult == "—", "wasChecking=\(wasChecking5) state=\(e5.state.rawValue) result=\(e5.lastResult)")

        // 6. Notification unavailable: siren path unaffected (warning still entered, failure queued).
        let queuedBefore = Notifier.queuedCount
        let e6 = makeEngine([outcome(.notFound)])
        var s6 = e6.settings
        s6.notifyMethodRaw = NotifyMethod.smtp.rawValue; s6.smtpUser = ""; s6.smtpTo = ""
        e6.settings = s6
        e6.handleLidClosed()
        _ = await poll(e6) { $0 == .warning || $0 == .idle }
        var queuedAfter = Notifier.queuedCount
        do {
            let end = Date().addingTimeInterval(3)
            while Date() < end && queuedAfter <= queuedBefore {
                try? await Task.sleep(nanoseconds: 50_000_000)
                queuedAfter = Notifier.queuedCount
            }
        }
        expect("Notify failure does not block warning", e6.lastResult == "NOT_FOUND", "status=\(e6.notifyStatus)")
        expect("Notify failure is queued for retry", queuedAfter > queuedBefore, "queued \(queuedBefore)->\(queuedAfter)")

        // 7. Unlock during CHECKING cancels; the late result is ignored.
        let slow7 = SlowFake()
        let e7 = makeEngine([])
        e7.detector = slow7
        e7.handleLidClosed()
        try? await Task.sleep(nanoseconds: 200_000_000)
        let wasChecking7 = e7.state == .checking
        e7.handleUnlock()
        let idleAfterUnlock = e7.state == .idle
        _ = await waitSem(slow7.done, seconds: 3)
        try? await Task.sleep(nanoseconds: 300_000_000)
        expect("Unlock during check cancels, late result ignored", wasChecking7 && idleAfterUnlock && e7.state == .idle && e7.lastResult == "—", "wasChecking=\(wasChecking7) state=\(e7.state.rawValue) result=\(e7.lastResult)")

        // 8. Presence fusion: a corroborating LAN/USB signal upgrades a
        //    Bluetooth miss to FOUND. Probes are OFF by default, so a plain
        //    Bluetooth miss must stay a miss (no behaviour change by default).
        do {
            let e8 = makeEngine([outcome(.notFound)])
            e8.presenceProbe = { _, _, _ in (true, false) } // LAN says present
            e8.handleLidClosed()
            _ = await poll(e8) { $0 == .idle }
            expect("Fusion off by default: BT miss stays NOT_FOUND", e8.lastResult == "NOT_FOUND", "result=\(e8.lastResult)")
        }
        do {
            let e8b = makeEngine([outcome(.notFound)])
            var s8 = e8b.settings
            s8.lanProbeEnabled = true
            e8b.settings = s8
            e8b.presenceProbe = { _, _, _ in (true, false) }
            e8b.handleLidClosed()
            _ = await poll(e8b) { $0 == .idle }
            expect("LAN corroboration upgrades BT miss to FOUND", e8b.lastResult == "FOUND", "result=\(e8b.lastResult)")
        }
        do {
            let e8c = makeEngine([outcome(.unknown)])
            var s8c = e8c.settings
            s8c.usbProbeEnabled = true
            e8c.settings = s8c
            e8c.presenceProbe = { _, _, _ in (false, true) }
            e8c.handleLidClosed()
            _ = await poll(e8c) { $0 == .idle }
            expect("USB corroboration upgrades UNKNOWN to FOUND", e8c.lastResult == "FOUND", "result=\(e8c.lastResult)")
        }

        // 9. Multi-channel: a partial outage queues ONLY the failed channel, so
        //    the healthy leg is never re-sent on retry.
        do {
            var s9 = LidveroSettings()
            s9.notifyMethods = [.ntfy, .telegram]
            // Unique per run: a fixed ID would merge into a previous run's
            // leftover queue entry (backoff included) and flush as "not due".
            let episodeID = "selftest-partial-\(UUID().uuidString)"
            let payload = Notifier.Payload(title: "Lidvero selftest partial", body: "partial outage", episodeID: episodeID)
            let lock = NSLock()
            var sent: [NotifyMethod] = []
            let sender: Notifier.Sender = { method, payload, done in
                if payload.episodeID == episodeID {
                    lock.lock(); sent.append(method); lock.unlock()
                }
                done(method == .telegram, method == .telegram ? "sent" : "ntfy down")
            }
            var failed: [NotifyMethod] = []
            let fanSem = DispatchSemaphore(value: 0)
            Notifier.fanOut(settings: s9, payload: payload, methods: [.ntfy, .telegram], sender: sender) { outcomes in
                failed = outcomes.filter { !$0.ok }.map(\.method)
                fanSem.signal()
            }
            let fanOK = await waitSem(fanSem, seconds: 5)
            expect("fanOut completes within timeout", fanOK)
            expect("Partial failure identifies the failed channel", failed == [.ntfy], "failed=\(failed)")
            Notifier.enqueue(payload, pendingMethods: failed)
            lock.withLock { sent.removeAll() }
            let flushSem = DispatchSemaphore(value: 0)
            Notifier.flush(settings: s9, sender: sender) { _, _ in flushSem.signal() }
            let flushOK = await waitSem(flushSem, seconds: 5)
            expect("flush completes within timeout", flushOK)
            let retried = lock.withLock { sent }
            expect("Flush retries only the failed channel", retried == [.ntfy], "retried=\(retried)")
        }

        // MARK: Wave A — assertions / journal / lock fallback (temp journal override, no real defaults beyond isolated suite)

        let waveFM = FileManager.default
        let waveDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("lidvero-selftest-waveA-\(UUID().uuidString)", isDirectory: true)
        let waveFile = waveDir.appendingPathComponent("episode.json")
        let waveTmp = waveDir.appendingPathComponent("episode.json.tmp")
        defer {
            EpisodeJournalStore.fileURLOverride = journalOverrideURL
            try? waveFM.removeItem(at: waveDir)
        }
        func resetWaveJournal() {
            try? waveFM.removeItem(at: waveFile)
            try? waveFM.removeItem(at: waveTmp)
            if let items = try? waveFM.contentsOfDirectory(atPath: waveDir.path) {
                for name in items where name.hasPrefix("episode.json.corrupt-") {
                    try? waveFM.removeItem(at: waveDir.appendingPathComponent(name))
                }
            }
        }

        // A1. Assertion refcount (real LidController; disabled mode counts but holds nothing).
        do {
            let lid = LidController(reconcileOwnedHold: false)
            lid.assertionsEnabled = true
            lid.forceReleaseIdleAssertions()
            let ok1 = lid.acquireIdleAssertion(reason: "selftest WaveA")
            let ok2 = lid.acquireIdleAssertion(reason: "selftest WaveA")
            expect("WaveA assertion acquire x2 held refCount==2",
                   ok1 && ok2 && lid.idleAssertionHeld && lid.idleAssertionRefCount == 2,
                   "ok=\(ok1),\(ok2) held=\(lid.idleAssertionHeld) refCount=\(lid.idleAssertionRefCount)")
            lid.releaseIdleAssertion()
            lid.releaseIdleAssertion()
            expect("WaveA assertion release x2 not held",
                   !lid.idleAssertionHeld && lid.idleAssertionRefCount == 0,
                   "held=\(lid.idleAssertionHeld) refCount=\(lid.idleAssertionRefCount)")
            lid.releaseIdleAssertion() // extra release: documented no-op at 0
            expect("WaveA assertion extra release no-op refCount stays 0",
                   !lid.idleAssertionHeld && lid.idleAssertionRefCount == 0,
                   "held=\(lid.idleAssertionHeld) refCount=\(lid.idleAssertionRefCount)")
            lid.forceReleaseIdleAssertions()
            expect("WaveA assertion cleanup leaves none held",
                   !lid.idleAssertionHeld && lid.idleAssertionRefCount == 0)

            // Actual disabled-mode behaviour (LidSleep.swift): acquire returns true,
            // refcount still increments, but no IOPM assertion is created (held stays false).
            let dlid = LidController(reconcileOwnedHold: false)
            dlid.assertionsEnabled = false
            dlid.forceReleaseIdleAssertions()
            let dok = dlid.acquireIdleAssertion(reason: "selftest WaveA disabled")
            expect("WaveA assertion disabled counts refcount, holds nothing (no IOPM)",
                   dok && dlid.idleAssertionRefCount == 1 && !dlid.idleAssertionHeld,
                   "ok=\(dok) held=\(dlid.idleAssertionHeld) refCount=\(dlid.idleAssertionRefCount)")
            dlid.releaseIdleAssertion()
            expect("WaveA assertion disabled release symmetric to 0, still not held",
                   dlid.idleAssertionRefCount == 0 && !dlid.idleAssertionHeld,
                   "held=\(dlid.idleAssertionHeld) refCount=\(dlid.idleAssertionRefCount)")
            dlid.forceReleaseIdleAssertions()
        }

        // A2. Journal round-trip via fileURLOverride.
        do {
            EpisodeJournalStore.fileURLOverride = waveFile
            resetWaveJournal()
            let journal = EpisodeJournal(
                version: 1, episodeID: "waveA-episode-1", state: "WARNING", trigger: "lid_close",
                startedWall: Date(timeIntervalSince1970: 1_700_000_000),
                deadlineWall: Date(timeIntervalSince1970: 1_700_000_060),
                durationSeconds: 60, deadlineContinuousSeconds: 12345,
                lockConfirmed: nil, lockFallbackArmed: true,
                savedAudio: JournalSavedAudio(deviceID: 123, deviceName: "Built-in Output", volume: 0.5, muted: false),
                lidClosedAtStart: true)
            let wrote = EpisodeJournalStore.write(journal)
            let readBack = EpisodeJournalStore.read()
            expect("WaveA journal write/read round-trip equals",
                   wrote && readBack == journal,
                   "wrote=\(wrote) readID=\(readBack?.episodeID ?? "nil") state=\(readBack?.state ?? "nil")")
            let wrongClear = EpisodeJournalStore.clear(episodeID: "wrong-episode-id")
            let afterWrong = EpisodeJournalStore.read()
            expect("WaveA journal clear wrong ID leaves file intact",
                   !wrongClear && waveFM.fileExists(atPath: waveFile.path) && afterWrong == journal,
                   "clear=\(wrongClear) exists=\(waveFM.fileExists(atPath: waveFile.path))")
            let rightClear = EpisodeJournalStore.clear(episodeID: journal.episodeID)
            expect("WaveA journal clear right ID removes file",
                   rightClear && !waveFM.fileExists(atPath: waveFile.path) && EpisodeJournalStore.read() == nil,
                   "clear=\(rightClear) exists=\(waveFM.fileExists(atPath: waveFile.path))")
            _ = EpisodeJournalStore.write(journal)
            try? Data("not json".utf8).write(to: waveFile)
            try? Data("stale tmp".utf8).write(to: waveTmp)
            let corruptRead = EpisodeJournalStore.read()
            let quarantine = (try? waveFM.contentsOfDirectory(atPath: waveDir.path))?
                .filter { $0.hasPrefix("episode.json.corrupt-") } ?? []
            expect("WaveA journal corrupt read nil, quarantined, no .tmp left",
                   corruptRead == nil && !waveFM.fileExists(atPath: waveFile.path)
                       && quarantine.count == 1 && !waveFM.fileExists(atPath: waveTmp.path),
                   "quarantine=\(quarantine) tmpExists=\(waveFM.fileExists(atPath: waveTmp.path)) fileExists=\(waveFM.fileExists(atPath: waveFile.path))")
            EpisodeJournalStore.fileURLOverride = journalOverrideURL
        }

        // A3. dryRun terminals leave NO journal (FOUND terminal, then NOT_FOUND→WARNING terminal).
        do {
            EpisodeJournalStore.fileURLOverride = waveFile
            resetWaveJournal()
            let eA3 = makeEngine([outcome(.found)])
            eA3.handleLidClosed()
            let idleFound = await poll(eA3) { $0 == .idle }
            expect("WaveA dryRun FOUND terminal leaves no journal",
                   idleFound && EpisodeJournalStore.read() == nil && !waveFM.fileExists(atPath: waveFile.path),
                   "state=\(eA3.state.rawValue) result=\(eA3.lastResult) journalExists=\(waveFM.fileExists(atPath: waveFile.path))")
            resetWaveJournal()
            let eA3b = makeEngine([outcome(.notFound)])
            eA3b.handleLidClosed()
            let idleNotFound = await poll(eA3b) { $0 == .idle }
            expect("WaveA dryRun NOT_FOUND warning terminal leaves no journal",
                   idleNotFound && EpisodeJournalStore.read() == nil && !waveFM.fileExists(atPath: waveFile.path),
                   "state=\(eA3b.state.rawValue) result=\(eA3b.lastResult) journalExists=\(waveFM.fileExists(atPath: waveFile.path))")
            EpisodeJournalStore.fileURLOverride = journalOverrideURL
        }

        // A4. Lock fallback: nil provider arms at WARNING and lid-open cancels;
        // true provider does not arm, lid-open ignored, unlock cancels.
        do {
            EpisodeJournalStore.fileURLOverride = waveFile
            resetWaveJournal()
            let eA4 = makeEngine([outcome(.notFound)])
            var sA4 = eA4.settings
            sA4.checkOnLidOpen = false
            sA4.warningSeconds = 30
            eA4.settings = sA4
            eA4.lockStateProvider = { () -> Bool? in nil }
            eA4.lidClosedProvider = { false }
            eA4.handleLidClosed()
            let sawWarningNil = await poll(eA4, until: { $0 == .warning }, timeout: 3)
            let jNil = EpisodeJournalStore.read()
            expect("WaveA lock fallback nil provider arms lockFallbackArmed at WARNING",
                   sawWarningNil && eA4.state == .warning && jNil?.state == "WARNING" && jNil?.lockFallbackArmed == true,
                   "state=\(eA4.state.rawValue) journalState=\(jNil?.state ?? "nil") armed=\(String(describing: jNil?.lockFallbackArmed)) lockConfirmed=\(String(describing: jNil?.lockConfirmed))")
            eA4.handleLidOpened()
            expect("WaveA lock fallback nil lid-open cancels to terminal idle",
                   eA4.state == .idle && EpisodeJournalStore.read() == nil,
                   "state=\(eA4.state.rawValue) journalExists=\(waveFM.fileExists(atPath: waveFile.path))")

            resetWaveJournal()
            let eA4b = makeEngine([outcome(.notFound)])
            var sA4b = eA4b.settings
            sA4b.checkOnLidOpen = false
            sA4b.warningSeconds = 30
            eA4b.settings = sA4b
            eA4b.lockStateProvider = { true }
            eA4b.lidClosedProvider = { false }
            eA4b.handleLidClosed()
            let sawWarningTrue = await poll(eA4b, until: { $0 == .warning }, timeout: 3)
            let jTrue = EpisodeJournalStore.read()
            expect("WaveA lock confirmed true provider not fallback-armed at WARNING",
                   sawWarningTrue && eA4b.state == .warning && jTrue?.lockFallbackArmed == false && jTrue?.lockConfirmed == true,
                   "state=\(eA4b.state.rawValue) journalState=\(jTrue?.state ?? "nil") armed=\(String(describing: jTrue?.lockFallbackArmed)) lockConfirmed=\(String(describing: jTrue?.lockConfirmed))")
            eA4b.handleLidOpened()
            let stateAfterOpen = eA4b.state
            let journalAfterOpen = EpisodeJournalStore.read()
            expect("WaveA lock confirmed lid-open does not cancel",
                   stateAfterOpen == .warning && journalAfterOpen != nil,
                   "state=\(stateAfterOpen.rawValue) journalExists=\(waveFM.fileExists(atPath: waveFile.path))")
            eA4b.handleUnlock()
            expect("WaveA lock confirmed unlock then cancels to idle",
                   eA4b.state == .idle && EpisodeJournalStore.read() == nil,
                   "state=\(eA4b.state.rawValue) journalExists=\(waveFM.fileExists(atPath: waveFile.path))")
            EpisodeJournalStore.fileURLOverride = journalOverrideURL
        }

        // A6. SleepDisabled parser (Insomnia read-back semantics).
        expect("parseSleepDisabled reads 1", LidController.parseSleepDisabled(" SleepDisabled\t\t1\n sleep 0") == true)
        expect("parseSleepDisabled reads 0", LidController.parseSleepDisabled("SleepDisabled 0") == false)
        expect("parseSleepDisabled unreadable is nil", LidController.parseSleepDisabled("nothing here") == nil)
        expect("parseSleepDisabled first line wins", LidController.parseSleepDisabled("SleepDisabled 0\nSleepDisabled 1") == false)

        // A7. Spurious lid-open: a fresh read still saying "closed" must
        // never cancel a live episode (production 2026-12-12 siren kill).
        do {
            EpisodeJournalStore.fileURLOverride = waveFile
            resetWaveJournal()
            let eA7 = makeEngine([outcome(.notFound)])
            var sA7 = eA7.settings
            sA7.checkOnLidOpen = false
            sA7.warningSeconds = 30
            eA7.settings = sA7
            eA7.lockStateProvider = { () -> Bool? in nil } // fallback-armed: the cancel path that bit
            eA7.lidClosedProvider = { true } // lid physically still closed
            eA7.handleLidClosed()
            let sawWarningA7 = await poll(eA7, until: { $0 == .warning }, timeout: 3)
            eA7.handleLidOpened()
            expect("Spurious lid-open ignored while lid still closed",
                   sawWarningA7 && eA7.state == .warning && EpisodeJournalStore.read() != nil,
                   "state=\(eA7.state.rawValue)")
            eA7.lidClosedProvider = { false }
            eA7.handleLidOpened()
            expect("Verified lid-open cancels fallback episode",
                   eA7.state == .idle && EpisodeJournalStore.read() == nil,
                   "state=\(eA7.state.rawValue)")
            EpisodeJournalStore.fileURLOverride = journalOverrideURL
        }

        // A8. Remote commands: codeless accepted from the whitelisted chat
        // (pollOnce filters), wrong supplied code rejected.
        do {
            let eR = makeEngine([outcome(.notFound)])
            var sR = eR.settings
            sR.warningSeconds = 30
            eR.settings = sR
            eR.lockStateProvider = { true }
            eR.lidClosedProvider = { true }
            eR.handleLidClosed()
            _ = await poll(eR, until: { $0 == .warning }, timeout: 3)
            eR.handleRemoteCommand("/silence wrongcode")
            expect("Remote wrong-code /silence rejected, still warning", eR.state == .warning, "state=\(eR.state.rawValue)")
            eR.handleRemoteCommand("/silence")
            expect("Remote codeless /silence cancels warning", eR.state == .idle, "state=\(eR.state.rawValue)")
        }
        do {
            let eR2 = makeEngine([])
            eR2.handleRemoteCommand("/disarm wrongcode")
            expect("Remote wrong-code /disarm rejected (no snooze)", eR2.settings.snoozedUntil == nil)
            eR2.handleRemoteCommand("/disarm")
            expect("Remote codeless /disarm snoozes", eR2.settings.snoozedUntil != nil)
            eR2.handleRemoteCommand("/arm")
            expect("Remote codeless /arm clears snooze", eR2.settings.snoozedUntil == nil)
            eR2.handleRemoteCommand("/disarm@bat_alerts_374228_bot")
            expect("Remote /disarm@botname suffix understood", eR2.settings.snoozedUntil != nil)
            expect("Whitelist: private+exact ID passes", Notifier.chatIsWhitelisted(chatID: "1742332316", configuredChatID: "1742332316", type: "private"))
            expect("Whitelist: wrong ID rejected", !Notifier.chatIsWhitelisted(chatID: "999", configuredChatID: "1742332316", type: "private"))
            expect("Whitelist: group chat rejected", !Notifier.chatIsWhitelisted(chatID: "1742332316", configuredChatID: "1742332316", type: "group"))
            expect("Whitelist: empty configured ID rejected", !Notifier.chatIsWhitelisted(chatID: "1742332316", configuredChatID: "", type: "private"))
        }

        // A24. Telegram control upgrade: update parser (messages +
        // callbacks), action mapping, keyboards, status/log/history
        // formatters, and engine dispatch (buttons, /check, /snooze, /set,
        // toggles). All pure seams — no network in tests.
        do {
            let now: TimeInterval = 1_800_000_000
            let chat: [String: Any] = ["id": NSNumber(value: 1742332316), "type": "private"]
            func messageUpdate(_ id: Int, _ text: String, _ date: TimeInterval, _ chatDict: [String: Any]) -> [String: Any] {
                ["update_id": NSNumber(value: id),
                 "message": ["chat": chatDict, "text": text, "date": NSNumber(value: date), "message_id": NSNumber(value: 9),
                             "from": ["id": NSNumber(value: 1742332316)]]]
            }
            let m1 = Notifier.parseTelegramUpdate(messageUpdate(5, "/status", now - 10, chat), configuredChatID: "1742332316", now: now)
            var cmdText = ""
            if case .command(let c)? = m1 { cmdText = c.text }
            expect("Parser: whitelisted message becomes a command", cmdText == "/status", "got \(cmdText)")
            let cbUpdate: [String: Any] = ["update_id": NSNumber(value: 6),
                "callback_query": ["id": "q1", "data": "act:silence",
                                   "from": ["id": NSNumber(value: 1742332316)],
                                   "message": ["chat": chat, "message_id": NSNumber(value: 12)]]]
            let m2 = Notifier.parseTelegramUpdate(cbUpdate, configuredChatID: "1742332316", now: now)
            var cbData = ""
            var cbMsg: Int64 = 0
            if case .callback(let c)? = m2 { cbData = c.data; cbMsg = c.messageID }
            expect("Parser: callback_query becomes a callback", cbData == "act:silence" && cbMsg == 12, "data=\(cbData) msg=\(cbMsg)")
            let wrongChat: [String: Any] = ["id": NSNumber(value: 999), "type": "private"]
            expect("Parser: foreign chat rejected",
                   Notifier.parseTelegramUpdate(messageUpdate(7, "/arm", now - 5, wrongChat), configuredChatID: "1742332316", now: now) == nil)
            let groupChat: [String: Any] = ["id": NSNumber(value: 1742332316), "type": "group"]
            expect("Parser: group chat rejected",
                   Notifier.parseTelegramUpdate(messageUpdate(8, "/arm", now - 5, groupChat), configuredChatID: "1742332316", now: now) == nil)
            expect("Parser: stale message rejected",
                   Notifier.parseTelegramUpdate(messageUpdate(9, "/arm", now - 601, chat), configuredChatID: "1742332316", now: now) == nil)
        }
        do { // F6: sender binding — from.id must equal the configured chat ID (both shapes)
            let now: TimeInterval = 1_800_000_000
            let chat: [String: Any] = ["id": NSNumber(value: 1742332316), "type": "private"]
            let wrongFrom: [String: Any] = ["id": NSNumber(value: 999)]
            let msgWrongSender: [String: Any] = ["update_id": NSNumber(value: 71),
                "message": ["chat": chat, "text": "/arm", "date": NSNumber(value: now - 5), "message_id": NSNumber(value: 9), "from": wrongFrom]]
            let msgNoSender: [String: Any] = ["update_id": NSNumber(value: 72),
                "message": ["chat": chat, "text": "/arm", "date": NSNumber(value: now - 5), "message_id": NSNumber(value: 9)]]
            let cbWrongSender: [String: Any] = ["update_id": NSNumber(value: 73),
                "callback_query": ["id": "q6", "data": "act:arm", "from": wrongFrom,
                                   "message": ["chat": chat, "message_id": NSNumber(value: 12)]]]
            let cfg = "1742332316"
            expect("F6 wrong from.id rejected (message + callback), missing from.id rejected",
                   Notifier.parseTelegramUpdate(msgWrongSender, configuredChatID: cfg, now: now) == nil
                       && Notifier.parseTelegramUpdate(cbWrongSender, configuredChatID: cfg, now: now) == nil
                       && Notifier.parseTelegramUpdate(msgNoSender, configuredChatID: cfg, now: now) == nil)
        }
        do {
            typealias A = Notifier.RemoteAction
            let cases: [(String, A?)] = [
                ("act:arm", .arm), ("act:disarm", .disarm), ("act:silence", .silence),
                ("act:siren", .siren), ("act:status", .status), ("act:check", .check),
                ("act:snooze60", .snooze(minutes: 60)), ("act:sensors", .sensors),
                ("act:settings", .settings),
                ("tog:motion", .toggleSignal(.motion)), ("tog:imu", .toggleSignal(.imu)),
                ("tog:light", .toggleSignal(.light)), ("tog:microphone", .toggleSignal(.microphone)),
                ("tog:camera", .toggleSignal(.camera)), ("tog:remoteSession", .toggleSignal(.remoteSession)),
                ("tog:diskAttach", .toggleSignal(.diskAttach)),
                ("tog:recording", .toggleRecording), ("tog:unknownsirens", nil), // Turn 3: deleted toggle maps to nil
                ("tog:confirmbefore", .toggleConfirmBeforeSiren),
                ("tog:powerdisconnect", .toggleCheckOnPowerDisconnect),
                ("tog:lanprobe", .toggleLanProbe), ("tog:usbprobe", .toggleUsbProbe),
                // F4 togset set-to-value (desired captured at render time)
                ("togset:motion:1", .setSignal(.motion, on: true)), ("togset:imu:0", .setSignal(.imu, on: false)),
                ("togset:diskAttach:1", .setSignal(.diskAttach, on: true)),
                ("togset:recording:0", .setRecording(false)), ("togset:confirmbefore:1", .setConfirmBeforeSiren(true)),
                ("togset:powerdisconnect:1", .setCheckOnPowerDisconnect(true)),
                ("togset:lanprobe:0", .setLanProbe(false)), ("togset:usbprobe:1", .setUsbProbe(true)),
                ("togset:motion:2", nil), ("togset:bogus:1", nil), ("togset:motion", nil),
                ("togset:unknownsirens:1", nil), ("togset:motion:", nil), ("togset:motion:1:1", nil),
                ("bogus", nil), ("act:", nil), ("tog:bogus", nil), ("", nil),
            ]
            let bad = cases.filter { Notifier.remoteAction(fromCallbackData: $0.0) != $0.1 }
            expect("Callback-data mapping (21 legacy + 8 togset valid, deleted/malformed nil)", bad.isEmpty, "bad=\(bad.map(\.0))")
        }
        do {
            func datas(_ kb: [[Notifier.TelegramButton]]) -> [String] { kb.flatMap { $0.map(\.data) } }
            let alarm = datas(Notifier.alarmKeyboard())
            expect("Alarm keyboard: silence/disarm/status buttons",
                   alarm.contains("act:silence") && alarm.contains("act:disarm") && alarm.contains("act:status"),
                   "datas=\(alarm)")
            let armedKb = datas(Notifier.statusKeyboard(armed: true, snoozed: false))
            expect("Status keyboard (armed): disarm/snooze/check/sensors, no arm",
                   armedKb.contains("act:disarm") && armedKb.contains("act:snooze60")
                       && armedKb.contains("act:check") && armedKb.contains("act:sensors")
                       && !armedKb.contains("act:arm"),
                   "datas=\(armedKb)")
            let snoozedKb = datas(Notifier.statusKeyboard(armed: false, snoozed: true))
            expect("Status keyboard (snoozed): arm + check, no disarm",
                   snoozedKb.contains("act:arm") && snoozedKb.contains("act:check") && !snoozedKb.contains("act:disarm"),
                   "datas=\(snoozedKb)")
            let sensorsKb = Notifier.sensorsKeyboard(enabled: [.motion])
            let sDatas = datas(sensorsKb)
            let motionBtn = sensorsKb.flatMap { $0 }.first { $0.data == "togset:motion:0" }
            let imuBtn = sensorsKb.flatMap { $0 }.first { $0.data == "togset:imu:1" }
            expect("Sensors keyboard: togset set-to-value data (!current), labels show state",
                   sDatas.contains("togset:imu:1") && sDatas.contains("togset:camera:1") && sDatas.contains("togset:microphone:1")
                       && !sDatas.contains(where: { $0.hasPrefix("tog:") })
                       && (motionBtn?.text.hasSuffix("on") ?? false) && (imuBtn?.text.hasSuffix("off") ?? false),
                   "motion=\(motionBtn?.text ?? "nil") imu=\(imuBtn?.text ?? "nil") datas=\(sDatas)")
            let setDatas = datas(Notifier.settingsKeyboard(recording: true,
                                                           confirmBeforeSiren: true, checkOnPowerDisconnect: true,
                                                           lanProbe: false, usbProbe: false))
            expect("Settings keyboard: togset data with desired=!current, deleted toggle absent",
                   setDatas.contains("togset:recording:0") && !setDatas.contains("togset:unknownsirens:1")
                       && setDatas.contains("togset:confirmbefore:0") && setDatas.contains("togset:powerdisconnect:0")
                       && setDatas.contains("togset:lanprobe:1") && setDatas.contains("togset:usbprobe:1")
                       && !setDatas.contains(where: { $0.hasPrefix("tog:") }),
                   "datas=\(setDatas)")
        }
        do {
            expect("Snooze minutes: explicit, default, garbage, clamps",
                   Notifier.parseSnoozeMinutes(["30"]) == 30
                       && Notifier.parseSnoozeMinutes([]) == 60
                       && Notifier.parseSnoozeMinutes(["banana"]) == 60
                       && Notifier.parseSnoozeMinutes(["5"]) == 10
                       && Notifier.parseSnoozeMinutes(["9999"]) == 720
                       && Notifier.parseSnoozeMinutes(["-3"]) == 60)
            expect("Count arg: explicit, default, garbage, clamp",
                   Notifier.parseCountArg(["7"], defaultCount: 10, maxCount: 25) == 7
                       && Notifier.parseCountArg([], defaultCount: 10, maxCount: 25) == 10
                       && Notifier.parseCountArg(["xyz"], defaultCount: 10, maxCount: 25) == 10
                       && Notifier.parseCountArg(["99"], defaultCount: 10, maxCount: 25) == 25
                       && Notifier.parseCountArg(["0"], defaultCount: 10, maxCount: 25) == 1)
            let setOK = Notifier.parseSetCommand(["/set", "warning", "45"])
            let setBadKey = Notifier.parseSetCommand(["/set", "bogus", "3"])
            let setNoVal = Notifier.parseSetCommand(["/set", "warning"])
            expect("Set-command parse: whitelist + value required (deleted key never accepted)",
                   setOK?.key == "warning" && setOK?.rawValue == "45" && setBadKey == nil && setNoVal == nil
                       && Notifier.parseSetCommand(["/set", "unknownsirens", "1"]) == nil,
                   "ok=\(String(describing: setOK)) bad=\(String(describing: setBadKey))")
        }
        do {
            expect("Snooze remaining text",
                   Notifier.snoozeRemainingText(45) == "under a minute left"
                       && Notifier.snoozeRemainingText(23 * 60) == "23 min left"
                       && Notifier.snoozeRemainingText(3900) == "1 h 5 min left"
                       && Notifier.snoozeRemainingText(3600) == "1 h left",
                   "23m=\(Notifier.snoozeRemainingText(1380)) 3900=\(Notifier.snoozeRemainingText(3900))")
            expect("Check age text",
                   Notifier.checkAgeText(45) == "just now"
                       && Notifier.checkAgeText(300) == "5 min ago"
                       && Notifier.checkAgeText(7320) == "2 h ago",
                   "300=\(Notifier.checkAgeText(300))")
            let line = Notifier.sensorsStatusLine([.motion, .light])
            expect("Sensors status line lists enabled sensors, nil when none",
                   (line?.contains("movement") ?? false) && (line?.contains("light") ?? false)
                       && Notifier.sensorsStatusLine([]) == nil,
                   "line=\(line ?? "nil")")
        }
        do {
            let lines = Notifier.remoteLogLines(fromJSONLines: [
                "{\"ts\":\"2026-12-13T05:03:11Z\",\"event\":\"check_started\",\"trigger\":\"lid_close\"}",
                "not json at all",
                "{\"ts\":\"2026-12-13T05:03:20Z\",\"event\":\"check_result\",\"result\":\"FOUND\",\"rssi\":-52}",
            ], limit: 10)
            let joined = lines.joined(separator: "\n")
            expect("Remote log: JSONL mapped to plain sentences, garbage skipped",
                   lines.count == 2 && joined.contains("Checking the phone") && joined.contains("signal -52 dBm"),
                   "lines=\(lines)")
            let lastOnly = Notifier.remoteLogLines(fromJSONLines: [
                "{\"ts\":\"2026-12-13T05:03:11Z\",\"event\":\"check_started\",\"trigger\":\"lid_close\"}",
                "{\"ts\":\"2026-12-13T05:03:20Z\",\"event\":\"check_result\",\"result\":\"FOUND\",\"rssi\":-52}",
            ], limit: 1)
            expect("Remote log: limit keeps newest", lastOnly.count == 1 && lastOnly.first?.contains("signal -52 dBm") == true,
                   "lines=\(lastOnly)")
            let hist = Notifier.remoteHistoryText([(ts: "2026-12-13T05:03:20Z", result: "FOUND"),
                                                   (ts: "2026-12-13T05:40:00Z", result: "NOT_FOUND"),
                                                   (ts: "2026-12-13T06:00:00Z", result: "UNKNOWN")])
            expect("Remote history: results worded honestly (UNKNOWN never 'not found')",
                   hist.contains(UICopy.TestResults.phoneFound)
                       && hist.contains(UICopy.TestResults.phoneDidNotAnswer)
                       && hist.contains(UICopy.TestResults.couldNotCheck),
                   "hist=\(hist)")
            expect("Remote history: empty says so", Notifier.remoteHistoryText([]).contains("No phone checks yet"))
        }
        do {
            // Engine dispatch: callback silence stops a warning; /check
            // seeds the last result; /snooze sets the requested duration;
            // toggles flip persisted settings.
            let eB = makeEngine([outcome(.notFound)])
            var sB = eB.settings; sB.warningSeconds = 30; eB.settings = sB
            eB.lockStateProvider = { true }
            eB.lidClosedProvider = { true }
            eB.handleLidClosed()
            _ = await poll(eB, until: { $0 == .warning }, timeout: 3)
            eB.handleRemoteCallback(Notifier.RemoteCallback(queryID: "q1", data: "act:silence", messageID: 12, updateID: 77))
            expect("Callback silence cancels warning", eB.state == .idle, "state=\(eB.state.rawValue)")
        }
        do {
            let eC24 = makeEngine([outcome(.found)])
            eC24.handleRemoteCommand("/check")
            let seeded = await poll(eC24, until: { _ in eC24.lastResult == "FOUND" }, timeout: 3)
            expect("/check runs a phone check and seeds the result", seeded, "lastResult=\(eC24.lastResult)")
        }
        do {
            let eS = makeEngine([])
            let before = Date()
            eS.handleRemoteCommand("/snooze 30")
            let until30 = eS.settings.snoozedUntil.map { $0.timeIntervalSince(before) } ?? -1
            expect("/snooze 30 snoozes ~30 min", eS.snoozed && (1700...1900).contains(until30), "until=+\(until30)s")
            let eS2 = makeEngine([])
            let before2 = Date()
            eS2.handleRemoteCommand("/snooze banana")
            let untilDef = eS2.settings.snoozedUntil.map { $0.timeIntervalSince(before2) } ?? -1
            expect("/snooze garbage falls back to 60 min", (3480...3720).contains(untilDef), "until=+\(untilDef)s")
        }
        do {
            let eToggle = makeEngine([])
            eToggle.handleRemoteCallback(Notifier.RemoteCallback(queryID: "q2", data: "tog:motion", messageID: 5, updateID: 88))
            let on = eToggle.settings.isSignalEnabled(.motion)
            eToggle.handleRemoteCallback(Notifier.RemoteCallback(queryID: "q3", data: "tog:motion", messageID: 5, updateID: 89))
            let off = !eToggle.settings.isSignalEnabled(.motion)
            eToggle.handleRemoteCallback(Notifier.RemoteCallback(queryID: "q4", data: "tog:recording", messageID: 5, updateID: 90))
            expect("Toggle callbacks flip persisted settings",
                   on && off && eToggle.settings.recordingEnabled,
                   "motion on=\(on) offAgain=\(off) recording=\(eToggle.settings.recordingEnabled)")
        }
        do {
            let eSet = makeEngine([])
            eSet.handleRemoteCommand("/set warning 45")
            let w45 = eSet.settings.warningSeconds == 45
            eSet.handleRemoteCommand("/set warning 99999")
            let clamped = eSet.settings.warningSeconds == 300
            eSet.handleRemoteCommand("/set retries 9")
            let retriesClamped = eSet.settings.retries == 5
            eSet.handleRemoteCommand("/set bogus 3")
            expect("/set writes clamped settings, unknown keys ignored",
                   w45 && clamped && retriesClamped && eSet.settings.warningSeconds == 300,
                   "warning=\(eSet.settings.warningSeconds) retries=\(eSet.settings.retries)")
        }

        // A25. Siren rule (owner, 2026-12-13): the AUTOMATIC siren needs
        // BOTH phone absent AND a lid-close attempt in the same episode.
        do {
            let eGate = makeEngine([outcome(.notFound)])
            var sG = eGate.settings
            sG.warningSeconds = 1; sG.alarmModeRaw = AlarmMode.siren.rawValue; sG.confirmBeforeSiren = false
            eGate.settings = sG
            eGate.lockStateProvider = { true }
            let suppressedBefore = logEventCount("siren_suppressed_no_lid_close")
            eGate.handleDiskAppeared(info: ["bsd": "disk9"])
            var sawWarning = false
            var sawAlarming = false
            let endG = Date().addingTimeInterval(5)
            while Date() < endG {
                if eGate.state == .warning { sawWarning = true }
                if eGate.state == .alarming { sawAlarming = true }
                if eGate.state == .idle, sawWarning { break }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            let suppressedFired = await poll(eGate, until: { _ in logEventCount("siren_suppressed_no_lid_close") > suppressedBefore }, timeout: 3)
            expect("Siren rule: phone absent WITHOUT lid close never sirens",
                   sawWarning && !sawAlarming && eGate.state == .idle && suppressedFired,
                   "warning=\(sawWarning) alarming=\(sawAlarming) state=\(eGate.state.rawValue)")
        }
        do {
            // Dry-run never sounds a real siren, so "gate passed" is
            // observed as the chime-only suppression firing instead of the
            // no-lid-close suppression (both end the episode in tests).
            let eGate2 = makeEngine([outcome(.notFound)])
            var sG2 = eGate2.settings
            sG2.warningSeconds = 2; sG2.alarmModeRaw = AlarmMode.siren.rawValue; sG2.confirmBeforeSiren = false
            eGate2.settings = sG2
            eGate2.lockStateProvider = { true }
            let chimeBefore = logEventCount("alarm_suppressed_chime_only")
            let suppressedBefore = logEventCount("siren_suppressed_no_lid_close")
            eGate2.handleDiskAppeared(info: ["bsd": "disk9"])
            _ = await poll(eGate2, until: { $0 == .warning }, timeout: 3)
            eGate2.handleLidClosed() // close attempt DURING the episode
            let gatePassed = await poll(eGate2, until: { _ in logEventCount("alarm_suppressed_chime_only") > chimeBefore }, timeout: 5)
            expect("Siren rule: lid close during warning passes the siren gate",
                   gatePassed && logEventCount("siren_suppressed_no_lid_close") == suppressedBefore,
                   "state=\(eGate2.state.rawValue)")
            eGate2.handleUnlock()
        }
        do {
            let eGate3 = makeEngine([outcome(.notFound)])
            var sG3 = eGate3.settings
            sG3.warningSeconds = 1; sG3.alarmModeRaw = AlarmMode.siren.rawValue; sG3.confirmBeforeSiren = false
            eGate3.settings = sG3
            eGate3.lockStateProvider = { true }
            eGate3.lidClosedProvider = { true }
            let chimeBefore = logEventCount("alarm_suppressed_chime_only")
            let suppressedBefore = logEventCount("siren_suppressed_no_lid_close")
            eGate3.handleLidClosed()
            let gatePassed = await poll(eGate3, until: { _ in logEventCount("alarm_suppressed_chime_only") > chimeBefore }, timeout: 5)
            expect("Siren rule: classic lid-close + phone absent passes the siren gate",
                   gatePassed && logEventCount("siren_suppressed_no_lid_close") == suppressedBefore,
                   "state=\(eGate3.state.rawValue)")
            eGate3.handleUnlock()
        }

        // A26. Pickable lid-close angle: the siren rule's close attempt can
        // trigger at a chosen angle instead of only fully shut. Default 0
        // preserves binary behavior exactly.
        do {
            let eAng = makeEngine([outcome(.notFound)])
            var sAng = eAng.settings; sAng.warningSeconds = 30; sAng.lidCloseAngleDegrees = 45
            eAng.settings = sAng
            eAng.lockStateProvider = { true }
            eAng.handleLidAngleSample(90) // baseline above threshold
            eAng.handleLidAngleSample(70) // still above
            let aboveIdle = eAng.state == .idle
            eAng.handleLidAngleSample(44) // falls through 45 -> check
            let warned = await poll(eAng, until: { $0 == .warning }, timeout: 3)
            expect("Lid angle falls through picked angle -> check -> WARNING",
                   aboveIdle && warned, "state=\(eAng.state.rawValue)")
            eAng.handleUnlock()
        }
        do {
            let eAng0 = makeEngine([outcome(.notFound)])
            eAng0.lockStateProvider = { true }
            eAng0.handleLidAngleSample(90)
            eAng0.handleLidAngleSample(45)
            let warned = await poll(eAng0, until: { $0 == .warning }, timeout: 1)
            expect("Default angle 0: mid-close angle does not check",
                   !warned && eAng0.state == .idle, "state=\(eAng0.state.rawValue)")
        }
        do {
            let eAng3 = makeEngine([outcome(.notFound)])
            var sA3 = eAng3.settings; sA3.lidCloseAngleDegrees = 45; eAng3.settings = sA3
            eAng3.lockStateProvider = { true }
            eAng3.handleLidAngleSample(20) // baseline below threshold
            eAng3.handleLidAngleSample(80) // rising = opening, not a close attempt
            let warned = await poll(eAng3, until: { $0 == .warning }, timeout: 1)
            expect("Lid angle rising through picked angle does not check",
                   !warned && eAng3.state == .idle, "state=\(eAng3.state.rawValue)")
        }
        do {
            let eAng2 = makeEngine([outcome(.notFound)])
            var sA2 = eAng2.settings
            sA2.warningSeconds = 2; sA2.alarmModeRaw = AlarmMode.siren.rawValue
            sA2.confirmBeforeSiren = false; sA2.lidCloseAngleDegrees = 45
            eAng2.settings = sA2
            eAng2.lockStateProvider = { true }
            let chimeBefore = logEventCount("alarm_suppressed_chime_only")
            let suppressedBefore = logEventCount("siren_suppressed_no_lid_close")
            eAng2.handleDiskAppeared(info: ["bsd": "disk9"])
            _ = await poll(eAng2, until: { $0 == .warning }, timeout: 3)
            eAng2.handleLidAngleSample(90)
            eAng2.handleLidAngleSample(40) // close attempt at the picked angle, mid-episode
            let gatePassed = await poll(eAng2, until: { _ in logEventCount("alarm_suppressed_chime_only") > chimeBefore }, timeout: 5)
            expect("Angle-close during warning passes the siren gate",
                   gatePassed && logEventCount("siren_suppressed_no_lid_close") == suppressedBefore,
                   "state=\(eAng2.state.rawValue)")
            eAng2.handleUnlock()
        }

        // A27. Movement after lid close (owner, 2026-12-13): lid shut +
        // phone absent + laptop gains speed -> siren. Movement with the
        // lid OPEN still never sirens alone.
        do {
            let eMove = makeEngine([outcome(.found), outcome(.notFound)])
            var sMv = eMove.settings
            sMv.warningSeconds = 1; sMv.alarmModeRaw = AlarmMode.siren.rawValue
            sMv.confirmBeforeSiren = false; sMv.enabledSignals = [.motion]
            eMove.settings = sMv
            eMove.lockStateProvider = { true }
            eMove.lidClosedProvider = { true }
            eMove.handleLidClosed() // close with phone nearby -> found, lid stays shut
            _ = await poll(eMove, until: { _ in eMove.lastResult == "FOUND" && eMove.state == .idle }, timeout: 3)
            let chimeBefore = logEventCount("alarm_suppressed_chime_only")
            let suppressedBefore = logEventCount("siren_suppressed_no_lid_close")
            eMove.handleMotionState(1) // baseline still
            eMove.handleMotionState(4) // laptop gains speed while shut
            let gatePassed = await poll(eMove, until: { _ in logEventCount("alarm_suppressed_chime_only") > chimeBefore }, timeout: 5)
            expect("Movement while lid shut + phone absent passes the siren gate",
                   gatePassed && logEventCount("siren_suppressed_no_lid_close") == suppressedBefore,
                   "state=\(eMove.state.rawValue)")
            eMove.handleUnlock()
        }
        do {
            let eMove2 = makeEngine([outcome(.notFound)])
            var sMv2 = eMove2.settings
            sMv2.warningSeconds = 1; sMv2.alarmModeRaw = AlarmMode.siren.rawValue
            sMv2.confirmBeforeSiren = false; sMv2.enabledSignals = [.motion]
            eMove2.settings = sMv2
            eMove2.lockStateProvider = { true }
            let suppressedBefore = logEventCount("siren_suppressed_no_lid_close")
            eMove2.handleMotionState(1)
            eMove2.handleMotionState(4)
            var sawWarning = false
            var sawAlarming = false
            let endM = Date().addingTimeInterval(4)
            while Date() < endM {
                if eMove2.state == .warning { sawWarning = true }
                if eMove2.state == .alarming { sawAlarming = true }
                if eMove2.state == .idle, sawWarning { break }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            let suppressedFired = await poll(eMove2, until: { _ in logEventCount("siren_suppressed_no_lid_close") > suppressedBefore }, timeout: 3)
            expect("Movement with lid open + phone absent never sirens",
                   sawWarning && !sawAlarming && eMove2.state == .idle && suppressedFired,
                   "warning=\(sawWarning) alarming=\(sawAlarming) state=\(eMove2.state.rawValue)")
        }

        // A28. Chaos-monkey fixes (2026-12-13): recordingMinutes overflow
        // trap (F1), CRLF event-log blindness (F4), journal-as-directory
        // wedge (F3), ntfyTopic Keychain isolation (F7 — fix landed with
        // the test; running it pre-fix would migrate a fake topic into
        // the owner's real Keychain, chaos F7 trace instead of RED run).
        do {
            LidveroSettings.store.set(NSNumber(value: Int64.min), forKey: "recordingMinutes")
            let tiny = LidveroSettings().recordingMinutes
            LidveroSettings.store.set(NSNumber(value: Int64.max), forKey: "recordingMinutes")
            let huge = LidveroSettings().recordingMinutes
            LidveroSettings.store.removeObject(forKey: "recordingMinutes")
            expect("Chaos F1: extreme recordingMinutes buckets without trapping",
                   tiny == 1 && huge == 10, "tiny=\(tiny) huge=\(huge)")
        }
        do {
            LidveroSettings.store.set("chaostopic", forKey: "ntfyTopic")
            let topic = LidveroSettings().ntfyTopic
            let stillStored = LidveroSettings.store.string(forKey: "ntfyTopic") == "chaostopic"
            LidveroSettings.store.removeObject(forKey: "ntfyTopic")
            expect("Chaos F7: ntfyTopic under test isolation stays local",
                   topic == "chaostopic" && stillStored, "topic=\(topic) stored=\(stillStored)")
        }
        do {
            let logURL = eventLogOverrideURL
            let original = try? Data(contentsOf: logURL)
            let crlf = "{\"ts\":\"2026-12-13T05:03:20Z\",\"event\":\"check_result\",\"result\":\"FOUND\"}\r\n{\"ts\":\"2026-12-13T05:04:20Z\",\"event\":\"check_result\",\"result\":\"NOT_FOUND\"}\r\n"
            try? Data(crlf.utf8).write(to: logURL)
            let results = EventLog.checkResults(limit: 5)
            if let original { try? original.write(to: logURL) } else { try? FileManager.default.removeItem(at: logURL) }
            expect("Chaos F4: CRLF event log still parses",
                   results.contains { $0.result == "FOUND" } && results.contains { $0.result == "NOT_FOUND" },
                   "results=\(results)")
        }
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lidvero-chaos-\(UUID().uuidString)")
            let journalURL = dir.appendingPathComponent("episode.json")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(at: journalURL, withIntermediateDirectories: false)
            EpisodeJournalStore.fileURLOverride = journalURL
            let journal = EpisodeJournal(episodeID: "chaos-dir-test", state: "CHECKING", trigger: "lid_close",
                                         startedWall: Date(), deadlineWall: Date().addingTimeInterval(60),
                                         durationSeconds: 60, deadlineContinuousSeconds: nil,
                                         lockConfirmed: nil, lockFallbackArmed: false,
                                         savedAudio: nil, lidClosedAtStart: true,
                                         recordCodeHash: nil, recordCodeExpiresAt: nil)
            let wrote = EpisodeJournalStore.write(journal)
            let back = EpisodeJournalStore.read()
            EpisodeJournalStore.fileURLOverride = journalOverrideURL
            try? FileManager.default.removeItem(at: dir)
            expect("Chaos F3: journal path as directory does not wedge writes",
                   wrote && back?.episodeID == "chaos-dir-test",
                   "wrote=\(wrote) back=\(back?.episodeID ?? "nil")")
        }

        // A29. Grace period off (owner, 2026-12-13): warningSeconds=0 makes
        // the gate decision immediate — no warning window at all.
        do {
            let eZero = makeEngine([outcome(.notFound)])
            var sZ = eZero.settings
            sZ.warningSeconds = 0; sZ.alarmModeRaw = AlarmMode.siren.rawValue; sZ.confirmBeforeSiren = false
            eZero.settings = sZ
            eZero.lockStateProvider = { true }
            eZero.lidClosedProvider = { true }
            let chimeBefore = logEventCount("alarm_suppressed_chime_only")
            eZero.handleLidClosed()
            let fired = await poll(eZero, until: { _ in logEventCount("alarm_suppressed_chime_only") > chimeBefore }, timeout: 3)
            expect("Zero grace: gate decision is immediate (no warning window)",
                   fired, "state=\(eZero.state.rawValue)")
            eZero.handleUnlock()
        }

        // A30. Grace off + single condition = complete silence (owner,
        // 2026-12-13): phone absent alone (disk trigger, lid open) ends
        // the episode without entering WARNING at all.
        do {
            let eSilent = makeEngine([outcome(.notFound)])
            var sSi = eSilent.settings
            sSi.warningSeconds = 0; sSi.alarmModeRaw = AlarmMode.siren.rawValue; sSi.confirmBeforeSiren = false
            eSilent.settings = sSi
            eSilent.lockStateProvider = { true }
            let suppressedBefore = logEventCount("siren_suppressed_no_lid_close")
            let warnBefore = logEventCount("warning_started")
            eSilent.handleDiskAppeared(info: ["bsd": "disk9"])
            let fired = await poll(eSilent, until: { _ in logEventCount("siren_suppressed_no_lid_close") > suppressedBefore }, timeout: 3)
            expect("Grace off + single condition: silent end, never warns",
                   fired && eSilent.state == .idle && logEventCount("warning_started") == warnBefore,
                   "state=\(eSilent.state.rawValue)")
        }

        // A31. Unlock pause (owner, 2026-12-13): unlock proves presence ->
        // stand-down window: fetch the phone freely inside it; setting 0
        // disables; default 5 min.
        do {
            let eP = makeEngine([outcome(.notFound)])
            var sP = eP.settings
            sP.warningSeconds = 0; sP.alarmModeRaw = AlarmMode.siren.rawValue; sP.confirmBeforeSiren = false
            eP.settings = sP
            var lockNow31 = true
            eP.lockStateProvider = { lockNow31 }
            eP.lidClosedProvider = { true }
            lockNow31 = false // genuine unlock: CGSession corroborates (audit F1)
            eP.handleUnlock() // owner present -> pause window starts
            lockNow31 = true
            let suppressedBefore = logEventCount("siren_suppressed_no_lid_close")
            let warnBefore = logEventCount("warning_started")
            eP.handleLidClosed() // close during pause, phone absent
            let fired = await poll(eP, until: { _ in logEventCount("siren_suppressed_no_lid_close") > suppressedBefore }, timeout: 3)
            expect("Unlock pause: lid-close during pause ends silently (no warn, no siren)",
                   fired && eP.state == .idle && logEventCount("warning_started") == warnBefore,
                   "state=\(eP.state.rawValue)")
        }
        do {
            let eP2 = makeEngine([outcome(.notFound)])
            var sP2 = eP2.settings
            sP2.warningSeconds = 0; sP2.alarmModeRaw = AlarmMode.siren.rawValue; sP2.confirmBeforeSiren = false
            sP2.unlockPauseMinutes = 0
            eP2.settings = sP2
            eP2.lockStateProvider = { true }
            eP2.lidClosedProvider = { true }
            eP2.handleUnlock()
            let chimeBefore = logEventCount("alarm_suppressed_chime_only")
            eP2.handleLidClosed()
            let passed = await poll(eP2, until: { _ in logEventCount("alarm_suppressed_chime_only") > chimeBefore }, timeout: 3)
            expect("Pause off (0 min): lid-close + phone absent passes gate",
                   passed, "state=\(eP2.state.rawValue)")
            eP2.handleUnlock()
        }
        do {
            LidveroSettings.store.removeObject(forKey: "unlockPauseMinutes")
            expect("Unlock pause default is 5 min", LidveroSettings().unlockPauseMinutes == 5,
                   "value=\(LidveroSettings().unlockPauseMinutes)")
        }

        // A32. Telegram help: topics resolve, full help lists the groups.
        do {
            expect("Help topics resolve (siren/sensors/settings/snooze)",
                   Engine.RemoteHelp.topic("siren")?.contains("BOTH") == true
                       && Engine.RemoteHelp.topic("sensors")?.contains("only add") == true
                       && Engine.RemoteHelp.topic("settings")?.contains("/set") == true
                       && Engine.RemoteHelp.topic("bogus") == nil
                       && (Engine.RemoteHelp.topic("SIREN")?.isEmpty == false),
                   "siren=\(Engine.RemoteHelp.topic("siren")?.prefix(30) ?? "nil")")
            expect("Full help lists every command group",
                   Engine.RemoteHelp.full.contains("/sensors") && Engine.RemoteHelp.full.contains("/snooze")
                       && Engine.RemoteHelp.full.contains("/help siren"),
                   "len=\(Engine.RemoteHelp.full.count)")
        }

        // A33. Must-fail specs from the coverage audit (pr-test-analyzer):
        // invariants that had NO failing-capable test. Each pins the exact
        // production branch it guards.
        do { // S1: snooze blocks the lid-close check entirely
            let eSnz = makeEngine([outcome(.notFound)])
            var sSnz = eSnz.settings; sSnz.snoozedUntil = Date().addingTimeInterval(3600); eSnz.settings = sSnz
            eSnz.lockStateProvider = { true }
            eSnz.lidClosedProvider = { true }
            let skipBefore = logEventCount("skipped_snoozed")
            eSnz.handleLidClosed()
            try? await Task.sleep(nanoseconds: 300_000_000)
            let det = eSnz.detector as? FakeDetector
            expect("S1 snooze blocks lid-close check (no page, no episode)",
                   eSnz.state == .idle && (det?.calls ?? -1) == 0 && logEventCount("skipped_snoozed") > skipBefore,
                   "state=\(eSnz.state.rawValue) calls=\(det?.calls ?? -1)")
        }
        do { // S4 + S5: confirm NOT_FOUND proceeds; confirm UNKNOWN always suppressed (Turn 3)
            let eCF2 = makeEngine([outcome(.notFound), outcome(.notFound)])
            var sC2 = eCF2.settings; sC2.confirmBeforeSiren = true; sC2.warningSeconds = 1; sC2.alarmModeRaw = AlarmMode.siren.rawValue; eCF2.settings = sC2
            let chimeB = logEventCount("alarm_suppressed_chime_only")
            eCF2.handleLidClosed()
            let proceeded = await poll(eCF2, until: { _ in logEventCount("alarm_suppressed_chime_only") > chimeB }, timeout: 5)
            expect("S4 confirm NOT_FOUND proceeds to alarm end",
                   proceeded && logEventCount("confirm_not_found") > 0,
                   "state=\(eCF2.state.rawValue)")
            // Legacy key seeded true: migration clears it first, exactly once.
            let eCU2 = makeEngine([outcome(.notFound), outcome(.unknown)])
            var sC3 = eCU2.settings; sC3.confirmBeforeSiren = true; sC3.alarmModeRaw = AlarmMode.siren.rawValue; sC3.warningSeconds = 1; eCU2.settings = sC3
            LidveroSettings.store.set(true, forKey: "unknownSirens")
            let migB = logEventCount("unknownsirens_migrated_off")
            eCU2.migrateUnknownSirensIfNeeded()
            let miggedOnce = LidveroSettings.store.object(forKey: "unknownSirens") == nil
                && logEventCount("unknownsirens_migrated_off") == migB + 1
            eCU2.migrateUnknownSirensIfNeeded()
            expect("S5 legacy unknownSirens=true migrated off once + logged",
                   miggedOnce && LidveroSettings.store.object(forKey: "unknownSirens") == nil
                       && logEventCount("unknownsirens_migrated_off") == migB + 1,
                   "migged=\(miggedOnce) events=\(logEventCount("unknownsirens_migrated_off") - migB)")
            let chimeB2 = logEventCount("alarm_suppressed_chime_only")
            let suppB2 = logEventCount("confirm_unknown_suppressed")
            eCU2.handleLidClosed()
            let suppressed2 = await poll(eCU2, until: { _ in logEventCount("confirm_unknown_suppressed") > suppB2 }, timeout: 5)
            expect("S5 confirm UNKNOWN suppressed even with legacy key seeded true (migrated first)",
                   suppressed2 && logEventCount("alarm_suppressed_chime_only") == chimeB2,
                   "state=\(eCU2.state.rawValue)")
            // Main-check UNKNOWN never enters WARNING (legacy key migrated away first).
            let eCU3 = makeEngine([outcome(.unknown)])
            var sC4 = eCU3.settings; sC4.alarmModeRaw = AlarmMode.siren.rawValue; sC4.warningSeconds = 30; sC4.confirmBeforeSiren = false; eCU3.settings = sC4
            LidveroSettings.store.set(true, forKey: "unknownSirens")
            eCU3.migrateUnknownSirensIfNeeded()
            var historyU: [EngineState] = []
            eCU3.handleLidClosed()
            do {
                let endU = Date().addingTimeInterval(5)
                while Date() < endU {
                    if historyU.last != eCU3.state { historyU.append(eCU3.state) }
                    if eCU3.state == .idle { break }
                    try? await Task.sleep(nanoseconds: 20_000_000)
                }
            }
            expect("S5b main-check UNKNOWN never enters WARNING (legacy key migrated)",
                   !historyU.contains(.warning) && eCU3.state == .idle && eCU3.lastResult == "UNKNOWN",
                   "state=\(eCU3.state.rawValue) history=\(historyU.map { $0.rawValue })")
        }
        do { // S5c: hung confirm page — watchdog always suppresses (Turn 3 fifth reader)
            final class HangSecondFake: PhoneDetector, @unchecked Sendable {
                private let lock = NSLock()
                private var n = 0
                func checkOnce(address: String, timeoutSlots: UInt16, allowAlreadyConnected: Bool) -> CheckOutcome {
                    let call = lock.withLock { n += 1; return n }
                    if call == 1 { return .init(result: .notFound, rssi: nil, attempts: 1, elapsed: 0.05, detail: "fake") }
                    Thread.sleep(forTimeInterval: 10) // hung confirm page; watchdog must win
                    return .init(result: .found, rssi: -40, attempts: 1, elapsed: 10, detail: "late fake")
                }
                func checkWithRetries(address: String, retries: Int, timeoutSlots: UInt16, allowAlreadyConnected: Bool) -> CheckOutcome {
                    checkOnce(address: address, timeoutSlots: timeoutSlots, allowAlreadyConnected: allowAlreadyConnected)
                }
            }
            let eHang = makeEngine([])
            eHang.detector = HangSecondFake()
            var sH = eHang.settings; sH.confirmBeforeSiren = true; sH.warningSeconds = 1; sH.alarmModeRaw = AlarmMode.siren.rawValue; eHang.settings = sH
            eHang.confirmWatchdogSecondsOverride = 0.5
            let wdB = logEventCount("confirm_watchdog_timeout")
            let chimeB3 = logEventCount("alarm_suppressed_chime_only")
            eHang.handleLidClosed()
            let timedOut = await poll(eHang, until: { _ in logEventCount("confirm_watchdog_timeout") > wdB }, timeout: 6)
            let idleH = await poll(eHang) { $0 == .idle }
            expect("S5c hung confirm watchdog cleans up, never proceeds",
                   timedOut && idleH && logEventCount("alarm_suppressed_chime_only") == chimeB3,
                   "state=\(eHang.state.rawValue)")
        }
        do { // F9: peek-flap during an in-flight confirm must not cancel+restart the page
            final class SlowConfirmFake: PhoneDetector, @unchecked Sendable {
                private let lock = NSLock()
                private var n = 0
                var calls: Int { lock.withLock { n } }
                func checkOnce(address: String, timeoutSlots: UInt16, allowAlreadyConnected: Bool) -> CheckOutcome {
                    let call = lock.withLock { n += 1; return n }
                    if call > 1 { Thread.sleep(forTimeInterval: 0.8) } // confirm page in flight
                    return .init(result: .notFound, rssi: nil, attempts: 1, elapsed: 0.05, detail: "fake")
                }
                func checkWithRetries(address: String, retries: Int, timeoutSlots: UInt16, allowAlreadyConnected: Bool) -> CheckOutcome {
                    checkOnce(address: address, timeoutSlots: timeoutSlots, allowAlreadyConnected: allowAlreadyConnected)
                }
            }
            let fake9 = SlowConfirmFake()
            let e9 = makeEngine([])
            e9.detector = fake9
            var s9 = e9.settings; s9.warningSeconds = 30; s9.alarmModeRaw = AlarmMode.siren.rawValue; s9.confirmBeforeSiren = true; e9.settings = s9
            e9.lockStateProvider = { true }
            e9.lidClosedProvider = { true }
            let chime9B = logEventCount("alarm_suppressed_chime_only")
            let already9B = logEventCount("confirm_already_running")
            e9.handleLidClosed()
            _ = await poll(e9, until: { $0 == .warning }, timeout: 3)
            e9.handleLidAnglePeek(degrees: 40) // first peek starts the confirm page
            try? await Task.sleep(nanoseconds: 200_000_000)
            for _ in 0..<3 { // flap ×3: must log-only, the in-flight page completes
                e9.handleLidAnglePeek(degrees: 40)
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
            let proceeded9 = await poll(e9, until: { _ in logEventCount("alarm_suppressed_chime_only") > chime9B }, timeout: 6)
            expect("F9 peek flaps during confirm: exactly 1 confirm page, terminal on schedule",
                   proceeded9 && fake9.calls == 2 && logEventCount("confirm_already_running") == already9B + 3,
                   "proceeded=\(proceeded9) calls=\(fake9.calls) alreadyRunning=\(logEventCount("confirm_already_running") - already9B) state=\(e9.state.rawValue)")
        }
        do { // S11: confirm-side LAN fusion parity with main check
            let eF11 = makeEngine([outcome(.notFound), outcome(.notFound)])
            var sF11 = eF11.settings; sF11.lanProbeEnabled = true; sF11.confirmBeforeSiren = true; sF11.warningSeconds = 1; eF11.settings = sF11
            final class ProbeCounter: @unchecked Sendable {
                private let lock = NSLock()
                private var n = 0
                func next() -> Int { lock.lock(); defer { lock.unlock() }; n += 1; return n }
            }
            let probeCounter = ProbeCounter()
            eF11.presenceProbe = { _, _, _ in (probeCounter.next() >= 2, false) } // main: absent; confirm: present
            let foundB = logEventCount("confirm_found")
            eF11.handleLidClosed()
            let fused = await poll(eF11, until: { _ in logEventCount("confirm_found") > foundB }, timeout: 5)
            expect("S11 confirm-side LAN fusion cancels episode", fused, "state=\(eF11.state.rawValue)")
        }
        do { // S7: latch — second close without verified open is ignored
            let eLatch = makeEngine([outcome(.found), outcome(.notFound)])
            var lidPhys = true
            eLatch.lidClosedProvider = { lidPhys }
            let detL = eLatch.detector as? FakeDetector
            eLatch.handleLidClosed()
            _ = await poll(eLatch, until: { _ in eLatch.lastResult == "FOUND" && eLatch.state == .idle }, timeout: 3)
            let latchedB = logEventCount("lid_close_ignored_latched")
            eLatch.handleLidClosed() // no intervening verified open
            try? await Task.sleep(nanoseconds: 300_000_000)
            let stillOne = (detL?.calls ?? -1) == 1 && logEventCount("lid_close_ignored_latched") > latchedB
            lidPhys = false
            eLatch.handleLidOpened() // verified open clears the latch
            lidPhys = true
            eLatch.handleLidClosed()
            let two = await poll(eLatch, until: { _ in (detL?.calls ?? 0) >= 2 }, timeout: 3)
            expect("S7 latch: second close ignored until verified open",
                   stillOne && two, "calls=\(detL?.calls ?? -1)")
            eLatch.handleUnlock()
        }
        do { // S9: record-code expiry enforced
            let eExp = makeEngine([outcome(.notFound)])
            var sE = eExp.settings; sE.warningSeconds = 30; eExp.settings = sE
            eExp.lockStateProvider = { true }
            eExp.lidClosedProvider = { true }
            eExp.handleLidClosed()
            _ = await poll(eExp, until: { $0 == .warning }, timeout: 3)
            eExp.plantRecordCodeForTesting("123456", expiresAt: Date().addingTimeInterval(-1))
            eExp.handleRemoteCommand("/silence 123456")
            let expiredRejected = eExp.state == .warning
            eExp.plantRecordCodeForTesting("123456", expiresAt: Date().addingTimeInterval(600))
            eExp.handleRemoteCommand("/silence 123456")
            expect("S9 expired record code rejected; fresh code accepted",
                   expiredRejected && eExp.state == .idle, "state=\(eExp.state.rawValue)")
        }
        do { // S10: lockout lower boundary — 4 wrong guesses still allow the right code
            let eLock2 = makeEngine([outcome(.notFound)])
            var sL2 = eLock2.settings; sL2.warningSeconds = 30; eLock2.settings = sL2
            eLock2.lockStateProvider = { true }
            eLock2.lidClosedProvider = { true }
            eLock2.handleLidClosed()
            _ = await poll(eLock2, until: { $0 == .warning }, timeout: 3)
            eLock2.plantRecordCodeForTesting("654321")
            for _ in 0..<4 { eLock2.handleRemoteCommand("/silence 000000") }
            eLock2.handleRemoteCommand("/silence 654321")
            expect("S10 four wrong codes do not lock out the correct code",
                   eLock2.state == .idle, "state=\(eLock2.state.rawValue)")
        }
        do { // S14: first-sample baselines (motion 4 / ALS dark must not fire)
            let eB1 = makeEngine([outcome(.notFound)])
            var sB1 = eB1.settings; sB1.enabledSignals = [.motion]; sB1.warningSeconds = 30; eB1.settings = sB1
            eB1.lockStateProvider = { true }
            eB1.handleMotionState(4) // first-ever sample IS moving: already-moving is the signal (RT2)
            let firedFirst = await poll(eB1, until: { $0 == .warning }, timeout: 3)
            let eB2 = makeEngine([outcome(.notFound)])
            var sB2 = eB2.settings; sB2.enabledSignals = [.light]; eB2.settings = sB2
            eB2.lockStateProvider = { true }
            eB2.handleAmbientLux(0.2) // first-ever sample IS dark: baseline only
            try? await Task.sleep(nanoseconds: 200_000_000)
            let detB2 = eB2.detector as? FakeDetector
            expect("S14 first motion sample=4 fires; first ALS dark baselines",
                   firedFirst && eB2.state == .idle && (detB2?.calls ?? -1) == 0,
                   "motionWarn=\(firedFirst) als=\(eB2.state.rawValue)/\(detB2?.calls ?? -1)")
            eB1.handleUnlock()
        }
        do { // S15: IMU mild-streak semantics (1 no, 2 yes, calm resets)
            func imuEngine() -> Engine {
                let e = makeEngine([outcome(.notFound)])
                var s = e.settings; s.enabledSignals = [.imu]; s.warningSeconds = 30; e.settings = s
                e.lockStateProvider = { true }
                return e
            }
            let mild = SIMD3<Double>(0, 0, -1.2) // |a|-1 = 0.20 (mild band)
            let calm = SIMD3<Double>(0, 0, -1.0)
            let eI1 = imuEngine()
            eI1.handleIMUSample(accel: mild, gyro: SIMD3(0, 0, 0))
            try? await Task.sleep(nanoseconds: 200_000_000)
            let detI1 = eI1.detector as? FakeDetector
            let eI2 = imuEngine()
            eI2.handleIMUSample(accel: mild, gyro: SIMD3(0, 0, 0))
            eI2.handleIMUSample(accel: mild, gyro: SIMD3(0, 0, 0))
            let warned2 = await poll(eI2, until: { $0 == .warning }, timeout: 3)
            let eI3 = imuEngine()
            eI3.handleIMUSample(accel: mild, gyro: SIMD3(0, 0, 0))
            eI3.handleIMUSample(accel: calm, gyro: SIMD3(0, 0, 0))
            eI3.handleIMUSample(accel: mild, gyro: SIMD3(0, 0, 0))
            try? await Task.sleep(nanoseconds: 200_000_000)
            let detI3 = eI3.detector as? FakeDetector
            expect("S15 IMU streak: one mild no, two mild yes, calm resets",
                   eI1.state == .idle && (detI1?.calls ?? -1) == 0 && warned2
                       && eI3.state == .idle && (detI3?.calls ?? -1) == 0,
                   "one=\(eI1.state.rawValue) two=\(warned2) reset=\(eI3.state.rawValue)")
            eI2.handleUnlock()
        }
        do { // S17: angle equality boundaries + peek 10->11
            let eA17 = makeEngine([outcome(.notFound)])
            var sA17 = eA17.settings; sA17.warningSeconds = 30; sA17.lidCloseAngleDegrees = 45; eA17.settings = sA17
            eA17.lockStateProvider = { true }
            eA17.handleLidAngleSample(90)
            eA17.handleLidAngleSample(45) // angle == threshold: fires
            let firedEq = await poll(eA17, until: { $0 == .warning }, timeout: 3)
            let eA17b = makeEngine([outcome(.notFound)])
            var sA17b = eA17b.settings; sA17b.lidCloseAngleDegrees = 45; eA17b.settings = sA17b
            eA17b.lockStateProvider = { true }
            eA17b.handleLidAngleSample(45) // baseline AT threshold
            eA17b.handleLidAngleSample(44) // prev == threshold: must NOT fire
            try? await Task.sleep(nanoseconds: 300_000_000)
            let detA = eA17b.detector as? FakeDetector
            let ePk = makeEngine([outcome(.notFound)])
            var sPk = ePk.settings; sPk.checkOnLidOpen = true; sPk.warningSeconds = 30; ePk.settings = sPk
            ePk.lockStateProvider = { true }
            ePk.lidClosedProvider = { true }
            ePk.handleLidAngleSample(10)
            ePk.handleLidAngleSample(11) // peek boundary crossing
            let peeked = await poll(ePk, until: { $0 == .warning }, timeout: 3)
            expect("S17 boundaries: ==threshold fires, prev==threshold doesn't, peek 10->11 fires",
                   firedEq && eA17b.state == .idle && (detA?.calls ?? -1) == 0 && peeked,
                   "eq=\(firedEq) prev=\(eA17b.state.rawValue) peek=\(peeked)")
            eA17.handleUnlock()
            ePk.handleUnlock()
        }
        do { // S18: callback whitelist rejection (foreign + group)
            let nowT: TimeInterval = 1_800_000_000
            func cbUpdate(_ chatDict: [String: Any]) -> [String: Any] {
                ["update_id": NSNumber(value: 42),
                 "callback_query": ["id": "q9", "data": "act:arm",
                                    "from": ["id": NSNumber(value: 1742332316)],
                                    "message": ["chat": chatDict, "message_id": NSNumber(value: 3)]]]
            }
            let foreign: [String: Any] = ["id": NSNumber(value: 999), "type": "private"]
            let group: [String: Any] = ["id": NSNumber(value: 1742332316), "type": "supergroup"]
            expect("S18 callback_query from foreign/group chat rejected",
                   Notifier.parseTelegramUpdate(cbUpdate(foreign), configuredChatID: "1742332316", now: nowT) == nil
                       && Notifier.parseTelegramUpdate(cbUpdate(group), configuredChatID: "1742332316", now: nowT) == nil)
        }
        do { // S19: freshness future + boundaries
            let nowT: TimeInterval = 1_800_000_000
            let chat: [String: Any] = ["id": NSNumber(value: 1742332316), "type": "private"]
            func msg(_ date: TimeInterval) -> [String: Any] {
                ["update_id": NSNumber(value: 7),
                 "message": ["chat": chat, "text": "/status", "date": NSNumber(value: date), "message_id": NSNumber(value: 1),
                             "from": ["id": NSNumber(value: 1742332316)]]]
            }
            func isCmd(_ d: [String: Any]) -> Bool {
                if case .command? = Notifier.parseTelegramUpdate(d, configuredChatID: "1742332316", now: nowT) { return true }
                return false
            }
            expect("S19 freshness: +121s future rejected, +120s and -600s accepted",
                   !isCmd(msg(nowT + 121)) && isCmd(msg(nowT + 120)) && isCmd(msg(nowT - 600)))
        }
        do { // S20: direct setter clamp matrix
            var sC = LidveroSettings()
            sC.warningSeconds = -1; let wLo = sC.warningSeconds
            sC.warningSeconds = 999; let wHi = sC.warningSeconds
            sC.alarmSeconds = -1; let aLo = sC.alarmSeconds
            sC.alarmSeconds = 99999; let aHi = sC.alarmSeconds
            sC.batteryFloorPercent = -1; let bLo = sC.batteryFloorPercent
            sC.batteryFloorPercent = 101; let bHi = sC.batteryFloorPercent
            sC.pageTimeoutSeconds = 0; let tLo = sC.pageTimeoutSeconds
            sC.pageTimeoutSeconds = 99; let tHi = sC.pageTimeoutSeconds
            sC.retries = 0; let rLo = sC.retries
            sC.idleGuardMinutes = -1; let iLo = sC.idleGuardMinutes
            sC.idleGuardMinutes = 99; let iHi = sC.idleGuardMinutes
            for key in ["warningSeconds", "alarmSeconds", "batteryFloor", "pageTimeout", "retries", "idleGuardMinutes"] {
                LidveroSettings.store.removeObject(forKey: key)
            }
            expect("S20 setter clamps: warning/alarm/battery/timeout/retries/idle",
                   wLo == 0 && wHi == 300 && aLo == 0 && aHi == 3600 && bLo == 0 && bHi == 100
                       && tLo == 1 && tHi == 10 && rLo == 1 && iLo == 0 && iHi == 60,
                   "w=\(wLo)/\(wHi) a=\(aLo)/\(aHi) b=\(bLo)/\(bHi) t=\(tLo)/\(tHi) r=\(rLo) i=\(iLo)/\(iHi)")
        }
        do { // S23: manual panic exempt from siren rule (owner-explicit)
            let ePan = makeEngine([])
            var sPn = ePan.settings; sPn.alarmModeRaw = AlarmMode.siren.rawValue; sPn.confirmBeforeSiren = false; ePan.settings = sPn
            let suppB = logEventCount("siren_suppressed_no_lid_close")
            ePan.handleRemoteCommand("/siren")
            expect("S23 manual /siren alarms without lid-close attempt",
                   ePan.state == .alarming && logEventCount("siren_suppressed_no_lid_close") == suppB,
                   "state=\(ePan.state.rawValue)")
            ePan.handleUnlock()
        }
        do { // S25: camera engine handler gating
            let eCam = makeEngine([outcome(.notFound)])
            var sCam = eCam.settings; sCam.enabledSignals = [.camera]; sCam.warningSeconds = 30; eCam.settings = sCam
            eCam.lockStateProvider = { true }
            eCam.handleCameraInUse(true)
            let camWarned = await poll(eCam, until: { $0 == .warning }, timeout: 3)
            let eCam2 = makeEngine([outcome(.notFound)])
            eCam2.lockStateProvider = { true }
            eCam2.handleCameraInUse(true) // disabled by default
            try? await Task.sleep(nanoseconds: 300_000_000)
            let detCam = eCam2.detector as? FakeDetector
            expect("S25 camera handler: enabled checks, disabled ignored",
                   camWarned && eCam2.state == .idle && (detCam?.calls ?? -1) == 0,
                   "on=\(camWarned) off=\(eCam2.state.rawValue)")
            eCam.handleUnlock()
        }
        do { // S6: stale pending lid-close (>10s) must NOT be adopted; fresh control adopted
            func pendingEngine(age: TimeInterval) -> Engine {
                let e = makeEngine([outcome(.notFound)])
                var s = e.settings
                s.warningSeconds = 1; s.alarmModeRaw = AlarmMode.siren.rawValue; s.confirmBeforeSiren = false
                s.snoozedUntil = Date().addingTimeInterval(3600)
                e.settings = s
                e.lockStateProvider = { true }
                e.lidClosedProvider = { true }
                e.handleLidClosed() // snoozed: pending recorded, no episode
                e.pendingLidCloseAt = Date().addingTimeInterval(age)
                e.settings.snoozedUntil = nil
                return e
            }
            let eStale = pendingEngine(age: -11)
            let suppB = logEventCount("siren_suppressed_no_lid_close")
            let chimeB = logEventCount("alarm_suppressed_chime_only")
            eStale.handleDiskAppeared(info: ["bsd": "disk9"])
            let staleSuppressed = await poll(eStale, until: { _ in logEventCount("siren_suppressed_no_lid_close") > suppB }, timeout: 3)
            let chimeAfterStale = logEventCount("alarm_suppressed_chime_only")
            let eFresh = pendingEngine(age: -5)
            let chimeB2 = logEventCount("alarm_suppressed_chime_only")
            eFresh.handleDiskAppeared(info: ["bsd": "disk9"])
            let freshPassed = await poll(eFresh, until: { _ in logEventCount("alarm_suppressed_chime_only") > chimeB2 }, timeout: 3)
            expect("S6 pending adoption window: 11s stale rejected, 5s fresh adopted",
                   staleSuppressed && chimeAfterStale == chimeB && freshPassed,
                   "stale=\(staleSuppressed) fresh=\(freshPassed)")
            eStale.handleUnlock()
            eFresh.handleUnlock()
        }
        do { // S27: unlock pause EXPIRY — after window lapses, gate passes again
            let ePx = makeEngine([outcome(.notFound)])
            var sPx = ePx.settings
            sPx.warningSeconds = 0; sPx.alarmModeRaw = AlarmMode.siren.rawValue; sPx.confirmBeforeSiren = false
            ePx.settings = sPx
            ePx.lockStateProvider = { true }
            ePx.lidClosedProvider = { true }
            ePx.handleUnlock()
            ePx.unlockPauseUntil = Date().addingTimeInterval(-1) // window lapsed
            let chimeB = logEventCount("alarm_suppressed_chime_only")
            ePx.handleLidClosed()
            let passed = await poll(ePx, until: { _ in logEventCount("alarm_suppressed_chime_only") > chimeB }, timeout: 3)
            expect("S27 expired unlock pause no longer suppresses", passed, "state=\(ePx.state.rawValue)")
            ePx.handleUnlock()
        }
        do { // S29b/F4: togset sets an absolute value (replay stays); legacy tog: still flips; deleted toggle inert
            let eTg = makeEngine([])
            let beforeC = eTg.settings.confirmBeforeSiren
            let desired = beforeC ? "togset:confirmbefore:0" : "togset:confirmbefore:1"
            eTg.handleRemoteCallback(Notifier.RemoteCallback(queryID: "qt2", data: desired, messageID: 5, updateID: 202))
            let setC = eTg.settings.confirmBeforeSiren == !beforeC
            eTg.handleRemoteCallback(Notifier.RemoteCallback(queryID: "qt2b", data: desired, messageID: 5, updateID: 204))
            let stayedC = eTg.settings.confirmBeforeSiren == !beforeC
            eTg.handleRemoteCallback(Notifier.RemoteCallback(queryID: "qt2c", data: "tog:confirmbefore", messageID: 5, updateID: 205))
            let legacyFlippedC = eTg.settings.confirmBeforeSiren == beforeC
            expect("S29b togset sets absolute confirm value (replay stays), legacy tog: flips",
                   setC && stayedC && legacyFlippedC, "confirm=\(beforeC)->\(eTg.settings.confirmBeforeSiren)")
            let stateBeforeDeleted = eTg.state
            eTg.handleRemoteCallback(Notifier.RemoteCallback(queryID: "qt3", data: "tog:unknownsirens", messageID: 5, updateID: 203))
            expect("S29b deleted tog:unknownsirens callback is inert",
                   eTg.state == stateBeforeDeleted && LidveroSettings.store.object(forKey: "unknownSirens") == nil,
                   "state=\(eTg.state.rawValue)")
        }

        // A34. Red-team regressions (RT1-RT6) + mutation survivors (#10/#12/#14/#17/dedupe).
        do { // RT1: ALS gradual dimming 120 -> 15 -> 0.4 must check (retained peak)
            let e = makeEngine([outcome(.notFound)])
            var s = e.settings; s.warningSeconds = 30; s.enabledSignals = [.light]; e.settings = s
            e.lockStateProvider = { true }
            e.handleAmbientLux(120); e.handleAmbientLux(15); e.handleAmbientLux(0.4)
            let warned = await poll(e, until: { $0 == .warning }, timeout: 3)
            expect("RT1 ALS gradual dimming checks", warned, "state=\(e.state.rawValue)")
            e.handleUnlock()
        }
        do { // RT3: light/mic while lid shut must NOT manufacture the marker (F5 regression guard)
            for (label, signals) in [("light", SensorSignal.light), ("mic", SensorSignal.microphone)] {
                let e = makeEngine([outcome(.found), outcome(.notFound)])
                var s = e.settings
                s.warningSeconds = 1; s.alarmModeRaw = AlarmMode.siren.rawValue
                s.confirmBeforeSiren = false; s.enabledSignals = [signals]
                e.settings = s
                e.lockStateProvider = { true }; e.lidClosedProvider = { true }
                e.handleLidClosed() // FOUND episode, lid stays shut
                _ = await poll(e, until: { _ in e.lastResult == "FOUND" && e.state == .idle }, timeout: 5)
                let gateBefore = logEventCount("alarm_suppressed_chime_only")
                let suppBefore = logEventCount("siren_suppressed_no_lid_close")
                if signals == .light { e.handleAmbientLux(120); e.handleAmbientLux(0.4) } else { e.handleMicInUse(true) }
                let decided = await poll(e, until: { _ in logEventCount("alarm_suppressed_chime_only") > gateBefore || logEventCount("siren_suppressed_no_lid_close") > suppBefore }, timeout: 5)
                expect("RT3 \(label) while shut does NOT pass siren gate",
                       decided && logEventCount("alarm_suppressed_chime_only") == gateBefore
                           && logEventCount("siren_suppressed_no_lid_close") > suppBefore,
                       "state=\(e.state.rawValue)")
                e.handleUnlock()
            }
        }
        do { // RT4: ALARMING journal with explicit lidCloseAttempted=false must not resume
            EpisodeJournalStore.fileURLOverride = waveFile; resetWaveJournal()
            let e = makeEngine([]); e.lockStateProvider = { true }
            _ = EpisodeJournalStore.write(EpisodeJournal(
                version: 1, episodeID: "rt4-\(UUID().uuidString)", state: "ALARMING", trigger: "lid_close",
                startedWall: Date().addingTimeInterval(-10), deadlineWall: Date().addingTimeInterval(50),
                durationSeconds: 60, deadlineContinuousSeconds: 0, lockConfirmed: true,
                lockFallbackArmed: false, savedAudio: nil, lidClosedAtStart: true, lidCloseAttempted: false))
            let handled = e.reconcilePersistedEpisodeAtLaunch()
            expect("RT4 ALARMING+lidClose=false does not resume siren",
                   handled && e.state != .alarming, "state=\(e.state.rawValue)")
            EpisodeJournalStore.fileURLOverride = journalOverrideURL
        }
        do { // RT4b: expired WARNING + lock nil + lid open at launch must cancel
            EpisodeJournalStore.fileURLOverride = waveFile; resetWaveJournal()
            let e = makeEngine([])
            var s = e.settings; s.confirmBeforeSiren = false; s.alarmModeRaw = AlarmMode.siren.rawValue; e.settings = s
            e.lockStateProvider = { nil }
            _ = EpisodeJournalStore.write(EpisodeJournal(
                version: 1, episodeID: "rt4b-\(UUID().uuidString)", state: "WARNING", trigger: "lid_close",
                startedWall: Date().addingTimeInterval(-120), deadlineWall: Date().addingTimeInterval(-10),
                durationSeconds: 60, deadlineContinuousSeconds: 0, lockConfirmed: true,
                lockFallbackArmed: false, savedAudio: nil, lidClosedAtStart: true, lidCloseAttempted: true))
            let chimeBefore = logEventCount("alarm_suppressed_chime_only")
            let handled = e.reconcilePersistedEpisodeAtLaunch()
            expect("RT4b expired WARNING lid-open+lock-nil cancels",
                   handled && logEventCount("alarm_suppressed_chime_only") == chimeBefore,
                   "state=\(e.state.rawValue)")
            EpisodeJournalStore.fileURLOverride = journalOverrideURL
        }
        do { // F3: recovered ALARMING/WARNING journal re-pages before any siren (flag forces confirm)
            func f3Journal(_ state: String, expired: Bool) -> EpisodeJournal {
                EpisodeJournal(
                    version: 1, episodeID: "f3-\(UUID().uuidString)", state: state, trigger: "lid_close",
                    startedWall: Date().addingTimeInterval(expired ? -120 : -10),
                    deadlineWall: Date().addingTimeInterval(expired ? -10 : 50),
                    durationSeconds: 60, deadlineContinuousSeconds: 0, lockConfirmed: true,
                    lockFallbackArmed: false, savedAudio: nil, lidClosedAtStart: true, lidCloseAttempted: true)
            }
            func f3Engine(_ script: [CheckOutcome]) -> Engine {
                let e = makeEngine(script)
                var s = e.settings; s.confirmBeforeSiren = false; s.alarmModeRaw = AlarmMode.siren.rawValue; e.settings = s
                e.lockStateProvider = { true }
                e.lidClosedProvider = { true }
                return e
            }
            do { // crafted ALARMING + FOUND re-page cancels, never sirens
                EpisodeJournalStore.fileURLOverride = waveFile; resetWaveJournal()
                let e = f3Engine([outcome(.found)])
                _ = EpisodeJournalStore.write(f3Journal("ALARMING", expired: false))
                let foundB = logEventCount("confirm_found"); let sirenB = logEventCount("siren_started")
                let handled = e.reconcilePersistedEpisodeAtLaunch()
                let idle = await poll(e) { $0 == .idle }
                expect("F3 crafted ALARMING + FOUND re-page -> idle, journal cleared, no siren",
                       handled && idle && EpisodeJournalStore.read() == nil
                           && logEventCount("confirm_found") > foundB && logEventCount("siren_started") == sirenB,
                       "state=\(e.state.rawValue) calls=\((e.detector as? FakeDetector)?.calls ?? -1)")
                EpisodeJournalStore.fileURLOverride = journalOverrideURL
            }
            do { // crafted ALARMING + NOT_FOUND proceeds after confirm (dryRun: proceed = chime-suppressed log)
                EpisodeJournalStore.fileURLOverride = waveFile; resetWaveJournal()
                let e = f3Engine([outcome(.notFound)])
                _ = EpisodeJournalStore.write(f3Journal("ALARMING", expired: false))
                let chimeB = logEventCount("alarm_suppressed_chime_only"); let nfB = logEventCount("confirm_not_found")
                _ = e.reconcilePersistedEpisodeAtLaunch()
                let proceeded = await poll(e, until: { _ in logEventCount("alarm_suppressed_chime_only") > chimeB }, timeout: 5)
                expect("F3 crafted ALARMING + NOT_FOUND proceeds after confirm",
                       proceeded && logEventCount("confirm_not_found") > nfB,
                       "state=\(e.state.rawValue)")
                EpisodeJournalStore.fileURLOverride = journalOverrideURL
            }
            do { // crafted ALARMING + UNKNOWN proceeds (fail-noisy exception; classic suppress-all unchanged)
                EpisodeJournalStore.fileURLOverride = waveFile; resetWaveJournal()
                let e = f3Engine([outcome(.unknown)])
                _ = EpisodeJournalStore.write(f3Journal("ALARMING", expired: false))
                let chimeB = logEventCount("alarm_suppressed_chime_only"); let suppB = logEventCount("confirm_unknown_suppressed")
                _ = e.reconcilePersistedEpisodeAtLaunch()
                let proceeded = await poll(e, until: { _ in logEventCount("alarm_suppressed_chime_only") > chimeB }, timeout: 5)
                expect("F3 crafted ALARMING + UNKNOWN proceeds (fail-noisy), no suppress log",
                       proceeded && logEventCount("confirm_unknown_suppressed") == suppB,
                       "state=\(e.state.rawValue)")
                EpisodeJournalStore.fileURLOverride = journalOverrideURL
            }
            do { // crafted expired WARNING, confirm setting OFF + FOUND -> flag forces confirm, no siren
                EpisodeJournalStore.fileURLOverride = waveFile; resetWaveJournal()
                let e = f3Engine([outcome(.found)])
                _ = EpisodeJournalStore.write(f3Journal("WARNING", expired: true))
                let chimeB = logEventCount("alarm_suppressed_chime_only"); let foundB = logEventCount("confirm_found")
                _ = e.reconcilePersistedEpisodeAtLaunch()
                let idle = await poll(e) { $0 == .idle }
                expect("F3 crafted expired WARNING (confirm off) + FOUND -> no siren",
                       idle && EpisodeJournalStore.read() == nil
                           && logEventCount("alarm_suppressed_chime_only") == chimeB && logEventCount("confirm_found") > foundB,
                       "state=\(e.state.rawValue)")
                EpisodeJournalStore.fileURLOverride = journalOverrideURL
            }
            do { // journal reads WARNING while the re-page confirm is pending (slow fake)
                EpisodeJournalStore.fileURLOverride = waveFile; resetWaveJournal()
                let e = f3Engine([])
                e.detector = SlowFake()
                _ = EpisodeJournalStore.write(f3Journal("ALARMING", expired: false))
                _ = e.reconcilePersistedEpisodeAtLaunch()
                let sawWarning = await poll(e, until: { $0 == .warning }, timeout: 3)
                let journalState = EpisodeJournalStore.read()?.state
                let idle = await poll(e) { $0 == .idle }
                expect("F3 journal shows WARNING while re-page pending",
                       sawWarning && journalState == "WARNING" && idle,
                       "journal=\(journalState ?? "nil") state=\(e.state.rawValue)")
                EpisodeJournalStore.fileURLOverride = journalOverrideURL
            }
        }
        do { // RT5: unlock inside post-wake grace during CHECKING is ignored
            let e = makeEngine([]); e.detector = SlowFake()
            e.handleWake()
            e.handleLidClosed()
            try? await Task.sleep(nanoseconds: 200_000_000)
            let wasChecking = e.state == .checking
            e.handleUnlock()
            expect("RT5 wake-grace unlock ignored during CHECKING",
                   wasChecking && e.state == .checking, "state=\(e.state.rawValue)")
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        do { // RT6 + dedupe: merged batch executes in update-id order, replay executes once
            let e6 = makeEngine([outcome(.notFound)])
            var s6 = e6.settings; s6.warningSeconds = 30; e6.settings = s6
            e6.lockStateProvider = { true }
            e6.lidClosedProvider = { true }
            e6.handleLidClosed()
            _ = await poll(e6, until: { $0 == .warning }, timeout: 3)
            let wasWarning = e6.state == .warning
            e6.processTelegramBatch(
                commands: [Notifier.RemoteCommand(text: "/status", messageID: 2, updateID: 101)],
                callbacks: [Notifier.RemoteCallback(queryID: "q", data: "act:silence", messageID: 1, updateID: 100)])
            expect("RT6 silence callback 100 not lost behind command 101",
                   wasWarning && e6.state == .idle, "state=\(e6.state.rawValue)")
            let eD = makeEngine([])
            let toggle = Notifier.RemoteCallback(queryID: "qd", data: "tog:motion", messageID: 5, updateID: 300)
            eD.processTelegramBatch(commands: [], callbacks: [toggle, toggle])
            expect("Replayed updateID executes once (toggle flipped once, not twice)",
                   eD.settings.isSignalEnabled(.motion), "motion=\(eD.settings.isSignalEnabled(.motion))")
        }
        do { // F4: seeded dedupe marker no-op; togset same-uid replay once; stale panel diff-uids stays; /set replay idempotent
            let eF4 = makeEngine([])
            var sF4 = eF4.settings; sF4.enabledSignals = [.motion]; sF4.warningSeconds = 7; eF4.settings = sF4
            eF4.lastExecutedUpdateID = 500
            let togB = logEventCount("remote_toggle")
            let seedCb = Notifier.RemoteCallback(queryID: "qf4a", data: "togset:motion:0", messageID: 5, updateID: 500)
            eF4.processTelegramBatch(commands: [], callbacks: [seedCb])
            let seededNoop = eF4.settings.isSignalEnabled(.motion) && logEventCount("remote_toggle") == togB
            let seededWarn = eF4.settings.warningSeconds
            let replayCb = Notifier.RemoteCallback(queryID: "qf4b", data: "togset:motion:0", messageID: 5, updateID: 501)
            eF4.processTelegramBatch(commands: [], callbacks: [replayCb, replayCb])
            let replayOnce = !eF4.settings.isSignalEnabled(.motion) && logEventCount("remote_toggle") == togB + 1
            let stale1 = Notifier.RemoteCallback(queryID: "qf4c", data: "togset:motion:0", messageID: 5, updateID: 600)
            let stale2 = Notifier.RemoteCallback(queryID: "qf4d", data: "togset:motion:0", messageID: 5, updateID: 601)
            eF4.processTelegramBatch(commands: [], callbacks: [stale1, stale2])
            let staleStaysOff = !eF4.settings.isSignalEnabled(.motion)
            let setB = logEventCount("remote_set")
            let setCmd = Notifier.RemoteCommand(text: "/set warning 42", messageID: 3, updateID: 700)
            eF4.processTelegramBatch(commands: [setCmd, setCmd], callbacks: [])
            let setReplay = eF4.settings.warningSeconds == 42 && logEventCount("remote_set") == setB + 1
            expect("F4 seeded marker batch no-op (no toggle log, settings unchanged)",
                   seededNoop && seededWarn == 7,
                   "motion=\(eF4.settings.isSignalEnabled(.motion)) warn=\(seededWarn)")
            expect("F4 togset same-uid replay applied once, value stays",
                   replayOnce, "motion=\(eF4.settings.isSignalEnabled(.motion)) togDelta=\(logEventCount("remote_toggle") - togB)")
            expect("F4 stale panel togset:motion:0 delivered twice (diff uids) stays OFF",
                   staleStaysOff, "motion=\(eF4.settings.isSignalEnabled(.motion))")
            expect("F4 /set replay idempotent (same uid executes once)",
                   setReplay, "warn=\(eF4.settings.warningSeconds) setDelta=\(logEventCount("remote_set") - setB)")
        }
        do { // #10: consumed code replay rejected without intervening mint
            let eC10 = makeEngine([outcome(.notFound)])
            var sC10 = eC10.settings; sC10.warningSeconds = 30; eC10.settings = sC10
            eC10.lockStateProvider = { true }
            eC10.lidClosedProvider = { true }
            eC10.handleLidClosed()
            _ = await poll(eC10, until: { $0 == .warning }, timeout: 3)
            eC10.plantRecordCodeForTesting("123456")
            eC10.handleRemoteCommand("/silence 123456") // consumes
            eC10.handleRemoteCommand("/disarm 123456") // replay, no new mint between
            expect("Consumed code replay rejected without intervening mint",
                   eC10.state == .idle && eC10.settings.snoozedUntil == nil,
                   "state=\(eC10.state.rawValue) snoozed=\(String(describing: eC10.settings.snoozedUntil))")
        }
        do { // #12: setter clamp is real at the store, not just on read
            var sRaw = LidveroSettings()
            sRaw.warningSeconds = 9999
            let rawStored = (LidveroSettings.store.object(forKey: "warningSeconds") as? NSNumber)?.intValue ?? -1
            LidveroSettings.store.removeObject(forKey: "warningSeconds")
            expect("Setter clamp stores ≤300 raw", rawStored >= 0 && rawStored <= 300, "raw=\(rawStored)")
        }
        do { // #14: confirm FOUND cancels without proceeding to alarm stage
            let eCF14 = makeEngine([outcome(.notFound), outcome(.found)])
            var s14 = eCF14.settings; s14.confirmBeforeSiren = true; s14.alarmModeRaw = AlarmMode.siren.rawValue; s14.warningSeconds = 1; eCF14.settings = s14
            eCF14.lidClosedProvider = { true }
            let chimeB = logEventCount("alarm_suppressed_chime_only")
            let foundB = logEventCount("confirm_found")
            eCF14.handleLidClosed()
            let settled = await poll(eCF14, until: { _ in logEventCount("confirm_found") > foundB }, timeout: 3)
            try? await Task.sleep(nanoseconds: 300_000_000)
            expect("Confirm FOUND cancels without proceeding to alarm stage",
                   settled && eCF14.state == .idle && logEventCount("alarm_suppressed_chime_only") == chimeB,
                   "state=\(eCF14.state.rawValue)")
        }
        do { // #17: threshold 0 — angle falling to 0 via sample does not angle-check
            let eT0 = makeEngine([outcome(.notFound)])
            eT0.lockStateProvider = { true }
            eT0.handleLidAngleSample(90)
            eT0.handleLidAngleSample(0)
            try? await Task.sleep(nanoseconds: 300_000_000)
            let detT0 = eT0.detector as? FakeDetector
            expect("Threshold 0: angle to 0 does not angle-check (binary path only)",
                   eT0.state == .idle && (detT0?.calls ?? -1) == 0,
                   "state=\(eT0.state.rawValue) calls=\(detT0?.calls ?? -1)")
        }

        // A36. Watchdog reality floor (live-found 2026-12-13): detector budgets
        // a 20s/page floor (measured wall-clock, audit #13) but the Engine
        // watchdog used nominal seconds (38s < 85s budget) and fired mid-retry,
        // ending absent-phone episodes as UNKNOWN. Watchdog must always exceed
        // the detector's own budget for the same parameters.
        do {
            func detectorBudget(retries: Int, pageTimeoutSeconds: Int) -> Double {
                let eff = max(Double(pageTimeoutSeconds), 20.0)
                let total = max(1, retries)
                return Double(total) * eff + 2.5 * Double(max(0, total - 1)) + eff
            }
            var ok = true
            var detail = ""
            for retries in 1...5 {
                for timeout in [1, 5, 10, 30] {
                    for addr in 1...3 {
                        let wd = Engine.watchdogSeconds(retries: retries, pageTimeoutSeconds: timeout, addressCount: addr)
                        let budget = detectorBudget(retries: retries, pageTimeoutSeconds: timeout)
                        if wd < budget { ok = false; detail += "r\(retries)t\(timeout)a\(addr):wd=\(wd)<budget=\(budget) " }
                    }
                }
            }
            let pinned = Engine.watchdogSeconds(retries: 3, pageTimeoutSeconds: 5, addressCount: 1) == 98
                && Engine.watchdogSeconds(retries: 1, pageTimeoutSeconds: 1, addressCount: 1) == 52
                && Engine.watchdogSeconds(retries: 1, pageTimeoutSeconds: 30, addressCount: 1) == 72
            expect("A36 watchdog exceeds detector budget at reality floor (20s/page)",
                   ok && pinned, "detail=\(detail) pinned=\(pinned)")
        }

        // A40. Idle-guard latch (live-found): one page per idle period, not
        // one per 60s tick while away; input activity re-arms it.
        do {
            let eIG = makeEngine([outcome(.notFound), outcome(.notFound)])
            var sIG = eIG.settings; sIG.idleGuardMinutes = 5; sIG.warningSeconds = 0; eIG.settings = sIG
            eIG.lockStateProvider = { true }
            var idleSecs: TimeInterval = 600
            eIG.idleSecondsProvider = { idleSecs }
            let detIG = eIG.detector as? FakeDetector
            eIG.checkIdleGuard()
            _ = await poll(eIG, until: { _ in (detIG?.calls ?? 0) >= 1 && eIG.state == .idle }, timeout: 5)
            eIG.checkIdleGuard(); eIG.checkIdleGuard() // latched: must not re-page
            try? await Task.sleep(nanoseconds: 300_000_000)
            let latchedCalls = detIG?.calls ?? -1
            idleSecs = 10 // activity observed -> re-arm on next tick
            eIG.checkIdleGuard()
            idleSecs = 600
            eIG.checkIdleGuard()
            _ = await poll(eIG, until: { _ in (detIG?.calls ?? 0) >= 2 }, timeout: 5)
            expect("A40 idle-guard latch: one page per idle period, activity re-arms",
                   latchedCalls == 1 && (detIG?.calls ?? -1) == 2,
                   "latched=\(latchedCalls) final=\(detIG?.calls ?? -1)")
        }

        // A41. Set-and-forget energy batch: sensor relevance gate, adaptive
        // angle poll interval, quiet menu bar setting round-trip.
        do {
            let relOK =
                Engine.sensorStreamRelevant(armed: true, snoozed: false, locked: true, lidClosed: false, episodeLive: false, isALS: false)
                && !Engine.sensorStreamRelevant(armed: true, snoozed: false, locked: false, lidClosed: false, episodeLive: false, isALS: false)
                && !Engine.sensorStreamRelevant(armed: true, snoozed: false, locked: true, lidClosed: true, episodeLive: false, isALS: true)
                && !Engine.sensorStreamRelevant(armed: true, snoozed: true, locked: true, lidClosed: false, episodeLive: false, isALS: false)
                && Engine.sensorStreamRelevant(armed: true, snoozed: false, locked: false, lidClosed: false, episodeLive: true, isALS: false)
                && !Engine.sensorStreamRelevant(armed: false, snoozed: false, locked: true, lidClosed: true, episodeLive: true, isALS: false)
            expect("A41 sensorStreamRelevant table (locked/ALS-closed/snoozed/episode)", relOK)
            let pollOK = Engine.anglePollInterval(stableSamples: 0) == 0.25
                && Engine.anglePollInterval(stableSamples: 7) == 0.25
                && Engine.anglePollInterval(stableSamples: 8) == 1.0
                && Engine.anglePollInterval(stableSamples: 100) == 1.0
            expect("A41 anglePollInterval: 0/7 -> 0.25s, 8/100 -> 1.0s", pollOK)
            let eQ = makeEngine([])
            var sQ = eQ.settings; sQ.quietMenuBar = true; eQ.settings = sQ
            let quietOK = LidveroSettings().quietMenuBar == true
            LidveroSettings.store.removeObject(forKey: "quietMenuBar") // cleanup: hermetic after this test
            let quietClean = LidveroSettings().quietMenuBar == false
            expect("A41 quietMenuBar round-trip true, cleanup removes key",
                   quietOK && quietClean, "set=\(quietOK) clean=\(quietClean)")
        }

        // A9. Launch reconcile branches (pr-test audit): CHECKING is
        // terminal UNKNOWN (never a siren, never a fresh page); an expired
        // WARNING goes straight to the alarm/chime end (never restarts the
        // warning); ALARMING with an unlocked screen terminates at once.
        func makeJournal(state: String, startedAgo: TimeInterval, deadlineAgo: TimeInterval,
                         lockConfirmed: Bool?, fallback: Bool) -> EpisodeJournal {
            EpisodeJournal(
                version: 1, episodeID: "waveA-rec-\(state)-\(UUID().uuidString)", state: state,
                trigger: "lid_close",
                startedWall: Date().addingTimeInterval(-startedAgo),
                deadlineWall: Date().addingTimeInterval(-deadlineAgo),
                durationSeconds: 60, deadlineContinuousSeconds: 0,
                lockConfirmed: lockConfirmed, lockFallbackArmed: fallback,
                savedAudio: nil, lidClosedAtStart: true)
        }
        do {
            EpisodeJournalStore.fileURLOverride = waveFile
            resetWaveJournal()
            let eC = makeEngine([])
            _ = EpisodeJournalStore.write(makeJournal(state: "CHECKING", startedAgo: 1, deadlineAgo: -60, lockConfirmed: nil, fallback: false))
            let handledC = eC.reconcilePersistedEpisodeAtLaunch()
            expect("WaveA reconcile CHECKING terminal UNKNOWN, journal cleared",
                   handledC && eC.state == .idle && eC.lastResult == "UNKNOWN" && eC.lastCheckDate != nil && EpisodeJournalStore.read() == nil,
                   "handled=\(handledC) state=\(eC.state.rawValue) result=\(eC.lastResult)")

            resetWaveJournal()
            let eW = makeEngine([])
            var sW = eW.settings; sW.confirmBeforeSiren = false; eW.settings = sW
            eW.lockStateProvider = { true }
            _ = EpisodeJournalStore.write(makeJournal(state: "WARNING", startedAgo: 120, deadlineAgo: 10, lockConfirmed: true, fallback: false))
            let handledW = eW.reconcilePersistedEpisodeAtLaunch()
            // F3: recovered expired WARNING re-pages (async confirm) before ending.
            let idleW = await poll(eW) { $0 == .idle }
            expect("WaveA reconcile expired WARNING does not restart warning",
                   handledW && idleW && EpisodeJournalStore.read() == nil,
                   "handled=\(handledW) state=\(eW.state.rawValue)")

            resetWaveJournal()
            let eA = makeEngine([])
            eA.lockStateProvider = { false }
            _ = EpisodeJournalStore.write(makeJournal(state: "ALARMING", startedAgo: 120, deadlineAgo: -60, lockConfirmed: true, fallback: false))
            let handledA = eA.reconcilePersistedEpisodeAtLaunch()
            expect("WaveA reconcile ALARMING unlocked terminates, journal cleared",
                   handledA && eA.state == .idle && EpisodeJournalStore.read() == nil,
                   "handled=\(handledA) state=\(eA.state.rawValue)")
            EpisodeJournalStore.fileURLOverride = journalOverrideURL
        }

        // A10. Confirm-before-siren (pr-test audit): a FOUND on the confirm
        // page cancels without alarming; an UNKNOWN confirm is always
        // suppressed (never siren on inconclusive; Turn 3).
        func eventLogText() -> String {
            (try? Data(contentsOf: eventLogOverrideURL)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        }
        do {
            EpisodeJournalStore.fileURLOverride = waveFile
            resetWaveJournal()
            let eCF = makeEngine([outcome(.notFound), outcome(.found)])
            var sCF = eCF.settings; sCF.confirmBeforeSiren = true; sCF.warningSeconds = 1; eCF.settings = sCF
            let detCF = eCF.detector as? FakeDetector
            eCF.handleLidClosed()
            _ = await poll(eCF, until: { $0 == .warning }, timeout: 3)
            let idleCF = await poll(eCF, until: { $0 == .idle }, timeout: 5)
            expect("Confirm FOUND cancels episode, no alarm",
                   idleCF && EpisodeJournalStore.read() == nil && (detCF?.calls ?? 0) >= 2 && eventLogText().contains("confirm_found"),
                   "state=\(eCF.state.rawValue) calls=\(detCF?.calls ?? -1)")

            resetWaveJournal()
            let eCU = makeEngine([outcome(.notFound), outcome(.unknown)])
            var sCU = eCU.settings; sCU.confirmBeforeSiren = true; sCU.warningSeconds = 1; eCU.settings = sCU
            let detCU = eCU.detector as? FakeDetector
            eCU.handleLidClosed()
            _ = await poll(eCU, until: { $0 == .warning }, timeout: 3)
            let idleCU = await poll(eCU, until: { $0 == .idle }, timeout: 5)
            expect("Confirm UNKNOWN suppressed (couldn't-check never sirens)",
                   idleCU && EpisodeJournalStore.read() == nil && (detCU?.calls ?? 0) >= 2 && eventLogText().contains("confirm_unknown_suppressed"),
                   "state=\(eCU.state.rawValue) calls=\(detCU?.calls ?? -1)")
            EpisodeJournalStore.fileURLOverride = journalOverrideURL
        }

        // A11. Correct record code: validated + consumed pre-dispatch, so a
        // replay in the next episode is rejected; five wrong guesses lock
        // the code out entirely (codeless owner command still works).
        do {
            var lidPhysicallyClosed = true
            let eCode = makeEngine([outcome(.notFound), outcome(.notFound)])
            var sCode = eCode.settings; sCode.warningSeconds = 30; sCode.checkOnLidOpen = false; eCode.settings = sCode
            eCode.lockStateProvider = { true }
            eCode.lidClosedProvider = { lidPhysicallyClosed }
            eCode.handleLidClosed()
            _ = await poll(eCode, until: { $0 == .warning }, timeout: 3)
            eCode.plantRecordCodeForTesting("123456")
            eCode.handleRemoteCommand("/silence 123456")
            expect("Correct code /silence accepted, ends warning", eCode.state == .idle, "state=\(eCode.state.rawValue)")
            lidPhysicallyClosed = false
            eCode.handleLidOpened() // clear the one-episode latch (verified open)
            lidPhysicallyClosed = true
            eCode.handleLidClosed()
            let warning2 = await poll(eCode, until: { $0 == .warning }, timeout: 3)
            eCode.handleRemoteCommand("/silence 123456")
            expect("Consumed code replay rejected in next episode", warning2 && eCode.state == .warning, "state=\(eCode.state.rawValue)")
            eCode.handleRemoteCommand("/silence")
            expect("Codeless /silence still works after replay rejection", eCode.state == .idle, "state=\(eCode.state.rawValue)")
        }
        do {
            let eLock = makeEngine([outcome(.notFound)])
            var sLock = eLock.settings; sLock.warningSeconds = 30; eLock.settings = sLock
            eLock.lockStateProvider = { true }
            eLock.lidClosedProvider = { true }
            eLock.handleLidClosed()
            _ = await poll(eLock, until: { $0 == .warning }, timeout: 3)
            eLock.plantRecordCodeForTesting("654321")
            for _ in 0..<5 { eLock.handleRemoteCommand("/silence 000000") }
            eLock.handleRemoteCommand("/silence 654321")
            expect("Five wrong codes lock out even the correct code", eLock.state == .warning, "state=\(eLock.state.rawValue)")
            eLock.handleRemoteCommand("/silence")
            expect("Codeless /silence still works after lockout", eLock.state == .idle, "state=\(eLock.state.rawValue)")
        }

        // A12. Locked lid-peek during CHECKING must not cancel (only unlock
        // does); the in-flight check completes normally.
        do {
            let slow12 = SlowFake()
            let e12 = makeEngine([])
            e12.detector = slow12
            e12.lockStateProvider = { true }
            e12.lidClosedProvider = { false } // lid physically open (peek), screen locked
            e12.handleLidClosed()
            try? await Task.sleep(nanoseconds: 200_000_000)
            let wasChecking12 = e12.state == .checking
            e12.handleLidOpened()
            let stillChecking12 = e12.state == .checking
            _ = await waitSem(slow12.done, seconds: 3)
            try? await Task.sleep(nanoseconds: 300_000_000)
            expect("Locked lid-peek during CHECKING ignored, check completes",
                   wasChecking12 && stillChecking12 && e12.state == .idle && e12.lastResult == "FOUND",
                   "wasChecking=\(wasChecking12) stillChecking=\(stillChecking12) state=\(e12.state.rawValue) result=\(e12.lastResult)")
        }

        // A13. Wake during WARNING: an unlocked read right after wake is
        // treated as unconfirmed NOW (episode kept, fallback armed) and
        // only a second unlocked read after the grace window cancels.
        do {
            EpisodeJournalStore.fileURLOverride = waveFile
            resetWaveJournal()
            var lockedNow: Bool? = true
            let e13 = makeEngine([outcome(.notFound)])
            var s13 = e13.settings; s13.warningSeconds = 30; e13.settings = s13
            e13.lockStateProvider = { lockedNow }
            e13.lidClosedProvider = { true }
            e13.handleLidClosed()
            let sawWarning13 = await poll(e13, until: { $0 == .warning }, timeout: 3)
            lockedNow = false // post-wake flap read
            e13.handleWake()
            let keptAfterWake = e13.state == .warning && EpisodeJournalStore.read()?.lockFallbackArmed == true
            let idle13 = await poll(e13, until: { $0 == .idle }, timeout: 10)
            expect("Wake WARNING flap kept, deferred recheck cancels",
                   sawWarning13 && keptAfterWake && idle13 && EpisodeJournalStore.read() == nil,
                   "sawWarning=\(sawWarning13) kept=\(keptAfterWake) finalIdle=\(idle13) state=\(e13.state.rawValue)")
            EpisodeJournalStore.fileURLOverride = journalOverrideURL
        }

        // A14. Check watchdog via the override seam: a hung page times out
        // to a terminal cleanup and the late result is ignored.
        do {
            let slow14 = SlowFake()
            let e14 = makeEngine([])
            e14.detector = slow14
            e14.watchdogSecondsOverride = 0.3
            e14.handleLidClosed()
            let idle14 = await poll(e14, until: { $0 == .idle }, timeout: 4)
            _ = await waitSem(slow14.done, seconds: 3)
            try? await Task.sleep(nanoseconds: 300_000_000)
            expect("Watchdog override times out hung check, late result ignored",
                   idle14 && e14.state == .idle && e14.lastResult == "UNKNOWN" && e14.lastCheckDate != nil,
                   "idle=\(idle14) state=\(e14.state.rawValue) result=\(e14.lastResult)")
        }

        print("SKIP  Recording approval latch — seam missing: approveIncidentRecording latches pendingRecordingUploadApproved (private) and capture requires a live recorder (mic); needs a recorder fake seam")
        print("SKIP  Telegram update-ID replay dedupe — pollOnce layer (network); command-layer consume/replay covered in A11")

        // A15. Lid-angle peek signal (additive; binary clamshell stays
        // authoritative). Angle refines the spurious-open guard at the
        // edges; a locked peek at idle checks early; a locked peek during
        // WARNING escalates now; an unlocked peek never escalates.
        do {
            EpisodeJournalStore.fileURLOverride = waveFile
            resetWaveJournal()
            // Angle says shut (1°) while binary says open: still spurious.
            let e15 = makeEngine([outcome(.notFound)])
            var s15 = e15.settings; s15.checkOnLidOpen = false; s15.warningSeconds = 30; e15.settings = s15
            e15.lockStateProvider = { () -> Bool? in nil }
            e15.lidAngleProvider = { 1 }
            e15.lidClosedProvider = { false }
            e15.handleLidClosed()
            let sawW15 = await poll(e15, until: { $0 == .warning }, timeout: 3)
            e15.handleLidOpened()
            expect("Angle shut overrides binary-open spurious guard",
                   sawW15 && e15.state == .warning && EpisodeJournalStore.read() != nil,
                   "state=\(e15.state.rawValue)")
            // Angle says opening (45°) while binary says shut: genuine open cancels fallback.
            e15.lidAngleProvider = { 45 }
            e15.lidClosedProvider = { true }
            e15.handleLidOpened()
            expect("Angle opening overrides binary-shut guard, fallback cancels",
                   e15.state == .idle && EpisodeJournalStore.read() == nil,
                   "state=\(e15.state.rawValue)")
            EpisodeJournalStore.fileURLOverride = journalOverrideURL
        }
        do {
            // Idle peek via sampled crossing (locked, check-on-open on)
            // starts a check right away.
            let e15b = makeEngine([outcome(.notFound)])
            var s15b = e15b.settings; s15b.warningSeconds = 30; s15b.checkOnLidOpen = true; e15b.settings = s15b
            e15b.lockStateProvider = { true }
            e15b.handleLidAngleSample(0)
            e15b.handleLidAngleSample(5) // still below threshold: no peek
            let noEarlyCheck = e15b.state == .idle
            e15b.handleLidAngleSample(25) // crossing: peek
            let sawW15b = await poll(e15b, until: { $0 == .warning }, timeout: 3)
            expect("Idle locked peek crossing starts check early -> WARNING",
                   noEarlyCheck && sawW15b && e15b.lastResult == "NOT_FOUND",
                   "state=\(e15b.state.rawValue) result=\(e15b.lastResult)")
            e15b.handleUnlock()
            // Locked peek during WARNING escalates now (confirm off -> terminal).
            let e15c = makeEngine([outcome(.notFound)])
            var s15c = e15c.settings; s15c.warningSeconds = 30; s15c.confirmBeforeSiren = false; e15c.settings = s15c
            e15c.lockStateProvider = { true }
            e15c.lidClosedProvider = { true }
            e15c.handleLidClosed()
            _ = await poll(e15c, until: { $0 == .warning }, timeout: 3)
            e15c.handleLidAnglePeek(degrees: 40)
            expect("Locked peek during WARNING escalates to terminal now",
                   e15c.state == .idle,
                   "state=\(e15c.state.rawValue)")
            // Unlocked peek during WARNING never escalates.
            let e15d = makeEngine([outcome(.notFound)])
            var s15d = e15d.settings; s15d.warningSeconds = 30; e15d.settings = s15d
            e15d.lockStateProvider = { false }
            e15d.handleLidClosed()
            _ = await poll(e15d, until: { $0 == .warning }, timeout: 3)
            e15d.handleLidAnglePeek(degrees: 40)
            expect("Unlocked peek during WARNING does not escalate",
                   e15d.state == .warning,
                   "state=\(e15d.state.rawValue)")
            e15d.handleUnlock()
        }

        // A16. Wave-A signals: login-screen poke counters (CGEventSource),
        // screen-lock push corroborated by CGSession, clock-change tamper.
        do {
            let eP = makeEngine([outcome(.notFound)])
            var sP = eP.settings; sP.warningSeconds = 30; sP.checkOnLidOpen = true; eP.settings = sP
            eP.lockStateProvider = { true }
            eP.handleInputCounters(["key": 10, "click": 5, "scroll": 0])
            let noPokeYet = eP.state == .idle
            eP.handleInputCounters(["key": 11, "click": 5, "scroll": 0])
            let pokeWarning = await poll(eP, until: { $0 == .warning }, timeout: 3)
            expect("Locked input poke at idle starts check -> WARNING",
                   noPokeYet && pokeWarning && eP.lastResult == "NOT_FOUND",
                   "state=\(eP.state.rawValue) result=\(eP.lastResult)")
            eP.handleUnlock()
        }
        do {
            let eL = makeEngine([outcome(.notFound)])
            var sL = eL.settings; sL.warningSeconds = 30; eL.settings = sL
            eL.lockStateProvider = { true }
            eL.screenLockCheckDelay = 0.2
            eL.handleScreenLockPush()
            let lockWarning = await poll(eL, until: { $0 == .warning }, timeout: 3)
            expect("Screen-lock push (confirmed, still locked) checks -> WARNING",
                   lockWarning && eL.lastResult == "NOT_FOUND",
                   "state=\(eL.state.rawValue) result=\(eL.lastResult)")
            eL.handleUnlock()
            // Unconfirmed push: CGSession says unlocked -> nothing scheduled.
            let eL2 = makeEngine([outcome(.notFound)])
            eL2.lockStateProvider = { false }
            eL2.screenLockCheckDelay = 0.2
            eL2.handleScreenLockPush()
            try? await Task.sleep(nanoseconds: 600_000_000)
            expect("Unconfirmed lock push does nothing",
                   eL2.state == .idle,
                   "state=\(eL2.state.rawValue)")
        }
        do {
            let eC16 = makeEngine([outcome(.notFound)])
            var sC16 = eC16.settings; sC16.warningSeconds = 30; eC16.settings = sC16
            eC16.lockStateProvider = { true }
            let t0 = Date()
            eC16.handleClockChange(now: t0)
            eC16.handleClockChange(now: t0.addingTimeInterval(30)) // NTP-scale: ignored
            let noSmallJump = eC16.state == .idle
            eC16.handleClockChange(now: t0.addingTimeInterval(3600))
            let clockWarning = await poll(eC16, until: { $0 == .warning }, timeout: 3)
            expect("Large clock jump while locked checks -> WARNING",
                   noSmallJump && clockWarning,
                   "state=\(eC16.state.rawValue)")
            eC16.handleUnlock()
        }

        // A17. Wave A batch 2: audio route change, network tuple change,
        // paired-BT diff, display-added — locked+idle checks, else evidence.
        do {
            let eA = makeEngine([outcome(.notFound)])
            var sA = eA.settings; sA.warningSeconds = 30; eA.settings = sA
            eA.lockStateProvider = { true }
            eA.handleAudioRouteChange(kind: "output")
            let audioWarning = await poll(eA, until: { $0 == .warning }, timeout: 3)
            expect("Locked audio route change at idle checks -> WARNING",
                   audioWarning && eA.lastResult == "NOT_FOUND",
                   "state=\(eA.state.rawValue) result=\(eA.lastResult)")
            eA.handleUnlock()
        }
        do {
            let eN = makeEngine([outcome(.notFound)])
            var sN = eN.settings; sN.warningSeconds = 30; eN.settings = sN
            eN.lockStateProvider = { true }
            let home = Engine.NetworkTuple(iface: "en0", gateway: "192.168.1.1", subnet: "255.255.255.0", dhcpServer: "192.168.1.1")
            eN.handleNetworkTuple(home)
            let baselineIdle = eN.state == .idle
            eN.handleNetworkTuple(Engine.NetworkTuple(iface: "en0", gateway: "10.0.0.1", subnet: "255.255.255.0", dhcpServer: "10.0.0.1"))
            let netWarning = await poll(eN, until: { $0 == .warning }, timeout: 3)
            expect("Network tuple change while locked checks -> WARNING",
                   baselineIdle && netWarning,
                   "state=\(eN.state.rawValue)")
            eN.handleUnlock()
        }
        do {
            let eB = makeEngine([outcome(.notFound)])
            var sB = eB.settings; sB.warningSeconds = 30; eB.settings = sB
            eB.lockStateProvider = { true }
            eB.handlePairedBTSample(paired: ["AA:BB"], connected: ["AA:BB"])
            let baselineIdleB = eB.state == .idle
            eB.handlePairedBTSample(paired: ["AA:BB", "CC:DD"], connected: ["AA:BB"])
            let btWarning = await poll(eB, until: { $0 == .warning }, timeout: 3)
            expect("New paired BT device while locked checks -> WARNING",
                   baselineIdleB && btWarning,
                   "state=\(eB.state.rawValue)")
            eB.handleUnlock()
            // Disconnect-only churn: logged, never a check by itself.
            let eB2 = makeEngine([])
            eB2.lockStateProvider = { true }
            eB2.handlePairedBTSample(paired: ["AA:BB"], connected: ["AA:BB"])
            eB2.handlePairedBTSample(paired: ["AA:BB"], connected: [])
            expect("BT disconnect-only churn does not check",
                   eB2.state == .idle,
                   "state=\(eB2.state.rawValue)")
        }
        do {
            let eD = makeEngine([outcome(.notFound)])
            var sD = eD.settings; sD.warningSeconds = 30; eD.settings = sD
            eD.lockStateProvider = { true }
            eD.handleDisplayAdded()
            let dispWarning = await poll(eD, until: { $0 == .warning }, timeout: 3)
            expect("Display added while locked checks -> WARNING",
                   dispWarning && eD.lastResult == "NOT_FOUND",
                   "state=\(eD.state.rawValue) result=\(eD.lastResult)")
            eD.handleUnlock()
        }

        // A18. Wave B batch 1: per-port yank/counter tamper, adapter swap,
        // device-plug push. Locked+idle checks; plug-in alone only logs.
        do {
            let eW = makeEngine([outcome(.notFound)])
            var sW = eW.settings; sW.warningSeconds = 30; eW.settings = sW
            eW.lockStateProvider = { true }
            eW.handlePortSnapshot(["Port-USB-C@2": Engine.PortState(active: true, plugEvents: 42)])
            let baseIdle = eW.state == .idle
            eW.handlePortSnapshot(["Port-USB-C@2": Engine.PortState(active: false, plugEvents: 43)])
            let yankWarning = await poll(eW, until: { $0 == .warning }, timeout: 3)
            expect("Port yank while locked checks -> WARNING",
                   baseIdle && yankWarning,
                   "state=\(eW.state.rawValue)")
            eW.handleUnlock()
        }
        do {
            let eW2 = makeEngine([outcome(.notFound)])
            var sW2 = eW2.settings; sW2.warningSeconds = 30; eW2.settings = sW2
            eW2.lockStateProvider = { true }
            eW2.handlePortSnapshot(["Port-USB-C@2": Engine.PortState(active: true, plugEvents: 10)])
            eW2.handlePortSnapshot(["Port-USB-C@2": Engine.PortState(active: true, plugEvents: 12)])
            let counterWarning = await poll(eW2, until: { $0 == .warning }, timeout: 3)
            expect("Plug-counter jump while locked checks -> WARNING",
                   counterWarning,
                   "state=\(eW2.state.rawValue)")
            eW2.handleUnlock()
            // Plug-in alone never checks.
            let eW3 = makeEngine([])
            eW3.lockStateProvider = { true }
            eW3.handlePortSnapshot(["Port-USB-C@1": Engine.PortState(active: false, plugEvents: 22)])
            eW3.handlePortSnapshot(["Port-USB-C@1": Engine.PortState(active: true, plugEvents: 23)])
            expect("Port plug-in alone does not check",
                   eW3.state == .idle,
                   "state=\(eW3.state.rawValue)")
        }
        do {
            let eAd = makeEngine([outcome(.notFound)])
            var sAd = eAd.settings; sAd.warningSeconds = 30; eAd.settings = sAd
            eAd.lockStateProvider = { true }
            eAd.handleAdapterFingerprint("SERIAL-A")
            let baseIdleAd = eAd.state == .idle
            eAd.handleAdapterFingerprint("SERIAL-B")
            let adWarning = await poll(eAd, until: { $0 == .warning }, timeout: 3)
            expect("Adapter serial change while locked checks -> WARNING",
                   baseIdleAd && adWarning,
                   "state=\(eAd.state.rawValue)")
            eAd.handleUnlock()
        }
        do {
            let ePlug = makeEngine([outcome(.notFound)])
            var sPlug = ePlug.settings; sPlug.warningSeconds = 30; ePlug.settings = sPlug
            ePlug.lockStateProvider = { true }
            ePlug.handleDevicePlugged(className: "IOUSBHostDevice")
            let plugWarning = await poll(ePlug, until: { $0 == .warning }, timeout: 3)
            expect("Device plugged while locked checks -> WARNING",
                   plugWarning,
                   "state=\(ePlug.state.rawValue)")
            ePlug.handleUnlock()
        }

        // A19. Wave B batch 2: utmpx remote session, disk attach, wake classification.
        do {
            let eU = makeEngine([outcome(.notFound)])
            var sU = eU.settings; sU.warningSeconds = 30; eU.settings = sU
            eU.lockStateProvider = { true }
            eU.handleUtmpxEntries([
                Engine.UtmpxEntry(user: "apple", line: "console", host: "", type: 7),
                Engine.UtmpxEntry(user: "apple", line: "ttys000", host: "", type: 7),
            ])
            let baseIdleU = eU.state == .idle
            eU.handleUtmpxEntries([
                Engine.UtmpxEntry(user: "apple", line: "console", host: "", type: 7),
                Engine.UtmpxEntry(user: "apple", line: "ttys000", host: "", type: 7),
                Engine.UtmpxEntry(user: "apple", line: "ttys001", host: "203.0.113.9", type: 7),
            ])
            let remoteWarning = await poll(eU, until: { $0 == .warning }, timeout: 3)
            expect("Remote utmpx session while locked checks -> WARNING",
                   baseIdleU && remoteWarning,
                   "state=\(eU.state.rawValue)")
            eU.handleUnlock()
            // Local-only ttys entry: never a check.
            let eU2 = makeEngine([])
            eU2.lockStateProvider = { true }
            eU2.handleUtmpxEntries([Engine.UtmpxEntry(user: "apple", line: "ttys002", host: "", type: 7)])
            eU2.handleUtmpxEntries([
                Engine.UtmpxEntry(user: "apple", line: "ttys002", host: "", type: 7),
                Engine.UtmpxEntry(user: "apple", line: "ttys003", host: "", type: 7),
            ])
            expect("Local ttys entry does not check",
                   eU2.state == .idle,
                   "state=\(eU2.state.rawValue)")
        }
        do {
            let eD2 = makeEngine([outcome(.notFound)])
            var sD2 = eD2.settings; sD2.warningSeconds = 30; eD2.settings = sD2
            eD2.lockStateProvider = { true }
            eD2.handleDiskAppeared(info: ["bsd": "disk4", "volume": "USB"])
            let diskWarning = await poll(eD2, until: { $0 == .warning }, timeout: 3)
            expect("Disk appeared while locked checks -> WARNING",
                   diskWarning,
                   "state=\(eD2.state.rawValue)")
            eD2.handleDiskDisappeared(info: ["bsd": "disk4"]) // log-only, must not change state
            expect("Disk disappeared is log-only",
                   eD2.state == .warning,
                   "state=\(eD2.state.rawValue)")
            eD2.handleUnlock()
        }
        do {
            let eW19 = makeEngine([])
            let first = eW19.handleWakeReason(Engine.WakeInfo(reason: "smc.sysState.Wake(0x70070000) lid SMC.OutboxNotEmpty", type: "UserActivity Assertion", lastSleep: "Software Sleep"))
            let again = eW19.handleWakeReason(Engine.WakeInfo(reason: "smc.sysState.Wake(0x70070000) lid SMC.OutboxNotEmpty", type: "UserActivity Assertion", lastSleep: "Software Sleep"))
            let changed = eW19.handleWakeReason(Engine.WakeInfo(reason: "EC.RTCWake", type: "RTC", lastSleep: "Idle Sleep"))
            let lidClass = eW19.classifyWakeReason("smc.sysState.Wake lid SMC.OutboxNotEmpty")
            expect("Wake reason baselines, dedupes, classifies changes",
                   first == nil && again == nil && changed == "rtc" && lidClass == "lid",
                   "changed=\(changed ?? "nil") lid=\(lidClass)")
        }

        // A20. Per-signal toggles: noisy new sensors default OFF, shipped
        // Wave-A/B watches stay ON, corrupt raw falls back to defaults.
        do {
            LidveroSettings.store.removeObject(forKey: "sensorSignals") // hermetic: defaults must not inherit a prior run
            let s = LidveroSettings()
            let noisyOff = [SensorSignal.motion, .imu, .light, .camera, .microphone]
                .allSatisfy { !s.isSignalEnabled($0) }
            let shippedOn = [SensorSignal.remoteSession, .diskAttach]
                .allSatisfy { s.isSignalEnabled($0) }
            expect("Noisy new signals default OFF, shipped watches default ON",
                   noisyOff && shippedOn,
                   "enabled=\(s.enabledSignals.map(\.rawValue).sorted())")
        }
        do {
            var s = LidveroSettings()
            s.enabledSignals = [.motion, .light]
            let persisted = LidveroSettings().enabledSignals
            expect("Toggle set persists exactly",
                   persisted == [.motion, .light],
                   "enabled=\(persisted.map(\.rawValue).sorted())")
            s.enabledSignals = []
            expect("All-off is an explicit empty set (not the default)",
                   LidveroSettings().enabledSignals.isEmpty,
                   "enabled=\(LidveroSettings().enabledSignals.map(\.rawValue).sorted())")
            LidveroSettings.store.set("not-a-signal", forKey: "sensorSignals")
            let corrupt = LidveroSettings()
            expect("Corrupt stored value falls back to defaults",
                   corrupt.isSignalEnabled(.remoteSession) && !corrupt.isSignalEnabled(.motion),
                   "enabled=\(corrupt.enabledSignals.map(\.rawValue).sorted())")
            LidveroSettings.store.removeObject(forKey: "sensorSignals")
        }

        // A21. SPU sensors (CMA motion / IMU / ALS): decode the exact bytes
        // captured from this Mac by /tmp probes, then the Engine rules.
        do {
            // Live-captured CMA reports (cma, page 0xFF0C usage 1):
            // still = type 0x03 byte4 1; type 0x02 carries a counter, not a state.
            let still = SPUSensors.decodeCMAState([0x03, 0x02, 0x00, 0x00, 0x01])
            let counter = SPUSensors.decodeCMAState([0x02, 0x01, 0x02, 0x00, 0xE9])
            let moving = SPUSensors.decodeCMAState([0x03, 0x02, 0x00, 0x00, 0x04])
            let short = SPUSensors.decodeCMAState([0x03, 0x02])
            expect("CMA decode: still=1, moving=4, non-state type ignored, short rejected",
                   still == 1 && moving == 4 && counter == nil && short == nil,
                   "still=\(still?.description ?? "nil") moving=\(moving?.description ?? "nil") counter=\(counter?.description ?? "nil")")
        }
        do {
            // Live-captured accel report (page 0xFF00 usage 3, 22B).
            let report: [UInt8] = [0x21, 0x57, 0x00, 0x00, 0x00, 0x00,
                                   0x0d, 0x02, 0x00, 0x00, 0x1e, 0xfd, 0xff, 0xff,
                                   0x8f, 0xfe, 0xfe, 0xff, 0x00, 0xb2, 0x1d, 0x00]
            let a = SPUSensors.decodeAccel(report)
            let g = SPUSensors.decodeGyro(report)
            expect("Accel decode: gravity on Z (|a| ≈ 1g)",
                   a != nil && abs(a!.z + 1.0056) < 0.01 && abs(SPUSensors.magnitude(a!) - 1.0) < 0.05,
                   "a=\(a?.description ?? "nil")")
            expect("Gyro decode: same layout, tiny rate",
                   g != nil && SPUSensors.magnitude(g!) < 2.0,
                   "g=\(g?.description ?? "nil")")
            expect("IMU decode rejects short reports",
                   SPUSensors.decodeAccel([0x21, 0x57]) == nil && SPUSensors.decodeGyro([0x21]) == nil)
        }
        do {
            // Live-captured ALS report (page 0xFF00 usage 4, 122B).
            var report = [UInt8](repeating: 0, count: 122)
            // Real captured bytes: lux f32 @40 (56.17), kelvin f32 @69 (3977.9),
            // 5 raw u32 channels @20..39 (368, 312, 460, 546, 373).
            let luxBytes: [UInt8] = [0x25, 0xae, 0x60, 0x42]
            let kelvinBytes: [UInt8] = [0x5b, 0x9e, 0x78, 0x45]
            for i in 0..<4 { report[40 + i] = luxBytes[i]; report[69 + i] = kelvinBytes[i] }
            let rawBytes: [[UInt8]] = [[0x70, 0x01, 0x00, 0x00], [0x38, 0x01, 0x00, 0x00], [0xCC, 0x01, 0x00, 0x00], [0x22, 0x02, 0x00, 0x00], [0x75, 0x01, 0x00, 0x00]]
            for (i, b) in rawBytes.enumerated() { for j in 0..<4 { report[20 + i * 4 + j] = b[j] } }
            let als = SPUSensors.decodeALS(report)
            expect("ALS decode: lux ≈ 56, kelvin ≈ 3978, 5 raw channels",
                   als != nil && abs(als!.lux - 56.17) < 0.5 && abs(als!.kelvin - 3977.9) < 20 && als!.rawChannels.count == 5,
                   "als=\(als?.description ?? "nil")")
            expect("ALS decode rejects short reports", SPUSensors.decodeALS([0x01, 0x02]) == nil)
        }
        do {
            // Engine rule: CMA moving (state 4) while armed+locked -> check.
            let eM = makeEngine([outcome(.notFound)])
            var sM = eM.settings; sM.warningSeconds = 30; sM.enabledSignals = [.motion]; eM.settings = sM
            eM.lockStateProvider = { true }
            eM.handleMotionState(1) // baseline: the Mac is still
            eM.handleMotionState(4) // then it moves
            let motionWarning = await poll(eM, until: { $0 == .warning }, timeout: 3)
            expect("CMA moving while locked -> WARNING", motionWarning, "state=\(eM.state.rawValue)")
            eM.handleUnlock()
        }
        do {
            // CMA "recently moved" (2) is not a fresh movement: never a check.
            let eM2 = makeEngine([outcome(.notFound)])
            var sM2 = eM2.settings; sM2.warningSeconds = 30; sM2.enabledSignals = [.motion]; eM2.settings = sM2
            eM2.lockStateProvider = { true }
            eM2.handleMotionState(1) // baseline
            eM2.handleMotionState(2) // recently moved (decaying), not a fresh movement
            let idle = await poll(eM2, until: { $0 == .warning }, timeout: 1)
            expect("CMA recently-moved does not check", !idle && eM2.state == .idle, "state=\(eM2.state.rawValue)")
        }
        do {
            // Disabled signal (default OFF) must be ignored entirely.
            let eOff = makeEngine([outcome(.notFound)])
            eOff.lockStateProvider = { true }
            eOff.handleMotionState(4)
            eOff.handleIMUSample(accel: SIMD3(0, 0, -1.4), gyro: SIMD3(0, 0, 0))
            eOff.handleAmbientLux(0.2)
            let stillIdle = await poll(eOff, until: { $0 == .warning }, timeout: 1)
            expect("Disabled sensor signals never trigger a check",
                   !stillIdle && eOff.state == .idle, "state=\(eOff.state.rawValue)")
        }
        do {
            // IMU jolt: |a| off gravity by >0.15g -> check.
            let eI = makeEngine([outcome(.notFound)])
            var sI = eI.settings; sI.warningSeconds = 30; sI.enabledSignals = [.imu]; eI.settings = sI
            eI.lockStateProvider = { true }
            eI.handleIMUSample(accel: SIMD3(0, 0, -1.4), gyro: SIMD3(0, 0, 0))
            let imuWarning = await poll(eI, until: { $0 == .warning }, timeout: 3)
            expect("IMU jolt while locked -> WARNING", imuWarning, "state=\(eI.state.rawValue)")
            eI.handleUnlock()
        }
        do {
            // ALS covered: lux collapses from lit to dark -> check.
            let eL = makeEngine([outcome(.notFound)])
            var sL = eL.settings; sL.warningSeconds = 30; sL.enabledSignals = [.light]; eL.settings = sL
            eL.lockStateProvider = { true }
            eL.handleAmbientLux(120)
            eL.handleAmbientLux(0.4)
            let lightWarning = await poll(eL, until: { $0 == .warning }, timeout: 3)
            expect("ALS light collapse while locked -> WARNING", lightWarning, "state=\(eL.state.rawValue)")
            eL.handleUnlock()
        }
        do {
            // ALS: a normal dimming (still lit) is not a trigger.
            let eL2 = makeEngine([outcome(.notFound)])
            var sL2 = eL2.settings; sL2.warningSeconds = 30; sL2.enabledSignals = [.light]; eL2.settings = sL2
            eL2.lockStateProvider = { true }
            eL2.handleAmbientLux(120)
            eL2.handleAmbientLux(25)
            let dim = await poll(eL2, until: { $0 == .warning }, timeout: 1)
            expect("ALS modest dimming does not check", !dim && eL2.state == .idle, "state=\(eL2.state.rawValue)")
        }

        // A22. CMIO observer: "another process has the input open" rule and
        // the Engine wiring (camera is not exposed by CMIO on this macOS).
        do {
            expect("CMIO rule: another process using the device is active",
                   CmioObserver.isActiveElsewhere(runningSomewhere: true, runningHere: false))
            expect("CMIO rule: Lidvero's own recording is not 'someone else'",
                   !CmioObserver.isActiveElsewhere(runningSomewhere: true, runningHere: true))
            expect("CMIO rule: an idle device is inactive",
                   !CmioObserver.isActiveElsewhere(runningSomewhere: false, runningHere: false))
        }
        do {
            let eC = makeEngine([outcome(.notFound)])
            var sC = eC.settings; sC.warningSeconds = 30; sC.enabledSignals = [.microphone]; eC.settings = sC
            eC.lockStateProvider = { true }
            eC.handleMicInUse(true)
            let micWarning = await poll(eC, until: { $0 == .warning }, timeout: 3)
            expect("Mic in use while locked -> WARNING", micWarning, "state=\(eC.state.rawValue)")
            eC.handleUnlock()
        }
        do {
            let eC2 = makeEngine([outcome(.notFound)])
            eC2.lockStateProvider = { true }
            eC2.handleMicInUse(true) // disabled by default -> ignored
            let idle = await poll(eC2, until: { $0 == .warning }, timeout: 1)
            expect("Disabled mic signal never checks", !idle && eC2.state == .idle, "state=\(eC2.state.rawValue)")
        }

        // A23. Dashboard sensor panel: the rows must state the truth.
        do {
            var s = LidveroSettings()
            s.enabledSignals = [.motion, .light]
            var state = Engine.SensorState()
            state.motionAvailable = true
            state.motionState = 1
            state.motionState = 4
            state.lightAvailable = false
            state.micInUse = nil
            state.cameraAvailable = false
            let rows = SensorPanelView.rows(from: state, settings: s)
            let motion = rows.first { $0.id == "motion" }
            let light = rows.first { $0.id == "light" }
            let mic = rows.first { $0.id == "mic" }
            let camera = rows.first { $0.id == "camera" }
            expect("Sensor rows: moving reads live, missing sensor says unavailable, disabled says off",
                   motion?.value == UICopy.Dashboard.sensorMoving
                       && light?.value == UICopy.Dashboard.sensorUnavailable
                       && mic?.value == UICopy.Dashboard.sensorOff
                       && camera?.value == UICopy.Dashboard.sensorOff,
                   "motion=\(motion?.value ?? "nil") light=\(light?.value ?? "nil") mic=\(mic?.value ?? "nil") camera=\(camera?.value ?? "nil")")
        }

        // A35. DEBUG control plane (Engine+Control): status dictionary shape
        // and verb routing with the gate OFF (selftest never sets env — the
        // handler's actions must still run; only the file write is gated).
        do {
            let eCtl = makeEngine([outcome(.found)])
            let dict = eCtl.controlStatusDictionary()
            let expectedKeys = ["state", "armed", "snoozed", "lastResult", "lastRSSI", "lastCheckAt",
                                "lidClosed", "lidAngle", "trigger", "telegramOffset", "enabledSignals",
                                "warningSeconds", "lidCloseAngleDegrees", "unlockPauseMinutes",
                                "alarmModeRaw", "timestamp", "lastVerb"]
            let missing = expectedKeys.filter { dict[$0] == nil }
            expect("A35 control status: all keys present, fresh engine IDLE",
                   missing.isEmpty && (dict["state"] as? String) == "IDLE"
                       && (dict["armed"] as? Bool) == false
                       && dict["lidAngle"] is NSNull
                       && (dict["timestamp"] as? String)?.isEmpty == false,
                   "missing=\(missing) state=\(dict["state"] ?? "nil")")
            expect("A35 control status: serializes to JSON",
                   (try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys])) != nil)
            eCtl.handleControlCommand("set:warning=9999")
            expect("A35 control set:warning=9999 clamps to 300",
                   eCtl.settings.warningSeconds == 300, "warning=\(eCtl.settings.warningSeconds)")
            eCtl.handleControlCommand("toggle:motion")
            let motionOn = eCtl.settings.enabledSignals.contains(.motion)
            eCtl.handleControlCommand("toggle:motion")
            expect("A35 control toggle:motion flips signal",
                   motionOn && !eCtl.settings.enabledSignals.contains(.motion),
                   "signals=\(eCtl.settings.enabledSignals.map(\.rawValue))")
            let unknownBefore = logEventCount("control_unknown_verb")
            let stateBefore = eCtl.state
            eCtl.handleControlCommand("bogusverb")
            expect("A35 control bogus verb: no state change, logged",
                   eCtl.state == stateBefore && logEventCount("control_unknown_verb") == unknownBefore + 1,
                   "state=\(eCtl.state.rawValue) unknowns=\(logEventCount("control_unknown_verb") - unknownBefore)")
        }

        // A37. Facts-with-ages (Turn 2): lastCheckDate set at every
        // lastCheckAt write; manual checks log check_result exactly once.
        do {
            for (label, result) in [("FOUND", CheckResult.found), ("NOT_FOUND", CheckResult.notFound), ("UNKNOWN", CheckResult.unknown)] {
                let e = makeEngine([outcome(result)])
                e.handleLidClosed()
                _ = await poll(e) { $0 == .idle }
                expect("A37 applyOutcome \(label) sets lastCheckDate",
                       e.lastCheckDate != nil && e.lastCheckAt != "never" && e.lastResult == label,
                       "date=\(String(describing: e.lastCheckDate)) result=\(e.lastResult)")
            }
            // testPageNow sets the date and logs once per manual check.
            let eManual = makeEngine([outcome(.found), outcome(.found)])
            let logBefore = logEventCount("check_result")
            for _ in 0..<2 {
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    eManual.testPageNow { _ in cont.resume() }
                }
            }
            let logDerived = eManual.computeRecentSummary()
            expect("A37 testPageNow sets lastCheckDate, logs check_result",
                   eManual.lastCheckDate != nil && logEventCount("check_result") == logBefore + 2,
                   "date=\(String(describing: eManual.lastCheckDate)) logDelta=\(logEventCount("check_result") - logBefore)")
            expect("A37 two manual checks counted once (no recentSummary double-count)",
                   eManual.recentSummary == logDerived,
                   "summary=\(eManual.recentSummary) logDerived=\(logDerived)")
            // Seed path: launch reuses the log's ISO date as lastCheckDate.
            let eSeed = makeEngine([])
            let seedBefore = Date().addingTimeInterval(-5)
            EventLog.log(event: "check_result", fields: ["result": "FOUND", "rssi": -50, "attempts": 1, "elapsed": 0.05, "detail": "seed-test"])
            eSeed.seedLastCheckFromLog()
            expect("A37 seed path sets lastCheckDate from log ISO ts",
                   eSeed.lastResult == "FOUND" && eSeed.lastCheckAt != "never"
                       && (eSeed.lastCheckDate.map { $0 >= seedBefore && $0 <= Date().addingTimeInterval(5) } ?? false),
                   "date=\(String(describing: eSeed.lastCheckDate)) result=\(eSeed.lastResult) at=\(eSeed.lastCheckAt)")
            // Wake-interrupted CHECKING sets the date on its UNKNOWN stamp.
            let slowW = SlowFake()
            let eWake = makeEngine([])
            eWake.detector = slowW
            eWake.handleLidClosed()
            _ = await poll(eWake, until: { $0 == .checking }, timeout: 3)
            eWake.handleWake()
            _ = await poll(eWake, until: { $0 == .idle }, timeout: 3)
            expect("A37 wake-interrupted sets lastCheckDate",
                   eWake.lastCheckDate != nil && eWake.lastResult == "UNKNOWN",
                   "date=\(String(describing: eWake.lastCheckDate)) result=\(eWake.lastResult)")
            _ = await waitSem(slowW.done, seconds: 3)
        }

        // A38. Weak-signal FOUND measurement (Turn 1 Phase 1, log-only):
        // rssi < -70 logs phone_found_weak; nil logs phone_found_unmeasured.
        do {
            let weakB = logEventCount("phone_found_weak")
            let unmeasB = logEventCount("phone_found_unmeasured")
            let eWeak = makeEngine([CheckOutcome(result: .found, rssi: -75, attempts: 1, elapsed: 0.05, detail: "fake")])
            eWeak.handleLidClosed()
            _ = await poll(eWeak) { $0 == .idle }
            expect("A38 FOUND rssi -75 logs phone_found_weak",
                   logEventCount("phone_found_weak") == weakB + 1 && logEventCount("phone_found_unmeasured") == unmeasB,
                   "weakDelta=\(logEventCount("phone_found_weak") - weakB)")
            let eStrong = makeEngine([outcome(.found)]) // rssi -50
            eStrong.handleLidClosed()
            _ = await poll(eStrong) { $0 == .idle }
            expect("A38 FOUND rssi -50 logs neither weak nor unmeasured",
                   logEventCount("phone_found_weak") == weakB + 1 && logEventCount("phone_found_unmeasured") == unmeasB,
                   "weakDelta=\(logEventCount("phone_found_weak") - weakB) unmeasDelta=\(logEventCount("phone_found_unmeasured") - unmeasB)")
            let eNilRssi = makeEngine([CheckOutcome(result: .found, rssi: nil, attempts: 1, elapsed: 0.05, detail: "fake")])
            eNilRssi.handleLidClosed()
            _ = await poll(eNilRssi) { $0 == .idle }
            expect("A38 FOUND rssi nil logs phone_found_unmeasured",
                   logEventCount("phone_found_unmeasured") == unmeasB + 1 && logEventCount("phone_found_weak") == weakB + 1,
                   "unmeasDelta=\(logEventCount("phone_found_unmeasured") - unmeasB)")
            // Manual path (testPageNow FOUND) shares noteFoundEvidence.
            let eManualWeak = makeEngine([CheckOutcome(result: .found, rssi: -80, attempts: 1, elapsed: 0.05, detail: "fake")])
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                eManualWeak.testPageNow { _ in cont.resume() }
            }
            expect("A38 testPageNow FOUND rssi -80 logs phone_found_weak",
                   logEventCount("phone_found_weak") == weakB + 2,
                   "weakDelta=\(logEventCount("phone_found_weak") - weakB)")
            let descW = LogEventMapper.describe(event: "phone_found_weak", fields: ["rssi": -75])
            let descU = LogEventMapper.describe(event: "phone_found_unmeasured", fields: [:])
            expect("A38 weak/unmeasured log sentences are plain system category",
                   descW.category == .system && descW.plainText.contains("-75")
                       && descU.category == .system && !descU.plainText.isEmpty,
                   "weak=\(descW.plainText) unmeasured=\(descU.plainText)")
        }

        // A39. Owner-ordered instant siren (2026-12-13): siren starts at
        // episode birth (before the verdict), FOUND stops it, NOT_FOUND /
        // UNKNOWN keep it running; pause + chime-only + setting-off exclusions.
        do {
            func instantEngine(_ script: [CheckOutcome]) -> Engine {
                let e = makeEngine(script)
                var s = e.settings
                s.instantSiren = true; s.alarmModeRaw = AlarmMode.siren.rawValue
                s.warningSeconds = 0; s.confirmBeforeSiren = false
                e.settings = s
                return e
            }
            func tweak(_ e: Engine, _ mutate: (inout LidveroSettings) -> Void) {
                var s = e.settings; mutate(&s); e.settings = s
            }
            do { // siren before verdict; NOT_FOUND (confirm off) keeps alarming
                let e = instantEngine([outcome(.notFound)])
                let chimeB = logEventCount("alarm_suppressed_chime_only")
                e.handleLidClosed()
                _ = await poll(e) { $0 == .alarming }
                _ = await poll(e, until: { _ in e.lastResult == "NOT_FOUND" }, timeout: 5)
                try? await Task.sleep(nanoseconds: 300_000_000)
                let lines = EventLog.recentLines(limit: 2000)
                let iIdx = lines.firstIndex { $0.contains("\"event\":\"siren_instant_started\"") }
                let cIdx = iIdx.flatMap { lines[$0...].firstIndex { $0.contains("\"event\":\"check_result\"") } }
                expect("A39 instant: siren before verdict, NOT_FOUND keeps alarming",
                       iIdx != nil && cIdx != nil && iIdx! < cIdx! && e.state == .alarming
                           && logEventCount("alarm_suppressed_chime_only") > chimeB,
                       "state=\(e.state.rawValue) instantIdx=\(String(describing: iIdx)) checkIdx=\(String(describing: cIdx)) chimeDelta=\(logEventCount("alarm_suppressed_chime_only") - chimeB)")
                e.handleUnlock()
            }
            do { // FOUND on the main check stops it
                let e = instantEngine([outcome(.found)])
                let startB = logEventCount("siren_instant_started")
                let stopB = logEventCount("siren_stopped_phone_found")
                e.handleLidClosed()
                let idle = await poll(e) { $0 == .idle }
                expect("A39 instant FOUND (main): started then stopped, idle",
                       idle && logEventCount("siren_instant_started") == startB + 1
                           && logEventCount("siren_stopped_phone_found") == stopB + 1 && e.lastResult == "FOUND",
                       "state=\(e.state.rawValue) started=\(logEventCount("siren_instant_started") - startB) stopped=\(logEventCount("siren_stopped_phone_found") - stopB)")
            }
            do { // FOUND on the confirm page stops it
                let e = instantEngine([outcome(.notFound), outcome(.found)])
                tweak(e) { $0.confirmBeforeSiren = true }
                let stopB = logEventCount("siren_stopped_phone_found")
                let confB = logEventCount("confirm_found")
                e.handleLidClosed()
                let idle = await poll(e) { $0 == .idle }
                expect("A39 instant confirm FOUND: siren stops at confirm",
                       idle && logEventCount("confirm_found") == confB + 1
                           && logEventCount("siren_stopped_phone_found") == stopB + 1,
                       "state=\(e.state.rawValue) confirm=\(logEventCount("confirm_found") - confB) stopped=\(logEventCount("siren_stopped_phone_found") - stopB)")
            }
            do { // UNKNOWN on the main check keeps it (owner override of T3, this mode only)
                let e = instantEngine([outcome(.unknown)])
                let keptB = logEventCount("siren_kept_unknown")
                e.handleLidClosed()
                let kept = await poll(e, until: { _ in logEventCount("siren_kept_unknown") > keptB }, timeout: 5)
                let keptAlarming = e.state == .alarming
                e.handleUnlock()
                expect("A39 instant UNKNOWN (main): siren kept, unlock ends it",
                       kept && keptAlarming && e.state == .idle && e.lastResult == "UNKNOWN",
                       "state=\(e.state.rawValue) keptAlarming=\(keptAlarming)")
            }
            do { // unlock pause excludes instant start (classic silent end)
                let e = instantEngine([outcome(.notFound)])
                var lockNow = true
                e.lockStateProvider = { lockNow }
                e.lidClosedProvider = { true }
                lockNow = false
                e.handleUnlock() // owner present -> 5 min pause starts
                lockNow = true
                let startB = logEventCount("siren_instant_started")
                let suppB = logEventCount("siren_suppressed_no_lid_close")
                e.handleLidClosed()
                let fired = await poll(e, until: { _ in logEventCount("siren_suppressed_no_lid_close") > suppB }, timeout: 5)
                expect("A39 instant excluded by unlock pause: no instant start, silent end",
                       fired && e.state == .idle && logEventCount("siren_instant_started") == startB,
                       "state=\(e.state.rawValue) instantDelta=\(logEventCount("siren_instant_started") - startB)")
            }
            do { // chime-only excludes instant start (classic warning path)
                let e = instantEngine([outcome(.notFound)])
                tweak(e) { $0.alarmModeRaw = AlarmMode.chimeOnly.rawValue }
                let startB = logEventCount("siren_instant_started")
                let warnB = logEventCount("warning_started")
                e.handleLidClosed()
                let idle = await poll(e) { $0 == .idle }
                expect("A39 instant excluded in chime-only: classic path, no instant start",
                       idle && logEventCount("warning_started") == warnB + 1
                           && logEventCount("siren_instant_started") == startB,
                       "state=\(e.state.rawValue) warnDelta=\(logEventCount("warning_started") - warnB)")
            }
            do { // setting OFF: classic grace-0 path (hermetic default), no instant start
                let e = makeEngine([outcome(.notFound)])
                tweak(e) { $0.alarmModeRaw = AlarmMode.siren.rawValue; $0.warningSeconds = 0; $0.confirmBeforeSiren = false }
                let startB = logEventCount("siren_instant_started")
                let chimeB = logEventCount("alarm_suppressed_chime_only")
                e.handleLidClosed()
                let fired = await poll(e, until: { _ in logEventCount("alarm_suppressed_chime_only") > chimeB }, timeout: 5)
                expect("A39 instant OFF: classic grace-0 path, no instant start",
                       fired && e.state == .idle && logEventCount("siren_instant_started") == startB,
                       "state=\(e.state.rawValue) instantDelta=\(logEventCount("siren_instant_started") - startB)")
            }
            do { // default ON + Telegram /set round-trip with stored on/off reply
                let e = makeEngine([])
                LidveroSettings.store.removeObject(forKey: "instantSiren")
                let defaultOn = LidveroSettings().instantSiren == true
                let reply0 = Notifier.parseSetCommand(["/set", "instantsiren", "0"]).flatMap { e.applySetCommand($0) }
                let offOK = e.settings.instantSiren == false && (reply0?.contains("off") ?? false)
                let reply1 = Notifier.parseSetCommand(["/set", "instantsiren", "1"]).flatMap { e.applySetCommand($0) }
                let onOK = e.settings.instantSiren == true && (reply1?.contains("on") ?? false)
                expect("A39 default ON + /set instantsiren 0|1 stored reply",
                       defaultOn && offOK && onOK,
                       "default=\(defaultOn) off=\(offOK) on=\(onOK) reply0=\(reply0 ?? "nil") reply1=\(reply1 ?? "nil")")
            }
        }

        // B4 (release honesty): an unverified sleep hold must not read as
        // armed. Pinned on the shared DisplayState chain (menu-bar word);
        // the dashboard pill mirrors the same order in UIDashboard but is
        // not instantiated here — doing so crashes selftest headless
        // (`setPreferredContentSize: must be invoked on main thread`).
        // dryRun engines are never pmset-armed, so the hold case also pins
        // the branch above the not-armed fallthrough.
        do {
            let e = makeEngine([outcome(.found)])
            e.handleRemoteCommand("/check")
            let seededB4 = await poll(e, until: { _ in e.lastResult == "FOUND" && e.state == .idle }, timeout: 3)
            let controlB4 = displayState(for: e)
            e.holdUnverifiedOverrideForTesting = true
            let holdB4 = displayState(for: e)
            expect("B4 displayState: unverified hold reads holdUnverified, not armed/notArmed",
                   seededB4 && controlB4 == .notArmed && holdB4 == .holdUnverified,
                   "control=\(controlB4) hold=\(holdB4) seeded=\(seededB4)")
            // Alarming stays above hold: an active incident still reads alarming.
            let eA = makeEngine([outcome(.notFound)])
            var sA = eA.settings
            sA.instantSiren = true; sA.alarmModeRaw = AlarmMode.siren.rawValue
            sA.warningSeconds = 0; sA.confirmBeforeSiren = false
            eA.settings = sA
            eA.holdUnverifiedOverrideForTesting = true
            eA.handleLidClosed()
            let alarmingB4 = await poll(eA, until: { _ in eA.state == .alarming }, timeout: 5)
            expect("B4 displayState: alarming wins over unverified hold",
                   alarmingB4 && displayState(for: eA) == .alarming,
                   "state=\(eA.state.rawValue) ds=\(displayState(for: eA))")
            eA.handleUnlock()
        }

        // A5. Cleanup idempotence / stale-ID: literal cleanup(episodeID:...) is private in
        // Engine.swift (no internal/testing seam), and every internal caller guards on the
        // current episodeID before calling it, so a second/stale call cannot be issued from
        // main.swift. SKIP rather than fake a PASS via a different (generation) guard path.
        print("SKIP  WaveA cleanup double-call same episodeID — seam missing: Engine.cleanup(episodeID:reason:destination:) is private (Engine.swift); need an internal/testing cleanup seam")
        print("SKIP  WaveA cleanup stale-ID during live episode — seam missing: Engine.cleanup(episodeID:reason:destination:) is private (Engine.swift); need an internal/testing cleanup seam exposing the stale-ID guard")

        print("SKIP  Battery-floor siren stop — manual/hardware test (§10)")
        print("SKIP  External display connected — hardware test (no external display attached now)")
        print("SKIP  Muted / headphones siren — hardware test on built-in speakers")
        print("SKIP  App killed mid-check / restart recovery — manual test (§10)")
        print(failures == 0 ? "SELFTEST: all simulated checks passed" : "SELFTEST: \(failures) FAILED")
        return failures == 0 ? 0 : 1
    }

    private static func selftest() -> Never {
        // No live-instance flock: the suite is fully hermetic (forced
        // suite, temp journal/log overrides, dryRun), so it may run
        // alongside the GUI app safely (audit M10 scopes the lock to
        // kernel-mutating commands: probe lid, install-hold).
        // Safe + hermetic: a dedicated domain that ALWAYS wins (over the DEBUG
        // LIDVERO_DEFAULTS_SUITE env var and the release default), wiped before
        // the first LidveroSettings access and again on exit, so the suite — and
        // the notify queue inside it — starts empty and stays empty.
        let domain = "com.lidvero.app.selftest"
        LidveroSettings.forcedSuiteName = domain
        UserDefaults.standard.removePersistentDomain(forName: domain)
        if UserDefaults(suiteName: domain)?.object(forKey: "snoozedUntil") != nil {
            fputs("SELFTEST ABORT: forced suite wipe failed\n", stderr); exit(1)
        }
        Task { @MainActor in
            let code = await runSelftest()
            UserDefaults.standard.removePersistentDomain(forName: domain)
            exit(code)
        }
        dispatchMain()
    }
}

// MARK: - App entry (AppKit menu-bar app; no SwiftUI macros under CLT)

final class AppDelegate: NSObject, NSApplicationDelegate {
    var engine: Engine!
    var ui: UIController!
    func applicationDidFinishLaunching(_ notification: Notification) {
        engine = Engine()
        engine.start()
        ui = UIController(engine: engine)
    }
    func applicationWillTerminate(_ notification: Notification) { engine?.shutdown() }
}

let cliArgs = Array(CommandLine.arguments.dropFirst())
if !cliArgs.isEmpty {
    CLI.run(cliArgs)
}
// GUI path only (CLI subcommands exit in CLI.run and never reach here):
// Single-instance lock, fd kept alive for the life of the process. Fails open:
// any lock error except a live holder logs and continues unlocked, so
// KeepAlive (SuccessfulExit=false) never sees a clean exit as protection down.
var instanceLockFD: Int32 = -1
let lockDir = NSHomeDirectory() + "/Library/Application Support/Lidvero"
try? FileManager.default.createDirectory(atPath: lockDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
let lockPath = lockDir + "/instance.lock" // not TMPDIR: macOS cleans it, swapping inodes under a live lock
instanceLockFD = Darwin.open(lockPath, Darwin.O_CREAT | Darwin.O_RDWR | Darwin.O_NOFOLLOW | Darwin.O_CLOEXEC, 0o600)
if instanceLockFD < 0 {
    let err = errno
    fputs("Lidvero instance lock open failed (errno \(err)); continuing unlocked\n", stderr)
} else {
    var st = stat()
    var trusted = fstat(instanceLockFD, &st) == 0
        && (st.st_mode & Darwin.S_IFMT) == Darwin.S_IFREG
        && st.st_uid == getuid()
    if trusted, (st.st_mode & 0o077) != 0 {
        // Repair mode on our held fd instead of failing open forever (audit S9#6).
        _ = fchmod(instanceLockFD, 0o600)
        trusted = fstat(instanceLockFD, &st) == 0 && (st.st_mode & 0o077) == 0
    }
    if !trusted {
        // A live holder is likelier than corruption: refuse a second instance.
        fputs("Lidvero instance lock untrusted; refusing second instance\n", stderr)
        exit(0)
    } else if flock(instanceLockFD, LOCK_EX | LOCK_NB) != 0 {
        let err = errno
        if err == EWOULDBLOCK {
            fputs("Lidvero already running\n", stderr)
            exit(0)
        }
        fputs("Lidvero instance lock failed (errno \(err)); continuing unlocked\n", stderr)
    }
}
// Also hold the pre-rename lock for this process's lifetime, so a still-running
// old GUI instance and this one can never coexist mid-upgrade (and old CLIs
// probing only the Lidvero path still see us). Fail-open like the primary lock;
// a live holder under the old path means refuse to start.
var legacyInstanceLockFD: Int32 = -1
let legacyLockDir = NSHomeDirectory() + "/Library/Application Support/Lidvero"
try? FileManager.default.createDirectory(atPath: legacyLockDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
let legacyLockPath = legacyLockDir + "/instance.lock"
legacyInstanceLockFD = Darwin.open(legacyLockPath, Darwin.O_CREAT | Darwin.O_RDWR | Darwin.O_NOFOLLOW | Darwin.O_CLOEXEC, 0o600)
if legacyInstanceLockFD >= 0, flock(legacyInstanceLockFD, LOCK_EX | LOCK_NB) != 0 {
    if errno == EWOULDBLOCK {
        fputs("Lidvero already running\n", stderr)
        exit(0)
    }
    fputs("Lidvero instance lock failed (errno \(errno)); continuing unlocked\n", stderr)
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
// SIGTERM/SIGINT/SIGHUP → orderly shutdown (restore audio/hold), then
// re-raise so launchd sees the original termination (audit S9#5).
var heldSignalSources: [DispatchSourceSignal] = []
for sig in [SIGTERM, SIGINT, SIGHUP] {
    signal(sig, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: sig, queue: .global())
    source.setEventHandler {
        Task { @MainActor in
            delegate.engine?.shutdown()
            signal(sig, SIG_DFL)
            raise(sig)
        }
    }
    source.resume()
    heldSignalSources.append(source)
}
app.run()
