import AppKit

/// Dependency-free accessibility helpers for Lidvero's AppKit UI.
/// Call on the main thread (all AppKit view mutation belongs there).
/// Nothing in UI.swift calls these yet — see docs/UI-A11Y-AUDIT.md for the
/// exact wiring instructions. Adding this file changes no behaviour.
enum A11y {

    // MARK: - Labels and roles

    /// Set the VoiceOver name (and optional help) on a view whose visible
    /// title does not become its accessibility label by itself — e.g. an
    /// `NSTextField` pill or a custom `NSView`. For a titled `NSButton`,
    /// AppKit already derives the label from the title, so call this only
    /// when the spoken name must differ from, or add to, the title.
    static func label(_ view: NSView, _ text: String, help: String? = nil) {
        view.setAccessibilityLabel(text)
        if let help {
            view.setAccessibilityHelp(help)
        }
    }

    /// Force a role when the default is wrong. Also marks the view as an
    /// accessibility element — a bare `NSView`/`NSTextField` that should be
    /// spoken (e.g. the status pill as `.staticText`) otherwise may not be
    /// exposed as one at all.
    static func role(_ view: NSView, _ role: NSAccessibility.Role) {
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(role)
    }

    // MARK: - VoiceOver reading / navigation order

    /// Set an explicit VoiceOver linear-navigation order for `views`,
    /// inferred to live in their shared superview (the common case in
    /// Lidvero: the dashboard root view and the settings document view both
    /// hold their controls directly). AppKit's spelling of the ordering
    /// API is `accessibilityChildrenInNavigationOrder` (macOS 13+,
    /// `NSAccessibilityProtocols.h`: "ordered for linear navigation") —
    /// there is no `setAccessibilityElementOrder` on macOS as there is
    /// on iOS. Misparented views are still listed; AppKit tolerates it,
    /// but pass `in:` when the container is not the direct superview.
    /// This replaces the container's accessibility children, so list
    /// every element that must stay in VoiceOver traversal.
    static func order(_ views: [NSView]) {
        guard let container = views.first?.superview else { return }
        order(views, in: container)
    }

    static func order(_ views: [NSView], in container: NSView) {
        guard !views.isEmpty else { return }
        container.setAccessibilityChildren(views)
        container.setAccessibilityChildrenInNavigationOrder(views)
    }

