import AppKit
import ObjectiveC

// MARK: - Shared interaction primitives for Lidvero's AppKit UI
//
// Composes with the existing house layers instead of duplicating them:
// `UITheme` (tokens/factories, Sources/Lidvero/UITheme.swift), `Motion`
// (Sources/Lidvero/UIMotion.swift), `A11y` (Sources/Lidvero/UIAccessibility.swift)
// and `UICopy` (Sources/Lidvero/UICopy.swift). Spec: docs/UI-POLISH.md.
//
// Every helper is main-thread only (AppKit view mutation; the announcement
// coalescer asserts it). Helpers hold no state of their own except the
// documented static announcement coalescer (resettable via
// `resetAnnouncementCoalescing()`) and per-button associated objects for
// the two-step confirm and hover highlight, which are released with the
// button. Nothing here starts timers at import time, touches the network,
// or writes files.

// MARK: - Invisible hit-target expansion (used by `hitTarget`)
//
// A stock NSButton always draws its bezel across its frame, and an
// instance cannot override `hitTest(_:)` — that is the limitation
// `A11y.hitTarget` documents (UIAccessibility.swift:92-95). The factory
// methods below therefore return this subclass: `hitTest` accepts points
// up to `hitExpandX/Y` outside the frame while the frame (and with it
// the bezel) stays pixel-identical. Callers only ever see `NSButton`.

private final class InteractionExpandingButton: NSButton {
    var hitExpandX: CGFloat = 0
    var hitExpandY: CGFloat = 0

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, alphaValue > 0.01, let superview else { return nil }
        let local = convert(point, from: superview)
        let expanded = bounds.insetBy(dx: -hitExpandX, dy: -hitExpandY)
        if expanded.contains(local) { return self }
        return super.hitTest(point)
    }
}

// MARK: - Per-button state (associated objects, released with the button)

private enum InteractionAssocKey {
    static var confirmState = 0
    static var hoverState = 0
}

private final class ConfirmState {
    var armed = false
    var deadline: Date = .distantPast
    var originalTitle = ""
    var originalBezelColor: NSColor?
    var token = UUID()
}

private final class HoverState {
    var hovering = false
    var pressed = false
    var monitor: Any?
    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }
}

enum Interaction {

    // MARK: - Associated-object plumbing

