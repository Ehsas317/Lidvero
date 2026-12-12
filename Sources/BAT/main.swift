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
        case "-h", "--help", "help":
            print("""
            BAT — Mac-only lid-triggered anti-theft alarm (see README.md)
              bat                                        run menu bar app
              bat probe <addr> [name|lid]                Gate A (20 pages) / Gate B (60 s lid test)
              bat enroll <addr>                          5 test pages; saves address if ≥4 answer
              bat selftest                               simulated state-machine tests (§10)
              bat status                                 armed / lid / phone / last check
              bat ssid                                   current Wi-Fi SSID/BSSID probe (spike)
            """)
            exit(0)
        default:
            fputs("unknown command '\(args.first ?? "")' — try: bat --help\n", stderr)
            exit(2)
        }
    }

    // MARK: Gate A/B probes (same logic as probe.swift, spec §9)

    private static func log(_ msg: String) { print(ISO8601DateFormatter().string(from: Date()), msg) }

    private static func probe(_ args: [String]) -> Never {
        guard args.count > 1, let phone = IOBluetoothDevice(addressString: args[1]) else {
            print("usage: bat probe <phone-bluetooth-address> [name|lid]"); exit(1)
        }
        let mode = args.count > 2 ? args[2] : "page"
        func check() -> Bool {
            if phone.isConnected() { log("FOUND (already connected; disconnect it for a fair test)"); return true }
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
            log("RESULT: \(hits)/20 found"); exit(0)
        }
        // Gate B
        let pm = IOPMFindPowerManagement(kIOMainPortDefault)
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        func setLidSleep(disabled: Bool) -> kern_return_t {
            var v: UInt64 = disabled ? 1 : 0
            return IOConnectCallScalarMethod(pm, 12, &v, 1, nil, nil)
        }
        func lidClosed() -> Bool {
            IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Bool == true
        }
        var sources: [DispatchSourceSignal] = []
        for sig in [SIGINT, SIGTERM, SIGHUP] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .global())
            src.setEventHandler { _ = setLidSleep(disabled: false); exit(1) }
            src.resume(); sources.append(src)
        }
        _ = sources
        let status = setLidSleep(disabled: true)
        guard status == KERN_SUCCESS else { log("Could not set the flag (code \(status)). Selector 12 failed — use the pmset disablesleep fallback."); exit(1) }
        log("Flag set. Unplug power and displays, then close the lid.")
        while !lidClosed() { Thread.sleep(forTimeInterval: 0.2) }
        log("LID CLOSED")
        Shell.run("/usr/bin/pmset", ["displaysleepnow"])
        for attempt in 1...3 { log("attempt \(attempt)"); if check() { break } }
        for second in 1...60 {
            log("awake \(second)s  lidClosed=\(lidClosed())")
            if second % 5 == 1 { Shell.run("/usr/bin/afplay", ["/System/Library/Sounds/Sosumi.aiff"]) }
            Thread.sleep(forTimeInterval: 1)
        }
        _ = setLidSleep(disabled: false)
        log("Done. Lid sleep restored. PASS = no time gaps above and you heard the sounds.")
        if lidClosed() { Shell.run("/usr/bin/pmset", ["sleepnow"]) }
        exit(0)
    }

    private static func enroll(_ args: [String]) -> Never {
        guard args.count > 1 else { print("usage: bat enroll <addr>"); exit(1) }
        var settings = BATSettings()
        let detector = BluetoothPageDetector()
        var found = 0
        for i in 1...5 {
            let out = detector.checkOnce(address: args[1], timeoutSlots: settings.pageTimeoutSlots, allowAlreadyConnected: false)
            print("trial \(i): \(out.result.rawValue) \(out.detail) (\(String(format: "%.2f", out.elapsed))s)")
            if out.result == .found { found += 1 }
            if i < 5 { Thread.sleep(forTimeInterval: 1) }
        }
        if found >= 4 {
            settings.phoneAddress = args[1]
            print("RESULT: accepted (\(found)/5) — saved to settings")
        } else {
            print("RESULT: rejected (\(found)/5) — need ≥4. Pair the phone, keep Bluetooth on, move closer.")
        }
        exit(found >= 4 ? 0 : 1)
    }

    private static func status() -> Never {
        let s = BATSettings()
        let lid = LidController()
        print("Phone added: \(s.phoneAddress.isEmpty ? "(not enrolled)" : s.phoneAddress)")
        print("lid:      \(lid.lidClosed() ? "closed" : "open")")
        print("Protection hold: \(!lid.clamshellCausesSleep() ? "applied" : "clear (registry — app must also be running)")")
        print("external: \(lid.hasExternalDisplay() ? "connected (checks skipped)" : "none")")
        print("mode:     \(s.alarmMode.rawValue)")
        exit(0)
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
        exit(0)
    }

    // MARK: Simulated state-machine tests (spec §10) — fake detector, no hardware touched

    @MainActor
    private static func runSelftest() async -> Int32 {
        var failures = 0
        func expect(_ name: String, _ cond: Bool, _ detail: String = "") {
            print("\(cond ? "PASS" : "FAIL")  \(name)\(detail.isEmpty ? "" : " — \(detail)")")
            if !cond { failures += 1 }
        }
        func outcome(_ r: CheckResult) -> CheckOutcome { .init(result: r, rssi: r == .found ? -50 : nil, attempts: 1, elapsed: 0.05, detail: "fake") }

        func makeEngine(_ script: [CheckOutcome]) -> Engine {
            let e = Engine(detector: FakeDetector(script), dryRun: true)
            var s = BATSettings()
            s.warningSeconds = 1; s.alarmSeconds = 1; s.retries = 1
            s.phoneAddress = "AA:BB:CC:DD:EE:FF"
            s.notifyMethodRaw = NotifyMethod.none.rawValue
            e.settings = s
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

        // 1. FOUND -> sleeps (dry-run: back to idle), no warning.
        let e1 = makeEngine([outcome(.found)])
        e1.handleLidClosed()
        expect("FOUND beside Mac, locked", await poll(e1) { $0 == .idle }, "state=\(e1.state.rawValue) result=\(e1.lastResult)")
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
        expect("UNKNOWN stays UNKNOWN (no siren)", await poll(e3) { $0 == .idle } && e3.lastResult == "UNKNOWN")

        // 4. Unlock during WARNING cancels.
        let e4 = makeEngine([outcome(.notFound)])
        e4.handleLidClosed()
        _ = await poll(e4) { $0 == .warning }
        e4.handleUnlock()
        expect("Unlock during warning cancels", e4.state == .idle)

        // 5. Lid reopened during CHECKING cancels; late result ignored.
        final class SlowFake: PhoneDetector, Sendable {
            func checkOnce(address: String, timeoutSlots: UInt16, allowAlreadyConnected: Bool) -> CheckOutcome {
                Thread.sleep(forTimeInterval: 0.8)
                return .init(result: .found, rssi: -40, attempts: 1, elapsed: 0.8, detail: "slow fake")
            }
            func checkWithRetries(address: String, retries: Int, timeoutSlots: UInt16, allowAlreadyConnected: Bool) -> CheckOutcome {
                checkOnce(address: address, timeoutSlots: timeoutSlots, allowAlreadyConnected: allowAlreadyConnected)
            }
        }
        let e5 = makeEngine([])
        e5.detector = SlowFake()
        e5.handleLidClosed()
        try? await Task.sleep(nanoseconds: 200_000_000)
        e5.handleLidOpened()
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        expect("Lid reopen cancels check, late result ignored", e5.state == .idle && e5.lastResult == "—", "state=\(e5.state.rawValue) result=\(e5.lastResult)")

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
        let e7 = makeEngine([])
        e7.detector = SlowFake()
        e7.handleLidClosed()
        try? await Task.sleep(nanoseconds: 200_000_000)
        e7.handleUnlock()
        let idleAfterUnlock = e7.state == .idle
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        expect("Unlock during check cancels, late result ignored", idleAfterUnlock && e7.state == .idle && e7.lastResult == "—", "state=\(e7.state.rawValue) result=\(e7.lastResult)")

        print("SKIP  Battery-floor siren stop — manual/hardware test (§10)")
        print("SKIP  Watchdog timeout during a hung page — manual test (would stall the suite)")
        print("SKIP  External display connected — hardware test (no external display attached now)")
        print("SKIP  Muted / headphones siren — hardware test on built-in speakers")
        print("SKIP  App killed mid-check / restart recovery — manual test (§10)")
        print(failures == 0 ? "SELFTEST: all simulated checks passed" : "SELFTEST: \(failures) FAILED")
        return failures == 0 ? 0 : 1
    }

    private static func selftest() -> Never {
        Task { @MainActor in exit(await runSelftest()) }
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
let lockDir = NSHomeDirectory() + "/Library/Application Support/BAT"
try? FileManager.default.createDirectory(atPath: lockDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
let lockPath = lockDir + "/instance.lock" // not TMPDIR: macOS cleans it, swapping inodes under a live lock
instanceLockFD = Darwin.open(lockPath, Darwin.O_CREAT | Darwin.O_RDWR | Darwin.O_NOFOLLOW | Darwin.O_CLOEXEC, 0o600)
if instanceLockFD < 0 {
    let err = errno
    fputs("BAT instance lock open failed (errno \(err)); continuing unlocked\n", stderr)
} else {
    var st = stat()
    let trusted = fstat(instanceLockFD, &st) == 0
        && (st.st_mode & Darwin.S_IFMT) == Darwin.S_IFREG
        && st.st_uid == getuid()
        && (st.st_mode & 0o077) == 0
    if !trusted {
        // Keep fd open and never unlink a file we cannot trust; a duplicate
        // risk beats silently running without protection. Proceed unlocked.
        fputs("BAT instance lock untrusted; continuing unlocked\n", stderr)
    } else if flock(instanceLockFD, LOCK_EX | LOCK_NB) != 0 {
        let err = errno
        if err == EWOULDBLOCK {
            fputs("BAT already running\n", stderr)
            exit(0)
        }
        fputs("BAT instance lock failed (errno \(err)); continuing unlocked\n", stderr)
    }
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