    /// Observe the genuine macOS accessibility-display-options change
    /// (`NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification`,
    /// NSAccessibility.h — posted to the `NSWorkspace` notification
    /// center, NOT `NotificationCenter.default`). The SDK headers carry
    /// no dedicated text-size notification (grep of NSWorkspace.h /
    /// NSAccessibility.h / NSFont.h finds only this one), so surfaces
    /// re-read the computed `UITheme` fonts here AND on every
    /// appear/refresh — the appear path is what picks up a text-size
    /// change made while the surface was hidden. Handler runs on main;
    /// capture `self` weakly (same pattern as the search/resize
    /// observers in UILog/UISettings).
    static func observeDisplayOptionsChanged(_ handler: @escaping () -> Void) {
        _ = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { handler() }
        }
    }

    // MARK: - Announcements

    /// Post a VoiceOver announcement for a state change the owner must
    /// hear without looking at the screen (armed/disarmed, siren,
    /// a failed save). Same call UI.swift's `postAnnouncement` already
    /// uses (UI.swift:44-47); empty messages are dropped. Posting when
    /// VoiceOver is off is harmless.
    static func announce(_ message: String, priority: NSAccessibilityPriorityLevel = .high) {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: priority])
    }

    // MARK: - Focus ring

    /// Ask AppKit to draw this button's own focus ring: `.exterior` makes
    /// the ring exclusive to this control (not a mask shared with/clipped
    /// by siblings), and the needs-display call forces a redraw.
    /// shortcut: public API cannot make AppKit draw a ring in a window that
    /// is not key — if the ring still vanishes in the transient popover,
    /// upgrade to an NSButton subclass that strokes `focusRingMaskBounds`
    /// in `draw(_:)` while it is first responder (see UI-A11Y-AUDIT.md §5).
    static func focusRingFix(_ button: NSButton) {
        button.focusRingType = .exterior
        button.setKeyboardFocusRingNeedsDisplay(button.bounds)
        button.needsDisplay = true
    }

    // MARK: - Hit target size

    /// Grow a control's frame symmetrically so both dimensions reach
    /// `atLeast` points, clamped inside its superview when it fits.
    /// Returns the new frame. Call before final layout or accept the
    /// small growth: Lidvero's dashboard buttons are 26pt (UI.swift:360) and
    /// most settings controls 20–24pt, so this adds ≤8pt.
    /// shortcut: stock controls expose no hit-test inset and `hitTest(_:)`
    /// cannot be overridden on an instance, so the frame (and with it the
    /// bezel/background) grows; upgrade to an `NSControl` subclass
    /// overriding `hitTest(_:)` if pixel-identical visuals ever matter.
    @discardableResult
    static func hitTarget(_ view: NSView, atLeast: CGFloat = 28) -> NSRect {
        var frame = view.frame
        let growW = max(0, atLeast - frame.width)
        let growH = max(0, atLeast - frame.height)
        guard growW > 0 || growH > 0 else { return frame }
        frame.origin.x -= growW / 2
        frame.origin.y -= growH / 2
        frame.size.width += growW
        frame.size.height += growH
        if let superview = view.superview {
            let bounds = superview.bounds
            if frame.width <= bounds.width {
                frame.origin.x = min(max(frame.origin.x, bounds.minX), bounds.maxX - frame.width)
            }
            if frame.height <= bounds.height {
                frame.origin.y = min(max(frame.origin.y, bounds.minY), bounds.maxY - frame.height)
            }
        }
        view.frame = frame
        return frame
    }

    // MARK: - System accessibility display options

    // All three are `NSWorkspace` properties available since macOS 10.10
    // (`NSAccessibility.h`, NSWorkspaceAccessibilityDisplay category), so
    // they are included rather than omitted. UI.swift currently reads only
    // Reduce Motion (UI.swift:80) and nothing reads the other two.

    static var isReducedTransparencyEnabled: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    }

    static var isHighContrastEnabled: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    }

    static var isReduceMotionEnabled: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    // MARK: - Status pill

    /// Text + SF Symbol + spoken label for a status pill, so state is
    /// never conveyed by fill colour alone (cf. UI.swift:453-478, where
    /// the pill fill is red/orange/green/gray). Label wording reuses the
    /// status-item strings already in UI.swift:183-193.
    /// Limit: `EngineState` alone cannot express the snoozed /
    /// not-enrolled / never-checked / unknown / screen-lock pills —
    /// those are `DisplayState` (UI.swift:52-67) with texts at
    /// UI.swift:455-464. Keep those texts for those cases and use this
    /// for the engine-state axis; `armed` resolves the `.idle` pill.
    struct StatusPill: Equatable {
        let text: String
        let symbolName: String
        let label: String
        let help: String
    }

    static func statusPillAccessibility(state: EngineState, armed: Bool = false) -> StatusPill {
        switch state {
        case .idle:
            return armed
                ? StatusPill(text: "ARMED", symbolName: "shield.fill",
                             label: "Lidvero, armed and watching",
                             help: "Protection on. Lidvero is watching your phone.")
                : StatusPill(text: "NOT ARMED", symbolName: "shield",
                             label: "Lidvero, not armed",
                             help: "Protection off. Turn protection on to arm Lidvero.")
        case .checking:
            return StatusPill(text: "CHECKING", symbolName: "magnifyingglass",
                              label: "Lidvero, checking phone",
                              help: "Lidvero is checking whether your phone is nearby.")
        case .warning:
            return StatusPill(text: "WARNING", symbolName: "exclamationmark.shield.fill",
                              label: "Lidvero, warning — phone did not answer. Unlock to cancel.",
                              help: "Unlock the Mac to cancel the warning.")
        case .alarming:
            return StatusPill(text: "ALARMING", symbolName: "exclamationmark.octagon.fill",
                              label: "Lidvero, alarming — unlock the Mac to stop.",
                              help: "Unlock the Mac to stop the alarm.")
        case .recovering:
            return StatusPill(text: "RECOVERING", symbolName: "arrow.clockwise",
                              label: "Lidvero, recovering",
                              help: "Lidvero is recovering after the previous alarm.")
        }
    }
}
