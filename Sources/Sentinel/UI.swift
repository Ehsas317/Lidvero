import AppKit
import ServiceManagement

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

    init(engine: Engine) {
        self.engine = engine
        super.init()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "shield", accessibilityDescription: "Sentinel")
            button.imagePosition = .imageLeading
            button.title = " Sentinel"
            button.target = self
            button.action = #selector(togglePopover)
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        }
        dashboard = DashboardViewController(engine: engine) { [weak self] in self?.openSettings() }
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
        switch engine.state {
        case .alarming: statusItem.button?.contentTintColor = .systemRed
        case .warning: statusItem.button?.contentTintColor = .systemOrange
        default: statusItem.button?.contentTintColor = nil
        }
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
        menu.addItem(withTitle: engine.armed ? "Disarm" : "Arm now", action: #selector(toggleArm), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Test page now", action: #selector(testPage), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Log…", action: #selector(openLog), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Sentinel", action: #selector(quit), keyEquivalent: "").target = self
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: 0), in: statusItem.button)
    }

    @objc private func toggleArm() { engine.armed ? engine.disarmNow() : engine.armNow(); refresh() }
    @objc private func testPage() { engine.testPageNow { _ in } }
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
    private var labels: [String: NSTextField] = [:]
    private var resultLabel: NSTextField!
    private var pill: NSTextField!
    private var hintLabel: NSTextField!

    init(engine: Engine, onSettings: @escaping () -> Void) {
        self.engine = engine
        self.onSettings = onSettings
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 332))
        var y: CGFloat = 304
        func sep(_ y: CGFloat) {
            let b = NSBox(frame: NSRect(x: 14, y: y, width: 312, height: 1))
            b.boxType = .separator
            view.addSubview(b)
        }
        let icon = NSImageView(image: NSImage(systemSymbolName: "shield.fill", accessibilityDescription: nil) ?? NSImage())
        icon.frame = NSRect(x: 14, y: y - 5, width: 22, height: 22)
        icon.contentTintColor = .labelColor
        view.addSubview(icon)
        let title = NSTextField(labelWithString: "Sentinel")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.frame = NSRect(x: 42, y: y, width: 180, height: 20)
        view.addSubview(title)
        pill = NSTextField(labelWithString: "OFF")
        pill.isBezeled = true; pill.isEditable = false; pill.isSelectable = false
        pill.font = .systemFont(ofSize: 11, weight: .bold); pill.alignment = .center
        pill.frame = NSRect(x: 258, y: y, width: 68, height: 20)
        view.addSubview(pill); y -= 30
        sep(y); y -= 14

        func row(_ key: String, _ id: String) {
            let k = NSTextField(labelWithString: key)
            k.font = .systemFont(ofSize: 12); k.textColor = .tertiaryLabelColor
            k.frame = NSRect(x: 14, y: y, width: 130, height: 16)
            let v = NSTextField(labelWithString: "—")
            v.font = .systemFont(ofSize: 12, weight: .medium); v.alignment = .right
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
        hintLabel.frame = NSRect(x: 14, y: y - 26, width: 312, height: 28)
        view.addSubview(hintLabel); y -= 34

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
        _ = button("Test page", 14, 92, action: #selector(testPage))
        _ = button("Settings…", 112, 84, action: #selector(openSettings))
        _ = button("Log…", 202, 64, action: #selector(stepLog))
        _ = button("Quit", 272, 54, action: #selector(quit))
        self.view = view
        refresh()
    }

    func refresh() {
        guard isViewLoaded else { return }
        labels["state"]?.stringValue = engine.state.rawValue
        labels["lid"]?.stringValue = engine.lidClosedNow ? "closed" : "open"
        labels["phone"]?.stringValue = engine.settings.phoneAddress.isEmpty ? "not enrolled" : engine.settings.phoneAddress
        labels["lastCheck"]?.stringValue = engine.lastCheckAt
        labels["result"]?.stringValue = engine.lastResult
        labels["rssi"]?.stringValue = engine.lastRSSI
        labels["lastAlarm"]?.stringValue = engine.lastAlarmAt
        labels["notify"]?.stringValue = engine.notifyStatus
        labels["mode"]?.stringValue = engine.settings.alarmMode.rawValue
        let armed = engine.armed
        pill?.stringValue = armed ? "ARMED" : "OFF"
        pill?.backgroundColor = armed ? .systemGreen : .systemGray
        pill?.textColor = .white
        hintLabel?.isHidden = !engine.settings.phoneAddress.isEmpty
    }

    @objc private func testPage() {
        resultLabel.stringValue = "paging…"
        engine.testPageNow { out in
            self.resultLabel.stringValue = "\(out.result.rawValue) — \(out.detail) (\(String(format: "%.1f", out.elapsed))s)"
        }
    }
    @objc private func openSettings() { onSettings() }
    @objc private func stepLog() {
        resultLabel.stringValue = "Use the menu-bar right-click → Log…"
    }
    @objc private func quit() { engine.shutdown(); NSApp.terminate(nil) }
}

// MARK: - Settings window

@MainActor
final class SettingsWindowController: NSWindowController {
    private let engine: Engine
    private var addressField: NSTextField!
    private var enrollLabel: NSTextField!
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
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 470, height: 586),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Sentinel Settings"
        window.center()
        super.init(window: window)
        window.contentView = buildView()
        loadValues()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func field(_ ph: String, y: CGFloat, w: CGFloat = 420, x: CGFloat = 25) -> NSTextField {
        let f = NSTextField(string: "")
        f.placeholderString = ph
        f.frame = NSRect(x: x, y: y, width: w, height: 24)
        return f
    }
    private func label(_ s: String, y: CGFloat, bold: Bool = false, small: Bool = false) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.font = bold ? .systemFont(ofSize: 13, weight: .semibold) : .systemFont(ofSize: small ? 11 : 12)
        if small { l.textColor = .secondaryLabelColor }
        l.frame = NSRect(x: 25, y: y, width: 420, height: 18)
        return l
    }

    private func buildView() -> NSView {
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 470, height: 586))
        var y: CGFloat = 546
        func add(_ view: NSView) { v.addSubview(view) }
        add(label("Phone enrollment", y: y, bold: true)); y -= 30
        addressField = field("Bluetooth address (aa-bb-cc-dd-ee-ff)", y: y, w: 290); add(addressField)
        let enroll = NSButton(title: "Enroll (5 pages)", target: self, action: #selector(enroll))
        enroll.bezelStyle = .rounded; enroll.frame = NSRect(x: 322, y: y, width: 123, height: 24); add(enroll); y -= 26
        enrollLabel = label("", y: y, small: true); add(enrollLabel); y -= 22
        add(label("Pair the phone first, then read its address: Settings → About phone → Status information.", y: y, small: true)); y -= 34

        add(label("Protection", y: y, bold: true)); y -= 28
        modePopup = NSPopUpButton(frame: NSRect(x: 25, y: y, width: 280, height: 26), pullsDown: false)
        modePopup.addItems(withTitles: AlarmMode.allCases.map(\.rawValue)); add(modePopup); y -= 32
        unknownToggle = NSButton(checkboxWithTitle: "Siren on UNKNOWN (default: chime only)", target: nil, action: nil)
        unknownToggle.frame = NSRect(x: 25, y: y, width: 420, height: 20); add(unknownToggle); y -= 26
        openToggle = NSButton(checkboxWithTitle: "Also check on lid open (spec §11.1, off by default)", target: nil, action: nil)
        openToggle.frame = NSRect(x: 25, y: y, width: 420, height: 20); add(openToggle); y -= 26
        loginToggle = NSButton(checkboxWithTitle: "Launch at login", target: nil, action: nil)
        loginToggle.frame = NSRect(x: 25, y: y, width: 420, height: 20); add(loginToggle); y -= 30
        func numRow(_ title: String, y: CGFloat) -> NSTextField {
            add(label(title, y: y + 2))
            let f = field("", y: y, w: 70, x: 370); add(f)
            return f
        }
        retriesField = numRow("Page retries (1–5)", y: y); y -= 30
        timeoutField = numRow("Page timeout, seconds", y: y); y -= 30
        warningField = numRow("Warning chime before siren, seconds", y: y); y -= 30
        alarmField = numRow("Max siren duration, seconds", y: y); y -= 30
        batteryField = numRow("Stop siren below battery, %", y: y); y -= 36

        add(label("Phone notification", y: y, bold: true)); y -= 28
        notifyPopup = NSPopUpButton(frame: NSRect(x: 25, y: y, width: 220, height: 26), pullsDown: false)
        notifyPopup.addItems(withTitles: NotifyMethod.allCases.map(\.rawValue))
        notifyPopup.target = self; notifyPopup.action = #selector(notifyChanged); add(notifyPopup); y -= 32
        ntfyServerField = field("ntfy server (https://ntfy.sh)", y: y); add(ntfyServerField); y -= 28
        ntfyTopicField = field("ntfy topic — subscribe in the phone browser", y: y); add(ntfyTopicField); y -= 28
        smtpUserField = field("Gmail address (sender)", y: y); add(smtpUserField); y -= 28
        smtpToField = field("Notify address (recipient)", y: y); add(smtpToField); y -= 28
        smtpHostField = field("SMTP host (smtp.gmail.com)", y: y, w: 290); add(smtpHostField)
        smtpPortField = field("465", y: y, w: 70, x: 322); add(smtpPortField); y -= 28
        passwordField = NSSecureTextField(string: "")
        passwordField.placeholderString = "App password (stored in Keychain)"
        passwordField.frame = NSRect(x: 25, y: y, width: 420, height: 24); add(passwordField); y -= 34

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
        notifyChanged()
    }

    @objc private func notifyChanged() {
        let m = notifyPopup.titleOfSelectedItem ?? ""
        let ntfy = m == NotifyMethod.ntfy.rawValue
        let smtp = m == NotifyMethod.smtp.rawValue
        ntfyServerField.isHidden = !ntfy; ntfyTopicField.isHidden = !ntfy
        smtpUserField.isHidden = !smtp; smtpToField.isHidden = !smtp
        smtpHostField.isHidden = !smtp; smtpPortField.isHidden = !smtp; passwordField.isHidden = !smtp
    }

    @objc private func enroll() {
        enrollLabel.stringValue = "paging 5×…"
        engine.enroll(address: addressField.stringValue.trimmingCharacters(in: .whitespaces)) { _, msg in
            self.enrollLabel.stringValue = msg
            self.addressField.stringValue = self.engine.settings.phoneAddress
        }
    }

    @objc private func cancel() { window?.close() }

    @objc private func save() {
        var s = engine.settings
        if !addressField.stringValue.isEmpty { s.phoneAddress = addressField.stringValue }
        s.retries = Int(retriesField.intValue); s.pageTimeoutSeconds = Int(timeoutField.intValue)
        s.warningSeconds = Int(warningField.intValue); s.alarmSeconds = Int(alarmField.intValue)
        s.batteryFloorPercent = Int(batteryField.intValue)
        s.alarmModeRaw = modePopup.titleOfSelectedItem ?? AlarmMode.chimeOnly.rawValue
        s.unknownSirens = unknownToggle.state == .on
        s.checkOnLidOpen = openToggle.state == .on
        s.notifyMethodRaw = notifyPopup.titleOfSelectedItem ?? NotifyMethod.none.rawValue
        s.ntfyServer = ntfyServerField.stringValue; s.ntfyTopic = ntfyTopicField.stringValue
        s.smtpUser = smtpUserField.stringValue; s.smtpTo = smtpToField.stringValue
        s.smtpHost = smtpHostField.stringValue; s.smtpPort = Int(smtpPortField.intValue)
        engine.settings = s
        if !passwordField.stringValue.isEmpty { Keychain.setPassword(passwordField.stringValue) }
        // Launch at login (best-effort: requires running from an app bundle).
        do {
            if loginToggle.state == .on { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch {
            enrollLabel.stringValue = "Launch-at-login failed: \(error.localizedDescription) (run from Sentinel.app)"
            return
        }
        engine.armNow()
        window?.close()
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
        textView.font = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
        textView.isEditable = false; textView.isSelectable = true
        scroll.documentView = textView
        window.contentView = scroll
        refresh()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func showWindow(_ sender: Any?) { refresh(); super.showWindow(sender) }
    private func refresh() {
        textView.string = EventLog.recentLines(limit: 400).reversed().joined(separator: "\n")
    }
}