    private static func confirmState(for button: NSButton) -> ConfirmState {
        if let existing = objc_getAssociatedObject(button, &InteractionAssocKey.confirmState) as? ConfirmState {
            return existing
        }
        let created = ConfirmState()
        objc_setAssociatedObject(button, &InteractionAssocKey.confirmState, created, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return created
    }

    private static func hoverState(for button: NSButton) -> HoverState {
        if let existing = objc_getAssociatedObject(button, &InteractionAssocKey.hoverState) as? HoverState {
            return existing
        }
        let created = HoverState()
        objc_setAssociatedObject(button, &InteractionAssocKey.hoverState, created, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return created
    }

    private static func hitExpansion(for button: NSButton) -> (x: CGFloat, y: CGFloat) {
        guard let expanding = button as? InteractionExpandingButton else { return (0, 0) }
        return (expanding.hitExpandX, expanding.hitExpandY)
    }

    // MARK: - Button factories

    /// The one prominent action of a surface (dashboard arm toggle):
    /// rounded bezel, semibold label, and a tint of the user's system
    /// accent (`UITheme.accent`, no second accent colour — brief §7).
    /// Deliberately does NOT set `keyEquivalent "\r"`: only one control
    /// per window may be the default button, so the caller decides
    /// (contrast `UITheme.primaryButton`, UITheme.swift:166-171).
    /// Caller sets the frame; width is intrinsic via `sizeToFit()`.
    static func primaryAction(_ title: String, action: Selector, target: AnyObject?) -> NSButton {
        let button = InteractionExpandingButton(title: title, target: target, action: action)
        button.bezelStyle = .rounded
        button.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        button.bezelColor = UITheme.accent.withAlphaComponent(0.18)
        button.sizeToFit()
        A11y.focusRingFix(button)
        installHoverHighlight(on: button)
        return button
    }

    /// Quiet, low-emphasis action (e.g. "Send test alert"): flat bezel,
    /// caption type, no accent tint, so it never competes with arm/disarm.
    static func quietAction(_ title: String, action: Selector, target: AnyObject?) -> NSButton {
        let button = InteractionExpandingButton(title: title, target: target, action: action)
        button.bezelStyle = .shadowlessSquare
        button.font = UITheme.captionFont
        button.sizeToFit()
        A11y.focusRingFix(button)
        installHoverHighlight(on: button)
        return button
    }

    /// Panic/destructive action with an explicit two-step confirm. The
    /// button keeps the caller's `target`/`action` unchanged — the
    /// controller stays in control and implements the two steps in its
    /// handler (see `armConfirmation` below). Visually neutral when
    /// idle (no red bezel, brief §7); arming tints the bezel warning
    /// orange and retitles the button "Click again to confirm".
    static func destructiveAction(_ title: String, action: Selector, target: AnyObject?) -> NSButton {
        let button = InteractionExpandingButton(title: title, target: target, action: action)
        button.bezelStyle = .rounded
        button.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        button.sizeToFit()
        A11y.focusRingFix(button)
        installHoverHighlight(on: button)
        return button
    }

    // MARK: - Two-step confirm (destructive/panic pattern)
    //
    // Controller contract — the handler runs on EVERY click and decides:
    //
    //     @objc func panic(_ sender: NSButton) {
    //         guard Interaction.confirmArmed(sender) else {
    //             Interaction.armConfirmation(sender)   // first click: arm only
    //             return                                // action does NOT fire
    //         }
    //         _ = Interaction.consumeConfirmation(sender)
    //         engine.panicNow()                          // second click: fire
    //     }
    //
    // A click after the window expires finds `confirmArmed` false again
    // (it restores title/bezel and returns false), so it re-arms instead
    // of firing. `disarmConfirmation` cancels a pending arm (e.g. the
    // popover closes or the controller disables the button mid-window).

    /// Arm the two-step confirm for `window` seconds (default 3): retitle
    /// to "Click again to confirm", tint the bezel, update the spoken
    /// label, and schedule an automatic restore at expiry. The deadline
    /// check in `confirmArmed` is authoritative; the timer is a courtesy
    /// restore for the sighted case.
    static func armConfirmation(_ button: NSButton, window: TimeInterval = 3) {
        let state = confirmState(for: button)
        if !state.armed {
            state.originalTitle = button.title
            state.originalBezelColor = button.bezelColor
        }
        state.token = UUID()
        let token = state.token
        state.armed = true
        state.deadline = Date().addingTimeInterval(window)
        button.title = "Click again to confirm"
        button.bezelColor = UITheme.warning.withAlphaComponent(0.30)
        A11y.label(button, "\(state.originalTitle). Click again to confirm.",
                   help: "This action needs a second click within \(Int(window)) seconds.")
        DispatchQueue.main.asyncAfter(deadline: .now() + window) { [weak button] in
            guard let button, confirmState(for: button).token == token else { return }
            disarmConfirmation(button)
        }
    }

    /// True only while armed and inside the confirm window. On expiry it
    /// restores the button and returns false. Pure query otherwise: it
    /// never fires the action and never arms.
    static func confirmArmed(_ button: NSButton) -> Bool {
        let state = confirmState(for: button)
        guard state.armed else { return false }
        guard Date() <= state.deadline else {
            restore(button, state)
            return false
        }
        return true
    }

    /// If armed and fresh: restore the button and return true (the caller
    /// now fires the real action). Otherwise restore if expired and
    /// return false. Pair with `confirmArmed` as shown above, or call it
    /// standalone: `guard Interaction.consumeConfirmation(sender) else { arm; return }`.
    @discardableResult
    static func consumeConfirmation(_ button: NSButton) -> Bool {
        guard confirmArmed(button) else { return false }
        let state = confirmState(for: button)
        restore(button, state)
        return true
    }

    /// Cancel a pending arm without firing (popover closed, button
    /// disabled, surface refreshed to a no-op state such as alarming).
    static func disarmConfirmation(_ button: NSButton) {
        restore(button, confirmState(for: button))
    }

    private static func restore(_ button: NSButton, _ state: ConfirmState) {
        state.armed = false
        state.token = UUID()
        state.deadline = .distantPast
        if !state.originalTitle.isEmpty {
            button.title = state.originalTitle
            A11y.label(button, state.originalTitle)
        }
        button.bezelColor = state.originalBezelColor
    }

    // MARK: - Focus / Tab chain

    /// Chain `views` in the given (visual) order via `nextKeyView` and
    /// seed the container window's `initialFirstResponder` with the
    /// first view (no-op while the container is windowless — call
    /// `setInitialFocus` once it is shown). AppKit skips
    /// hidden/disabled stops via `nextValidKeyView` regardless of the
    /// chain, so conditionally-hidden controls (e.g. Settings notify
    /// fields) stay correct without re-chaining.
    static func chainFocus(_ views: [NSView], in container: NSView) {
        guard !views.isEmpty else { return }
        for (a, b) in zip(views, views.dropFirst()) {
            a.nextKeyView = b
        }
        views.last?.nextKeyView = nil
        container.window?.initialFirstResponder = views.first
    }

    /// Make `view` the window's initial first responder and focus it now.
    static func setInitialFocus(_ view: NSView, in window: NSWindow) {
        window.initialFirstResponder = view
        window.makeFirstResponder(view)
    }

    // MARK: - Keyboard shortcuts (Return = Save, Escape = Cancel)

    /// Wire the window's Save/Cancel buttons found by matching
    /// `target`/`action`: Save gets `"\r"`, Cancel gets Escape
    /// (`"\u{1B}"`), matching the existing Save key equivalent
    /// (UI.swift:759). Tab order is NOT set here — call `chainFocus`
    /// separately with the window's controls in visual order.
    ///
    /// Opt out / never clobbers: pass `nil` to skip a wiring, and if any
    /// button in the window already owns `"\r"` (or Escape), that
    /// control stays the default and nothing is reassigned. A text
    /// field with its own action keeps its Return (e.g. the Bluetooth
    /// address field enrolling, UI.swift:642) because key equivalents
    /// do not pre-empt a field editor that has an action. If several
    /// buttons share the selector, the first in subview order is wired,
    /// so give Save/Cancel their own selectors. If no button matches,
    /// nothing is installed — callers that build buttons without this
    /// helper set `keyEquivalent` themselves.
    static func installShortcuts(on window: NSWindow, save: Selector?, cancel: Selector?, target: AnyObject?) {
        guard let content = window.contentView else { return }
        let buttons = allButtons(in: content)
        if let save {
            let returnOwned = buttons.contains { $0.keyEquivalent == "\r" || $0.keyEquivalent == "\n" }
            if !returnOwned,
               let button = buttons.first(where: { $0.action == save && (target == nil || $0.target === target) }),
               button.keyEquivalent.isEmpty {
                button.keyEquivalent = "\r"
            }
        }
        if let cancel {
            let escapeOwned = buttons.contains { $0.keyEquivalent == "\u{1B}" }
            if !escapeOwned,
               let button = buttons.first(where: { $0.action == cancel && (target == nil || $0.target === target) }),
               button.keyEquivalent.isEmpty {
                button.keyEquivalent = "\u{1B}"
            }
        }
    }

    private static func allButtons(in view: NSView) -> [NSButton] {
        var result: [NSButton] = []
        for subview in view.subviews {
            if let button = subview as? NSButton, !(subview is NSPopUpButton) {
                result.append(button)
            }
            result.append(contentsOf: allButtons(in: subview))
        }
        return result
    }

    // MARK: - VoiceOver announcements (rate-limited)

    // Coalescer state. Rule (documented in docs/UI-POLISH.md):
    // - a message identical to the last announced message is dropped
    //   while within 1.0 s of that announcement;
    // - any message arriving < 0.3 s after the last announcement is
    //   dropped (max ~1 announcement per 300 ms), whatever its priority;
    // - dropped messages do not move either timestamp, so a settle
    //   period re-enables announcements deterministically.
    private static var lastAnnouncedMessage: String?
    private static var lastAnnouncedAt: Date?

    /// Clear the coalescer (tests, or a surface that wants the next
    /// announcement guaranteed to speak).
    static func resetAnnouncementCoalescing() {
        lastAnnouncedMessage = nil
        lastAnnouncedAt = nil
    }

    /// Post a rate-limited VoiceOver announcement via `A11y.announce`.
    /// Main-thread only. Returns true if posted, false if coalesced/
    /// rate-limited/empty (so callers and tests can observe the decision
    /// without a screen reader attached).
    @discardableResult
    static func announce(_ message: String, priority: NSAccessibilityPriorityLevel = .high) -> Bool {
        assert(Thread.isMainThread, "Interaction.announce must be called on the main thread")
        guard Thread.isMainThread else { return false }
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        let now = Date()
        if let lastAnnouncedMessage, let lastAnnouncedAt {
            if text == lastAnnouncedMessage, now.timeIntervalSince(lastAnnouncedAt) < 1.0 {
                return false
            }
            if now.timeIntervalSince(lastAnnouncedAt) < 0.3 {
                return false
            }
        }
        A11y.announce(text, priority: priority)
        lastAnnouncedMessage = text
        lastAnnouncedAt = now
        return true
    }

    // MARK: - Hover / press feedback

    /// Subtle hover highlight plus press feedback, mouse-only. Enter
    /// dips alpha to 0.88, leave restores 1.0; mouse-down/up call
    /// `Motion.pressFeedbackDown/Up`. All of it is a no-op under Reduce
    /// Motion (`Motion` gates itself; enter additionally guards here so
    /// no instant change slips through).
    ///
    /// Keyboard activation never triggers this: detection is a local
    /// monitor for `.mouseMoved`/`.leftMouseDown`/`.leftMouseUp` only,
    /// and Space/Return produce none of those events — the dip requires
    /// a real mouse point inside the button (expanded frame included).
    /// Known limit: after a click the alpha restores to 1.0 rather than
    /// the hover 0.88 until the pointer leaves and re-enters.
    /// Idempotent: installing twice on one button is a no-op.
    static func installHoverHighlight(on button: NSButton) {
        let state = hoverState(for: button)
        guard state.monitor == nil else { return }
        state.monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown, .leftMouseUp]) { [weak button] event in
            guard let button else { return event }
            let inside = Interaction.pointInside(button, event: event)
            switch event.type {
            case .mouseMoved:
                if inside, !state.hovering, button.isEnabled {
                    state.hovering = true
                    Interaction.hoverEnter(button)
                } else if !inside, state.hovering {
                    state.hovering = false
                    Interaction.hoverLeave(button)
                }
            case .leftMouseDown:
                if inside, button.isEnabled {
                    state.pressed = true
                    Motion.pressFeedbackDown(button)
                }
            case .leftMouseUp:
                if state.pressed {
                    state.pressed = false
                    Motion.pressFeedbackUp(button)
                    if state.hovering { Motion.animate({ button.animator().alphaValue = 0.88 }, duration: .fast) }
                }
            default:
                break
            }
            return event
        }
    }

