import AppKit

// MARK: - Design tokens + control factories for Lidvero's AppKit UI
//
// A small, stateless layer extracted from the patterns already used in
// UI.swift (DashboardViewController / SettingsWindowController): system
// fonts, semantic colors, system control styles. No gradients, no custom
// chrome, no subclassed controls — light/dark mode, focus rings, keyboard
// behaviour and accessibility settings stay native. The integration into
// UI.swift is done by the caller; nothing here assumes it has happened.

/// Namespace for tokens and factories. `enum` with no cases = never instantiated.
enum UITheme {

    // MARK: Spacing (points)

    static let spacingXS: CGFloat = 4
    static let spacingS: CGFloat = 8
    static let spacingM: CGFloat = 12
    static let spacingL: CGFloat = 16
    static let spacingXL: CGFloat = 20
    static let spacingXXL: CGFloat = 24

    // MARK: Corner radius

    /// Grouped-content corner radius (pill uses its own height/2).
    static let cornerRadius: CGFloat = 6

    /// Translucent fill alpha for pill/button tints (raised under Increase Contrast).
    static let tintFillAlpha: CGFloat = 0.18
    static let controlHeight: CGFloat = 28

    // MARK: Type ramp — system fonts only, so Dynamic Type / appearance adapt

    // Computed preferred fonts: honor the user's text-size setting
    // (static systemFont sizes freeze at launch values, audit #22-1).
    private static func scaledFont(_ style: NSFont.TextStyle, weight: NSFont.Weight = .regular) -> NSFont {
        // Preferred point size honors the user's text-size setting; re-apply
        // the requested weight at that size (preferredFont has no weight arg).
        let size = NSFont.preferredFont(forTextStyle: style).pointSize
        return NSFont.systemFont(ofSize: size, weight: weight)
    }
    static var titleFont: NSFont { scaledFont(.title3, weight: .semibold) }
    static var sectionTitleFont: NSFont { scaledFont(.headline, weight: .semibold) }
    /// Log diagnostic-card values (body semibold; cards are not sections).
    static var cardValueFont: NSFont { scaledFont(.body, weight: .semibold) }
    static var rowLabelFont: NSFont { scaledFont(.body) }
    static var valueFont: NSFont { scaledFont(.callout, weight: .medium) }
    static var captionFont: NSFont { scaledFont(.subheadline) }
    static var pillFont: NSFont { scaledFont(.caption1, weight: .semibold) }
    static var buttonFont: NSFont { scaledFont(.callout, weight: .medium) }

    // MARK: Semantic colors — resolved through NSColor, never hardcoded hex

    static var labelColor: NSColor { .labelColor }
    static var secondaryLabel: NSColor { .secondaryLabelColor }
    static var tertiaryLabel: NSColor { .tertiaryLabelColor }
    static var separator: NSColor { .separatorColor }
    static var controlBackground: NSColor { .controlBackgroundColor }
    /// The user's system accent (used for the in-progress "checking" state).
    static var accent: NSColor { .controlAccentColor }
    static var success: NSColor { .systemGreen }
    static var warning: NSColor { .systemOrange }
    static var danger: NSColor { .systemRed }
    static var neutral: NSColor { .systemGray }

    // MARK: Engine-state palette

    /// How one engine state should look. Meaning is always carried by
    /// `text` + `symbolName` as well as `tint` — never colour alone.
    struct StatusStyle {
        let text: String
        let tint: NSColor
        let symbolName: String
    }

    /// State → (text, tint, symbol). Symbols are SF Symbols available on
    /// macOS 13+; `statusPill` falls back to "circle.fill" if one is missing,
    /// so a glyph can never take the text down with it.
    static let statusPalette: [EngineState: StatusStyle] = [
        .idle:       StatusStyle(text: "Idle",       tint: .systemGreen,       symbolName: "checkmark.shield.fill"),
        .checking:   StatusStyle(text: "Checking",   tint: .controlAccentColor, symbolName: "magnifyingglass"),
        .warning:    StatusStyle(text: "Warning",    tint: .systemOrange,      symbolName: "exclamationmark.triangle.fill"),
        .alarming:   StatusStyle(text: "Alarming",   tint: .systemRed,         symbolName: "exclamationmark.octagon.fill"),
        .recovering: StatusStyle(text: "Recovering", tint: .systemGreen,       symbolName: "checkmark.circle.fill"),
    ]

