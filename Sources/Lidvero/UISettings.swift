import AppKit
import AVFoundation
import Security
import ServiceManagement
import UniformTypeIdentifiers

// MARK: - Settings window (grouped, System Settings style)
//
// Replacement for the old flat 470x1378 document in UI.swift
// (SettingsWindowController). Same settings, same keys, same save
// semantics — regrouped per docs/UI-UX-REDESIGN-BRIEF.md §4:
// Phone -> Protection -> Alerts -> Recording -> Extra checks -> Advanced,
// with a sticky Cancel/Save footer outside the scroll view (§4/§6 #5).
//
// Presentation: Lidvero is a menu-bar app with no main window, so there is no
// window to sheet on. `present()` activates the app and orders the window
// front (makeKeyAndOrderFront via showWindow). Integration (parent):
// replace `SettingsWindowController(engine:)` in UIController.openSettings
// with `SettingsPanelWindowController.make(settings: engine.settings,
// engine: engine)` kept in a stored property, and call `present()`.

private func settingsPhoneCheckWord(_ raw: String) -> String {
    switch raw {
    case "FOUND": return UICopy.TestResults.phoneFound
    case "NOT_FOUND": return UICopy.TestResults.phoneDidNotAnswer
    case "UNKNOWN": return UICopy.TestResults.couldNotCheck
    default: return raw
    }
}

private func settingsIsValidBluetoothAddress(_ raw: String) -> Bool {
    let separators = CharacterSet(charactersIn: ":-").union(.whitespacesAndNewlines)
    let cleaned = raw.components(separatedBy: separators).joined()
    let hexDigits = "0123456789abcdefABCDEF"
    return cleaned.count == 12 && cleaned.allSatisfy { hexDigits.contains($0) }
}

private func settingsIsValidIPv4Literal(_ raw: String) -> Bool {
    let parts = raw.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 4 else { return false }
    return parts.allSatisfy { part in
        guard !part.isEmpty, part.count <= 3, part.allSatisfy({ $0.isNumber }) else { return false }
        guard let n = Int(part) else { return false }
        return (0...255).contains(n)
    }
}

private func settingsLanKnownIPsAreValid(_ raw: String) -> Bool {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return true }
    // Engine splits on comma/space/newline; mirror it, and reject
    // unspecified/broadcast/multicast the probe can never match (audit L8).
    return trimmed.components(separatedBy: CharacterSet(charactersIn: ", \t\n\r"))
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }
        .allSatisfy { ip in
            guard settingsIsValidIPv4Literal(ip) else { return false }
            let first = Int(ip.split(separator: ".").first ?? "") ?? -1
            return first >= 1 && first < 224 && ip != "255.255.255.255"
        }
}

/// Chrome literals with no UICopy catalogue entry (verified against
/// UICopy.swift): section headers and the switch value word "On".
/// ("Off" reuses UICopy.Dashboard.notificationOff; "Last verified:"
/// is composed in `updateLastNotifyTestLabel`.)
private enum SettingsChrome {
    static let sectionRecording = "Recording"
    static let sectionAdvanced = "Advanced"
    static let switchOn = "On"
    static let logFileLabel = "Event log:"
}

@MainActor
final class SettingsPanelWindowController: NSWindowController, NSWindowDelegate {
    private let engine: Engine
    /// Kept in sync with `engine.settings` on load/save. `engine.settings`
    /// is the live source of truth (old window semantics): LidveroSettings is
    /// UserDefaults-backed, and `Engine.enroll` writes through it directly.
    private var settings: LidveroSettings

    // Chrome (set during buildUI, before any use).
    private var scrollView: NSScrollView!
    private var documentContainer: NSView!
    private var footerView: NSView!
    private var footerSeparator: NSView!
    private var errorLabel: NSTextField!
    var cancelButton: NSButton!
    var saveButton: NSButton!
    /// Section header labels in visual order (diagnostics/harness).
    private(set) var sectionHeaderLabels: [NSTextField] = []
    private var a11yOrder: [NSView] = []
    private var switchValuePairs: [(control: NSSwitch, value: NSTextField)] = []
    // C4 font registries: every font assigned once at build, grouped by
    // role, so applyFonts() can re-assign the computed theme fonts when
    // the text size changes (fonts are computed vars; views captured
    // instances at build). Controls whose fonts were never assigned by
    // us (default AppKit control fonts) are deliberately not registered.
    private var fontCaptionLabels: [NSTextField] = []
    private var fontRowLabels: [NSTextField] = []
    private var fontButtons: [NSButton] = []
    private var appliedFontSignature = ""

    // Phone
    private var addressField: NSTextField!
    private var enrollButton: NSButton!
    private var phoneStatusLabel: NSTextField!
    private var checkPhoneButton: NSButton!

    // Protection
    private var modePopup: NSPopUpButton!
    private var loginSwitch: NSSwitch!
    private var lidSwitch: NSSwitch!
    private var powerSwitch: NSSwitch!
    private var confirmSwitch: NSSwitch!
    private var instantSwitch: NSSwitch!
    private var screenLockLabel: NSTextField!

    // Alerts
    private var ntfyToggle: NSButton!
    private var smtpToggle: NSButton!
    private var telegramToggle: NSButton!
    private var guidanceLabel: NSTextField!
    private var testNotifyButton: NSButton!
    private var testNotifyResultLabel: NSTextField!
    private var lastNotifyTestLabel: NSTextField!
    private var ntfyGroup: NSStackView!
    private var ntfyServerField: NSTextField!
    private var ntfyTopicField: NSSecureTextField!
    private var ntfyGenerateButton: NSButton!
    private var smtpGroup: NSStackView!
    private var smtpUserField: NSTextField!
    private var smtpToField: NSTextField!
    private var passwordField: NSSecureTextField!
    private var telegramGroup: NSStackView!
    private var telegramTokenField: NSSecureTextField!
    private var telegramChatIDField: NSTextField!

    // Recording
    private var recordingSwitch: NSSwitch!
    private var recordingPopup: NSPopUpButton!
    private let recordingMinuteValues = [1, 2, 3, 5, 10]
    private var micStatusLabel: NSTextField!
    private var requestMicButton: NSButton!

    // Extra checks
    private var lanSwitch: NSSwitch!
    private var lanKnownIPsLabel: NSTextField!
    private var lanKnownIPsField: NSTextField!
    private var lanIPHintLabel: NSTextField!
    private var usbSwitch: NSSwitch!
    private var motionSwitch: NSSwitch!
    private var imuSwitch: NSSwitch!
    private var lightSwitch: NSSwitch!
    private var micSensorSwitch: NSSwitch!
    private var cameraSensorSwitch: NSSwitch!

    // Advanced
    private var retriesField: NSTextField!
    private var lidAngleField: NSTextField!
    private var timeoutField: NSTextField!
    private var warningField: NSTextField!
    private var batteryField: NSTextField!
    private var idleGuardField: NSTextField!
    private var smtpHostField: NSTextField!
    private var smtpPortField: NSTextField!
    private var sirenValueLabel: NSTextField!
    private var logPathLabel: NSTextField!
    private var pendingSirenURL: URL?
    private var pendingSirenCleared = false

    // MARK: - Init / public API