    private static func pointInside(_ button: NSButton, event: NSEvent) -> Bool {
        guard let window = button.window, event.window === window else { return false }
        let point = button.convert(event.locationInWindow, from: nil)
        let expansion = hitExpansion(for: button)
        let bounds = button.bounds.insetBy(dx: -expansion.x, dy: -expansion.y)
        return bounds.contains(point)
    }

    private static func hoverEnter(_ button: NSButton) {
        guard !Motion.reducedMotionEnabled else { return }
        Motion.animate({ button.animator().alphaValue = 0.88 }, duration: .fast)
    }

    private static func hoverLeave(_ button: NSButton) {
        if Motion.reducedMotionEnabled {
            button.alphaValue = 1
            return
        }
        Motion.animate({ button.animator().alphaValue = 1 }, duration: .fast)
    }

    // MARK: - Hit targets (visual size unchanged for factory buttons)

    /// Guarantee a ≥28pt hit target. For buttons from this file's
    /// factories the frame — and therefore the bezel — does not move:
    /// only the `hitTest` acceptance rect grows (see
    /// `InteractionExpandingButton` above), which is the pixel-identical
    /// upgrade `A11y.hitTarget`'s shortcut note asks for
    /// (UIAccessibility.swift:92-95). For any other view this falls back
    /// to `A11y.hitTarget`, which grows the frame (bezel grows too).
    /// Expansion is clipped by the superview's bounds at layout edges.
    @discardableResult
    static func hitTarget(_ view: NSView, atLeast: CGFloat = 28) -> NSRect {
        if let button = view as? InteractionExpandingButton {
            button.hitExpandX = max(0, (atLeast - button.frame.width) / 2)
            button.hitExpandY = max(0, (atLeast - button.frame.height) / 2)
            return button.frame
        }
        return A11y.hitTarget(view, atLeast: atLeast)
    }

