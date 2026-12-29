import AppKit
import AVFoundation
import QuartzCore
import Security
import ServiceManagement
import UniformTypeIdentifiers

private func humanResult(_ raw: String) -> String {
    switch raw {
    case "FOUND": return UICopy.TestResults.phoneFound
    case "NOT_FOUND": return UICopy.TestResults.phoneDidNotAnswer
    case "UNKNOWN": return UICopy.TestResults.couldNotCheck
    default: return raw
    }
}

/// One priority chain for every status surface (pill, status line, menu-bar
/// tint/label, shield fill, setup hint). First match wins; honest states
/// (empty address, never checked, UNKNOWN) never fall through to ARMED.
/// Internal (not private) so the B4 selftest can pin the chain directly;
/// instantiating the dashboard VC in selftest crashes headless
/// (`setPreferredContentSize: must be invoked on main thread`).
enum DisplayState {
    case alarming, warning, snoozed, notEnrolled, neverChecked, unknown, holdUnverified, screenLock, notArmed, armedChime, armedSiren
}

@MainActor
func displayState(for engine: Engine) -> DisplayState {
    if engine.state == .alarming { return .alarming }
    if engine.state == .warning { return .warning }
    if engine.snoozed { return .snoozed }
    if engine.settings.phoneAddress.isEmpty { return .notEnrolled }
    if engine.lastCheckAt == "never" || engine.lastResult == "—" { return .neverChecked }
    if engine.lastResult == "UNKNOWN" { return .unknown }
    // B4: above notArmed (unlike screenLock below) because Engine.armed is
    // pmset-verified state — a selector-12-only hold implies armed == false,
    // so a below-notArmed placement would never read. Alarming/warning and
    // the honest evidence states above still win over it.
    if engine.holdUnverified { return .holdUnverified }
    if !engine.armed { return .notArmed } // dashboard priority: not-armed wins over screen-lock caption (audit M5)
    if !engine.screenLockImmediate { return .screenLock }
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

private func statusTintColor(for ds: DisplayState) -> NSColor? {
    switch ds {
    case .alarming: return .systemRed
    case .warning, .snoozed, .notEnrolled, .neverChecked, .unknown, .holdUnverified, .screenLock, .notArmed:
        return .systemOrange
    case .armedChime, .armedSiren:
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
    private var dashboard: DashboardPanelViewController!
    private var settingsPanel: SettingsPanelWindowController?
    private var logPanel: LogPanelWindowController?
    private var lastTestResult: String?
    private var menuCheckInFlight = false
    private var lastAnnouncedArmed: Bool?
    private var lastAnnouncedSnoozed: Bool?
    private var dashboardRefreshScheduled = false

    init(engine: Engine) {
        self.engine = engine
        super.init()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.length = 148 // fixed: widest title word ("Lidvero setup"/"Lidvero chime") + shield, no per-state jitter (audit #20-2); was 104 for the 3-letter name
        if let button = statusItem.button {
            button.image = UIIdentity.menuBarImage(state: engine.state, armed: engine.armed, snoozed: engine.snoozed)
            button.imagePosition = .imageLeading
            button.title = "Lidvero"
            button.toolTip = "Lidvero — click for dashboard, right-click for menu"
            button.setAccessibilityHelp("Click for dashboard, right-click for menu")
            button.target = self
            button.action = #selector(togglePopover)
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        }
        dashboard = DashboardPanelViewController.make(
            engine: engine,
            onOpenSettings: { [weak self] in self?.popover.performClose(nil); self?.openSettings() },
            onOpenLog: { [weak self] in self?.openLog(); self?.popover.performClose(nil) }
        )
        popover.contentViewController = dashboard
        _ = dashboard.view // force-load: announceStateChanges must run before first open (a11y critical)
        popover.behavior = .transient
        engine.onChange = { [weak self] in self?.scheduleDashboardRefresh() }
        engine.onRecordingChange = { recording in
            Interaction.announce(recording ? "Lidvero recording started. Buffering sound on this Mac." : "Lidvero recording stopped.")
        }
        refresh()
        if !UserDefaults.standard.bool(forKey: "lidvero.firstLaunchSeen"), !UserDefaults.standard.bool(forKey: "lidvero.firstLaunchSeen") {
            UserDefaults.standard.set(true, forKey: "lidvero.firstLaunchSeen")
            UserDefaults.standard.set(true, forKey: "lidvero.firstLaunchSeen")
            DispatchQueue.main.async { [weak self] in self?.togglePopover() } // first launch: show, don't hide (audit onboarding #8)
        }
    }

    /// Coalesces engine-driven refreshes to one per runloop turn: the
    /// engine fires `onChange` many times in one synchronous turn, but
    /// only the settled state needs rendering. If a refresh is already
    /// scheduled, further `onChange`s this turn are skipped. Button
    /// handlers keep calling `refresh()` synchronously (immediate
    /// re-render for press feedback/focus), so a handler turn can render
    /// once synchronously and once more when the scheduled block lands.
    private func scheduleDashboardRefresh() {
        guard !dashboardRefreshScheduled else { return }
        dashboardRefreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.dashboardRefreshScheduled = false
            self.refresh()
        }
    }

    private func refresh() {
        // Arm/snooze/disarm transitions only (edge-triggered; first refresh
        // records silently). The dashboard panel announces the state
        // changes it renders, so this only covers the menu-bar surfaces.
        let armedNow = engine.armed
        let snoozedNow = engine.snoozed
        if let prevArmed = lastAnnouncedArmed, let prevSnoozed = lastAnnouncedSnoozed,
           prevArmed != armedNow || prevSnoozed != snoozedNow {
            if !popover.isShown { // dashboard owns announcements while visible (audit #20-8)
                var parts: [String] = []
                if snoozedNow && !prevSnoozed { parts.append("Lidvero snoozed until \(snoozedUntilText(for: engine)) — protection off") }
                if prevSnoozed && !snoozedNow { parts.append(armedNow ? "Lidvero snooze ended — protection on" : "Lidvero snooze cleared — protection off") }
                if prevArmed != armedNow, prevSnoozed == snoozedNow {
                    parts.append(armedNow ? "Lidvero is armed and watching for your phone." : "Lidvero protection is off.")
                }
                if !parts.isEmpty { Interaction.announce(parts.joined(separator: " ")) }
            }
        }
        lastAnnouncedArmed = armedNow
        lastAnnouncedSnoozed = snoozedNow
        let ds = displayState(for: engine)
        let filledByState = ds == .alarming || ds == .warning || ds == .armedChime || ds == .armedSiren
        statusItem.button?.image = UIIdentity.menuBarImage(state: engine.state, armed: filledByState, snoozed: ds == .snoozed)
        statusItem.button?.contentTintColor = statusTintColor(for: ds)
        statusItem.button?.setAccessibilityLabel(statusItemAccessibilityLabel(for: ds))
        if engine.settings.quietMenuBar {
            statusItem.button?.title = ""
            statusItem.length = NSStatusItem.variableLength // icon only; a11y label/tooltip below stay set
        } else {
            statusItem.length = 148 // fixed length restored with the title word
            statusItem.button?.title = statusItemTitleWord(for: ds) // visible state word, never colour alone (audit M5)
        }
        statusItem.button?.toolTip = statusItemAccessibilityLabel(for: ds) + " — click for dashboard, right-click for menu"
        if settingsPanel?.window?.isVisible == true { settingsPanel?.refresh() } // hidden: showWindow loadValues()s on open
        dashboard.refresh()
        logPanel?.refreshWhenVisible()
        if popover.contentSize != dashboard.contentSize { popover.contentSize = dashboard.contentSize }
    }

    private func statusItemTitleWord(for ds: DisplayState) -> String {
        switch ds {
        case .alarming: return "Lidvero!!"
        case .warning: return "Lidvero!"
        case .snoozed: return "Lidvero zzz"
        case .notEnrolled: return "Lidvero setup"
        case .neverChecked: return "Lidvero ?"
        case .unknown: return "Lidvero ?!"
        case .holdUnverified: return "Lidvero unverified" // fits the fixed 148pt item; full phrase in label/tooltip + dashboard pill
        case .screenLock: return "Lidvero lock"
        case .notArmed: return "Lidvero off"
        case .armedChime: return "Lidvero chime"
        case .armedSiren: return "Lidvero on"
        }
    }

    private func statusItemAccessibilityLabel(for ds: DisplayState) -> String {
        switch ds {
        case .alarming: return "Lidvero!!, alarming"
        case .warning: return "Lidvero!, warning"
        case .snoozed: return "Lidvero zzz, snoozed until \(snoozedUntilText(for: engine))"
        case .notEnrolled: return "Lidvero setup, phone not set up"
        case .neverChecked: return "Lidvero ?, not checked yet"
        case .unknown: return "Lidvero ?!, couldn't check phone"
        case .holdUnverified: return "Lidvero hold unverified, sleep hold unverified"
        case .screenLock: return "Lidvero lock, screen lock not immediate"
        case .notArmed: return "Lidvero off, not armed"
        case .armedChime: return "Lidvero chime, armed and watching (chime only)"
        case .armedSiren: return "Lidvero on, armed and watching"
        }
    }

    @objc private func togglePopover() {
        guard let button = statusItem.button else { return }
        if NSApp.currentEvent?.type == .rightMouseDown {
            showContextMenu()
            return
        }
        if popover.isShown { popover.performClose(nil) }
        else {
            _ = dashboard.view // force load so contentSize is real, not the stale default (audit L7)
            dashboard.view.layoutSubtreeIfNeeded()
            button.layoutSubtreeIfNeeded()
            dashboard.refresh()
            if popover.contentSize != dashboard.contentSize { popover.contentSize = dashboard.contentSize }
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }

    private func showContextMenu() {
        let menu = NSMenu()
        popover.performClose(nil)
        let ds = displayState(for: engine)
        let enrolled = !engine.settings.phoneAddress.isEmpty
        menu.addItem(withTitle: statusItemAccessibilityLabel(for: ds), action: nil, keyEquivalent: "").isEnabled = false
        if !enrolled {
            menu.addItem(withTitle: UICopy.StatusMenu.setUpPhoneItem, action: #selector(openSettings), keyEquivalent: "").target = self
        }
        if ds == .alarming {
            menu.addItem(withTitle: UICopy.Dashboard.stopSirenButton, action: #selector(toggleArm), keyEquivalent: "").target = self
        } else if ds == .warning {
            menu.addItem(withTitle: UICopy.Dashboard.cancelWarningButton, action: #selector(toggleArm), keyEquivalent: "").target = self
        } else {
            let armTitle = ds == .snoozed ? "Cancel snooze (protection on)"
                : (engine.armed ? UICopy.StatusMenu.turnProtectionOffItem : UICopy.StatusMenu.turnProtectionOnItem)
            menu.addItem(withTitle: armTitle, action: #selector(toggleArm), keyEquivalent: "").target = self
        }
        let checkItem = menu.addItem(withTitle: menuCheckInFlight ? "Checking…" : UICopy.StatusMenu.checkPhoneItem, action: #selector(testPage), keyEquivalent: "")
        checkItem.target = self
        checkItem.isEnabled = !menuCheckInFlight
        menu.addItem(.separator())
        menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Log…", action: #selector(openLog), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Lidvero", action: #selector(quit), keyEquivalent: "").target = self
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: 0), in: statusItem.button)
    }

    @objc private func toggleArm() { engine.armed ? engine.disarmNow() : engine.armNow(); refresh() }
    @objc private func testPage() {
        guard !menuCheckInFlight else { return }
        menuCheckInFlight = true
        lastTestResult = "paging…"
        engine.testPageNow { out in
            self.menuCheckInFlight = false
            let s = "\(humanResult(out.result.rawValue)) — \(out.detail) (\(String(format: "%.1f", out.elapsed))s)"
            self.lastTestResult = s
            self.dashboard.showManualCheckResult(s)
            Interaction.announce(s)
            self.refresh()
        }
    }
    @objc private func openSettings() {
        if settingsPanel == nil {
            settingsPanel = SettingsPanelWindowController.make(settings: engine.settings, engine: engine)
        }
        settingsPanel?.present()
    }
    @objc private func openLog() {
        if logPanel == nil {
            logPanel = LogPanelWindowController.make(engine: engine, logURL: EventLog.fileURL)
        }
        logPanel?.present()
    }
    @objc private func quit() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Quit Lidvero?"
        alert.informativeText = "Protection stops until Lidvero is launched again."
        alert.addButton(withTitle: "Keep protection")
        alert.addButton(withTitle: "Quit Lidvero")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        engine.shutdown(); NSApp.terminate(nil)
    }
}
