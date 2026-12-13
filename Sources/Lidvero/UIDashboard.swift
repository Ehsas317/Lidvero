import AppKit

// MARK: - Dashboard popover (redesigned, brief §1/§2/§3/§5)
//
// Self-contained replacement for UI.swift's DashboardViewController.
// Four things in read order: status pill, protection sentence, phone-evidence
// line, alerts line (screen-lock fault demoted to a caption under the
// protection sentence; RSSI-as-band-word only, raw dBm/counts/last-alarm
// stay in the Log). All copy comes from UICopy except the few glue phrases
// the brief fixes verbatim and UICopy has no string for (documented inline).
// All visuals come from UITheme/UIMotion/UIAccessibility — this file adds
// no tokens, colours, or animation curves of its own.
//
// Threading: the class is @MainActor; `refresh()` must be called on the
// main thread. Engine is @MainActor and fires `onChange` on main, so the
// caller (UI.swift) wires `engine.onChange` → `panel.refresh()` and hops
// to main there if needed. No timers are started here.
//
// Panic safety (brief §5): "Sound siren" sits alone below a separator and
// needs an NSAlert confirm (default button = Cancel). It is also disabled
// while warning/alarming (the engine no-ops there anyway).

@MainActor
final class DashboardPanelViewController: NSViewController {

    // Dependencies (callbacks keep window/popover ownership in UI.swift).
    private let engine: Engine
    private let onOpenSettings: () -> Void
    private let onOpenLog: () -> Void

    // MARK: Views (internal, not private, so the throwaway harness in the
    // build report can read them; same-module access only in production)

    let pillContainer = NSView()
    let pillSymbolView = NSImageView()
    let pillLabel = NSTextField(labelWithString: "")
    let titleLabel = NSTextField(labelWithString: UICopy.Dashboard.title)
    let shieldView = NSImageView()
    let protectionLabel = NSTextField(wrappingLabelWithString: "")
    let captionLabel = NSTextField(wrappingLabelWithString: "")
    let phoneLabel = NSTextField(wrappingLabelWithString: "")
    let alertsLabel = NSTextField(wrappingLabelWithString: "")
    let sensorPanel = SensorPanelView()
    let armButton: NSButton
    let snoozeButton: NSButton
    let checkPhoneButton: NSButton
    let testAlertButton: NSButton
    let panicButton: NSButton
    let settingsButton: NSButton
    let logButton: NSButton

    // MARK: Layout constants (brief §1 sizes; width fixed, height dynamic)

    private let width: CGFloat = 320
    private let pad: CGFloat = UITheme.spacingL // 16
    private var storedContentSize = NSSize(width: 320, height: 252)

    /// Popover content size. Width is fixed at 320; height grows/shrinks
    /// with wrapped text and caption visibility (see `layout()`).
    var contentSize: NSSize { storedContentSize }

    // MARK: Transient / edge state

    /// Result of a manual "Check phone" (engine.testPageNow does not write
    /// lastResult, so the outcome is carried here until a real check —
    /// identified by a changed `lastCheckAt` stamp — supersedes it).
    private var transientPhoneText: String?
    private var transientBaseStamp: String?
    private var testAlertInFlight = false
    private var appliedFontSignature = ""
    private var alarmPulseRunning = false
    private var currentPillSymbolName = ""
    private var lastPillBackgroundColor: CGColor?

    private struct Snapshot: Equatable {
        let state: EngineState
        let armed: Bool
        let snoozed: Bool
    }
    private var lastSnapshot: Snapshot?

    // MARK: Init