    // MARK: - Empty states

    /// Reusable "nothing to show yet" block: symbol, title, and a
    /// one-sentence explanation, centered. For the log window's empty
    /// case and any future list surface. Title/message are plain
    /// static text for VoiceOver; the icon is decorative.
    static func emptyStateView(title: String, message: String, symbolName: String) -> NSView {
        let container = NSView()
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = UITheme.spacingS
        stack.translatesAutoresizingMaskIntoConstraints = false

        let imageView = NSImageView()
        if let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: title) {
            imageView.image = image.withSymbolConfiguration(
                NSImage.SymbolConfiguration(pointSize: 28, weight: .regular))
        }
        imageView.contentTintColor = UITheme.tertiaryLabel
        imageView.imageScaling = .scaleProportionallyDown
        imageView.setAccessibilityElement(false)

        let titleField = NSTextField(labelWithString: title)
        titleField.font = UITheme.sectionTitleFont
        titleField.textColor = UITheme.labelColor
        titleField.alignment = .center
        A11y.role(titleField, .staticText)

        let messageField = NSTextField(wrappingLabelWithString: message)
        messageField.font = UITheme.captionFont
        messageField.textColor = UITheme.secondaryLabel
        messageField.alignment = .center
        A11y.role(messageField, .staticText)

        stack.addArrangedSubview(imageView)
        stack.addArrangedSubview(titleField)
        stack.addArrangedSubview(messageField)
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: container.topAnchor),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])
        return container
    }
}
