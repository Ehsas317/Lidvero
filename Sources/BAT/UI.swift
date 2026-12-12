import AppKit
import QuartzCore
import Security
import ServiceManagement

private func humanResult(_ raw: String) -> String {
    switch raw {
    case "FOUND": return "Phone found"
    case "NOT_FOUND": return "Phone not found"
    case "UNKNOWN": return "Couldn't check"
    default: return raw
    }
}

private func isValidBluetoothAddress(_ raw: String) -> Bool {
    let separators = CharacterSet(charactersIn: ":-").union(.whitespacesAndNewlines)
    let cleaned = raw.components(separatedBy: separators).joined()
    let hexDigits = "0123456789abcdefABCDEF"
    return cleaned.count == 12 && cleaned.allSatisfy { hexDigits.contains($0) }
}

private let shieldImage = NSImage(systemSymbolName: "shield", accessibilityDescription: "BAT") ?? NSImage()
private let shieldFillImage = NSImage(systemSymbolName: "shield.fill", accessibilityDescription: "BAT") ?? NSImage()

private func postAnnouncement(_ message: String) {
    NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                         userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high])
}

/// One priority chain for every status surface (pill, status line, menu-bar
/// tint/label, shield fill, setup hint). First match wins; honest states
/// (empty address, never checked, UNKNOWN) never fall through to ARMED.
private enum DisplayState {
    case alarming, warning, snoozed, notEnrolled, neverChecked, unknown, screenLock, notArmed, armedChime, armedSiren
}

@MainActor
private func displayState(for engine: Engine) -> DisplayState {
    if engine.state == .alarming { return .alarming }
    if engine.state == .warning { return .warning }
    if engine.snoozed { return .snoozed }
    if engine.settings.phoneAddress.isEmpty { return .notEnrolled }
    if engine.lastCheckAt == "never" || engine.lastResult == "—" { return .neverChecked }
    if engine.lastResult == "UNKNOWN" { return .unknown }
    if !engine.screenLockImmediate { return .screenLock }
    if !engine.armed { return .notArmed }
    return engine.settings.alarmMode == .chimeOnly ? .armedChime : .armedSiren
}

@MainActor
private func snoozedUntilText(for engine: Engine) -> String {
    guard let until = engine.settings.snoozedUntil else { return "" }
    let f = DateFormatter()
    f.dateStyle = .none
    f.timeStyle = .short
    return f.string(from: until)
}

/// Apple-style motion (WWDC24 spring contexts; easings.net easeOutQuint):
/// short, interruptible, and disabled entirely under Reduce Motion.
private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

private func fadeInChanged(_ field: NSTextField) {
    guard !reduceMotion else { return }
    field.alphaValue = 0.55
    NSAnimationContext.runAnimationGroup({ ctx in
        ctx.duration = 0.25
        ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
        field.animator().alphaValue = 1
    })
}

private func statusTintColor(for ds: DisplayState) -> NSColor? {
    switch ds {
    case .alarming: return .systemRed
    case .warning, .snoozed, .notEnrolled, .neverChecked, .unknown, .screenLock, .notArmed:
        return .systemOrange
    case .armedChime, .armedSiren:
        return nil
    }
}

private func shieldIsFilled(_ ds: DisplayState, armed: Bool) -> Bool {
    ds == .armedChime || ds == .armedSiren
        || ((ds == .screenLock || ds == .alarming || ds == .warning) && armed)
}

// AppKit menu-bar UI (spec §7). No SwiftUI: the Command Line Tools SwiftPM
// toolchain has no SwiftUI macro plugin, so @State/@ObservedObject cannot
// compile here. AppKit needs no macros.

@MainActor
final class UIController: NSObject {
    let engine: Engine
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private var dashboard: DashboardViewController!
    private var settingsWindow: SettingsWindowController?
    private var logWindow: LogWindowController?
    private var lastTestResult: String?
    private var lastAnnouncedState: EngineState?
    private var lastAnnouncedArmed: Bool?
    private var lastAnnouncedSnoozed: Bool?
    private var currentShieldName = "shield"