    init(engine: Engine,
         onOpenSettings: @escaping () -> Void,
         onOpenLog: @escaping () -> Void) {
        self.engine = engine
        self.onOpenSettings = onOpenSettings
        self.onOpenLog = onOpenLog
        self.armButton = UITheme.primaryButton(UICopy.Dashboard.turnProtectionOn,
                                               action: #selector(toggleArm),
                                               target: nil)
        armButton.keyEquivalent = "" // Return must activate the FOCUSED control, never toggle protection (audit #16-1)
        self.snoozeButton = UITheme.secondaryButton(UICopy.Dashboard.snoozeButton,
                                                    action: #selector(toggleSnooze),
                                                    target: nil)
        self.checkPhoneButton = UITheme.secondaryButton(UICopy.Dashboard.checkPhoneButton,
                                                        action: #selector(checkPhone),
                                                        target: nil)
        self.testAlertButton = UITheme.secondaryButton(UICopy.Dashboard.sendTestAlertButton,
                                                       action: #selector(sendTestAlert),
                                                       target: nil)
        self.panicButton = UITheme.secondaryButton(UICopy.Dashboard.soundSirenButton,
                                                   action: #selector(confirmPanic),
                                                   target: nil)
        panicButton.bezelColor = UITheme.danger.withAlphaComponent(0.15) // destructive weight
        self.settingsButton = UITheme.secondaryButton(UICopy.Dashboard.settingsButton,
                                                      action: #selector(openSettings),
                                                      target: nil)
        self.logButton = UITheme.secondaryButton(UICopy.Dashboard.logButton,
                                                 action: #selector(openLog),
                                                 target: nil)
        super.init(nibName: nil, bundle: nil)
        // Buttons need a live target; factory target is nil because `self`
        // does not exist until super.init returns.
        for button in allButtons { button.target = self }
        preferredContentSize = storedContentSize
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    static func make(engine: Engine,
                     onOpenSettings: @escaping () -> Void,
                     onOpenLog: @escaping () -> Void) -> DashboardPanelViewController {
        DashboardPanelViewController(engine: engine,
                                     onOpenSettings: onOpenSettings,
                                     onOpenLog: onOpenLog)
    }

    private var allButtons: [NSButton] {
        [armButton, snoozeButton, checkPhoneButton, testAlertButton,
         panicButton, settingsButton, logButton]
    }

    // MARK: - View hierarchy (code-only, built in loadView)

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: width, height: storedContentSize.height))
        view = root

        shieldView.image = UIIdentity.symbolImage(UIIdentity.menuBarSymbolName, pointSize: 20, weight: .semibold)
        shieldView.contentTintColor = UITheme.labelColor
        shieldView.imageScaling = .scaleNone
        root.addSubview(shieldView)

        titleLabel.font = UITheme.titleFont
        titleLabel.textColor = UITheme.labelColor
        shieldView.setAccessibilityElement(false)
        titleLabel.setAccessibilityElement(false) // popover purpose carries it; avoid orphan stops
        root.addSubview(titleLabel)

        // Pill: tinted rounded container + symbol + text label (brief §6#9:
        // rounded pill ratified, isBezeled=false — an NSTextField pill field
        // would have no place for the SF Symbol).
        pillContainer.wantsLayer = true
        pillContainer.layer?.cornerRadius = 10
        pillContainer.layer?.masksToBounds = true
        pillLabel.font = UITheme.pillFont
        pillLabel.setAccessibilityElement(false) // pill container speaks once
        pillSymbolView.setAccessibilityElement(false)
        pillLabel.textColor = UITheme.labelColor
        pillLabel.alignment = .left
        pillLabel.isBezeled = false
        pillLabel.drawsBackground = false
        pillLabel.isEditable = false
        pillLabel.isSelectable = false
        pillSymbolView.imageScaling = .scaleProportionallyDown
        pillContainer.addSubview(pillSymbolView)
        pillContainer.addSubview(pillLabel)
        root.addSubview(pillContainer)

        protectionLabel.font = UITheme.valueFont
        protectionLabel.textColor = UITheme.labelColor
        root.addSubview(protectionLabel)

        captionLabel.font = UITheme.captionFont
        captionLabel.textColor = UITheme.secondaryLabel
        root.addSubview(captionLabel)

        phoneLabel.font = UITheme.valueFont
        phoneLabel.textColor = UITheme.labelColor
        root.addSubview(phoneLabel)

        alertsLabel.font = UITheme.captionFont
        alertsLabel.textColor = UITheme.secondaryLabel
        root.addSubview(alertsLabel)

        sensorPanel.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(sensorPanel)

        for button in allButtons {
            button.font = UITheme.captionFont
            root.addSubview(button)
        }
        armButton.font = UITheme.sectionTitleFont // the one prominent button (13pt semibold)

        root.addSubview(UITheme.separatorLine())
        root.addSubview(UITheme.separatorLine())

        // Accessibility: roles, names, ≥28pt targets, focus rings, order.
        A11y.role(pillContainer, .staticText)
        for label in [protectionLabel, captionLabel, phoneLabel, alertsLabel] {
            A11y.role(label, .staticText)
        }
        for button in allButtons {
            A11y.focusRingFix(button)
            _ = A11y.hitTarget(button, atLeast: 28)
        }
        A11y.order([pillContainer, protectionLabel, captionLabel, phoneLabel, alertsLabel,
                    sensorPanel,
                    armButton, snoozeButton, checkPhoneButton, testAlertButton,
                    panicButton, settingsButton, logButton])

        // Live text-size/display-option changes: re-read the computed
        // theme fonts via refresh()->applyFonts(). Reopening the popover
        // also re-applies (viewDidAppear->refresh), covering changes
        // made while the popover was hidden.
        A11y.observeDisplayOptionsChanged { [weak self] in self?.refresh() }

        refresh()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        refresh() // re-syncs state and restarts the alarm pulse if alarming
        Motion.presentDashboard(view)
        if let window = view.window {
            if engine.state == .warning {
                A11y.announce(UICopy.StatusMenu.announcementWarning)
            } else if engine.state == .alarming {
                A11y.announce(UICopy.StatusMenu.announcementAlarming)
            }
            let focusTarget: NSButton = [armButton, snoozeButton, checkPhoneButton].first { !$0.isHidden && $0.isEnabled } ?? armButton
            window.makeFirstResponder(focusTarget)
            A11y.focusRingFix(focusTarget)
        }
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        // No Motion.dismissDashboard here: the popover's own close owns
        // dismissal, and the 0.12s fade ran on a detaching view.
        stopAlarmPulseIfRunning()
        transientPhoneText = nil // manual-check evidence never outlives the popover (audit #15-2)
    }

    // No viewDidChangeEffectiveAppearance override: that hook is NSView-only
    // in the macOS 13 SDK. Semantic colours re-resolve automatically; the
    // pill's layer tint (a CGColor snapshot) re-syncs on the next refresh()
    // or viewDidAppear().

    // MARK: - Refresh (main thread only; safe to call any time on main)

    /// Sensor-fusion rows. Every row states the truth: a sensor that is off,
    /// missing or silent is shown as such — never as a healthy reading.
    private func sensorRows() -> [SensorPanelView.Row] {
        SensorPanelView.rows(from: engine.sensorState(), settings: engine.settings)
    }

    /// Re-assign every font loadView captured once. The theme fonts are
    /// computed (they re-read the preferred sizes on each access), so
    /// re-assigning here — from refresh(), which viewDidAppear and the
    /// display-options observer both drive — is what makes a text-size
    /// change live. Button `sizeToFit` caching and sensor-row fonts are
    /// only redone when a size actually changed (fingerprint), so the
    /// common refresh path stays a handful of property sets.
    private func applyFonts() {
        titleLabel.font = UITheme.titleFont
        pillLabel.font = UITheme.pillFont
        protectionLabel.font = UITheme.valueFont
        captionLabel.font = UITheme.captionFont
        phoneLabel.font = UITheme.valueFont
        alertsLabel.font = UITheme.captionFont
        for button in allButtons { button.font = UITheme.captionFont }
        armButton.font = UITheme.sectionTitleFont
        let signature = "\(UITheme.titleFont.pointSize)|\(UITheme.pillFont.pointSize)|\(UITheme.valueFont.pointSize)|\(UITheme.captionFont.pointSize)|\(UITheme.sectionTitleFont.pointSize)|\(UITheme.rowLabelFont.pointSize)"
        guard signature != appliedFontSignature else { return }
        appliedFontSignature = signature
        lastButtonTitles.removeAll() // stale widths at the old sizes; layout() re-sizeToFits
        sensorPanel.refreshFonts()
    }

    func refresh() {
        guard isViewLoaded else { return }
        applyFonts()
        let r = resolvedContent()

        // Protection sentence + phone/alerts/caption text (plain sets; the
        // pill is the only element that cross-fades, via Motion below).
        let instantText = engine.state == .warning || engine.state == .alarming
        if instantText {
            protectionLabel.stringValue = r.protectionText
        } else {
            Motion.transitionState(to: r.protectionText, in: protectionLabel)
        }
        phoneLabel.stringValue = r.phoneText
        phoneLabel.textColor = r.phoneIsDimmed ? UITheme.secondaryLabel : UITheme.labelColor
        alertsLabel.stringValue = testAlertInFlight
            ? UICopy.Dashboard.sendingTestAlert : r.alertsText
        captionLabel.stringValue = r.captionTexts.joined(separator: "\n")
        captionLabel.setAccessibilityElement(!r.captionTexts.isEmpty) // no blank VO stop (audit #16-5)
        sensorPanel.update(rows: sensorRows())

        // Pill: text + symbol + tint (never colour alone).
        let highContrast = A11y.isHighContrastEnabled
        if pillLabel.stringValue != r.pillText {
            if instantText {
                pillLabel.stringValue = r.pillText
            } else {
                Motion.transitionState(to: r.pillText, in: pillLabel)
            }
        }
        if currentPillSymbolName != r.pillSymbolName {
            currentPillSymbolName = r.pillSymbolName
            setPillSymbol(r.pillSymbolName, tint: r.pillTint, highContrast: highContrast)
        } else {
            pillSymbolView.contentTintColor = highContrast ? UITheme.labelColor : r.pillTint
        }
        let pillBackground = highContrast ? UITheme.controlBackground : r.pillTint.withAlphaComponent(0.18)
        pillContainer.layer?.borderWidth = highContrast ? 1 : 0
        pillContainer.layer?.borderColor = highContrast ? UITheme.separator.cgColor : nil
        let pillBackgroundCG = pillBackground.cgColor
        if lastPillBackgroundColor != pillBackgroundCG {
            lastPillBackgroundColor = pillBackgroundCG
            if instantText {
                pillContainer.layer?.backgroundColor = pillBackgroundCG
            } else {
                Motion.animateLayerColor(pillBackgroundCG, in: pillContainer, duration: .standard)
            }
        }
        let pillA11y = A11y.statusPillAccessibility(state: engine.state, armed: engine.armed)
        A11y.label(pillContainer, r.pillAccessibilityLabel, help: r.pillAccessibilityHelp.isEmpty ? pillA11y.help : r.pillAccessibilityHelp)

        // Buttons.
        if armButton.title != r.armTitle { armButton.title = r.armTitle }
        armButton.bezelColor = engine.state == .alarming ? UITheme.danger.withAlphaComponent(0.18) : nil
        if snoozeButton.title != r.snoozeTitle { snoozeButton.title = r.snoozeTitle }
        panicButton.isEnabled = r.panicEnabled
        let midEpisode = engine.state == .warning || engine.state == .alarming
        checkPhoneButton.isEnabled = engine.state != .checking && !isCheckingPhoneManually && !midEpisode
        testAlertButton.isEnabled = !testAlertInFlight && !midEpisode
        // Arming before enrolment can never read as ARMED (the priority
        // chain keeps NOT SET UP on top), so the primary must not invite
        // it — the setup hint already points at Settings.
        let enrolledForArm = !engine.settings.phoneAddress.trimmingCharacters(in: .whitespaces).isEmpty
        armButton.isEnabled = engine.state != .checking && engine.state != .recovering && enrolledForArm
        snoozeButton.isEnabled = !(engine.state == .checking || engine.state == .recovering || midEpisode) && (engine.armed || engine.snoozed)
        snoozeButton.setAccessibilityHelp(engine.snoozed ? "Resume protection now." : "Pause protection for 1 hour.")
        armButton.keyEquivalent = midEpisode ? "\r" : "" // Return = Stop/Cancel only mid-episode

        // Focus-stranded fix: never leave first responder on a control this
        // refresh just disabled/hid — land on Arm (Stop/Cancel mid-episode).
        if let window = view.window, let fr = window.firstResponder as? NSButton,
           fr.isHidden || !fr.isEnabled {
            if let target = [armButton, snoozeButton, checkPhoneButton, testAlertButton, panicButton].first(where: { !$0.isHidden && $0.isEnabled }) {
                window.makeFirstResponder(target)
            }
        }
        updateAlarmPulse()
        announceStateChanges()
        layout(r)
    }

    // MARK: State resolution (brief §2 priority chain)

    private struct Resolved {
        var pillText: String
        var pillTint: NSColor
        var pillSymbolName: String
        var pillAccessibilityLabel: String
        var pillAccessibilityHelp: String
        var protectionText: String
        var phoneText: String
        var phoneIsDimmed: Bool
        var alertsText: String
        var captionTexts: [String]
        var armTitle: String
        var snoozeTitle: String
        var panicEnabled: Bool
    }

    private func resolvedContent() -> Resolved {
        let state = engine.state
        let armed = engine.armed
        let snoozed = engine.snoozed
        let enrolled = !engine.settings.phoneAddress.trimmingCharacters(in: .whitespaces).isEmpty
        let neverChecked = engine.lastCheckAt == "never" || engine.lastResult == "—"
        let unknown = engine.lastResult == "UNKNOWN"
        let screenLockFault = !engine.screenLockImmediate
        let chimeOnly = engine.settings.alarmMode == .chimeOnly

        var r = Resolved(
            pillText: "", pillTint: .clear, pillSymbolName: "",
            pillAccessibilityLabel: "", pillAccessibilityHelp: "",
            protectionText: "", phoneText: "", phoneIsDimmed: false,
            alertsText: "", captionTexts: [],
            armTitle: "", snoozeTitle: "", panicEnabled: true)

        // Pill + protection sentence. Priority mirrors brief §2:
        // alarming > warning > checking/recovering (engine overlays) >
        // snoozed > not-enrolled > never-checked > unknown >
        // hold-unverified (B4) > not-armed >
        // screen-lock (tint only; sentence stays the protection sentence) >
        // armed.
        switch state {
        case .alarming:
            r.pillText = UICopy.Dashboard.pillAlarming
            r.pillTint = UITheme.statusStyle(for: .alarming).tint
            r.pillSymbolName = A11y.statusPillAccessibility(state: .alarming).symbolName
            r.pillAccessibilityLabel = A11y.statusPillAccessibility(state: .alarming).label
            r.protectionText = UICopy.Dashboard.statusAlarming
        case .warning:
            r.pillText = UICopy.Dashboard.pillWarning
            r.pillTint = UITheme.statusStyle(for: .warning).tint
            r.pillSymbolName = A11y.statusPillAccessibility(state: .warning).symbolName
            // Brief §6#2: UNKNOWN warning must not be announced/spoken as
            // "phone did not answer" — the label follows the cause split.
            if unknown {
                r.pillAccessibilityLabel = UICopy.Dashboard.statusWarningCouldNotCheck
            } else {
                r.pillAccessibilityLabel = A11y.statusPillAccessibility(state: .warning).label
            }
            r.protectionText = unknown
                ? UICopy.Dashboard.statusWarningCouldNotCheck
                : UICopy.Dashboard.statusWarningPhoneDidNotAnswer
        case .checking:
            // Brief §2 checking row: pill keeps the arm word, sentence is
            // "Checking phone…"; tint/symbol/label from the checking style.
            r.pillText = armed ? UICopy.Dashboard.pillArmed : UICopy.Dashboard.pillNotArmed
            r.pillTint = UITheme.statusStyle(for: .checking).tint
            r.pillSymbolName = A11y.statusPillAccessibility(state: .checking).symbolName
            r.pillAccessibilityLabel = A11y.statusPillAccessibility(state: .checking).label
            r.protectionText = UICopy.Dashboard.stateCheckingPhone
        case .recovering:
            r.pillText = armed ? UICopy.Dashboard.pillArmed : UICopy.Dashboard.pillNotArmed
            r.pillTint = UITheme.statusStyle(for: .recovering).tint
            r.pillSymbolName = A11y.statusPillAccessibility(state: .recovering).symbolName
            r.pillAccessibilityLabel = A11y.statusPillAccessibility(state: .recovering).label
            r.protectionText = UICopy.Dashboard.stateWrappingUp
        case .idle:
            if snoozed {
                r.pillText = UICopy.Dashboard.pillSnoozed
                r.pillTint = .systemGray
                r.pillSymbolName = "moon.zzz.fill"
                r.pillAccessibilityLabel = snoozedUntilText().isEmpty
                    ? "Lidvero, snoozed" : UICopy.StatusMenu.a11ySnoozed(until: snoozedUntilText())
                r.pillAccessibilityHelp = UICopy.Dashboard.statusSnoozedNoTime
                r.protectionText = snoozedUntilText().isEmpty
                    ? UICopy.Dashboard.statusSnoozedNoTime
                    : UICopy.Dashboard.statusSnoozed(until: snoozedUntilText())
            } else if !enrolled {
                r.pillText = UICopy.Dashboard.pillSetUp
                r.pillTint = UITheme.warning
                r.pillSymbolName = "gearshape.fill"
                r.pillAccessibilityLabel = UICopy.StatusMenu.a11yPhoneNotSetUp
                r.pillAccessibilityHelp = UICopy.Dashboard.statusNotSetUp
                r.protectionText = UICopy.Dashboard.statusNotSetUp
            } else if neverChecked {
                r.pillText = UICopy.Dashboard.pillNotChecked
                r.pillTint = UITheme.warning
                r.pillSymbolName = A11y.statusPillAccessibility(state: .checking).symbolName
                r.pillAccessibilityLabel = UICopy.StatusMenu.a11yNotCheckedYet
                r.protectionText = UICopy.Dashboard.statusNotCheckedYet
            } else if unknown {
                r.pillText = UICopy.Dashboard.pillUnknown
                r.pillTint = UITheme.warning
                r.pillSymbolName = "questionmark.circle.fill"
                r.pillAccessibilityLabel = UICopy.StatusMenu.a11yCouldNotCheckPhone
                r.pillAccessibilityHelp = UICopy.Dashboard.statusCouldNotCheck
                r.protectionText = UICopy.Dashboard.statusCouldNotCheck
            } else if engine.holdUnverified {
                // B4: above not-armed (selector-only hold implies
                // Engine.armed == false, so below it would be dead code);
                // alarming/warning above still win via the state switch.
                r.pillText = UICopy.Dashboard.pillHoldUnverified
                r.pillTint = UITheme.warning
                r.pillSymbolName = "exclamationmark.triangle.fill"
                r.pillAccessibilityLabel = UICopy.StatusMenu.a11yHoldUnverified
                r.pillAccessibilityHelp = UICopy.Dashboard.holdUnverifiedCaption
                r.protectionText = UICopy.Dashboard.statusHoldUnverified
            } else if !armed {
                r.pillText = UICopy.Dashboard.pillNotArmed
                r.pillTint = .systemGray
                r.pillSymbolName = A11y.statusPillAccessibility(state: .idle, armed: false).symbolName
                r.pillAccessibilityLabel = A11y.statusPillAccessibility(state: .idle, armed: false).label
                r.protectionText = UICopy.Dashboard.statusNotArmed
            } else {
                r.pillText = UICopy.Dashboard.pillArmed
                r.pillTint = screenLockFault ? UITheme.warning : UITheme.statusStyle(for: .idle).tint
                r.pillSymbolName = A11y.statusPillAccessibility(state: .idle, armed: true).symbolName
                r.pillAccessibilityLabel = screenLockFault
                    ? UICopy.StatusMenu.a11yScreenLockNotImmediate
                    : A11y.statusPillAccessibility(state: .idle, armed: true).label
                r.protectionText = chimeOnly
                    ? UICopy.Dashboard.statusArmedChimeOnly
                    : UICopy.Dashboard.statusArmedSirenOn
            }
        }

        // Captions under the protection sentence: setup hint only while
        // the phone is not enrolled (brief §1), screen-lock fault whenever
        // present. Never-checked keeps its own protection sentence; the
        // step-by-step hint would wrongly repeat the enrolment steps.
        if !enrolled, state == .idle {
            r.captionTexts.append(UICopy.Dashboard.setupHint)
        }
        if screenLockFault, state == .idle {
            r.captionTexts.append(UICopy.Dashboard.statusScreenLockNotImmediate)
        }
        if engine.holdUnverified, state == .idle {
            r.captionTexts.append(UICopy.Dashboard.holdUnverifiedCaption)
        }
        if engine.settings.alarmMode == .siren, !engine.settings.hasAnyNotifyMethod, state == .idle {
            r.captionTexts.append(UICopy.Dashboard.sirenOnNoNotifyCaption)
        }
        if unknown {
            r.captionTexts.append(UICopy.Dashboard.bluetoothPermissionCaption)
        }
        if !engine.batteryInfoForUI.onAC, let pct = engine.batteryInfoForUI.percent,
           pct < engine.settings.batteryFloorPercent {
            r.captionTexts.append(UICopy.Dashboard.batteryCriticalCaption(pct))
        }
        if engine.sirenDegraded, state == .alarming {
            r.captionTexts.append(UICopy.Dashboard.sirenDegradedCaption)
        }

        r.phoneText = phoneEvidenceText(state: state, enrolled: enrolled,
                                        neverChecked: neverChecked, unknown: unknown)
        r.phoneIsDimmed = !armed || snoozed
        r.alertsText = alertsText()
        if state == .alarming {
            r.armTitle = UICopy.Dashboard.stopSirenButton
        } else if state == .warning {
            r.armTitle = UICopy.Dashboard.cancelWarningButton
        } else {
            r.armTitle = snoozed
                ? UICopy.Dashboard.snoozedArmButton
                : (armed ? UICopy.Dashboard.turnProtectionOff : UICopy.Dashboard.turnProtectionOn)
        }
        r.snoozeTitle = snoozed ? "Cancel snooze" : UICopy.Dashboard.snoozeButton
        r.panicEnabled = state != .alarming
        return r
    }

    /// Line 3 — phone evidence, orthogonal to protection state (brief §2).
    /// UNKNOWN is always "couldn't check", never absence (brief §2 rule).
    private func phoneEvidenceText(state: EngineState, enrolled: Bool,
                                   neverChecked: Bool, unknown: Bool) -> String {
        if state == .checking { return UICopy.Dashboard.checkingPhone }
        if let transientPhoneText, engine.lastCheckAt == transientBaseStamp,
           state != .warning, state != .alarming {
            return transientPhoneText
        }
        if !enrolled { return UICopy.StatusMenu.statusPhoneNotSetUp }
        if neverChecked {
            return "\(UICopy.EmptyStates.noChecksYet) — press \(UICopy.Dashboard.checkPhoneButton)"
        }
        let stamp = engine.lastCheckAt
        let age = engine.lastCheckDate.map { " · \(Notifier.checkAgeText(Date().timeIntervalSince($0)))" } ?? ""
        switch engine.lastResult {
        case "FOUND":
            var text = "Phone answered at \(stamp)"
            if let band = signalBandWord() { text += ", signal \(band)" }
            return text + age
        case "NOT_FOUND":
            return "\(UICopy.TestResults.phoneDidNotAnswer) — last check \(stamp)\(age)"
        case "UNKNOWN":
            return "\(UICopy.TestResults.couldNotCheck) — last check \(stamp)\(age)"
        default:
            return unknown
                ? "\(UICopy.TestResults.couldNotCheck) — last check \(stamp)\(age)"
                : "\(UICopy.EmptyStates.noChecksYet) — press \(UICopy.Dashboard.checkPhoneButton)"
        }
    }

    /// RSSI band word only (brief §1/§7#4); raw dBm stays in the Log.
    /// Thresholds: ≥ −60 dBm strong, ≥ −80 okay, below that weak.
    private func signalBandWord() -> String? {
        guard let dbm = Int(engine.lastRSSI.trimmingCharacters(in: .whitespaces)) else { return nil }
        if dbm >= -55 { return "strong" }
        if dbm >= -70 { return "okay" }
        return "weak"
    }

    /// Line 4 — alerts from engine.notifyStatus + configured methods.
    private func alertsText() -> String {
        let queued = Notifier.queuedCount
        if queued > 0 {
            return "Phone alerts: \(queued) saved — will retry"
        }
        guard !engine.settings.notifyMethods.isEmpty else {
            return engine.settings.alarmMode == .chimeOnly
                ? "Phone alerts: Off — chime only on this Mac"
                : "Phone alerts: Off — siren only"
        }
        let status = engine.notifyStatus.trimmingCharacters(in: .whitespaces)
        if status == "queue empty" { return "Phone alerts: ready" }
        if status == "sent" { return "Phone alerts: Sent" }
        if status == "not sent" { return "Phone alerts: Not sent yet" }
        if status == "not configured" {
            return "Phone alerts: \(UICopy.Notifications.statusNotConfigured)"
        }
        if status.hasPrefix("queued:") {
            return UICopy.Notifications.statusQueuedFlush(
                String(status.dropFirst("queued:".count)).trimmingCharacters(in: .whitespaces))
        }
        if status.hasPrefix("queued send failed:") {
            return UICopy.Notifications.statusFailed(
                String(status.dropFirst("queued send failed:".count)).trimmingCharacters(in: .whitespaces))
        }
        if status.hasPrefix("failed:") {
            return UICopy.Notifications.statusFailed(
                String(status.dropFirst("failed:".count)).trimmingCharacters(in: .whitespaces))
        }
        return "Phone alerts: \(status)"
    }

    private func snoozedUntilText() -> String {
        guard let until = engine.settings.snoozedUntil else { return "" }
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter.string(from: until)
    }

    // MARK: Alarm pulse (task §2: one slow subtle pulse, alarming only)

    private func updateAlarmPulse() {
        // Reconcile every refresh against both truths — (a) Reduce Motion
        // right now, (b) whether the pulse animation is actually on the
        // layer (animation(forKey:)) — instead of trusting the remembered
        // flag. Fixes both desyncs: RM on→off never started (stale
        // "running" flag) and RM off→on kept pulsing. Only start in a
        // window (a hidden popover's pill must not silently pulse).
        let pulseOnLayer = pillContainer.layer?.animation(forKey: "motion.alarmPulse") != nil
        if engine.state == .alarming, !Motion.refreshReducedMotion(), view.window != nil {
            alarmPulseRunning = pulseOnLayer ? true : Motion.alarmPulse(pillContainer)
        } else if pulseOnLayer || alarmPulseRunning {
            Motion.stopAlarmPulse(pillContainer)
            alarmPulseRunning = false
        }
    }

    private func stopAlarmPulseIfRunning() {
        guard alarmPulseRunning else { return }
        Motion.stopAlarmPulse(pillContainer)
        alarmPulseRunning = false
    }

    // MARK: Announcements (edge-triggered; first refresh records silently)

    private func announceStateChanges() {
        let now = Snapshot(state: engine.state, armed: engine.armed, snoozed: engine.snoozed)
        defer { lastSnapshot = now }
        guard let prev = lastSnapshot, prev != now else { return }

        if engine.state != prev.state {
            switch engine.state {
            case .warning:
                A11y.announce(engine.lastResult == "UNKNOWN"
                    ? UICopy.Dashboard.statusWarningCouldNotCheck
                    : UICopy.StatusMenu.announcementWarning)
                return
            case .alarming:
                A11y.announce(UICopy.StatusMenu.announcementAlarming)
                return
            case .checking:
                A11y.announce("Lidvero is checking your phone.")
                return
            case .recovering:
                A11y.announce("Lidvero is wrapping up.")
                return
            default:
                break
            }
            if prev.state == .alarming {
                A11y.announce("Lidvero siren stopped.") // no UICopy string exists
                return
            }
            if prev.state == .warning, engine.state != .warning {
                A11y.announce(UICopy.StatusMenu.announcementWarningCleared)
                return
            }
        }
        // Arm/snooze flips while the popover is open: UIController
        // suppresses its announcements then (single-announcer dedupe), so
        // the dashboard must speak here or VO users hear nothing.
        if engine.snoozed != prev.snoozed {
            if engine.snoozed {
                let until = snoozedUntilText()
                A11y.announce(until.isEmpty ? "Lidvero snoozed — protection off." : "Lidvero snoozed until \(until) — protection off.")
            } else {
                A11y.announce(engine.armed ? "Lidvero snooze ended — protection on." : "Lidvero snooze cleared — protection off.")
            }
            return
        }
        if engine.armed != prev.armed {
            A11y.announce(engine.armed ? "Lidvero protection on." : "Lidvero protection off.")
        }
    }

    // MARK: - Layout (manual frames, top-down; height follows content)

    // Height AppKit will actually draw the text at. NSString boundingRect
    // under-measures wrapping NSTextField labels by ~1pt per line (the
    // cell's line height runs taller than font leading), so a 7-line caption
    // overflowed 7pt into the phone line below it — found via `lidvero uishot`
    // (2026-12-13). cellSize(forBounds:) is the cell's own measure, the same
    // code path the draw uses. A scratch label keeps live texts (mid
    // cross-fade) untouched.
    private let measureLabel = NSTextField(wrappingLabelWithString: "")

    // Layout caches (pure work cuts, no visual change): fittedHeight keyed
    // by (text, font, width) — the popover width is fixed so in practice
    // text+font carry it — and each button's last measured title.
    private struct FittedHeightKey: Hashable {
        let text: String
        let font: NSFont
        let width: CGFloat
    }
    private var fittedHeightCache: [FittedHeightKey: CGFloat] = [:]
    private var lastButtonTitles: [ObjectIdentifier: String] = [:]

    private func fittedHeight(_ text: String, font: NSFont, width: CGFloat) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        let key = FittedHeightKey(text: text, font: font, width: width)
        if let cached = fittedHeightCache[key] { return cached }
        measureLabel.stringValue = text
        measureLabel.font = font
        let size = measureLabel.cell!.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 2000))
        let height = ceil(size.height)
        if fittedHeightCache.count >= 128 { fittedHeightCache.removeAll() } // small dict: drop, don't grow
        fittedHeightCache[key] = height
        return height
    }

    private func setPillSymbol(_ name: String, tint: NSColor, highContrast: Bool) {
        // UITheme.statusPill's fallback pattern: a missing glyph must never
        // take the pill's text down with it.
        for candidate in [name, "circle.fill"] {
            if let image = NSImage(systemSymbolName: candidate, accessibilityDescription: pillLabel.stringValue) {
                pillSymbolView.image = image.withSymbolConfiguration(
                    NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
                break
            }
        }
        pillSymbolView.contentTintColor = highContrast ? UITheme.labelColor : tint
        Motion.iconSwapIn(pillSymbolView) // scale-in on glyph swap (transitions.dev #09, adapted)
    }

    // Measurements come from the resolved strings, not the labels:
    // Motion.transitionState swaps pill/protection text asynchronously
    // (midpoint of the cross-fade), so label stringValues can still hold
    // the previous state's text when layout runs.
    private func layout(_ r: Resolved) {
        let contentWidth = width - pad * 2
        // Pill grows with its font (UITheme.statusPill's max(20, line+6)
        // precedent) instead of clipping at a fixed 20pt; the header
        // follows so the pill stays centred in it.
        let pillFontLineHeight = UITheme.pillFont.ascender - UITheme.pillFont.descender + UITheme.pillFont.leading
        let pillHeight = max(20, ceil(pillFontLineHeight) + 6)
        let headerHeight = max(24, pillHeight)
        let pillTextWidth = ceil((r.pillText as NSString)
            .size(withAttributes: [.font: UITheme.pillFont]).width)
        let pillWidth = max(72, UITheme.spacingS * 2 + 12 + UITheme.spacingXS + pillTextWidth)

        let protectionHeight = fittedHeight(r.protectionText,
                                            font: UITheme.valueFont, width: contentWidth)
        let captionHeight = fittedHeight(r.captionTexts.joined(separator: "\n"),
                                         font: UITheme.captionFont, width: contentWidth)
        let phoneHeight = fittedHeight(r.phoneText,
                                       font: UITheme.valueFont, width: contentWidth)
        let alertsHeight = fittedHeight(testAlertInFlight
                                            ? UICopy.Dashboard.sendingTestAlert : r.alertsText,
                                        font: UITheme.captionFont, width: contentWidth)

        for button in allButtons {
            let buttonID = ObjectIdentifier(button)
            if lastButtonTitles[buttonID] != button.title {
                button.sizeToFit()
                lastButtonTitles[buttonID] = button.title
            }
            var frame = button.frame
            frame.size.height = 28
            button.frame = frame
            _ = A11y.hitTarget(button, atLeast: 28)
        }

        // Distance-from-top offsets, then one conversion at the end
        // (AppKit frames are bottom-up; total height is known only after
        // every wrapped text block has been measured).
        // Row 1 wraps the snooze button onto its own row when the armed
        // title ("Turn protection off for 60 minutes") + snooze would
        // overflow the fixed popover width (found via `lidvero uishot`).
        // Rows 2 and 3 wrap the same way (audit C1): at scaled fonts the
        // unwrapped buttons clipped past the 320pt popover edge —
        // focusable but invisible. Row 3's right-aligned Settings/Log
        // pair drops below Panic as a pair (right alignment kept); if
        // the pair alone is too wide, Log drops below Settings.
        let snoozeWraps = armButton.frame.width + UITheme.spacingS + snoozeButton.frame.width > contentWidth
        let testAlertWraps = checkPhoneButton.frame.width + UITheme.spacingS + testAlertButton.frame.width > contentWidth
        let row3PairWidth = settingsButton.frame.width + UITheme.spacingS + logButton.frame.width
        let row3PairWraps = panicButton.frame.width + UITheme.spacingS + row3PairWidth > contentWidth
        let logWraps = row3PairWidth > contentWidth

        var y = 12 + headerHeight + UITheme.spacingS
        let protectionTop = y; y += protectionHeight + UITheme.spacingXS
        let captionTop = y; y += captionHeight + (captionHeight > 0 ? UITheme.spacingXS : 0)
        let phoneTop = y; y += phoneHeight + UITheme.spacingXS
        let alertsTop = y; y += alertsHeight + UITheme.spacingM
        let panelHeight = sensorPanel.intrinsicContentSize.height
        let panelTop = y; y += panelHeight + (panelHeight > 0 ? UITheme.spacingM : 0)
        let separator1Top = y; y += 1 + UITheme.spacingS
        let row1Top = y; y += 28 + UITheme.spacingS
        let row1bTop = y
        if snoozeWraps { y += 28 + UITheme.spacingS }
        let row2Top = y; y += 28 + UITheme.spacingS
        let row2bTop = y
        if testAlertWraps { y += 28 + UITheme.spacingS }
        let separator2Top = y; y += 1 + UITheme.spacingS
        let row3Top = y; y += 28 + (row3PairWraps ? UITheme.spacingS : 0)
        let row3bTop = y
        if row3PairWraps { y += 28 + (logWraps ? UITheme.spacingS : 0) }
        let row3cTop = y
        if row3PairWraps && logWraps { y += 28 }
        let totalHeight = y + 12

        func rect(top: CGFloat, x: CGFloat, w: CGFloat, h: CGFloat) -> NSRect {
            NSRect(x: x, y: totalHeight - top - h, width: w, height: h)
        }

        shieldView.frame = rect(top: 12, x: pad, w: 20, h: 20)
        titleLabel.frame = rect(top: 12, x: pad + 26, w: 140, h: 20)
        pillContainer.frame = rect(top: 12 + (headerHeight - pillHeight) / 2,
                                   x: width - pad - pillWidth, w: pillWidth, h: pillHeight)
        pillSymbolView.frame = NSRect(x: UITheme.spacingS, y: (pillHeight - 12) / 2, width: 12, height: 12)
        pillLabel.frame = NSRect(x: UITheme.spacingS + 12 + UITheme.spacingXS, y: 2,
                                 width: pillTextWidth + 2, height: pillHeight - 4)

        protectionLabel.frame = rect(top: protectionTop, x: pad, w: contentWidth, h: protectionHeight)
        captionLabel.frame = rect(top: captionTop, x: pad, w: contentWidth, h: captionHeight)
        phoneLabel.frame = rect(top: phoneTop, x: pad, w: contentWidth, h: phoneHeight)
        alertsLabel.frame = rect(top: alertsTop, x: pad, w: contentWidth, h: alertsHeight)
        sensorPanel.isHidden = panelHeight <= 0
        sensorPanel.frame = rect(top: panelTop, x: pad, w: contentWidth, h: panelHeight)

        let separators = view.subviews.compactMap { $0 as? NSBox }
        if separators.count > 0 {
            separators[0].frame = rect(top: separator1Top, x: pad, w: contentWidth, h: 1)
        }
        if separators.count > 1 {
            separators[1].frame = rect(top: separator2Top, x: pad, w: contentWidth, h: 1)
        }

        armButton.frame = rect(top: row1Top, x: pad, w: min(armButton.frame.width, contentWidth), h: 28)
        if snoozeWraps {
            snoozeButton.frame = rect(top: row1bTop, x: pad, w: min(snoozeButton.frame.width, contentWidth), h: 28)
        } else {
            snoozeButton.frame = rect(top: row1Top, x: pad + armButton.frame.width + UITheme.spacingS,
                                      w: snoozeButton.frame.width, h: 28)
        }
        checkPhoneButton.frame = rect(top: row2Top, x: pad, w: min(checkPhoneButton.frame.width, contentWidth), h: 28)
        if testAlertWraps {
            testAlertButton.frame = rect(top: row2bTop, x: pad, w: min(testAlertButton.frame.width, contentWidth), h: 28)
        } else {
            testAlertButton.frame = rect(top: row2Top, x: pad + checkPhoneButton.frame.width + UITheme.spacingS,
                                         w: testAlertButton.frame.width, h: 28)
        }
        panicButton.frame = rect(top: row3Top, x: pad, w: min(panicButton.frame.width, contentWidth), h: 28)
        // Right-aligned pair: on Panic's row when all three fit, else on
        // the next row (still right-aligned); Log alone on a third row
        // only if the pair itself overflows. Widths clamp to the content
        // width so a lone oversized button stays inside the popover.
        let pairTop = row3PairWraps ? row3bTop : row3Top
        if row3PairWraps && logWraps {
            let settingsW = min(settingsButton.frame.width, contentWidth)
            let logW = min(logButton.frame.width, contentWidth)
            settingsButton.frame = rect(top: pairTop, x: width - pad - settingsW, w: settingsW, h: 28)
            logButton.frame = rect(top: row3cTop, x: width - pad - logW, w: logW, h: 28)
        } else {
            let logX = width - pad - logButton.frame.width
            let settingsX = logX - UITheme.spacingS - settingsButton.frame.width
            settingsButton.frame = rect(top: pairTop, x: settingsX, w: settingsButton.frame.width, h: 28)
            logButton.frame = rect(top: pairTop, x: logX, w: logButton.frame.width, h: 28)
        }

        storedContentSize = NSSize(width: width, height: totalHeight)
        preferredContentSize = storedContentSize
        var rootFrame = view.frame
        rootFrame.size = storedContentSize
        view.frame = rootFrame
    }

    // MARK: - Actions (engine mutations only via buttons, then refresh)

    private var isCheckingPhoneManually = false

    @objc private func toggleArm() {
        Motion.pressFeedback(armButton)
        // No Engine.toggleArm exists; same toggle UI.swift uses today.
        if engine.state == .warning || engine.state == .alarming || (engine.armed && !engine.snoozed) { engine.disarmNow() } else { engine.armNow() }
        refresh()
    }

    @objc private func toggleSnooze() {
        Motion.pressFeedback(snoozeButton)
        // While snoozed the button is "Cancel snooze" and re-arms now
        // (brief §5); calling snooze() again would only extend it silently.
        if engine.snoozed { engine.armNow() } else { engine.snooze(minutes: 60) }
        refresh()
    }

    /// Menu-bar manual check result lands here (transient phone line).
    func showManualCheckResult(_ text: String) {
        transientPhoneText = text
        transientBaseStamp = engine.lastCheckAt
        refresh()
    }


    @objc private func checkPhone() {
        guard engine.state != .checking, !isCheckingPhoneManually else { return }
        Motion.pressFeedback(checkPhoneButton)
        isCheckingPhoneManually = true
        transientPhoneText = UICopy.Dashboard.checkingPhone
        transientBaseStamp = engine.lastCheckAt
        checkPhoneButton.isEnabled = false
        refresh()
        engine.testPageNow { [weak self] outcome in
            guard let self else { return }
            self.isCheckingPhoneManually = false
            self.checkPhoneButton.isEnabled = true
            let word: String
            switch outcome.result {
            case .found: word = UICopy.TestResults.phoneFound
            case .notFound: word = UICopy.TestResults.phoneDidNotAnswer
            case .unknown: word = UICopy.TestResults.couldNotCheck
            }
            let detail = outcome.detail.trimmingCharacters(in: .whitespacesAndNewlines)
            let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .short)
            let resultText = detail.isEmpty ? word : "\(word) — \(detail)"
            transientPhoneText = "Manual check \(stamp) — \(resultText)"
            transientBaseStamp = engine.lastCheckAt
            self.refresh()
            // announceStateChanges already spoke if this landed in WARNING.
            if self.engine.state != .warning, self.engine.state != .alarming {
                A11y.announce(resultText)
            }
            if let window = self.view.window, (window.firstResponder == nil || window.firstResponder === self.checkPhoneButton), self.checkPhoneButton.isEnabled {
                window.makeFirstResponder(self.checkPhoneButton)
            }
        }
    }

    @objc private func sendTestAlert() {
        guard !testAlertInFlight else { return }
        Motion.pressFeedback(testAlertButton)
        testAlertInFlight = true
        testAlertButton.isEnabled = false
        refresh()
        engine.sendTestNotification { [weak self] _, message in
            guard let self else { return }
            testAlertInFlight = false
            testAlertButton.isEnabled = true
            refresh()
            if let window = self.view.window, (window.firstResponder == nil || window.firstResponder === self.testAlertButton), self.testAlertButton.isEnabled {
                window.makeFirstResponder(self.testAlertButton)
            }
            A11y.announce(message)
        }
    }

    @objc private func confirmPanic() {
        guard panicButton.isEnabled else { return }
        Motion.pressFeedback(panicButton)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = UICopy.Dashboard.panicConfirmTitle
        alert.informativeText = "\(UICopy.Notifications.panicBody) Sound the siren now?"
        alert.addButton(withTitle: UICopy.Settings.cancelButton)
        alert.addButton(withTitle: UICopy.Dashboard.soundSirenButton)
        // Default button is Cancel (first added, Esc-safe per brief §5).
        guard alert.runModal() == .alertSecondButtonReturn else { refresh(); return }
        engine.panicNow()
        refresh() // alarming edge in refresh() announces + starts the pulse
    }

    @objc private func openSettings() {
        Motion.pressFeedback(settingsButton)
        onOpenSettings()
    }

    @objc private func openLog() {
        Motion.pressFeedback(logButton)
        onOpenLog()
    }
}
