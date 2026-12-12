import AppKit
import ServiceManagement

private func humanResult(_ raw: String) -> String {
    switch raw {
    case "FOUND": return "Phone found"
    case "NOT_FOUND": return "Phone not found"
    case "UNKNOWN": return "Couldn't check"
    default: return raw
    }
}

@MainActor
private func statusTintColor(for engine: Engine) -> NSColor? {
    switch engine.state {
    case .alarming: return .systemRed
    case .warning: return .systemOrange
    default:
        if (!engine.armed || engine.settings.phoneAddress.isEmpty) && !engine.lidClosedNow {
            return .systemOrange
        }
        return nil
    }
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
    private var pollTimer: Timer?
    private var lastTestResult: String?

    init(engine: Engine) {
        self.engine = engine
        super.init()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "shield", accessibilityDescription: "Sentinel")
            button.imagePosition = .imageLeading
            button.title = "Sentinel"
            button.toolTip = "Sentinel — click for dashboard, right-click for menu"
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
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        refresh()
    }

    private func refresh() {
        let name = engine.armed ? "shield.fill" : "shield"
        statusItem.button?.image = NSImage(systemSymbolName: name, accessibilityDescription: "Sentinel")
        statusItem.button?.contentTintColor = statusTintColor(for: engine)
        let enrolled = !engine.settings.phoneAddress.isEmpty
        let a11y: String
        if engine.state == .alarming { a11y = "Sentinel, alarming" }
        else if engine.state == .warning { a11y = "Sentinel, warning" }
        else if !enrolled { a11y = "Sentinel, not enrolled" }
        else if !engine.armed { a11y = "Sentinel, not armed" }
        else { a11y = "Sentinel, armed and watching" }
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
        menu.addItem(withTitle: engine.armed ? "Disarm" : "Arm now", action: #selector(toggleArm), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Test page", action: #selector(testPage), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Log…", action: #selector(openLog), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Sentinel", action: #selector(quit), keyEquivalent: "").target = self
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
    var externalTestResult: String?

    init(engine: Engine, onSettings: @escaping () -> Void, onLog: @escaping () -> Void, onTestResult: @escaping (String) -> Void) {
        self.engine = engine
        self.onSettings = onSettings
        self.onLog = onLog
        self.onTestResult = onTestResult
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 398))
        var y: CGFloat = 370
        func sep(_ y: CGFloat) {
            let b = NSBox(frame: NSRect(x: 14, y: y, width: 312, height: 1))
            b.boxType = .separator
            view.addSubview(b)
        }
        shieldIcon = NSImageView(image: NSImage(systemSymbolName: "shield.fill", accessibilityDescription: nil) ?? NSImage())
        shieldIcon.frame = NSRect(x: 14, y: y - 5, width: 22, height: 22)
        shieldIcon.contentTintColor = .labelColor
        view.addSubview(shieldIcon)
        let title = NSTextField(labelWithString: "Sentinel")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.frame = NSRect(x: 42, y: y, width: 180, height: 20)
        view.addSubview(title)
        pill = NSTextField(labelWithString: "NOT ARMED")
        pill.isBezeled = true; pill.isEditable = false; pill.isSelectable = false
        pill.font = .systemFont(ofSize: 11, weight: .bold); pill.alignment = .center
        pill.frame = NSRect(x: 242, y: y, width: 84, height: 20)
        view.addSubview(pill)
        statusLabel = NSTextField(labelWithString: "")
        statusLabel.font = .systemFont(ofSize: 12, weight: .medium)
        statusLabel.frame = NSRect(x: 14, y: y - 22, width: 312, height: 16)
        view.addSubview(statusLabel); y -= 30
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
        self.view = view
        refresh()
    }

    func refresh() {
        guard isViewLoaded else { return }
        let enrolled = !engine.settings.phoneAddress.isEmpty
        func set(_ id: String, _ key: String, _ value: String) {
            labels[id]?.stringValue = value
            labels[id]?.setAccessibilityLabel("\(key): \(value)")
        }
        let stateText: String
        switch engine.state {
        case .idle: stateText = "Watching"
        case .checking: stateText = "Checking phone…"
        case .warning: stateText = "Unlock to cancel"
        case .alarming: stateText = "Unlock to stop"
        case .recovering: stateText = "Recovering…"
        }
        set("state", "State", stateText)
        set("lid", "Lid", engine.lidClosedNow ? "closed" : "open")
        set("phone", "Phone", enrolled ? "Enrolled" : "not enrolled")
        labels["phone"]?.textColor = enrolled ? .labelColor : .systemRed
        set("lastCheck", "Last check", engine.lastCheckAt)
        set("result", "Result", humanResult(engine.lastResult))
        let rssi = engine.lastRSSI.trimmingCharacters(in: .whitespaces)
        set("rssi", "RSSI", Int(rssi) != nil ? "\(rssi) dBm" : engine.lastRSSI)
        set("lastAlarm", "Last alarm", engine.lastAlarmAt == "never" ? "—" : engine.lastAlarmAt)
        set("notify", "Notification", engine.settings.notifyMethod == .none ? "Off" : engine.notifyStatus)
        set("mode", "Mode", engine.settings.alarmMode.rawValue)
        if let externalTestResult { resultLabel.stringValue = externalTestResult }
        // Status line (spec §7): priority alarming > warning > not enrolled > not armed > armed.
        if engine.state == .alarming {
            statusLabel.stringValue = "ALARMING — unlock the Mac to stop"; statusLabel.textColor = .systemRed
        } else if engine.state == .warning {
            statusLabel.stringValue = "Warning — phone not found nearby. Unlock to cancel."; statusLabel.textColor = .systemOrange
        } else if !enrolled {
            statusLabel.stringValue = "Not protected yet — enroll your phone in Settings"; statusLabel.textColor = .systemRed
        } else if !engine.armed {
            statusLabel.stringValue = "Not armed — protection is off"; statusLabel.textColor = .labelColor
        } else if engine.settings.alarmMode == .chimeOnly {
            statusLabel.stringValue = "Protected — chime only (no siren yet)"; statusLabel.textColor = .secondaryLabelColor
        } else {
            statusLabel.stringValue = "Protected — siren on"; statusLabel.textColor = .secondaryLabelColor
        }
        if engine.state == .alarming {
            pill?.stringValue = "ALARMING"; pill?.backgroundColor = .systemRed
        } else if engine.state == .warning {
            pill?.stringValue = "WARNING"; pill?.backgroundColor = .systemOrange
        } else if engine.armed {
            pill?.stringValue = "ARMED"; pill?.backgroundColor = .systemGreen
        } else {
            pill?.stringValue = "NOT ARMED"; pill?.backgroundColor = .systemGray
        }
        pill?.textColor = .black
        shieldIcon.image = NSImage(systemSymbolName: engine.armed ? "shield.fill" : "shield", accessibilityDescription: nil)
        shieldIcon.contentTintColor = statusTintColor(for: engine) ?? .labelColor
        hintLabel?.isHidden = enrolled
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
    private var retriesField: NSTextField!
    private var timeoutField: NSTextField!
    private var warningField: NSTextField!
    private var alarmField: NSTextField!
    private var batteryField: NSTextField!
    private var notifyPopup: NSPopUpButton!
    private var ntfyServerField: NSTextField!
    private var ntfyTopicField: NSTextField!
    private var smtpUserField: NSTextField!
    private var smtpToField: NSTextField!
    private var smtpHostField: NSTextField!
    private var smtpPortField: NSTextField!
    private var passwordField: NSSecureTextField!

    init(engine: Engine) {
        self.engine = engine
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 470, height: 762),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Sentinel Settings"
        window.center()
        super.init(window: window)
        window.contentView = buildView()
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
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 470, height: 762))
        var y: CGFloat = 722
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

        sep(y + 22)
        add(label("Phone notification", y: y, bold: true)); y -= 24
        add(label("Notification method", y: y, small: true)); y -= 26
        notifyPopup = NSPopUpButton(frame: NSRect(x: 25, y: y, width: 220, height: 26), pullsDown: false)
        notifyPopup.addItems(withTitles: NotifyMethod.allCases.map(\.rawValue))
        notifyPopup.target = self; notifyPopup.action = #selector(notifyChanged); notifyPopup.setAccessibilityLabel("Notification method"); add(notifyPopup); y -= 30
        guidanceLabel = NSTextField(wrappingLabelWithString: "")
        guidanceLabel.font = .systemFont(ofSize: 11); guidanceLabel.textColor = .secondaryLabelColor
        guidanceLabel.frame = NSRect(x: 25, y: y, width: 420, height: 32); add(guidanceLabel); y -= 34
        ntfyServerField = field("ntfy server (https://ntfy.sh)", y: y); add(ntfyServerField); y -= 26
        ntfyTopicField = field("ntfy topic — subscribe in the phone browser", y: y); add(ntfyTopicField); y -= 26
        smtpUserField = field("Gmail address (sender)", y: y); add(smtpUserField); y -= 26
        smtpToField = field("Notify address (recipient)", y: y); add(smtpToField); y -= 26
        smtpHostField = field("SMTP host (smtp.gmail.com)", y: y, w: 290); add(smtpHostField)
        smtpPortField = field("465", y: y, w: 70, x: 322); smtpPortField.formatter = intFormatter(); smtpPortField.setAccessibilityLabel("SMTP port"); add(smtpPortField); y -= 26
        passwordField = NSSecureTextField(string: "")
        passwordField.placeholderString = "App password (stored in Keychain)"
        passwordField.setAccessibilityLabel("App password")
        passwordField.frame = NSRect(x: 25, y: y, width: 420, height: 24); add(passwordField); y -= 34

        errorLabel = NSTextField(wrappingLabelWithString: "")
        errorLabel.font = .systemFont(ofSize: 11); errorLabel.textColor = .systemRed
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
        modePopup.selectItem(withTitle: s.alarmModeRaw)
        unknownToggle.state = s.unknownSirens ? .on : .off
        openToggle.state = s.checkOnLidOpen ? .on : .off
        loginToggle.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
        notifyPopup.selectItem(withTitle: s.notifyMethodRaw)
        ntfyServerField.stringValue = s.ntfyServer; ntfyTopicField.stringValue = s.ntfyTopic
        smtpUserField.stringValue = s.smtpUser; smtpToField.stringValue = s.smtpTo
        smtpHostField.stringValue = s.smtpHost; smtpPortField.stringValue = "\(s.smtpPort)"
        passwordField.stringValue = ""
        updatePasswordPlaceholder()
        notifyChanged()
    }

    private func updatePasswordPlaceholder() {
        passwordField.placeholderString = Keychain.password() != nil
            ? "App password saved — leave blank to keep"
            : "App password (stored in Keychain)"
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
        ntfyServerField.isHidden = !ntfy; ntfyTopicField.isHidden = !ntfy
        smtpUserField.isHidden = !smtp; smtpToField.isHidden = !smtp
        smtpHostField.isHidden = !smtp; smtpPortField.isHidden = !smtp; passwordField.isHidden = !smtp
        if ntfy {
            guidanceLabel.stringValue = "On the phone, open https://ntfy.sh/<topic> and tap Subscribe. A random topic acts as a password — keep it secret."
        } else if smtp {
            guidanceLabel.stringValue = "Use a separate sender account + Gmail app password (Google Account → Security → App passwords). Mail to yourself may not notify."
        } else {
            guidanceLabel.stringValue = ""
        }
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
              let port = parseInt(smtpPortField, 1...65535, "SMTP port") else { return }
        var s = engine.settings
        if !addressField.stringValue.isEmpty { s.phoneAddress = addressField.stringValue }
        s.retries = retries; s.pageTimeoutSeconds = timeout
        s.warningSeconds = warning; s.alarmSeconds = alarm
        s.batteryFloorPercent = battery
        s.alarmModeRaw = modePopup.titleOfSelectedItem ?? AlarmMode.chimeOnly.rawValue
        s.unknownSirens = unknownToggle.state == .on
        s.checkOnLidOpen = openToggle.state == .on
        s.notifyMethodRaw = notifyPopup.titleOfSelectedItem ?? NotifyMethod.none.rawValue
        s.ntfyServer = ntfyServerField.stringValue; s.ntfyTopic = ntfyTopicField.stringValue
        s.smtpUser = smtpUserField.stringValue; s.smtpTo = smtpToField.stringValue
        s.smtpHost = smtpHostField.stringValue; s.smtpPort = port
        // Attempt launch-at-login BEFORE persisting, so a failure cannot leave a partial save.
        do {
            if loginToggle.state == .on { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch {
            engine.settings = s
            persistPasswordAndArmed(wasArmed: wasArmed)
            errorLabel.stringValue = "Settings saved, but Launch at login couldn't be enabled. Run Sentinel from /Applications (Sentinel.app), or enable it in System Settings → General → Login Items."
            return
        }
        engine.settings = s
        persistPasswordAndArmed(wasArmed: wasArmed)
        window?.close()
    }

    private func persistPasswordAndArmed(wasArmed: Bool) {
        if !passwordField.stringValue.isEmpty, Keychain.setPassword(passwordField.stringValue) {
            passwordField.stringValue = ""
            updatePasswordPlaceholder()
        }
        if wasArmed { engine.armNow() } else { engine.disarmNow() }
    }
}

// MARK: - Log window

@MainActor
final class LogWindowController: NSWindowController {
    private var textView: NSTextView!
    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 440),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "Sentinel — Event Log"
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