    /// Palette lookup; falls back to the idle style (palette above is exhaustive).
    static func statusStyle(for state: EngineState) -> StatusStyle {
        statusPalette[state]
            ?? StatusStyle(text: "Idle", tint: .systemGreen, symbolName: "checkmark.shield.fill")
    }

    /// Armed-aware variant: idle-but-not-armed reads grey with the outline
    /// shield (mirrors the dashboard pill), never the armed green. This is
    /// still the one state→style mapping; callers pass `engine.armed`.
    static func statusStyle(for state: EngineState, armed: Bool) -> StatusStyle {
        if state == .idle && !armed {
            return StatusStyle(text: "Not armed", tint: .systemGray, symbolName: "shield")
        }
        return statusStyle(for: state)
    }

    // MARK: Grouped-content styling

    /// Subtle rounded border + control background for grouped content.
    /// shortcut: layer colors snapshot the current appearance; re-call after
    /// an appearance change (e.g. in `viewDidChangeEffectiveAppearance`).
    static func styleGroupedView(_ view: NSView) {
        view.wantsLayer = true
        guard let layer = view.layer else { return }
        layer.cornerRadius = cornerRadius
        layer.borderWidth = 1
        layer.borderColor = separator.cgColor
        layer.backgroundColor = controlBackground.cgColor
        layer.masksToBounds = true
    }

    // MARK: Window defaults (settings sheet) — conservative

    /// Sets sensible behaviour for the Lidvero settings window without fighting
    /// the caller: style bits are only added (never removed), and the minimum
    /// size only ever grows to the current settings floor (470×520).
    static func applyDefaults(to window: NSWindow, minSize: NSSize = NSSize(width: 470, height: 520)) {
        window.styleMask.formUnion([.titled, .closable, .resizable])
        // Explicit default: opaque titlebar, title stays visible (current look).
        window.titlebarAppearsTransparent = false
        window.isMovableByWindowBackground = true
        let floor = minSize
        window.minSize = NSSize(width: max(window.minSize.width, floor.width),
                                  height: max(window.minSize.height, floor.height))
    }

    // MARK: Label factories (type-ramp roles)

    /// Section heading: 13pt semibold, primary label color.
    static func sectionHeader(_ title: String) -> NSTextField {
        let field = NSTextField(labelWithString: title)
        field.font = sectionTitleFont
        field.textColor = labelColor
        return field
    }

    /// Row label: 13pt regular primary. When `secondary` is given it is
    /// appended on a second line in caption style (single view, per signature).
    static func rowLabel(_ title: String, secondary: String? = nil) -> NSTextField {
        guard let secondary else {
            let field = NSTextField(labelWithString: title)
            field.font = rowLabelFont
            field.textColor = labelColor
            return field
        }
        let attributed = NSMutableAttributedString(
            string: title,
            attributes: [.font: rowLabelFont, .foregroundColor: labelColor])
        attributed.append(NSAttributedString(
            string: "\n\(secondary)",
            attributes: [.font: captionFont, .foregroundColor: secondaryLabel]))
        let field = NSTextField(wrappingLabelWithString: "")
        field.attributedStringValue = attributed
        field.lineBreakMode = .byWordWrapping
        return field
    }

    /// Right-aligned row value: 12pt medium primary (dashboard values).
    static func valueLabel(_ title: String) -> NSTextField {
        let field = NSTextField(labelWithString: title)
        field.font = valueFont
        field.textColor = labelColor
        field.alignment = .right
        return field
    }