    init(settings: LidveroSettings, engine: Engine) {
        self.settings = settings
        self.engine = engine
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 470, height: 680),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        super.init(window: window)
        window.title = UICopy.Settings.windowTitle
        UITheme.applyDefaults(to: window)
        window.setFrameAutosaveName("LidveroSettings")
        window.delegate = self
        buildUI()
        window.center()
        window.initialFirstResponder = addressField
        loadValues()
        testDirtyObserver = NotificationCenter.default.addObserver(forName: NSTextField.textDidChangeNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.refreshTestButtonsEnabled() } }
        NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.layoutFooter() } }
        A11y.observeDisplayOptionsChanged { [weak self] in self?.refresh() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    static func make(settings: LidveroSettings, engine: Engine) -> SettingsPanelWindowController {
        SettingsPanelWindowController(settings: settings, engine: engine)
    }

    /// Shows the window. Menu-bar apps have no main window to attach a
    /// sheet to, so: activate the app, then showWindow (makeKeyAndOrderFront
    /// path). Reloads all values first, like the old window's showWindow.
    private var settingsDirty: Bool {
        if pendingSirenURL != nil || pendingSirenCleared { return true }
        let textDirty = testSensitiveFields.contains { $0.stringValue != (loadedFieldSnapshot[ObjectIdentifier($0)] ?? "") }
        if textDirty { return true }
        let numericDirty = [retriesField, timeoutField, warningField, batteryField, idleGuardField, lidAngleField]
            .contains { $0.stringValue != (loadedNumericSnapshot[ObjectIdentifier($0)] ?? "") }
        if numericDirty { return true }
        if modePopup.indexOfSelectedItem != loadedModeIndex { return true }
        if recordingPopup.indexOfSelectedItem != loadedRecordingIndex { return true }
        let toggleStates: [(Bool, Bool)] = [
            (loginSwitch.state == .on, loginEnabledAtLoad),
            (lidSwitch.state == .on, settings.checkOnLidOpen),
            (powerSwitch.state == .on, settings.checkOnPowerDisconnect),
            (confirmSwitch.state == .on, settings.confirmBeforeSiren),
            (instantSwitch.state == .on, settings.instantSiren),
            (recordingSwitch.state == .on, settings.recordingEnabled),
            (lanSwitch.state == .on, settings.lanProbeEnabled),
            (usbSwitch.state == .on, settings.usbProbeEnabled),
            (motionSwitch.state == .on, settings.isSignalEnabled(.motion)),
            (imuSwitch.state == .on, settings.isSignalEnabled(.imu)),
            (lightSwitch.state == .on, settings.isSignalEnabled(.light)),
            (micSensorSwitch.state == .on, settings.isSignalEnabled(.microphone)),
            (cameraSensorSwitch.state == .on, settings.isSignalEnabled(.camera)),
            (ntfyToggle.state == .on, settings.notifyMethods.contains(.ntfy)),
            (smtpToggle.state == .on, settings.notifyMethods.contains(.smtp)),
            (telegramToggle.state == .on, settings.notifyMethods.contains(.telegram)),
        ]
        return toggleStates.contains { $0.0 != $0.1 }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard settingsDirty else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Discard unsaved changes?"
        alert.informativeText = "Your edits in this window have not been saved."
        alert.addButton(withTitle: "Keep editing")
        alert.addButton(withTitle: "Discard changes")
        return alert.runModal() == .alertSecondButtonReturn
    }

    private weak var lastFirstResponder: NSView?

    func windowWillClose(_ notification: Notification) {
        guard let win = notification.object as? NSWindow else { return }
        lastFirstResponder = win.firstResponder as? NSView
    }


    func present() {
        applyFonts() // text-size changes made while hidden land here
        NSApp.activate(ignoringOtherApps: true)
        if window?.isVisible == true { window?.makeKeyAndOrderFront(nil); return } // keep unsaved edits (audit L4)
        showWindow(nil)
        setPhoneStatus("")
        errorLabel.stringValue = ""
        layoutFooter()
    }

    override func showWindow(_ sender: Any?) {
        applyFonts()
        loadValues()
        super.showWindow(sender)
        if let window, !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(window.frame) }) {
            window.center() // autosaved frame can strand off-screen (audit #18-7)
        }
        if let remembered = lastFirstResponder, remembered.window === window {
            focusField(remembered) // restore place instead of teleporting to top (audit #18-8)
        } else {
            focusField(addressField)
        }
        if let content = window?.contentView {
            Motion.presentDashboard(content)
        }
    }

    /// Re-assign every font captured once at build from the computed
    /// theme ramp (C4). Fingerprinted: an unchanged ramp (the common
    /// refresh) is a no-op. The document is AutoLayout stacks, so label
    /// heights flow automatically; the frame-based footer re-measures
    /// via layoutFooter(). logPath keeps its monospaced face at the
    /// caption size (was a frozen 11pt).
    private func applyFonts() {
        let signature = "\(UITheme.captionFont.pointSize)|\(UITheme.rowLabelFont.pointSize)|\(UITheme.sectionTitleFont.pointSize)|\(UITheme.buttonFont.pointSize)|\(A11y.isHighContrastEnabled)"
        guard signature != appliedFontSignature else { return }
        appliedFontSignature = signature
        for label in fontCaptionLabels { label.font = UITheme.captionFont }
        for label in fontRowLabels { label.font = UITheme.rowLabelFont }
        for header in sectionHeaderLabels { header.font = UITheme.sectionTitleFont }
        for button in fontButtons { button.font = UITheme.buttonFont }
        if let cancelButton { cancelButton.font = UITheme.buttonFont }
        if let saveButton { saveButton.font = UITheme.buttonFont }
        if let logPathLabel {
            logPathLabel.font = NSFont.monospacedSystemFont(ofSize: UITheme.captionFont.pointSize, weight: .regular)
        }
        if let errorLabel {
            errorLabel.font = A11y.isHighContrastEnabled
                ? NSFont.systemFont(ofSize: UITheme.captionFont.pointSize, weight: .semibold)
                : UITheme.captionFont
        }
        layoutFooter()
    }

    /// Re-reads state-dependent text only (screen-lock row, mic status,
    /// last-notify-test time, launch-at-login, switch value words).
    /// Deliberately does NOT overwrite editable fields mid-edit; a full
    /// reload happens on present()/showWindow.
    func refresh() {
        applyFonts()
        holdApproveButtonStorage?.isEnabled = !holdApproveInFlight && !engine.lidRuleInstalledForUI
        updateScreenLockRow()
        updateMicAccessUI()
        updateLastNotifyTestLabel()
        if !settingsDirty { // never revert an unsaved toggle (interaction #16)
            loginSwitch.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
        }
        for pair in switchValuePairs { updateSwitchValueLabel(pair) }
    }

    // MARK: - Construction helpers

    private final class FlippedView: NSView {
        override var isFlipped: Bool { true }
    }

    private func verticalStack(spacing: CGFloat = UITheme.spacingS) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .width
        stack.distribution = .fill
        stack.spacing = spacing
        return stack
    }

    /// NSStackView's `.width` alignment does not stretch arranged views
    /// that have an intrinsic width (labels, short rows): they hug the
    /// trailing edge instead. Pinning restores the intended full width.
    private func stretchArrangedWidth(_ stack: NSStackView) {
        for sub in stack.arrangedSubviews {
            sub.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
    }

    private func horizontalStack(spacing: CGFloat = UITheme.spacingS) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.distribution = .fill
        stack.spacing = spacing
        return stack
    }

    private func button(_ title: String, action: Selector, primary: Bool = false) -> NSButton {
        let b = primary
            ? UITheme.primaryButton(title, action: action, target: self)
            : UITheme.secondaryButton(title, action: action, target: self)
        b.heightAnchor.constraint(equalToConstant: 28).isActive = true
        b.setContentHuggingPriority(.required, for: .horizontal)
        A11y.focusRingFix(b)
        a11yOrder.append(b)
        fontButtons.append(b)
        return b
    }

    private func textField(placeholder: String) -> NSTextField {
        let f = UITheme.textField(placeholder: placeholder)
        f.heightAnchor.constraint(equalToConstant: 28).isActive = true
        f.setContentHuggingPriority(.defaultLow, for: .horizontal)
        a11yOrder.append(f)
        return f
    }

    private func secureField(placeholder: String) -> NSSecureTextField {
        let f = NSSecureTextField(string: "")
        f.placeholderString = placeholder
        if !placeholder.isEmpty { f.setAccessibilityLabel(placeholder) }
        f.heightAnchor.constraint(equalToConstant: 28).isActive = true
        f.setContentHuggingPriority(.defaultLow, for: .horizontal)
        a11yOrder.append(f)
        return f
    }

    /// Informational caption label (C3/C4): a static-text AX element in
    /// its visual position in `a11yOrder` — `A11y.order` replaces the
    /// document's AX children, so any label not appended is dropped
    /// from VoiceOver traversal entirely (dashboard pattern) — and
    /// registered for font re-application. Creation order here is
    /// visual order, matching the button()/textField() helpers.
    private func infoLabel(_ text: String) -> NSTextField {
        let label = UITheme.captionLabel(text)
        A11y.role(label, .staticText)
        a11yOrder.append(label)
        fontCaptionLabels.append(label)
        return label
    }

    /// Label-left / control-right row with an On/Off value word.
    private func switchRow(title: String, caption: String? = nil) -> NSStackView {
        let sw = NSSwitch()
        sw.target = self
        sw.action = #selector(switchChanged)
        sw.heightAnchor.constraint(equalToConstant: 28).isActive = true
        sw.setContentHuggingPriority(.required, for: .horizontal)
        A11y.label(sw, title, help: caption)
        a11yOrder.append(sw)

        let value = NSTextField(labelWithString: SettingsChrome.switchOn)
        value.font = UITheme.captionFont
        value.textColor = UITheme.secondaryLabel
        value.alignment = .right
        value.setContentHuggingPriority(.required, for: .horizontal)
        value.widthAnchor.constraint(equalToConstant: 30).isActive = true
        value.setAccessibilityElement(false) // visual On/Off word only; the switch carries state (audit #18-4)
        fontCaptionLabels.append(value) // font-only registry; stays out of a11yOrder (above)

        let titleField: NSTextField
        if let caption {
            titleField = UITheme.rowLabel(title, secondary: caption)
        } else {
            titleField = NSTextField(wrappingLabelWithString: title)
            titleField.font = UITheme.rowLabelFont
            titleField.textColor = UITheme.labelColor
            titleField.lineBreakMode = .byWordWrapping
        }
        titleField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // Not in a11yOrder: its text duplicates the switch's AX label.
        // Font registry only (plain path; the attributed-caption path is
        // currently unused — no switchRow caller passes a caption).
        fontRowLabels.append(titleField)

        switchValuePairs.append((control: sw, value: value))
        let row = horizontalStack(spacing: UITheme.spacingM)
        row.addArrangedSubview(titleField)
        row.addArrangedSubview(value)
        row.addArrangedSubview(sw)
        return row
    }

    private func updateSwitchValueLabel(_ pair: (control: NSSwitch, value: NSTextField)) {
        pair.value.stringValue = pair.control.state == .on ? SettingsChrome.switchOn : UICopy.Dashboard.notificationOff
    }

    @objc private func switchChanged(_ sender: NSSwitch) {
        if let pair = switchValuePairs.first(where: { $0.control === sender }) {
            updateSwitchValueLabel(pair)
        }
        if sender === lanSwitch { lanProbeChanged() }
    }

    private func section(_ title: String, spacing: CGFloat = UITheme.spacingS) -> NSStackView {
        let header = UITheme.sectionHeader(title)
        A11y.label(header, title)
        // (No .heading role in this SDK's NSAccessibility.Role; order placement carries structure.)
        a11yOrder.append(header)
        sectionHeaderLabels.append(header)
        let stack = verticalStack(spacing: spacing)
        stack.addArrangedSubview(header)
        return stack
    }

    private func intFormatter() -> NumberFormatter {
        let f = NumberFormatter()
        f.numberStyle = .none
        f.allowsFloats = false
        return f
    }

    private func numericField(label: String) -> NSTextField {
        let f = textField(placeholder: "")
        f.formatter = intFormatter()
        f.setAccessibilityLabel(label)
        f.widthAnchor.constraint(equalToConstant: 76).isActive = true
        f.setContentHuggingPriority(.required, for: .horizontal)
        return f
    }

    private func numericRow(label: String) -> (row: NSStackView, field: NSTextField) {
        let l = UITheme.rowLabel(label)
        // Not in a11yOrder: the field carries this exact AX label.
        fontRowLabels.append(l)
        l.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let f = numericField(label: label)
        let row = horizontalStack(spacing: UITheme.spacingM)
        row.addArrangedSubview(l)
        row.addArrangedSubview(f)
        return (row, f)
    }

    // MARK: - Build

    private func buildUI() {
        guard let window else { return }
        let root = NSView(frame: window.contentView?.bounds ?? NSRect(x: 0, y: 0, width: 470, height: 680))
        root.autoresizingMask = [.width, .height]
        window.contentView = root

        // Scroll view above the sticky footer.
        scrollView = NSScrollView(frame: NSRect(x: 0, y: 56, width: 470, height: 624))
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.scrollerStyle = .overlay
        scrollView.borderType = .noBorder
        scrollView.autoresizingMask = [.width, .height]
        scrollView.translatesAutoresizingMaskIntoConstraints = true
        root.addSubview(scrollView)

        let document = FlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = document
        documentContainer = document
        // Document width tracks the visible scroll width (470pt design
        // width; grows with the window). Height follows the stack.
        document.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor).isActive = true

        let sections = buildSectionsStack()
        sections.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(sections)
        NSLayoutConstraint.activate([
            sections.topAnchor.constraint(equalTo: document.topAnchor, constant: UITheme.spacingM),
            sections.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: UITheme.spacingXL),
            sections.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -UITheme.spacingXL),
            sections.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -UITheme.spacingXXL),
        ])

        buildFooter(into: root)
        A11y.order(a11yOrder, in: document)
    }

    private func buildSectionsStack() -> NSStackView {
        let outer = verticalStack(spacing: UITheme.spacingM)
        let sections: [NSView] = [
            buildPhoneSection(), buildProtectionSection(), buildAlertsSection(),
            buildRecordingSection(), buildExtraChecksSection(),
            buildExtraSensorsSection(), buildAdvancedSection(),
        ]
        for (index, sectionView) in sections.enumerated() {
            if index > 0 { outer.addArrangedSubview(separatorWithSpacing()) }
            outer.addArrangedSubview(sectionView)
            if let sectionStack = sectionView as? NSStackView {
                stretchArrangedWidth(sectionStack)
            }
        }
        stretchArrangedWidth(outer)
        return outer
    }

    private func separatorWithSpacing() -> NSView {
        let sep = UITheme.separatorLine()
        sep.heightAnchor.constraint(equalToConstant: 1).isActive = true
        sep.setContentHuggingPriority(.required, for: .vertical)
        return sep
    }

    private func buildPhoneSection() -> NSView {
        let stack = section(UICopy.Settings.sectionPhone, spacing: 6)

        addressField = textField(placeholder: UICopy.Settings.bluetoothAddressPlaceholder)
        addressField.target = self
        addressField.action = #selector(enroll)
        enrollButton = button(UICopy.Settings.setUpPhoneButton, action: #selector(enroll))
        let addressRow = horizontalStack()
        addressRow.addArrangedSubview(addressField)
        addressRow.addArrangedSubview(enrollButton)
        stack.addArrangedSubview(addressRow)

        phoneStatusLabel = infoLabel("")
        phoneStatusLabel.textColor = UITheme.labelColor
        phoneStatusLabel.isHidden = true
        phoneStatusLabel.setAccessibilityElement(false) // empty until setPhoneStatus speaks
        stack.addArrangedSubview(phoneStatusLabel)

        stack.addArrangedSubview(infoLabel(UICopy.Settings.pairPhoneHint))
        stack.addArrangedSubview(infoLabel(UICopy.Settings.appliesOnSaveHint))

        checkPhoneButton = button(UICopy.Dashboard.checkPhoneButton, action: #selector(checkPhone))
        A11y.label(checkPhoneButton, UICopy.Dashboard.checkPhoneButton)
        let checkRow = horizontalStack()
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        checkRow.addArrangedSubview(checkPhoneButton)
        checkRow.addArrangedSubview(spacer)
        stack.addArrangedSubview(checkRow)
        return stack
    }

    private func buildProtectionSection() -> NSView {
        let stack = section(UICopy.Settings.sectionProtection, spacing: 6)

        modePopup = NSPopUpButton(frame: .zero, pullsDown: false)
        modePopup.addItems(withTitles: AlarmMode.allCases.map(\.rawValue))
        modePopup.setAccessibilityLabel(UICopy.Settings.alarmModeLabel)
        modePopup.setContentHuggingPriority(.defaultLow, for: .horizontal)
        modePopup.heightAnchor.constraint(equalToConstant: 28).isActive = true
        a11yOrder.append(modePopup)
        let modeLabel = UITheme.rowLabel(UICopy.Settings.alarmModeLabel)
        fontRowLabels.append(modeLabel) // popup carries this AX label; font registry only
        modeLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let modeRow = horizontalStack(spacing: UITheme.spacingM)
        modeRow.addArrangedSubview(modeLabel)
        modeRow.addArrangedSubview(modePopup)
        stack.addArrangedSubview(modeRow)
        stack.addArrangedSubview(infoLabel(UICopy.Settings.instantSirenDefaultCaption))
        stack.addArrangedSubview(infoLabel(UICopy.Settings.requiredCaption))

        let holdRow = horizontalStack(spacing: UITheme.spacingM)
        let holdLabel = infoLabel(UICopy.Settings.holdApproveCaption)
        holdLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let holdButton = button(UICopy.Settings.holdApproveButton, action: #selector(approveHold))
        holdApproveButtonStorage = holdButton
        holdRow.addArrangedSubview(holdLabel)
        holdRow.addArrangedSubview(holdButton)
        stack.addArrangedSubview(holdRow)

        let loginRow = switchRow(title: UICopy.Settings.launchAtLoginToggle)
        loginSwitch = switchValuePairs.last!.control
        stack.addArrangedSubview(loginRow)

        let lidRow = switchRow(title: UICopy.Settings.checkOnLidOpenToggle)
        lidSwitch = switchValuePairs.last!.control
        stack.addArrangedSubview(lidRow)

        let angleRow = numericRow(label: UICopy.Settings.lidCloseAngleLabel)
        lidAngleField = angleRow.field
        stack.addArrangedSubview(angleRow.row)
        stack.addArrangedSubview(infoLabel(UICopy.Settings.lidCloseAngleCaption))

        let powerRow = switchRow(title: UICopy.Settings.checkOnUnplugToggle)
        powerSwitch = switchValuePairs.last!.control
        stack.addArrangedSubview(powerRow)

        let confirmRow = switchRow(title: UICopy.Settings.confirmBeforeSirenToggle)
        confirmSwitch = switchValuePairs.last!.control
        stack.addArrangedSubview(confirmRow)

        let instantRow = switchRow(title: UICopy.Settings.instantSirenToggle)
        instantSwitch = switchValuePairs.last!.control
        stack.addArrangedSubview(instantRow)
        stack.addArrangedSubview(infoLabel(UICopy.Settings.instantSirenCaption))

        screenLockLabel = infoLabel(UICopy.Dashboard.statusScreenLockNotImmediate)
        screenLockLabel.textColor = UITheme.labelColor // 11pt caption: label color for contrast (audit L2)
        screenLockLabel.isHidden = true
        stack.addArrangedSubview(screenLockLabel)
        return stack
    }

    private func buildAlertsSection() -> NSView {
        let stack = section(UICopy.Settings.sectionPhoneAlerts)

        stack.addArrangedSubview(infoLabel(UICopy.Settings.alertMeByLabel))

        ntfyToggle = UITheme.checkbox(UICopy.Settings.ntfyCheckbox, action: #selector(notifyChanged), target: self)
        smtpToggle = UITheme.checkbox(UICopy.Settings.emailCheckbox, action: #selector(notifyChanged), target: self)
        telegramToggle = UITheme.checkbox(UICopy.Settings.telegramCheckbox, action: #selector(notifyChanged), target: self)
        for t in [ntfyToggle!, smtpToggle!, telegramToggle!] {
            t.heightAnchor.constraint(equalToConstant: 28).isActive = true
            A11y.focusRingFix(t)
            a11yOrder.append(t)
        }
        let methodsRow = horizontalStack(spacing: UITheme.spacingL)
        methodsRow.addArrangedSubview(ntfyToggle)
        methodsRow.addArrangedSubview(smtpToggle)
        methodsRow.addArrangedSubview(telegramToggle)
        let methodsSpacer = NSView()
        methodsSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        methodsRow.addArrangedSubview(methodsSpacer)
        stack.addArrangedSubview(methodsRow)

        guidanceLabel = infoLabel("")
        stack.addArrangedSubview(guidanceLabel)

        testNotifyButton = button(UICopy.Dashboard.sendTestAlertButton, action: #selector(sendTestAlert))
        testNotifyResultLabel = infoLabel("")
        testNotifyResultLabel.setAccessibilityElement(false) // empty until a test speaks
        testNotifyResultLabel.textColor = UITheme.labelColor
        let testRow = horizontalStack()
        testRow.addArrangedSubview(testNotifyButton)
        testRow.addArrangedSubview(testNotifyResultLabel)
        stack.addArrangedSubview(testRow)

        lastNotifyTestLabel = infoLabel("")
        lastNotifyTestLabel.setAccessibilityElement(false) // empty until a test time exists
        stack.addArrangedSubview(lastNotifyTestLabel)

        // ntfy fields (shown only when ntfy is on)
        ntfyGroup = verticalStack()
        ntfyServerField = textField(placeholder: UICopy.Settings.ntfyServerPlaceholder)
        ntfyTopicField = secureField(placeholder: UICopy.Settings.ntfyTopicPlaceholder)
        ntfyTopicField.setAccessibilityLabel(UICopy.Settings.ntfyTopicAccessibility)
        ntfyGenerateButton = button(UICopy.Settings.generateTopicButton, action: #selector(generateNtfyTopic))
        A11y.label(ntfyGenerateButton, UICopy.Settings.generateTopicAccessibility)
        let topicRow = horizontalStack()
        topicRow.addArrangedSubview(ntfyTopicField)
        topicRow.addArrangedSubview(ntfyGenerateButton)
        ntfyGroup.addArrangedSubview(ntfyServerField)
        ntfyGroup.addArrangedSubview(topicRow)
        stack.addArrangedSubview(ntfyGroup)

        // Email fields (shown only when Email is on; host/port live in Advanced)
        smtpGroup = verticalStack()
        smtpUserField = textField(placeholder: UICopy.Settings.smtpUserPlaceholder)
        smtpToField = textField(placeholder: UICopy.Settings.smtpRecipientPlaceholder)
        passwordField = secureField(placeholder: UICopy.Settings.appPasswordPlaceholder)
        passwordField.setAccessibilityLabel(UICopy.Settings.appPasswordAccessibility)
        smtpGroup.addArrangedSubview(smtpUserField)
        smtpGroup.addArrangedSubview(smtpToField)
        smtpGroup.addArrangedSubview(passwordField)
        stack.addArrangedSubview(smtpGroup)

        // Telegram fields (shown only when Telegram is on)
        telegramGroup = verticalStack()
        let tokenLabel = infoLabel(UICopy.Settings.telegramTokenLabel)
        telegramTokenField = secureField(placeholder: UICopy.Settings.telegramTokenPlaceholder)
        telegramTokenField.setAccessibilityLabel(UICopy.Settings.telegramTokenLabel)
        let chatLabel = infoLabel(UICopy.Settings.telegramChatIDLabel)
        telegramChatIDField = textField(placeholder: UICopy.Settings.telegramChatIDPlaceholder)
        telegramGroup.addArrangedSubview(tokenLabel)
        telegramGroup.addArrangedSubview(telegramTokenField)
        telegramGroup.addArrangedSubview(chatLabel)
        telegramGroup.addArrangedSubview(telegramChatIDField)
        stack.addArrangedSubview(telegramGroup)
        stretchArrangedWidth(ntfyGroup)
        stretchArrangedWidth(smtpGroup)
        stretchArrangedWidth(telegramGroup)
        return stack
    }

    private func buildRecordingSection() -> NSView {
        let stack = section(SettingsChrome.sectionRecording)

        let recRow = switchRow(title: UICopy.Settings.recordingToggle)
        recordingSwitch = switchValuePairs.last!.control
        stack.addArrangedSubview(recRow)

        recordingPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        recordingPopup.addItems(withTitles: recordingMinuteValues.map { $0 == 1 ? UICopy.Settings.keepOneMinute : UICopy.Settings.keepMinutes($0) })
        recordingPopup.setAccessibilityLabel(UICopy.Settings.keepLastLabel)
        recordingPopup.setContentHuggingPriority(.defaultLow, for: .horizontal)
        recordingPopup.heightAnchor.constraint(equalToConstant: 28).isActive = true
        a11yOrder.append(recordingPopup)
        let keepLabel = UITheme.rowLabel(UICopy.Settings.keepLastLabel)
        fontRowLabels.append(keepLabel) // recording popup carries this AX label; font registry only
        keepLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let keepRow = horizontalStack(spacing: UITheme.spacingM)
        keepRow.addArrangedSubview(keepLabel)
        keepRow.addArrangedSubview(recordingPopup)
        stack.addArrangedSubview(keepRow)

        micStatusLabel = infoLabel("")
        stack.addArrangedSubview(micStatusLabel)

        requestMicButton = button(UICopy.Settings.allowMicrophoneButton, action: #selector(requestMicrophoneAccess))
        let micRow = horizontalStack()
        micRow.addArrangedSubview(requestMicButton)
        let micSpacer = NSView()
        micSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        micRow.addArrangedSubview(micSpacer)
        stack.addArrangedSubview(micRow)

        stack.addArrangedSubview(infoLabel(UICopy.Settings.recordingPrivacy))
        return stack
    }

    private func buildExtraChecksSection() -> NSView {
        let stack = section(UICopy.Settings.sectionExtraChecks)

        stack.addArrangedSubview(infoLabel(UICopy.Settings.presenceChecksWarning))

        let lanRow = switchRow(title: UICopy.Settings.lanCheckToggle)
        lanSwitch = switchValuePairs.last!.control
        stack.addArrangedSubview(lanRow)

        lanKnownIPsLabel = infoLabel(UICopy.Settings.phoneIPLabel)
        lanKnownIPsField = textField(placeholder: UICopy.Settings.phoneIPPlaceholder)
        lanKnownIPsField.setAccessibilityLabel(UICopy.Settings.phoneIPLabel)
        lanKnownIPsField.target = self
        lanKnownIPsField.action = #selector(lanIPFieldChanged)
        let lanStack = verticalStack(spacing: UITheme.spacingXS)
        lanStack.addArrangedSubview(lanKnownIPsLabel)
        lanStack.addArrangedSubview(lanKnownIPsField)
        stretchArrangedWidth(lanStack)
        stack.addArrangedSubview(lanStack)

        lanIPHintLabel = infoLabel("")
        lanIPHintLabel.setAccessibilityElement(false) // empty until an invalid IP speaks
        lanIPHintLabel.textColor = UITheme.labelColor // 11pt caption contrast (audit L2)
        stack.addArrangedSubview(lanIPHintLabel)

        let usbRow = switchRow(title: UICopy.Settings.usbCheckToggle)
        usbSwitch = switchValuePairs.last!.control
        stack.addArrangedSubview(usbRow)
        return stack
    }

    /// Optional Mac sensors. Off by default; when on they only add a
    /// phone check, never a recording or an upload.
    private func buildExtraSensorsSection() -> NSView {
        let stack = section(UICopy.Settings.sectionExtraSensors)
        stack.addArrangedSubview(infoLabel(UICopy.Settings.extraSensorsCaption))

        let motionRow = switchRow(title: UICopy.Settings.motionSensorToggle)
        motionSwitch = switchValuePairs.last!.control
        stack.addArrangedSubview(motionRow)

        let imuRow = switchRow(title: UICopy.Settings.imuSensorToggle)
        imuSwitch = switchValuePairs.last!.control
        stack.addArrangedSubview(imuRow)

        let lightRow = switchRow(title: UICopy.Settings.lightSensorToggle)
        lightSwitch = switchValuePairs.last!.control
        stack.addArrangedSubview(lightRow)

        let micRow = switchRow(title: UICopy.Settings.micSensorToggle)
        micSensorSwitch = switchValuePairs.last!.control
        stack.addArrangedSubview(micRow)

        let cameraRow = switchRow(title: UICopy.Settings.cameraSensorToggle)
        cameraSensorSwitch = switchValuePairs.last!.control
        stack.addArrangedSubview(cameraRow)

        stack.addArrangedSubview(infoLabel(UICopy.Settings.sensorsUnavailableNote))
        return stack
    }

    private func buildAdvancedSection() -> NSView {
        let stack = section(SettingsChrome.sectionAdvanced)

        var r = numericRow(label: UICopy.Settings.triesPerCheckLabel)
        retriesField = r.field; stack.addArrangedSubview(r.row)
        r = numericRow(label: UICopy.Settings.waitPerTryLabel)
        timeoutField = r.field; stack.addArrangedSubview(r.row)
        r = numericRow(label: UICopy.Settings.warningChimeLabel)
        warningField = r.field; stack.addArrangedSubview(r.row)
        // No max-siren-time field: the siren has no time cap by design
        // (stops at unlock, /silence, /disarm, or the battery floor).
        r = numericRow(label: UICopy.Settings.stopSirenBelowBatteryLabel)
        batteryField = r.field; stack.addArrangedSubview(r.row)
        r = numericRow(label: UICopy.Settings.idleCheckLabel)
        idleGuardField = r.field; stack.addArrangedSubview(r.row)

        // SMTP host + port (expert knobs; brief §4)
        smtpHostField = textField(placeholder: UICopy.Settings.smtpHostPlaceholder)
        smtpPortField = numericField(label: UICopy.Settings.smtpPortAccessibility)
        smtpPortField.placeholderString = UICopy.Settings.smtpPortPlaceholder
        let smtpRow = horizontalStack()
        smtpRow.addArrangedSubview(smtpHostField)
        smtpRow.addArrangedSubview(smtpPortField)
        stack.addArrangedSubview(smtpRow)

        // Custom siren picker (brief §4: Advanced)
        let sirenTitle = UITheme.rowLabel(UICopy.Settings.sirenSoundLabel)
        A11y.role(sirenTitle, .staticText)
        a11yOrder.append(sirenTitle) // no control carries this text; it was VO-dropped (C3)
        fontRowLabels.append(sirenTitle)
        sirenValueLabel = NSTextField(labelWithString: UICopy.Settings.builtInSiren)
        A11y.role(sirenValueLabel, .staticText)
        a11yOrder.append(sirenValueLabel)
        fontRowLabels.append(sirenValueLabel)
        sirenValueLabel.font = UITheme.rowLabelFont
        sirenValueLabel.textColor = UITheme.labelColor
        sirenValueLabel.lineBreakMode = .byTruncatingMiddle
        sirenValueLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        sirenValueLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let sirenValueRow = horizontalStack(spacing: UITheme.spacingM)
        sirenValueRow.addArrangedSubview(sirenTitle)
        sirenValueRow.addArrangedSubview(sirenValueLabel)
        stack.addArrangedSubview(sirenValueRow)

        let chooseButton = button(UICopy.Settings.chooseSirenButton, action: #selector(chooseSiren))
        chooseSirenButton = chooseButton
        let builtInButton = button(UICopy.Settings.useBuiltInSirenButton, action: #selector(useBuiltInSiren))
        let sirenButtonsRow = horizontalStack()
        sirenButtonsRow.addArrangedSubview(chooseButton)
        sirenButtonsRow.addArrangedSubview(builtInButton)
        let sirenSpacer = NSView()
        sirenSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        sirenButtonsRow.addArrangedSubview(sirenSpacer)
        stack.addArrangedSubview(sirenButtonsRow)

        // Diagnostics: event-log path (read-only, no settings key).
        let logRow = horizontalStack(spacing: UITheme.spacingM)
        let logTitle = infoLabel(SettingsChrome.logFileLabel)
        let logPath = infoLabel(EventLog.fileURL.path)
        logPathLabel = logPath // stored for applyFonts() (monospaced at caption size)
        logPath.font = NSFont.monospacedSystemFont(ofSize: UITheme.captionFont.pointSize, weight: .regular)
        logPath.lineBreakMode = .byTruncatingMiddle
        logPath.isSelectable = true
        logPath.setContentHuggingPriority(.defaultLow, for: .horizontal)
        logPath.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        logRow.addArrangedSubview(logTitle)
        logRow.addArrangedSubview(logPath)
        stack.addArrangedSubview(logRow)
        return stack
    }

    // MARK: - Sticky footer

    private func buildFooter(into root: NSView) {
        footerView = NSView(frame: NSRect(x: 0, y: 0, width: 470, height: 56))
        footerView.autoresizingMask = [.width, .minYMargin]
        root.addSubview(footerView)

        let sep = UITheme.separatorLine()
        sep.frame = NSRect(x: 0, y: 55, width: 470, height: 1)
        sep.autoresizingMask = [.width, .minYMargin]
        footerSeparator = sep
        footerView.addSubview(sep)

        errorLabel = NSTextField(wrappingLabelWithString: "")
        errorLabel.font = A11y.isHighContrastEnabled
            ? NSFont.systemFont(ofSize: UITheme.captionFont.pointSize, weight: .semibold)
            : UITheme.captionFont
        errorLabel.textColor = UITheme.labelColor // 11pt caption contrast (audit L2)
        errorLabel.frame = NSRect(x: 16, y: 8, width: 262, height: 40)
        errorLabel.autoresizingMask = [.width, .minYMargin]
        footerView.addSubview(errorLabel)
        A11y.role(errorLabel, .staticText)

        cancelButton = UITheme.secondaryButton(UICopy.Settings.cancelButton, action: #selector(cancelTapped), target: self)
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.frame = NSRect(x: 290, y: 14, width: 84, height: 28)
        cancelButton.autoresizingMask = [.minXMargin, .minYMargin]
        footerView.addSubview(cancelButton)

        saveButton = UITheme.primaryButton(UICopy.Settings.saveButton, action: #selector(save), target: self)
        saveButton.frame = NSRect(x: 382, y: 14, width: 84, height: 28)
        saveButton.autoresizingMask = [.minXMargin, .minYMargin]
        footerView.addSubview(saveButton)

        for b in [cancelButton!, saveButton!] {
            A11y.focusRingFix(b)
            A11y.hitTarget(b)
        }
        A11y.order([errorLabel!, cancelButton!, saveButton!], in: footerView)
        layoutFooter()
    }

    /// Footer height grows to fit the error text (capped); the scroll view
    /// shrinks by the same amount. Buttons stay anchored to the footer's
    /// bottom edge on window resize via autoresizing masks.
    private func layoutFooter() {
        guard let footerView, let errorLabel, let scrollView, let root = footerView.superview else { return }
        let w = root.bounds.width
        let buttonsWidth: CGFloat = 16 + 84 + UITheme.spacingS + 84 + 16 // margins + both buttons
        let avail = max(120, w - buttonsWidth)
        let text = currentErrorMessage.isEmpty
            ? (settingsDirty ? "Unsaved changes — Save applies them. Enrolling a phone applies immediately." : "")
            : currentErrorMessage
        errorLabel.stringValue = text
        errorLabel.setAccessibilityElement(!text.isEmpty)
        errorLabel.textColor = currentErrorMessage.isEmpty ? UITheme.secondaryLabel : UITheme.labelColor
        var footerHeight: CGFloat = 56
        if !text.isEmpty {
            let measured = (text as NSString).boundingRect(
                with: NSSize(width: avail, height: 1000),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: errorLabel.font ?? UITheme.captionFont]).height
            footerHeight = min(132, max(56, ceil(measured) + 24))
        }
        footerView.frame = NSRect(x: 0, y: 0, width: w, height: footerHeight)
        footerSeparator.frame = NSRect(x: 0, y: footerHeight - 1, width: w, height: 1)
        errorLabel.frame = NSRect(x: 16, y: 8, width: avail, height: max(0, footerHeight - 16))
        let buttonY = max(6, (footerHeight - 28) / 2)
        saveButton.frame = NSRect(x: w - 16 - 84, y: buttonY, width: 84, height: 28)
        cancelButton.frame = NSRect(x: saveButton.frame.minX - UITheme.spacingS - 84, y: buttonY, width: 84, height: 28)
        let rootHeight = root.bounds.height
        scrollView.frame = NSRect(x: 0, y: footerHeight, width: w, height: max(0, rootHeight - footerHeight))
    }

    /// Focus + scroll-into-view helper for every save-error path (audit #18-1).
    private func focusField(_ field: NSView) {
        field.scrollToVisible(field.bounds)
        window?.makeFirstResponder(field)
    }

    private func showError(_ message: String) {
        currentErrorMessage = message
        errorLabel.stringValue = message
        layoutFooter()
        A11y.announce(message)
    }

    private func clearError() {
        currentErrorMessage = ""
        errorLabel.stringValue = ""
        layoutFooter()
    }

    // MARK: - Load / refresh of values

    private var loginEnabledAtLoad = false
    private var holdApproveButtonStorage: NSButton?
    private var chooseSirenButton: NSButton!
    private var loadedFieldSnapshot: [ObjectIdentifier: String] = [:]
    private var loadedNumericSnapshot: [ObjectIdentifier: String] = [:]
    private var loadedModeIndex = -1
    private var loadedRecordingIndex = -1
    private var currentErrorMessage = ""
    private var testDirtyObserver: NSObjectProtocol?
    private var lastGuidanceAnnounced = ""
    private var lanHintAnnounced = false
    private var enrollGeneration = 0
    private var checkGeneration = 0
    private var testGeneration = 0
    private var lastVerifiedAddress = ""

    private var testSensitiveFields: [NSTextField] {
        [addressField, ntfyServerField, ntfyTopicField, smtpUserField, smtpToField, smtpHostField, smtpPortField, passwordField, telegramTokenField, telegramChatIDField]
    }

    private func loadValues() {
        // Live truth (see `settings` doc); injected value kept in sync.
        let s = engine.settings
        settings = s
        lastVerifiedAddress = s.phoneAddress
        // Reset in-flight disables from a previous present (audit L5).
        enrollButton.isEnabled = true
        addressField.isEnabled = true
        checkPhoneButton.isEnabled = true
        testNotifyButton.isEnabled = true

        addressField.stringValue = s.phoneAddress
        modePopup.selectItem(withTitle: s.alarmModeRaw)

        loginSwitch.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
        loginEnabledAtLoad = (SMAppService.mainApp.status == .enabled)
        lidSwitch.state = s.checkOnLidOpen ? .on : .off
        powerSwitch.state = s.checkOnPowerDisconnect ? .on : .off
        confirmSwitch.state = s.confirmBeforeSiren ? .on : .off
        instantSwitch.state = s.instantSiren ? .on : .off
        for pair in switchValuePairs { updateSwitchValueLabel(pair) }
        updateScreenLockRow()

        let enabledMethods = s.notifyMethods
        ntfyToggle.state = enabledMethods.contains(.ntfy) ? .on : .off
        smtpToggle.state = enabledMethods.contains(.smtp) ? .on : .off
        telegramToggle.state = enabledMethods.contains(.telegram) ? .on : .off
        ntfyServerField.stringValue = s.ntfyServer
        ntfyTopicField.stringValue = ""
        updateNtfyPlaceholder()
        smtpUserField.stringValue = s.smtpUser
        smtpToField.stringValue = s.smtpTo
        smtpHostField.stringValue = s.smtpHost
        smtpPortField.stringValue = "\(s.smtpPort)"
        passwordField.stringValue = ""
        updatePasswordPlaceholder()
        telegramChatIDField.stringValue = s.telegramChatID
        telegramTokenField.stringValue = ""
        updateTelegramPlaceholder()
        updateLastNotifyTestLabel()
        notifyChanged()

        recordingSwitch.state = s.recordingEnabled ? .on : .off
        if let pair = switchValuePairs.first(where: { $0.control === recordingSwitch }) {
            updateSwitchValueLabel(pair)
        }
        if let idx = recordingMinuteValues.firstIndex(of: s.recordingMinutes) {
            recordingPopup.selectItem(at: idx)
        } else {
            recordingPopup.selectItem(at: 2)
        }
        updateMicAccessUI()

        lanSwitch.state = s.lanProbeEnabled ? .on : .off
        usbSwitch.state = s.usbProbeEnabled ? .on : .off
        motionSwitch.state = s.isSignalEnabled(.motion) ? .on : .off
        imuSwitch.state = s.isSignalEnabled(.imu) ? .on : .off
        lightSwitch.state = s.isSignalEnabled(.light) ? .on : .off
        micSensorSwitch.state = s.isSignalEnabled(.microphone) ? .on : .off
        cameraSensorSwitch.state = s.isSignalEnabled(.camera) ? .on : .off
        for sw in [lanSwitch!, usbSwitch!, motionSwitch!, imuSwitch!, lightSwitch!, micSensorSwitch!, cameraSensorSwitch!] {
            if let pair = switchValuePairs.first(where: { $0.control === sw }) {
                updateSwitchValueLabel(pair)
            }
        }
        lanKnownIPsField.stringValue = s.lanKnownIPs
        lanProbeChanged()
        updateLanIPHint()

        pendingSirenURL = nil
        pendingSirenCleared = false
        sirenValueLabel.stringValue = s.customSirenPath.isEmpty
            ? UICopy.Settings.builtInSiren
            : (s.customSirenPath as NSString).lastPathComponent

        retriesField.stringValue = "\(s.retries)"
        timeoutField.stringValue = "\(s.pageTimeoutSeconds)"
        warningField.stringValue = "\(s.warningSeconds)"
        batteryField.stringValue = "\(s.batteryFloorPercent)"
        idleGuardField.stringValue = "\(s.idleGuardMinutes)"
        lidAngleField.stringValue = "\(s.lidCloseAngleDegrees)"

        // Dirty tracking (audit M3): test buttons exercise SAVED config,
        // so field edits disable them until Save.
        loadedFieldSnapshot = Dictionary(uniqueKeysWithValues: testSensitiveFields.map { (ObjectIdentifier($0), $0.stringValue) })
        loadedNumericSnapshot = Dictionary(uniqueKeysWithValues: [retriesField, timeoutField, warningField, batteryField, idleGuardField, lidAngleField].map { (ObjectIdentifier($0), $0.stringValue) })
        loadedModeIndex = modePopup.indexOfSelectedItem
        loadedRecordingIndex = recordingPopup.indexOfSelectedItem
        refreshTestButtonsEnabled()
    }

    private func refreshTestButtonsEnabled() {
        let dirty = testSensitiveFields.contains { $0.stringValue != (loadedFieldSnapshot[ObjectIdentifier($0)] ?? "") }
        checkPhoneButton.isEnabled = !dirty
        testNotifyButton.isEnabled = !dirty
        testNotifyResultLabel.textColor = UITheme.labelColor
        if dirty {
            testNotifyResultLabel.stringValue = UICopy.Settings.saveFirstToTest
        } else if testNotifyResultLabel.stringValue == UICopy.Settings.saveFirstToTest {
            testNotifyResultLabel.stringValue = ""
        }
        testNotifyResultLabel.setAccessibilityElement(!testNotifyResultLabel.stringValue.isEmpty)
    }

    private func updateScreenLockRow() {
        let immediate = engine.screenLockImmediate
        screenLockLabel.isHidden = immediate
        screenLockLabel.setAccessibilityElement(!immediate)
        if !immediate {
            screenLockLabel.stringValue = UICopy.Dashboard.statusScreenLockNotImmediate
        }
    }

    private func updateLastNotifyTestLabel() {
        guard let at = engine.settings.lastNotifyTestAt else {
            lastNotifyTestLabel.stringValue = ""
            lastNotifyTestLabel.setAccessibilityElement(false)
            return
        }
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        lastNotifyTestLabel.stringValue = "Last verified: \(f.string(from: at))"
        lastNotifyTestLabel.setAccessibilityElement(true)
    }

    private func updatePasswordPlaceholder() {
        let saved = Keychain.secretPresent(Keychain.account)
        passwordField.placeholderString = saved
            ? UICopy.Settings.appPasswordSavedPlaceholder
            : UICopy.Settings.appPasswordPlaceholder
        A11y.label(passwordField, saved ? "App password, saved" : UICopy.Settings.appPasswordAccessibility,
                   help: saved ? "Leave blank to keep the saved app password." : nil)
    }

    private func updateTelegramPlaceholder() {
        let saved = Keychain.secretPresent(Keychain.telegramAccount)
        telegramTokenField.placeholderString = saved
            ? UICopy.Settings.telegramTokenSavedPlaceholder
            : UICopy.Settings.telegramTokenPlaceholder
        A11y.label(telegramTokenField, saved ? "Telegram bot token, saved" : "Telegram bot token",
                   help: saved ? "Leave blank to keep the saved bot token." : nil)
    }

    private func updateNtfyPlaceholder() {
        let saved = Keychain.secretPresent(Keychain.ntfyTopicAccount)
        ntfyTopicField.placeholderString = saved
            ? UICopy.Settings.ntfyTopicSavedPlaceholder
            : UICopy.Settings.ntfyTopicPlaceholder
        A11y.label(ntfyTopicField, saved ? "ntfy topic, saved" : "ntfy topic",
                   help: saved ? "Leave blank to keep the saved ntfy topic." : nil)
    }

    private func updateMicAccessUI() {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        let granted = status == .authorized
        let word: String
        switch status {
        case .authorized: word = UICopy.Settings.microphoneGranted
        case .notDetermined: word = UICopy.Settings.microphoneNotAskedYet
        case .denied, .restricted: word = UICopy.Settings.microphoneDenied
        @unknown default: word = UICopy.Settings.microphoneDenied
        }
        micStatusLabel.stringValue = word
        requestMicButton.isHidden = granted
        requestMicButton.isEnabled = !granted
    }

    // MARK: - Actions: phone

    private func setPhoneStatus(_ text: String) {
        phoneStatusLabel.stringValue = text
        phoneStatusLabel.isHidden = text.isEmpty
        phoneStatusLabel.setAccessibilityElement(!text.isEmpty)
    }

    @objc private func enroll() {
        guard enrollButton.isEnabled else { return }
        let address = addressField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty, settingsIsValidBluetoothAddress(address) else {
            showError(UICopy.Errors.bluetoothAddress)
            focusField(addressField)
            return
        }
        enrollGeneration += 1
        let gen = enrollGeneration
        enrollButton.isEnabled = false
        addressField.isEnabled = false
        setPhoneStatus(UICopy.Errors.enrollChecking)
        A11y.announce(UICopy.Errors.enrollChecking)
        engine.enroll(address: address) { [weak self] found, _ in
            guard let self, self.enrollGeneration == gen else { return }
            let msg = found >= 4
                ? UICopy.Errors.enrollAccepted(found)
                : UICopy.Errors.enrollRejected(found)
            self.setPhoneStatus(msg)
            A11y.announce(msg)
            self.enrollButton.isEnabled = true
            self.addressField.isEnabled = true
            if self.window?.firstResponder == nil || self.window?.firstResponder === self.enrollButton {
                self.focusField(self.enrollButton)
            }
            if found >= 4 {
                self.addressField.stringValue = self.engine.settings.phoneAddress
                self.lastVerifiedAddress = self.addressField.stringValue
                self.loadedFieldSnapshot[ObjectIdentifier(self.addressField)] = self.addressField.stringValue
                self.refreshTestButtonsEnabled()
            }
        }
    }

    @objc private func checkPhone() {
        checkGeneration += 1
        let gen = checkGeneration
        checkPhoneButton.isEnabled = false
        setPhoneStatus(UICopy.Dashboard.checkingPhone)
        A11y.announce(UICopy.Dashboard.checkingPhone)
        engine.testPageNow { [weak self] out in
            guard let self, self.checkGeneration == gen else { return }
            let s = "\(settingsPhoneCheckWord(out.result.rawValue)) — \(out.detail) (\(String(format: "%.1f", out.elapsed))s)"
            self.setPhoneStatus(s)
            A11y.announce(s)
            self.checkPhoneButton.isEnabled = true
            if self.window?.isVisible == true, (self.window?.firstResponder == nil || self.window?.firstResponder === self.checkPhoneButton) {
                self.focusField(self.checkPhoneButton)
            }
        }
    }

    // MARK: - Actions: alerts

    @objc private func notifyChanged() {
        let ntfy = ntfyToggle.state == .on
        let smtp = smtpToggle.state == .on
        let telegram = telegramToggle.state == .on
        ntfyGroup.isHidden = !ntfy
        smtpGroup.isHidden = !smtp
        telegramGroup.isHidden = !telegram
        var parts: [String] = []
        if ntfy { parts.append(UICopy.Guidance.ntfy) }
        if smtp { parts.append(UICopy.Guidance.email) }
        if telegram { parts.append(UICopy.Guidance.telegram) }
        if parts.isEmpty {
            guidanceLabel.stringValue = UICopy.Guidance.noPhoneAlerts
        } else {
            var activeNames: [String] = []
            if ntfy { activeNames.append(Notifier.shortName(.ntfy)) }
            if smtp { activeNames.append(Notifier.shortName(.smtp)) }
            if telegram { activeNames.append(Notifier.shortName(.telegram)) }
            parts.append(UICopy.Guidance.activeMethods(activeNames.joined(separator: ", ")))
            guidanceLabel.stringValue = parts.joined(separator: "\n\n") // blank line between method paragraphs
        }
        if window?.isVisible == true, guidanceLabel.stringValue != lastGuidanceAnnounced {
            lastGuidanceAnnounced = guidanceLabel.stringValue
            A11y.announce(guidanceLabel.stringValue)
        }
    }

    @objc private func sendTestAlert() {
        testNotifyButton.isEnabled = false
        testNotifyResultLabel.textColor = UITheme.labelColor
        testNotifyResultLabel.stringValue = UICopy.Dashboard.sendingTestAlert
        testNotifyResultLabel.setAccessibilityElement(true)
        A11y.announce(UICopy.Dashboard.sendingTestAlert)
        testGeneration += 1
        let gen = testGeneration
        engine.sendTestNotification { [weak self] ok, msg in
            guard let self, self.testGeneration == gen else { return }
            self.testNotifyResultLabel.stringValue = msg
            self.testNotifyResultLabel.setAccessibilityElement(!msg.isEmpty)
            self.testNotifyResultLabel.textColor = ok ? UITheme.labelColor : UITheme.danger
            self.testNotifyButton.isEnabled = true
            self.updateLastNotifyTestLabel()
            if self.window?.isVisible == true, (self.window?.firstResponder == nil || self.window?.firstResponder === self.testNotifyButton) {
                self.focusField(self.testNotifyButton)
            }
            A11y.announce(msg)
        }
    }

    @objc private func generateNtfyTopic() {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-")
        let limit = 256 - (256 % alphabet.count) // rejection sampling: bytes >= limit are dropped, so no modulo bias
        var topic = ""
        while topic.count < 32 {
            var byte: UInt8 = 0
            guard SecRandomCopyBytes(kSecRandomDefault, 1, &byte) == errSecSuccess else {
                showError(UICopy.Errors.generateTopicFailed)
                return
            }
            if Int(byte) >= limit { continue }
            topic.append(alphabet[Int(byte) % alphabet.count])
        }
        ntfyTopicField.stringValue = topic
        A11y.announce("New ntfy topic generated. Save to keep it.")
        focusField(ntfyTopicField)
    }

    // MARK: - Actions: recording / extra checks

    @objc private func requestMicrophoneAccess() {
        requestMicButton.isEnabled = false
        AudioRecorder().requestPermission { [weak self] granted in
            DispatchQueue.main.async {
                self?.updateMicAccessUI()
                A11y.announce(granted ? "Microphone access granted." : "Microphone access denied.")
            }
        }
    }

    @objc private func lanProbeChanged() {
        let on = lanSwitch.state == .on
        lanKnownIPsField.isEnabled = on
        lanKnownIPsLabel.isEnabled = on
    }

    @objc private func lanIPFieldChanged() {
        updateLanIPHint()
    }

    private func updateLanIPHint() {
        let raw = lanKnownIPsField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let showHint = !raw.isEmpty && !settingsLanKnownIPsAreValid(raw)
        lanIPHintLabel.stringValue = showHint ? UICopy.Settings.lanIPHintError : ""
        lanIPHintLabel.setAccessibilityElement(showHint)
        if showHint && !lanHintAnnounced { A11y.announce(UICopy.Settings.lanIPHintError) }
        lanHintAnnounced = showHint
    }

    // MARK: - Actions: advanced (siren picker)

    @objc private func chooseSiren() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.audio]
        panel.prompt = UICopy.Settings.sirenFilePrompt
        if panel.runModal() == .OK, let url = panel.url {
            pendingSirenURL = url
            pendingSirenCleared = false
            sirenValueLabel.stringValue = url.lastPathComponent
            A11y.announce("Custom siren: \(url.lastPathComponent)")
        }
    }

    @objc private func useBuiltInSiren() {
        pendingSirenURL = nil
        pendingSirenCleared = true
        sirenValueLabel.stringValue = UICopy.Settings.builtInSiren
        A11y.announce("Using built-in siren")
    }

    // MARK: - Save / cancel

    private var holdApproveInFlight = false

    @objc private func approveHold() {
        guard !holdApproveInFlight else { return }
        holdApproveInFlight = true
        holdApproveButtonStorage?.isEnabled = false
        engine.approveLidHold { [weak self] ok in
            guard let self else { return }
            self.holdApproveInFlight = false
            if ok { self.engine.armNow() } // failed auth must never arm (planner P0)
            self.refresh()
            if ok {
                A11y.announce("Sleep hold approved — protection is on.")
            } else {
                self.showError("Sleep hold could not be approved. Check the password prompt, then try again.")
            }
        }
    }

    @objc private func cancelTapped() { window?.close() }

    private func parseInt(_ f: NSTextField, _ range: ClosedRange<Int>, _ name: String) -> Int? {
        let text = f.stringValue.trimmingCharacters(in: .whitespaces)
        guard let n = intFormatter().number(from: text)?.intValue, range.contains(n) else {
            showError(UICopy.Errors.wholeNumber(name, range.lowerBound, range.upperBound))
            focusField(f)
            return nil
        }
        return n
    }

    @objc private func save() {
        clearError()
        let wasArmed = engine.armed
        guard let retries = parseInt(retriesField, 1...5, UICopy.Errors.fieldTriesPerCheck),
              let timeout = parseInt(timeoutField, 1...10, UICopy.Errors.fieldWaitPerTry),
              let warning = parseInt(warningField, 0...300, UICopy.Errors.fieldWarningChime),
              let battery = parseInt(batteryField, 0...100, UICopy.Errors.fieldBatteryPercent),
              let idleGuard = parseInt(idleGuardField, 0...60, UICopy.Errors.fieldIdleMinutes),
              let lidAngle = parseInt(lidAngleField, 0...90, UICopy.Errors.fieldLidAngle),
              let port = parseInt(smtpPortField, 1...65535, UICopy.Errors.fieldMailPort) else { return }

        let address = addressField.stringValue.trimmingCharacters(in: .whitespaces)
        if !address.isEmpty && !settingsIsValidBluetoothAddress(address) {
            showError(UICopy.Errors.bluetoothAddress)
            focusField(addressField)
            return
        }
        if recordingSwitch.state == .on, AVCaptureDevice.authorizationStatus(for: .audio) != .authorized {
            showError(UICopy.Errors.recordingNeedsMicrophone); focusField(requestMicButton)
            return
        }
        if !address.isEmpty, address.caseInsensitiveCompare(lastVerifiedAddress) != .orderedSame {
            showError(UICopy.Errors.addressNotVerified)
            focusField(addressField)
            return
        }

        let ntfyTopicToSave: String? = !ntfyTopicField.stringValue.isEmpty ? ntfyTopicField.stringValue : nil
        var ntfyShortWarning: String?
        if let topic = ntfyTopicToSave {
            let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
            if topic.count > 64 || topic.rangeOfCharacter(from: allowed.inverted) != nil {
                showError(UICopy.Errors.ntfyTopicCharacters)
                focusField(ntfyTopicField)
                return
            }
            if topic.count < 16 {
                showError(UICopy.Errors.ntfyTopicTooShort)
                focusField(ntfyTopicField)
                return
            }
            if topic.count < 32 {
                ntfyShortWarning = UICopy.Errors.ntfyTopicWeakWarning
            }
        }

        let lanKnownIPsRaw = lanKnownIPsField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        updateLanIPHint()
        var lanIPWarning: String?
        if !lanKnownIPsRaw.isEmpty && !settingsLanKnownIPsAreValid(lanKnownIPsRaw) {
            lanIPWarning = UICopy.Errors.lanIPSavedWarning
        }

        var newCustomSirenPath: String?
        if pendingSirenCleared {
            newCustomSirenPath = ""
        } else if let url = pendingSirenURL {
            let ext = url.pathExtension.lowercased()
            guard !ext.isEmpty else {
                showError(UICopy.Errors.sirenNoExtension); focusField(chooseSirenButton)
                return
            }
            guard let audioFile = try? AVAudioFile(forReading: url), audioFile.fileFormat.sampleRate > 0,
                  Double(audioFile.length) / audioFile.fileFormat.sampleRate >= 1.0 else {
                showError(UICopy.Errors.sirenCopyFailed); focusField(chooseSirenButton)
                return
            }
            do {
                let soundsDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("Lidvero/Sounds", isDirectory: true) // pre-rename siren copies stay readable via the stored absolute customSirenPath
                try FileManager.default.createDirectory(at: soundsDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                let dest = soundsDir.appendingPathComponent("siren.\(ext)")
                if url.path != dest.path {
                    // Atomic: copy to a unique sibling temp, then replace —
                    // a failed copy never destroys the previous siren (audit #17-6).
                    let tmpDest = soundsDir.appendingPathComponent("siren.\(ext).tmp-\(UUID().uuidString)")
                    try FileManager.default.copyItem(at: url, to: tmpDest)
                    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tmpDest.path)
                    if FileManager.default.fileExists(atPath: dest.path) {
                        _ = try FileManager.default.replaceItemAt(dest, withItemAt: tmpDest, backupItemName: nil, options: [])
                    } else {
                        try FileManager.default.moveItem(at: tmpDest, to: dest)
                    }
                }
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dest.path)
                newCustomSirenPath = dest.path
            } catch {
                showError(UICopy.Errors.sirenCopyFailed); focusField(chooseSirenButton)
                return
            }
        }

        var s = settings
        s.phoneAddress = address // cleared field = unenroll (audit M7)
        s.retries = retries
        s.pageTimeoutSeconds = timeout
        s.warningSeconds = warning
        s.batteryFloorPercent = battery
        s.alarmModeRaw = modePopup.titleOfSelectedItem ?? AlarmMode.chimeOnly.rawValue
        s.checkOnLidOpen = lidSwitch.state == .on
        s.confirmBeforeSiren = confirmSwitch.state == .on
        s.instantSiren = instantSwitch.state == .on
        s.checkOnPowerDisconnect = powerSwitch.state == .on
        s.idleGuardMinutes = idleGuard
        s.lidCloseAngleDegrees = lidAngle
        s.recordingEnabled = recordingSwitch.state == .on
        if recordingMinuteValues.indices.contains(recordingPopup.indexOfSelectedItem) {
            s.recordingMinutes = recordingMinuteValues[recordingPopup.indexOfSelectedItem]
        }
        if let newCustomSirenPath { s.customSirenPath = newCustomSirenPath }

        var selectedNotifyMethods: [NotifyMethod] = []
        if ntfyToggle.state == .on { selectedNotifyMethods.append(.ntfy) }
        if smtpToggle.state == .on { selectedNotifyMethods.append(.smtp) }
        if telegramToggle.state == .on { selectedNotifyMethods.append(.telegram) }
        // Channel validation (audit M8): an enabled channel must have
        // valid fields + a saved secret before Save succeeds.
        if selectedNotifyMethods.contains(.telegram) {
            let chatID = telegramChatIDField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let validChat = !chatID.isEmpty && chatID.count <= 64 && !chatID.unicodeScalars.contains(where: { $0 < " " || $0 == "\u{7f}" || $0.properties.isWhitespace })
            if !validChat {
                showError(UICopy.Errors.telegramChatIDInvalid)
                focusField(telegramChatIDField)
                return
            }
            if !Keychain.secretPresent(Keychain.telegramAccount), telegramTokenField.stringValue.isEmpty {
                showError(UICopy.Errors.telegramTokenInvalid); focusField(telegramTokenField)
                return
            }
        }
        if selectedNotifyMethods.contains(.smtp) {
            func addrOK(_ s: String) -> Bool {
                !s.isEmpty && !s.unicodeScalars.contains(where: { $0 < " " || $0 == "\u{7f}" || $0 == " " || $0 == "<" || $0 == ">" })
            }
            if !addrOK(smtpUserField.stringValue) || !addrOK(smtpToField.stringValue) || smtpHostField.stringValue.trimmingCharacters(in: .whitespaces).isEmpty {
                showError(UICopy.Errors.emailAddressInvalid); focusField(smtpUserField)
                return
            }
            if !Keychain.secretPresent(Keychain.account), passwordField.stringValue.isEmpty {
                showError(UICopy.Errors.emailPasswordMissing); focusField(passwordField)
                return
            }
        }
        if selectedNotifyMethods.contains(.ntfy) {
            let server = ntfyServerField.stringValue.trimmingCharacters(in: .whitespaces)
            let host = URL(string: server)?.host?.lowercased()
            let isLocal = host == "localhost" || host == "127.0.0.1" || host == "::1"
            if !(URL(string: server)?.scheme?.lowercased() == "https" || isLocal) {
                showError(UICopy.Errors.ntfyBadServerAddress); focusField(ntfyServerField)
                return
            }
            if !Keychain.secretPresent(Keychain.ntfyTopicAccount), ntfyTopicField.stringValue.isEmpty {
                showError(UICopy.Errors.ntfyTopicMissing); focusField(ntfyTopicField)
                return
            }
        }

        s.notifyMethodsRaw = selectedNotifyMethods.map(\.rawValue).joined(separator: ",")
        s.ntfyServer = ntfyServerField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        s.smtpUser = smtpUserField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        s.smtpTo = smtpToField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        s.smtpHost = smtpHostField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        s.smtpPort = port
        if s.notifyMethods.contains(.telegram) { s.telegramChatID = telegramChatIDField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }
        s.lanProbeEnabled = lanSwitch.state == .on
        s.lanKnownIPs = lanKnownIPsRaw
        s.usbProbeEnabled = usbSwitch.state == .on
        var signals = s.enabledSignals
        if motionSwitch.state == .on { signals.insert(.motion) } else { signals.remove(.motion) }
        if imuSwitch.state == .on { signals.insert(.imu) } else { signals.remove(.imu) }
        if lightSwitch.state == .on { signals.insert(.light) } else { signals.remove(.light) }
        if micSensorSwitch.state == .on { signals.insert(.microphone) } else { signals.remove(.microphone) }
        if cameraSensorSwitch.state == .on { signals.insert(.camera) } else { signals.remove(.camera) }
        s.enabledSignals = signals

        // Attempt launch-at-login BEFORE persisting (pre-check status for
        // idempotence), then persist settings, then secrets + re-arm —
        // same order/semantics as the old window.
        var launchMessage: String?
        let loginStatus = SMAppService.mainApp.status
        do {
            if loginSwitch.state == .on {
                if loginStatus == .enabled {
                    // Already registered; skip register().
                } else if loginStatus == .requiresApproval {
                    launchMessage = UICopy.Errors.launchNeedsApproval
                } else {
                    try SMAppService.mainApp.register()
                }
            } else if loginSwitch.state == .off, loginEnabledAtLoad, loginStatus == .enabled {
                // Only unregister what this window turned off (audit M6):
                // an external approval while Settings sat open survives Save.
                try SMAppService.mainApp.unregister()
            }
        } catch {
            launchMessage = UICopy.Errors.launchFailed
        }

        engine.settings = s
        engine.reconcileSensors() // start/stop the optional sensor readers to match the new toggles
        settings = s
        let passwordSaved = persistPasswordAndArmed(wasArmed: wasArmed)

        var telegramSaved = true
        let trimmedToken = telegramTokenField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.notifyMethods.contains(.telegram) && !trimmedToken.isEmpty {
            if Keychain.setTelegramToken(trimmedToken) {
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
        if !passwordSaved { messages.append(UICopy.Errors.passwordSaveFailed) }
        if !telegramSaved { messages.append(UICopy.Errors.telegramTokenSaveFailed) }
        if !ntfySaved { messages.append(UICopy.Errors.ntfyTopicSaveFailed) }
        if let ntfyShortWarning { messages.append(ntfyShortWarning) }
        if let lanIPWarning { messages.append(lanIPWarning) }
        // M3: `build.sh install` also installs a LaunchAgent, which the
        // Login Item toggle does not unregister — say so in the footer
        // instead of letting "Launch at login off" overclaim. Registration
        // behavior itself is unchanged above.
        if loginSwitch.state == .off,
           FileManager.default.fileExists(atPath: NSHomeDirectory() + "/Library/LaunchAgents/com.lidvero.app.plist") {
            messages.append(UICopy.Errors.launchAgentCoexistsNote)
        }

        if messages.isEmpty {
            A11y.announce(UICopy.Errors.settingsSavedPrefix)
            window?.close()
        } else {
            // Settings already persisted; keep the window open (secret
            // fields that failed are not cleared) and say what happened.
            let text = UICopy.Errors.settingsSavedPrefix + messages.joined(separator: "\n")
            errorLabel.stringValue = text
            layoutFooter()
            A11y.announce(text)
        }
    }

    private func persistPasswordAndArmed(wasArmed: Bool) -> Bool {
        var ok = true
        let trimmedPassword = passwordField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedPassword.isEmpty {
            if Keychain.setPassword(trimmedPassword) {
                passwordField.stringValue = ""
                updatePasswordPlaceholder()
            } else {
                ok = false
            }
        }
        if wasArmed { engine.armNow() } // disarmed save preserves armed/snoozed state (audit H1)
        return ok
    }
}