    init(engine: Engine) {
        self.engine = engine
        super.init()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = shieldImage
            button.imagePosition = .imageLeading
            button.title = "BAT"
            button.toolTip = "BAT — click for dashboard, right-click for menu"
            button.target = self
            button.action = #selector(togglePopover)
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        }
        dashboard = DashboardViewController(
            engine: engine,
            onSettings: { [weak self] in self?.openSettings() },
            onLog: { [weak self] in self?.openLog(); self?.popover.performClose(nil) },
            onTestResult: { [weak self] s in self?.lastTestResult = s }
        )
        popover.contentViewController = dashboard
        popover.behavior = .transient
        engine.onChange = { [weak self] in self?.refresh() }
        refresh()
    }

    private func refresh() {
        if engine.state != lastAnnouncedState {
            switch engine.state {
            case .warning: postAnnouncement("BAT warning — phone did not answer. Unlock to cancel.")
            case .alarming: postAnnouncement("BAT alarming — unlock the Mac to stop.")
            default: break
            }
            lastAnnouncedState = engine.state
        }
        let ds = displayState(for: engine)
        // Arm/snooze/disarm transitions only (edge-triggered; first refresh records silently).
        let armedNow = engine.armed
        let snoozedNow = engine.snoozed
        if let prevArmed = lastAnnouncedArmed, let prevSnoozed = lastAnnouncedSnoozed,
           prevArmed != armedNow || prevSnoozed != snoozedNow {
            if snoozedNow && !prevSnoozed {
                postAnnouncement("BAT snoozed until \(snoozedUntilText(for: engine)) — protection off")
            } else if prevSnoozed && !snoozedNow {
                postAnnouncement(armedNow ? "BAT snooze ended — protection on" : "BAT snooze cleared — protection off")
            } else if armedNow {
                postAnnouncement("BAT armed — watching your phone")
            } else {
                postAnnouncement("BAT protection off")
            }
        }
        lastAnnouncedArmed = armedNow
        lastAnnouncedSnoozed = snoozedNow
        let name = shieldIsFilled(ds, armed: armedNow) ? "shield.fill" : "shield"
        if name != currentShieldName {
            currentShieldName = name
            statusItem.button?.image = name == "shield.fill" ? shieldFillImage : shieldImage
        }
        statusItem.button?.contentTintColor = statusTintColor(for: ds)
        let a11y: String
        if ds == .alarming { a11y = "BAT, alarming" }
        else if ds == .warning { a11y = "BAT, warning" }
        else if ds == .snoozed { a11y = "BAT, snoozed until \(snoozedUntilText(for: engine))" }
        else if ds == .notEnrolled { a11y = "BAT, not enrolled" }
        else if ds == .neverChecked { a11y = "BAT, not verified yet" }
        else if ds == .unknown { a11y = "BAT, couldn't check phone" }
        else if ds == .screenLock { a11y = "BAT, screen lock not immediate" }
        else if ds == .notArmed { a11y = "BAT, not armed" }
        else { a11y = "BAT, armed and watching" }
        statusItem.button?.setAccessibilityLabel(a11y)
        dashboard.externalTestResult = lastTestResult
        dashboard.refresh()
    }

    @objc private func togglePopover() {
        guard let button = statusItem.button else { return }
        if NSApp.currentEvent?.type == .rightMouseDown {
            showContextMenu()
            return
        }
        if popover.isShown { popover.performClose(nil) }
        else { popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY) }
    }

    private func showContextMenu() {
        let menu = NSMenu()
        let enrolled = !engine.settings.phoneAddress.isEmpty
        let statusTitle = !enrolled ? "Not enrolled — open Settings to enroll" : (engine.armed ? "Armed — watching" : "Not armed")
        menu.addItem(withTitle: statusTitle, action: nil, keyEquivalent: "").isEnabled = false
        if !enrolled {
            menu.addItem(withTitle: "Enroll phone…", action: #selector(openSettings), keyEquivalent: "").target = self
        }
        menu.addItem(withTitle: engine.armed ? "Turn protection off" : "Turn protection on", action: #selector(toggleArm), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Test page", action: #selector(testPage), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Log…", action: #selector(openLog), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit BAT", action: #selector(quit), keyEquivalent: "").target = self
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: 0), in: statusItem.button)
    }

    @objc private func toggleArm() { engine.armed ? engine.disarmNow() : engine.armNow(); refresh() }
    @objc private func testPage() {
        lastTestResult = "paging…"
        dashboard.externalTestResult = "paging…"
        dashboard.refresh()
        engine.testPageNow { out in
            let s = "\(humanResult(out.result.rawValue)) — \(out.detail) (\(String(format: "%.1f", out.elapsed))s)"
            self.lastTestResult = s
            self.dashboard.externalTestResult = s
            postAnnouncement(s)
            self.refresh()
        }
    }
    @objc private func openSettings() {
        if settingsWindow == nil { settingsWindow = SettingsWindowController(engine: engine) }
        settingsWindow?.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    @objc private func openLog() {
        if logWindow == nil { logWindow = LogWindowController() }
        logWindow?.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    @objc private func quit() { engine.shutdown(); NSApp.terminate(nil) }
}

// MARK: - Dashboard popover

@MainActor
final class DashboardViewController: NSViewController {
    private let engine: Engine
    private let onSettings: () -> Void
    private let onLog: () -> Void
    private let onTestResult: (String) -> Void
    private var labels: [String: NSTextField] = [:]
    private var resultLabel: NSTextField!
    private var pill: NSTextField!
    private var hintLabel: NSTextField!
    private var statusLabel: NSTextField!
    private var shieldIcon: NSImageView!
    private var testButton: NSButton!
    private var armButton: NSButton!
    private var panicButton: NSButton!
    private var snoozeButton: NSButton!
    private var testNotifyButton: NSButton!
    private var currentShieldName = "shield.fill"
    private var currentPillFill: NSColor?
    var externalTestResult: String?

    private func setLabel(_ id: String, _ key: String, _ value: String) {
        guard let f = labels[id], f.stringValue != value else { return }
        f.stringValue = value
        fadeInChanged(f)
        f.setAccessibilityLabel("\(key): \(value)")
    }
    private func setText(_ field: NSTextField?, _ value: String) {
        guard let field, field.stringValue != value else { return }
        field.stringValue = value
        fadeInChanged(field)
    }

    init(engine: Engine, onSettings: @escaping () -> Void, onLog: @escaping () -> Void, onTestResult: @escaping (String) -> Void) {
        self.engine = engine
        self.onSettings = onSettings
        self.onLog = onLog
        self.onTestResult = onTestResult
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 458))
        var y: CGFloat = 430
        func sep(_ y: CGFloat) {
            let b = NSBox(frame: NSRect(x: 14, y: y, width: 312, height: 1))
            b.boxType = .separator
            view.addSubview(b)
        }
        shieldIcon = NSImageView(image: shieldFillImage)
        shieldIcon.frame = NSRect(x: 14, y: y - 5, width: 22, height: 22)
        shieldIcon.wantsLayer = true
        shieldIcon.contentTintColor = .labelColor
        view.addSubview(shieldIcon)
        let title = NSTextField(labelWithString: "BAT")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.frame = NSRect(x: 42, y: y, width: 180, height: 20)
        view.addSubview(title)
        pill = NSTextField(labelWithString: "NOT ARMED")
        pill.isBezeled = true; pill.isEditable = false; pill.isSelectable = false
        pill.drawsBackground = true
        pill.font = .systemFont(ofSize: 11, weight: .bold); pill.alignment = .center
        pill.frame = NSRect(x: 242, y: y, width: 84, height: 20)
        pill.wantsLayer = true
        pill.layer?.cornerRadius = 10
        pill.layer?.masksToBounds = true
        view.addSubview(pill)
        statusLabel = NSTextField(wrappingLabelWithString: "")
        statusLabel.font = .systemFont(ofSize: 12, weight: .medium)
        statusLabel.frame = NSRect(x: 14, y: y - 40, width: 312, height: 34)
        view.addSubview(statusLabel); y -= 48
        sep(y); y -= 14

        func row(_ key: String, _ id: String) {
            let k = NSTextField(labelWithString: key)
            k.font = .systemFont(ofSize: 12); k.textColor = .secondaryLabelColor
            k.frame = NSRect(x: 14, y: y, width: 130, height: 16)
            let v = NSTextField(labelWithString: "—")
            v.font = .systemFont(ofSize: 12, weight: .medium); v.alignment = .right
            v.setAccessibilityLabel("\(key): —")
            v.frame = NSRect(x: 150, y: y, width: 176, height: 16)
            view.addSubview(k); view.addSubview(v)
            labels[id] = v
            y -= 21
        }
        for (k, id) in [("State", "state"), ("Lid", "lid"), ("Phone", "phone")] { row(k, id) }
        y -= 4; sep(y); y -= 14
        for (k, id) in [("Last check", "lastCheck"), ("Result", "result"), ("RSSI", "rssi")] { row(k, id) }
        y -= 4; sep(y); y -= 14
        for (k, id) in [("Last alarm", "lastAlarm"), ("Notification", "notify"), ("Mode", "mode")] { row(k, id) }
        y -= 6

        hintLabel = NSTextField(wrappingLabelWithString: "Setup: pair your phone (Bluetooth), then Settings → Enroll. Run the probe gates before enabling the siren — see README.")
        hintLabel.font = .systemFont(ofSize: 11); hintLabel.textColor = .secondaryLabelColor
        hintLabel.frame = NSRect(x: 14, y: y - 26, width: 312, height: 42)
        view.addSubview(hintLabel); y -= 50

        resultLabel = NSTextField(labelWithString: "")
        resultLabel.font = .systemFont(ofSize: 11); resultLabel.textColor = .secondaryLabelColor
        resultLabel.frame = NSRect(x: 14, y: y, width: 312, height: 16)
        view.addSubview(resultLabel); y -= 30

        func button(_ title: String, _ x: CGFloat, _ w: CGFloat, action: Selector) -> NSButton {
            let b = NSButton(title: title, target: self, action: action)
            b.bezelStyle = .rounded
            b.frame = NSRect(x: x, y: y, width: w, height: 26)
            view.addSubview(b)
            return b
        }
        testButton = button("Test page", 14, 92, action: #selector(testPage))
        _ = button("Settings…", 112, 84, action: #selector(openSettings))
        _ = button("Log…", 202, 64, action: #selector(openLog))
        _ = button("Quit", 272, 54, action: #selector(quit))
        y -= 32
        armButton = button("Turn protection on", 14, 116, action: #selector(toggleArm))
        panicButton = button("Sound alarm", 134, 66, action: #selector(panic))
        snoozeButton = button("Snooze", 204, 54, action: #selector(snooze))
        testNotifyButton = button("Test notify", 262, 64, action: #selector(testNotify))
        for b in [armButton!, panicButton!, snoozeButton!, testNotifyButton!] { b.font = .systemFont(ofSize: 11) }
        self.view = view
        refresh()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(armButton)
        // Subtle entrance: spring scale + fade (presentation-only; model
        // values untouched so refresh() state is never affected).
        guard !reduceMotion else { return }
        view.wantsLayer = true
        guard let layer = view.layer else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.55; fade.toValue = 1.0; fade.duration = 0.18
        let spring = CASpringAnimation(keyPath: "transform.scale")
        spring.fromValue = 0.97; spring.toValue = 1.0
        spring.mass = 1; spring.stiffness = 180; spring.damping = 18
        spring.initialVelocity = 0; spring.duration = spring.settlingDuration
        let group = CAAnimationGroup()
        group.animations = [fade, spring]
        group.duration = max(fade.duration, spring.duration)
        layer.add(group, forKey: "dashboardAppear")
    }

    func refresh() {
        guard isViewLoaded else { return }
        let enrolled = !engine.settings.phoneAddress.isEmpty
        let stateText: String
        switch engine.state {
        case .idle: stateText = "Watching"
        case .checking: stateText = "Checking phone…"
        case .warning: stateText = "Unlock to cancel"
        case .alarming: stateText = "Unlock to stop"
        case .recovering: stateText = "Recovering…"
        }
        setLabel("state", "State", stateText)
        setLabel("lid", "Lid", engine.lidClosedNow ? "closed" : "open")
        setLabel("phone", "Phone", enrolled ? "Enrolled" : "not enrolled")
        labels["phone"]?.textColor = .labelColor
        setLabel("lastCheck", "Last check", engine.lastCheckAt)
        setLabel("result", "Result", humanResult(engine.lastResult))
        let rssi = engine.lastRSSI.trimmingCharacters(in: .whitespaces)
        setLabel("rssi", "RSSI", Int(rssi) != nil ? "\(rssi) dBm" : engine.lastRSSI)
        setLabel("lastAlarm", "Last alarm", engine.lastAlarmAt == "never" ? "—" : engine.lastAlarmAt)
        setLabel("notify", "Notification", engine.settings.notifyMethod == .none ? "Off" : engine.notifyStatus)
        setLabel("mode", "Mode", engine.settings.alarmMode.rawValue)
        if let externalTestResult { setText(resultLabel, externalTestResult) }
        else if resultLabel.stringValue.isEmpty { setText(resultLabel, engine.recentSummary) }
        // One displayState chain drives status line, pill, shield fill/tint and hint.
        // Words always carry the meaning, so status/phone text is labelColor in every state.
        let ds = displayState(for: engine)
        statusLabel.textColor = .labelColor
        let statusText: String
        switch ds {
        case .alarming:
            statusText = "ALARMING — unlock the Mac to stop"
        case .warning:
            statusText = engine.lastResult == "UNKNOWN"
                ? "Warning — couldn't check phone. Unlock to cancel."
                : "Warning — phone not found nearby. Unlock to cancel."
        case .snoozed:
            let until = snoozedUntilText(for: engine)
            statusText = until.isEmpty ? "Snoozed — protection off" : "Snoozed until \(until) — protection off"
        case .notEnrolled:
            statusText = "Set up phone — enroll your phone in Settings"
        case .neverChecked:
            statusText = "Not verified yet — tap Test page with your phone nearby"
        case .unknown:
            statusText = "Couldn't check phone — turn Bluetooth on, pair, then tap Test page"
        case .screenLock:
            statusText = "Screen lock is not immediate — set Require password: Immediately in System Settings"
        case .notArmed:
            statusText = "Not armed — protection is off"
        case .armedChime:
            statusText = "Protected — chime only (no siren yet)"
        case .armedSiren:
            statusText = "Protected — siren on"
        }
        setText(statusLabel, statusText)
        let pillText: String
        let pillFill: NSColor
        switch ds {
        case .alarming: pillText = "ALARMING"; pillFill = .systemRed
        case .warning: pillText = "WARNING"; pillFill = .systemOrange
        case .snoozed: pillText = "SNOOZED"; pillFill = .systemGray
        case .notEnrolled: pillText = "SET UP"; pillFill = .systemOrange
        case .neverChecked: pillText = "UNVERIFIED"; pillFill = .systemOrange
        case .unknown: pillText = "UNKNOWN"; pillFill = .systemOrange
        case .screenLock: pillText = engine.armed ? "ARMED" : "NOT ARMED"; pillFill = .systemOrange
        case .notArmed: pillText = "NOT ARMED"; pillFill = .systemGray
        case .armedChime, .armedSiren: pillText = "ARMED"; pillFill = .systemGreen
        }
        setText(pill, pillText)
        if currentPillFill != pillFill {
            let oldFill = currentPillFill
            currentPillFill = pillFill
            if let layer = pill?.layer, let oldFill, !reduceMotion {
                let anim = CABasicAnimation(keyPath: "backgroundColor")
                anim.fromValue = oldFill.cgColor; anim.toValue = pillFill.cgColor
                anim.duration = 0.3
                layer.add(anim, forKey: "pillFill")
            }
            pill?.backgroundColor = pillFill
        }
        pill?.textColor = .labelColor
        let shieldName = shieldIsFilled(ds, armed: engine.armed) ? "shield.fill" : "shield"
        if shieldName != currentShieldName {
            currentShieldName = shieldName
            shieldIcon.image = shieldName == "shield.fill" ? shieldFillImage : shieldImage
            if !reduceMotion, let layer = shieldIcon.layer {
                let spring = CASpringAnimation(keyPath: "transform.scale")
                spring.fromValue = 0.82; spring.toValue = 1.0
                spring.mass = 1; spring.stiffness = 180; spring.damping = 14
                spring.initialVelocity = 0; spring.duration = spring.settlingDuration
                layer.add(spring, forKey: "shieldPop")
            }
        }
        shieldIcon.contentTintColor = statusTintColor(for: ds) ?? .labelColor
        hintLabel?.isHidden = enrolled && ds != .neverChecked && ds != .unknown
        let armTitle = engine.snoozed ? "Snoozed — tap to arm" : (engine.armed ? "Turn protection off" : "Turn protection on")
        if armButton.title != armTitle { armButton.title = armTitle }
    }

    @objc private func testPage() {
        testButton.isEnabled = false
        resultLabel.stringValue = "paging…"
        externalTestResult = "paging…"
        onTestResult("paging…")
        engine.testPageNow { out in
            let s = "\(humanResult(out.result.rawValue)) — \(out.detail) (\(String(format: "%.1f", out.elapsed))s)"
            self.resultLabel.stringValue = s
            self.externalTestResult = s
            self.testButton.isEnabled = true
            self.onTestResult(s)
            postAnnouncement(s)
        }
    }
    @objc private func toggleArm() {
        if engine.armed && !engine.snoozed { engine.disarmNow() } else { engine.armNow() }
        refresh()
    }
    @objc private func panic() { engine.panicNow() }
    @objc private func snooze() { engine.snooze(minutes: 60) }
    @objc private func testNotify() {
        testNotifyButton.isEnabled = false
        resultLabel.stringValue = "sending test notification…"
        externalTestResult = resultLabel.stringValue
        engine.sendTestNotification { ok, msg in
            self.resultLabel.stringValue = msg
            self.externalTestResult = msg
            self.testNotifyButton.isEnabled = true
            self.onTestResult(msg)
            postAnnouncement(msg)
            _ = ok
        }
    }
    @objc private func openSettings() { onSettings() }
    @objc private func openLog() { onLog() }
    @objc private func quit() { engine.shutdown(); NSApp.terminate(nil) }
}

// MARK: - Settings window

@MainActor
final class SettingsWindowController: NSWindowController {
    private let engine: Engine
    private var addressField: NSTextField!
    private var enrollButton: NSButton!
    private var enrollLabel: NSTextField!
    private var errorLabel: NSTextField!
    private var guidanceLabel: NSTextField!
    private var modePopup: NSPopUpButton!
    private var unknownToggle: NSButton!
    private var openToggle: NSButton!
    private var loginToggle: NSButton!
    private var confirmToggle: NSButton!
    private var powerToggle: NSButton!
    private var idleGuardField: NSTextField!
    private var retriesField: NSTextField!
    private var timeoutField: NSTextField!
    private var warningField: NSTextField!
    private var alarmField: NSTextField!
    private var batteryField: NSTextField!
    private var notifyPopup: NSPopUpButton!
    private var ntfyServerField: NSTextField!
    private var ntfyTopicField: NSSecureTextField!
    private var ntfyGenerateButton: NSButton!
    private var smtpUserField: NSTextField!
    private var smtpToField: NSTextField!
    private var smtpHostField: NSTextField!
    private var smtpPortField: NSTextField!
    private var passwordField: NSSecureTextField!
    private var telegramTokenField: NSSecureTextField!
    private var telegramChatIDField: NSTextField!
    private var telegramTokenLabel: NSTextField!
    private var telegramChatIDLabel: NSTextField!

    init(engine: Engine) {
        self.engine = engine
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 470, height: 982),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "BAT Settings"
        window.minSize = NSSize(width: 470, height: 520)
        window.center()
        super.init(window: window)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 470, height: 982))
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.scrollerStyle = .overlay
        scroll.autoresizingMask = [.width, .height]
        scroll.documentView = buildView()
        window.contentView = scroll
        window.initialFirstResponder = addressField
        loadValues()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func field(_ ph: String, y: CGFloat, w: CGFloat = 420, x: CGFloat = 25) -> NSTextField {
        let f = NSTextField(string: "")
        f.placeholderString = ph
        if !ph.isEmpty { f.setAccessibilityLabel(ph) }
        f.frame = NSRect(x: x, y: y, width: w, height: 24)
        return f
    }
    private func intFormatter() -> NumberFormatter {
        let f = NumberFormatter()
        f.numberStyle = .none
        f.allowsFloats = false
        return f
    }
    private func label(_ s: String, y: CGFloat, bold: Bool = false, small: Bool = false, w: CGFloat = 420) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.font = bold ? .systemFont(ofSize: 13, weight: .semibold) : .systemFont(ofSize: small ? 11 : 12)
        if small { l.textColor = .secondaryLabelColor }
        l.frame = NSRect(x: 25, y: y, width: w, height: 18)
        return l
    }

    private func buildView() -> NSView {
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 470, height: 982))
        var y: CGFloat = 942
        func add(_ view: NSView) { v.addSubview(view) }
        func sep(_ y: CGFloat) {
            let b = NSBox(frame: NSRect(x: 25, y: y, width: 420, height: 1))
            b.boxType = .separator; add(b)
        }
        add(label("Phone enrollment", y: y, bold: true)); y -= 26
        addressField = field("Bluetooth address (aa-bb-cc-dd-ee-ff)", y: y, w: 290)
        addressField.target = self; addressField.action = #selector(enroll); add(addressField)
        enrollButton = NSButton(title: "Enroll phone", target: self, action: #selector(enroll))
        enrollButton.bezelStyle = .rounded; enrollButton.frame = NSRect(x: 322, y: y, width: 123, height: 24); add(enrollButton); y -= 24
        enrollLabel = label("", y: y, small: true); add(enrollLabel); y -= 18
        add(label("Pair first: Settings → About phone → Status information.", y: y, small: true)); y -= 20
        add(label("Enrolling applies immediately; other settings apply on Save.", y: y, small: true)); y -= 20

        sep(y + 19)
        add(label("Protection", y: y, bold: true)); y -= 24
        add(label("Alarm mode", y: y, small: true)); y -= 26
        modePopup = NSPopUpButton(frame: NSRect(x: 25, y: y, width: 280, height: 26), pullsDown: false)
        modePopup.addItems(withTitles: AlarmMode.allCases.map(\.rawValue)); modePopup.setAccessibilityLabel("Alarm mode"); add(modePopup); y -= 28
        unknownToggle = NSButton(checkboxWithTitle: "Siren also on UNKNOWN (Bluetooth problem — default: chime only)", target: nil, action: nil)
        unknownToggle.frame = NSRect(x: 25, y: y, width: 420, height: 20); add(unknownToggle); y -= 22
        openToggle = NSButton(checkboxWithTitle: "Also check on lid open", target: nil, action: nil)
        openToggle.frame = NSRect(x: 25, y: y, width: 420, height: 20); add(openToggle); y -= 22
        loginToggle = NSButton(checkboxWithTitle: "Launch at login", target: nil, action: nil)
        loginToggle.frame = NSRect(x: 25, y: y, width: 420, height: 20); add(loginToggle); y -= 24
        confirmToggle = NSButton(checkboxWithTitle: "Confirm phone again before siren", target: nil, action: nil)
        confirmToggle.frame = NSRect(x: 25, y: y, width: 420, height: 20); add(confirmToggle); y -= 22
        powerToggle = NSButton(checkboxWithTitle: "Check when power is unplugged", target: nil, action: nil)
        powerToggle.frame = NSRect(x: 25, y: y, width: 420, height: 20); add(powerToggle); y -= 24
        func numRow(_ title: String, y: CGFloat) -> NSTextField {
            add(label(title, y: y + 2, w: 330))
            let f = field("", y: y, w: 70, x: 370); f.formatter = intFormatter(); f.setAccessibilityLabel(title); add(f)
            return f
        }
        retriesField = numRow("Page retries (1–5)", y: y); y -= 26
        timeoutField = numRow("Page timeout, seconds", y: y); y -= 26
        warningField = numRow("Warning chime before siren, seconds", y: y); y -= 26
        alarmField = numRow("Max siren duration, seconds", y: y); y -= 26
        batteryField = numRow("Stop siren below battery, %", y: y); y -= 26
        idleGuardField = numRow("Idle guard minutes (0 = off)", y: y); y -= 26

        sep(y + 22)
        add(label("Phone notification", y: y, bold: true)); y -= 24
        add(label("Notification method", y: y, small: true)); y -= 26
        notifyPopup = NSPopUpButton(frame: NSRect(x: 25, y: y, width: 220, height: 26), pullsDown: false)
        notifyPopup.addItems(withTitles: NotifyMethod.allCases.map(\.rawValue))
        notifyPopup.target = self; notifyPopup.action = #selector(notifyChanged); notifyPopup.setAccessibilityLabel("Notification method"); add(notifyPopup); y -= 30
        guidanceLabel = NSTextField(wrappingLabelWithString: "")
        guidanceLabel.font = .systemFont(ofSize: 11); guidanceLabel.textColor = .secondaryLabelColor
        y -= 12 // taller frame extends downward, keeping the top (below the popup) fixed
        guidanceLabel.frame = NSRect(x: 25, y: y, width: 420, height: 44); add(guidanceLabel); y -= 34
        ntfyServerField = field("ntfy server (https://ntfy.sh)", y: y); add(ntfyServerField); y -= 26
        ntfyTopicField = NSSecureTextField(string: "")
        ntfyTopicField.placeholderString = "Long random topic (32+ chars)"
        ntfyTopicField.setAccessibilityLabel("ntfy topic")
        ntfyTopicField.frame = NSRect(x: 25, y: y, width: 332, height: 24); add(ntfyTopicField)
        ntfyGenerateButton = NSButton(title: "Generate", target: self, action: #selector(generateNtfyTopic))
        ntfyGenerateButton.bezelStyle = .rounded
        ntfyGenerateButton.setAccessibilityLabel("Generate random ntfy topic")
        ntfyGenerateButton.frame = NSRect(x: 365, y: y, width: 80, height: 24); add(ntfyGenerateButton); y -= 26
        smtpUserField = field("Gmail address (sender)", y: y); add(smtpUserField); y -= 26
        smtpToField = field("Notify address (recipient)", y: y); add(smtpToField); y -= 26
        smtpHostField = field("SMTP host (smtp.gmail.com)", y: y, w: 290); add(smtpHostField)
        smtpPortField = field("465", y: y, w: 70, x: 322); smtpPortField.formatter = intFormatter(); smtpPortField.setAccessibilityLabel("SMTP port"); add(smtpPortField); y -= 26
        passwordField = NSSecureTextField(string: "")
        passwordField.placeholderString = "App password (stored in Keychain)"
        passwordField.setAccessibilityLabel("App password")
        passwordField.frame = NSRect(x: 25, y: y, width: 420, height: 24); add(passwordField); y -= 26
        telegramTokenLabel = label("Telegram bot token", y: y, small: true); add(telegramTokenLabel); y -= 24
        telegramTokenField = NSSecureTextField(string: "")
        telegramTokenField.placeholderString = "Bot token from @BotFather"
        telegramTokenField.setAccessibilityLabel("Telegram bot token")
        telegramTokenField.frame = NSRect(x: 25, y: y, width: 420, height: 24); add(telegramTokenField); y -= 26
        telegramChatIDLabel = label("Telegram chat ID", y: y, small: true); add(telegramChatIDLabel); y -= 24
        telegramChatIDField = field("Chat ID (e.g. 123456789)", y: y); add(telegramChatIDField); y -= 34

        errorLabel = NSTextField(wrappingLabelWithString: "")
        errorLabel.font = .systemFont(ofSize: 11); errorLabel.textColor = .labelColor
        errorLabel.frame = NSRect(x: 25, y: 48, width: 420, height: 40); add(errorLabel)

        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancel))
        cancel.frame = NSRect(x: 300, y: 14, width: 80, height: 28); add(cancel)
        let save = NSButton(title: "Save", target: self, action: #selector(save))
        save.bezelStyle = .rounded; save.keyEquivalent = "\r"
        save.frame = NSRect(x: 386, y: 14, width: 80, height: 28); add(save)
        return v
    }

    private func loadValues() {
        let s = engine.settings
        addressField.stringValue = s.phoneAddress
        retriesField.stringValue = "\(s.retries)"; timeoutField.stringValue = "\(s.pageTimeoutSeconds)"
        warningField.stringValue = "\(s.warningSeconds)"; alarmField.stringValue = "\(s.alarmSeconds)"
        batteryField.stringValue = "\(s.batteryFloorPercent)"
        idleGuardField.stringValue = "\(s.idleGuardMinutes)"
        modePopup.selectItem(withTitle: s.alarmModeRaw)
        unknownToggle.state = s.unknownSirens ? .on : .off
        openToggle.state = s.checkOnLidOpen ? .on : .off
        confirmToggle.state = s.confirmBeforeSiren ? .on : .off
        powerToggle.state = s.checkOnPowerDisconnect ? .on : .off
        loginToggle.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
        notifyPopup.selectItem(withTitle: s.notifyMethodRaw)
        ntfyServerField.stringValue = s.ntfyServer; ntfyTopicField.stringValue = ""
        updateNtfyPlaceholder()
        smtpUserField.stringValue = s.smtpUser; smtpToField.stringValue = s.smtpTo
        smtpHostField.stringValue = s.smtpHost; smtpPortField.stringValue = "\(s.smtpPort)"
        passwordField.stringValue = ""
        updatePasswordPlaceholder()
        telegramChatIDField.stringValue = s.telegramChatID
        telegramTokenField.stringValue = ""
        updateTelegramPlaceholder()
        notifyChanged()
    }

    private func updatePasswordPlaceholder() {
        passwordField.placeholderString = Keychain.password() != nil
            ? "App password saved — leave blank to keep"
            : "App password (stored in Keychain)"
    }

    private func updateTelegramPlaceholder() {
        telegramTokenField.placeholderString = Keychain.telegramToken() != nil
            ? "Telegram bot token saved in Keychain — leave blank to keep"
            : "Bot token from @BotFather"
    }

    private func updateNtfyPlaceholder() {
        ntfyTopicField.placeholderString = Keychain.ntfyTopic() != nil
            ? "ntfy topic saved in Keychain — leave blank to keep"
            : "Long random topic (32+ chars)"
    }

    override func showWindow(_ sender: Any?) {
        loadValues()
        enrollLabel.stringValue = ""
        errorLabel.stringValue = ""
        super.showWindow(sender)
        window?.initialFirstResponder = addressField
    }

    @objc private func notifyChanged() {
        let m = notifyPopup.titleOfSelectedItem ?? ""
        let ntfy = m == NotifyMethod.ntfy.rawValue
        let smtp = m == NotifyMethod.smtp.rawValue
        let telegram = m == NotifyMethod.telegram.rawValue
        ntfyServerField.isHidden = !ntfy; ntfyTopicField.isHidden = !ntfy; ntfyGenerateButton.isHidden = !ntfy
        smtpUserField.isHidden = !smtp; smtpToField.isHidden = !smtp
        smtpHostField.isHidden = !smtp; smtpPortField.isHidden = !smtp; passwordField.isHidden = !smtp
        telegramTokenField.isHidden = !telegram; telegramChatIDField.isHidden = !telegram
        telegramTokenLabel.isHidden = !telegram; telegramChatIDLabel.isHidden = !telegram
        if ntfy {
            guidanceLabel.stringValue = "On the phone, open https://ntfy.sh/<topic> and tap Subscribe. A random topic acts as a password — keep it secret. Topic is a secret (anyone who guesses it can read/inject alerts) — stored in Keychain, never shown again."
        } else if smtp {
            guidanceLabel.stringValue = "Use a separate sender account + Gmail app password (Google Account → Security → App passwords). Mail to yourself may not notify."
        } else if telegram {
            guidanceLabel.stringValue = "Create a bot with @BotFather (/newbot), copy its token here, then send your bot /start once and put your chat ID in the field below (find it via https://api.telegram.org/bot<TOKEN>/getUpdates in a browser)."
        } else {
            guidanceLabel.stringValue = ""
        }
    }

    @objc private func generateNtfyTopic() {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-")
        let limit = 256 - (256 % alphabet.count) // rejection sampling: bytes >= limit are dropped, so no modulo bias
        var topic = ""
        while topic.count < 32 {
            var byte: UInt8 = 0
            guard SecRandomCopyBytes(kSecRandomDefault, 1, &byte) == errSecSuccess else {
                errorLabel.stringValue = "Could not generate a random ntfy topic. Try again."
                return
            }
            if Int(byte) >= limit { continue }
            topic.append(alphabet[Int(byte) % alphabet.count])
        }
        ntfyTopicField.stringValue = topic
        window?.makeFirstResponder(ntfyTopicField)
    }

    @objc private func enroll() {
        guard enrollButton.isEnabled else { return }
        enrollButton.isEnabled = false
        addressField.isEnabled = false
        enrollLabel.stringValue = "paging 5×…"
        engine.enroll(address: addressField.stringValue.trimmingCharacters(in: .whitespaces)) { found, msg in
            self.enrollLabel.stringValue = msg
            self.enrollButton.isEnabled = true
            self.addressField.isEnabled = true
            postAnnouncement(msg)
            if found >= 4 { self.addressField.stringValue = self.engine.settings.phoneAddress }
        }
    }

    @objc private func cancel() { window?.close() }

    private func parseInt(_ f: NSTextField, _ range: ClosedRange<Int>, _ name: String) -> Int? {
        let text = f.stringValue.trimmingCharacters(in: .whitespaces)
        guard let n = intFormatter().number(from: text)?.intValue, range.contains(n) else {
            errorLabel.stringValue = "Enter a whole number for \(name) (\(range.lowerBound)–\(range.upperBound))."
            return nil
        }
        return n
    }

    @objc private func save() {
        errorLabel.stringValue = ""
        let wasArmed = engine.armed
        guard let retries = parseInt(retriesField, 1...5, "Page retries"),
              let timeout = parseInt(timeoutField, 1...10, "Page timeout"),
              let warning = parseInt(warningField, 0...300, "Warning chime seconds"),
              let alarm = parseInt(alarmField, 0...3600, "Max siren duration"),
              let battery = parseInt(batteryField, 0...100, "Battery floor"),
              let idleGuard = parseInt(idleGuardField, 0...60, "Idle guard minutes"),
              let port = parseInt(smtpPortField, 1...65535, "SMTP port") else { return }
        let address = addressField.stringValue.trimmingCharacters(in: .whitespaces)
        if !address.isEmpty && !isValidBluetoothAddress(address) {
            errorLabel.stringValue = "Enter the Bluetooth address like aa-bb-cc-dd-ee-ff (6 hex pairs), or leave it blank."
            postAnnouncement(errorLabel.stringValue)
            window?.makeFirstResponder(addressField)
            return
        }
        let ntfyTopicToSave: String? = (notifyPopup.titleOfSelectedItem == NotifyMethod.ntfy.rawValue && !ntfyTopicField.stringValue.isEmpty) ? ntfyTopicField.stringValue : nil
        var ntfyShortWarning: String?
        if let topic = ntfyTopicToSave {
            let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
            if topic.count > 64 || topic.rangeOfCharacter(from: allowed.inverted) != nil {
                errorLabel.stringValue = "Enter an ntfy topic using only letters, numbers, \"-\" or \"_\", up to 64 characters."
                postAnnouncement(errorLabel.stringValue)
                window?.makeFirstResponder(ntfyTopicField)
                return
            }
            if topic.count < 16 {
                errorLabel.stringValue = "ntfy topic is too short — use at least 16 characters (32+ random characters recommended)."
                postAnnouncement(errorLabel.stringValue)
                window?.makeFirstResponder(ntfyTopicField)
                return
            }
            if topic.count < 32 {
                ntfyShortWarning = "Short topics are guessable — rotate to 32+ random chars soon"
            }
        }
        var s = engine.settings
        if !address.isEmpty { s.phoneAddress = address }
        s.retries = retries; s.pageTimeoutSeconds = timeout
        s.warningSeconds = warning; s.alarmSeconds = alarm
        s.batteryFloorPercent = battery
        s.alarmModeRaw = modePopup.titleOfSelectedItem ?? AlarmMode.chimeOnly.rawValue
        s.unknownSirens = unknownToggle.state == .on
        s.checkOnLidOpen = openToggle.state == .on
        s.confirmBeforeSiren = confirmToggle.state == .on
        s.checkOnPowerDisconnect = powerToggle.state == .on
        s.idleGuardMinutes = idleGuard
        s.notifyMethodRaw = notifyPopup.titleOfSelectedItem ?? NotifyMethod.none.rawValue
        s.ntfyServer = ntfyServerField.stringValue
        s.smtpUser = smtpUserField.stringValue; s.smtpTo = smtpToField.stringValue
        s.smtpHost = smtpHostField.stringValue; s.smtpPort = port
        if s.notifyMethod == .telegram { s.telegramChatID = telegramChatIDField.stringValue }
        // Attempt launch-at-login BEFORE persisting (pre-check status for idempotence), then persist settings, then password.
        var launchMessage: String?
        let loginStatus = SMAppService.mainApp.status
        do {
            if loginToggle.state == .on {
                if loginStatus == .enabled {
                    // Already registered; skip register().
                } else if loginStatus == .requiresApproval {
                    launchMessage = "Launch at login needs approval in System Settings → General → Login Items."
                } else {
                    try SMAppService.mainApp.register()
                }
            } else if loginStatus == .enabled {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            launchMessage = "Launch at login couldn't be enabled. Run BAT from /Applications (BAT.app), or enable it in System Settings → General → Login Items."
        }
        engine.settings = s
        let passwordSaved = persistPasswordAndArmed(wasArmed: wasArmed)
        var telegramSaved = true
        if s.notifyMethod == .telegram && !telegramTokenField.stringValue.isEmpty {
            if Keychain.setTelegramToken(telegramTokenField.stringValue) {
                telegramTokenField.stringValue = ""
                updateTelegramPlaceholder()
            } else {
                telegramSaved = false
            }
        }
        var ntfySaved = true
        if let topic = ntfyTopicToSave {
            if Keychain.setNtfyTopic(topic) {
                ntfyTopicField.stringValue = ""
                updateNtfyPlaceholder()
            } else {
                ntfySaved = false
            }
        }
        var messages: [String] = []
        if let launchMessage { messages.append(launchMessage) }
        if !passwordSaved {
            messages.append("Could not save the Gmail app password in Keychain. Unlock your keychain and try again.")
        }
        if !telegramSaved {
            messages.append("Could not save Telegram bot token in Keychain. Unlock your keychain and try again.")
        }
        if !ntfySaved {
            messages.append("Could not save ntfy topic in Keychain. Unlock your keychain and try again.")
        }
        if let ntfyShortWarning {
            messages.append(ntfyShortWarning)
        }
        if messages.isEmpty {
            window?.close()
        } else {
            // Settings already persisted; keep window open (password field not cleared on failure).
            let text = "Settings saved. " + messages.joined(separator: "\n")
            errorLabel.stringValue = text
            postAnnouncement(text)
        }
    }

    private func persistPasswordAndArmed(wasArmed: Bool) -> Bool {
        var ok = true
        if !passwordField.stringValue.isEmpty {
            if Keychain.setPassword(passwordField.stringValue) {
                passwordField.stringValue = ""
                updatePasswordPlaceholder()
            } else {
                ok = false
            }
        }
        if wasArmed { engine.armNow() } else { engine.disarmNow() }
        return ok
    }
}

// MARK: - Log window

@MainActor
final class LogWindowController: NSWindowController {
    private var textView: NSTextView!
    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 440),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "BAT — Event Log"
        window.center()
        super.init(window: window)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 680, height: 440))
        scroll.hasVerticalScroller = true; scroll.hasHorizontalScroller = true
        scroll.autoresizingMask = [.width, .height]
        textView = NSTextView()
        textView.font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        textView.isEditable = false; textView.isSelectable = true
        scroll.documentView = textView
        window.contentView = scroll
        window.initialFirstResponder = textView
        refresh()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func showWindow(_ sender: Any?) { refresh(); super.showWindow(sender) }
    private func refresh() {
        let lines = EventLog.recentLines(limit: 400)
        textView.string = lines.isEmpty ? "(no events yet)" : lines.reversed().joined(separator: "\n")
    }
}