    /// Wrapping caption: 11pt regular secondary (hints and guidance).
    static func captionLabel(_ title: String) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: title)
        field.font = captionFont
        field.textColor = secondaryLabel
        return field
    }

    // MARK: Control factories (system styles only; caller sets the frame)

    /// The one default button of a window: rounded, Return key equivalent
    /// (mirrors the existing Save button). Use at most once per window.
    static func primaryButton(_ title: String, action: Selector, target: AnyObject?) -> NSButton {
        let button = NSButton(title: title, target: target, action: action)
        button.bezelStyle = .rounded
        button.font = buttonFont
        button.keyEquivalent = "\r"
        return button
    }

    /// Standard rounded button with no key equivalent.
    static func secondaryButton(_ title: String, action: Selector, target: AnyObject?) -> NSButton {
        let button = NSButton(title: title, target: target, action: action)
        button.bezelStyle = .rounded
        button.font = buttonFont
        return button
    }

    /// Standard checkbox.
    static func checkbox(_ title: String, action: Selector, target: AnyObject?) -> NSButton {
        NSButton(checkboxWithTitle: title, target: target, action: action)
    }

    /// Editable text field with placeholder (also its accessibility label,
    /// mirroring the existing settings `field()` helper).
    static func textField(placeholder: String) -> NSTextField {
        let field = NSTextField(string: "")
        field.placeholderString = placeholder
        if !placeholder.isEmpty { field.setAccessibilityLabel(placeholder) }
        field.frame = NSRect(x: 0, y: 0, width: 200, height: 24)
        return field
    }

    /// 1pt separator line (`.separator` box type, as used throughout UI.swift).
    static func separatorLine() -> NSBox {
        let box = NSBox(frame: NSRect(x: 0, y: 0, width: 280, height: 1))
        box.boxType = .separator
        return box
    }

    // MARK: Status pill

    /// Compact rounded pill: tinted background (palette tint at low alpha),
    /// palette symbol, and `text` (pass "" to use the palette text for the
    /// state). Default height 20 with full-round corners, like the current
    /// dashboard pill; sizing to content happens here, the caller may still
    /// set the frame afterwards (subviews autoresize).
    static func statusPill(text: String, state: EngineState, armed: Bool = true) -> NSView {
        let style = statusStyle(for: state, armed: armed)
        let labelText = text.isEmpty ? style.text : text

        let label = NSTextField(labelWithString: labelText)
        label.font = pillFont
        label.textColor = labelColor
        label.setAccessibilityLabel(labelText)

        let imageView = NSImageView()
        let symbolNames = Array(Set([style.symbolName, "circle.fill"]))
        for name in symbolNames {
            if let image = NSImage(systemSymbolName: name, accessibilityDescription: labelText) {
                imageView.image = image.withSymbolConfiguration(
                    NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
                break
            }
        }
        imageView.contentTintColor = style.tint
        imageView.imageScaling = .scaleProportionallyDown
        imageView.setAccessibilityElement(false) // container speaks once

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = spacingXS
        stack.addArrangedSubview(imageView)
        stack.addArrangedSubview(label)

        // NSStackView.intrinsicContentSize is (-1,-1) before the stack has
        // been laid out in a hierarchy, so size from the arranged views'
        // own intrinsic sizes instead (dashboard pill uses the same math).
        let iconSlot: CGFloat = 12
        imageView.widthAnchor.constraint(equalToConstant: iconSlot).isActive = true
        imageView.heightAnchor.constraint(equalToConstant: iconSlot).isActive = true
        let labelSize = label.intrinsicContentSize
        let height = max(20, labelSize.height + 6)
        let width = spacingS * 2 + iconSlot + spacingXS + labelSize.width
        let pill = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        pill.wantsLayer = true
        pill.layer?.cornerRadius = height / 2
        pill.layer?.masksToBounds = true
        let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        pill.layer?.backgroundColor = highContrast ? UITheme.controlBackground.cgColor : style.tint.withAlphaComponent(tintFillAlpha).cgColor
        pill.layer?.borderWidth = highContrast ? 1 : 0
        pill.layer?.borderColor = highContrast ? UITheme.separator.cgColor : nil
        pill.addSubview(stack)
        stack.frame = pill.bounds.insetBy(dx: spacingS, dy: 0)
        stack.autoresizingMask = [.width, .height]
        stack.distribution = .fill
        label.setAccessibilityElement(false) // container carries the label
        A11y.role(pill, .staticText)
        A11y.label(pill, labelText)
        return pill
    }
}
