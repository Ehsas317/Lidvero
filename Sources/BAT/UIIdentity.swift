import AppKit

// MARK: - BAT iconography + visual identity
//
// One source of truth for every SF Symbol BAT draws. State → symbol/tint is
// owned by `UITheme.statusStyle(for:)` and only delegated to here; evidence
// (FOUND / NOT_FOUND / UNKNOWN) and alert channels get their glyphs here.
// See docs/UI-IDENTITY.md for the symbol table and rationale.
//
// Rules baked in: template images only for the menu bar (alpha carries the
// drawing, system appearance carries the colour), no custom-drawn glyphs,
// no emoji, and UNKNOWN never renders like NOT_FOUND.

enum UIIdentity {

    // MARK: Menu-bar identity glyph

    /// The menu-bar status-item glyph in its primary (armed) form: a solid
    /// shield. Chosen over `shield.lefthalf.filled` (half-tone detail muddies
    /// at 16pt and reads as a battery gauge), `lock.shield` (double metaphor,
    /// busy at 16–18pt, and a padlock claims a locked-down certainty BAT has
    /// not proven — Gate B), and `antenna.radiowaves.left.and.right` (thin
    /// arcs fade at 16pt and imply continuous broadcast/Bluetooth presence).
    /// A solid silhouette is the only candidate that stays legible as a
    /// template at 16, 18 and 22pt in both appearances. The off/snoozed form
    /// is its outline counterpart `shield` (see `menuBarImage`).
    static let menuBarSymbolName: String = "shield.fill"

    // MARK: Engine state → symbol / tint (delegated to UITheme, single source of truth)

    /// Delegates to `UITheme.statusStyle(for:).symbolName` — do not duplicate
    /// the mapping here. If a different state mapping is ever wanted, it is
    /// changed once in UITheme.swift.
    static func statusSymbol(for state: EngineState) -> String {
        UITheme.statusStyle(for: state).symbolName
    }

    /// Delegates to `UITheme.statusStyle(for:).tint`; no colour hardcoded twice.
    static func severityTint(for state: EngineState) -> NSColor {
        UITheme.statusStyle(for: state).tint
    }

    // MARK: Menu-bar status-item image

    /// Template status-item image for the current state at `pointSize`
    /// (default 18pt, the menu-bar extra size; 16 and 22pt render crisply
    /// from the same vector symbol rep — nothing is bitmap-scaled).
    ///
    /// One glyph only, no glued-on badge/dot: the brief (§7) forbids badge
    /// counts/exclamations on the shield, and a dot at 16–18pt reads as dust.
    /// State is carried by the caller's `contentTintColor` (via
    /// `severityTint`), the status-item title word set by UIController,
    /// and the accessibility label — never by a second glyph.
    ///
    /// Armed and not snoozed (including warning/alarming episodes, which
    /// only occur while armed) uses solid `shield.fill`; disarmed or
    /// snoozed uses outline `shield` at semibold weight so its strokes
    /// survive 16pt. `isTemplate = true` so the image inverts correctly in
    /// light/dark mode and on selection highlight.
    static func menuBarImage(state: EngineState, armed: Bool, snoozed: Bool, pointSize: CGFloat = 18) -> NSImage {
        let filled = (armed && !snoozed) || state == .warning || state == .alarming
        let name = filled ? menuBarSymbolName : "shield"
        let weight: NSFont.Weight = filled ? .regular : .semibold
        // `circle.fill` is available on every macOS ≥ 13, so this cannot fail
        // in practice; the empty image is the never-crash last resort.
        return templateImage(named: name, pointSize: pointSize, weight: weight)
            ?? templateImage(named: "circle.fill", pointSize: pointSize)
            ?? NSImage()
    }

    // MARK: Phone evidence → symbol

    /// Symbol for the phone-evidence line (`lastResult` raw values).
    ///
    /// - FOUND → `iphone`: the phone itself, answered. A checkmark would say
    ///   "task succeeded" generically; the phone glyph says what answered.
    /// - NOT_FOUND → `iphone.slash`: the phone, unreachable — "didn't
    ///   answer", not "gone". The slash denies contact, not presence.
    /// - UNKNOWN (and any other/unrecognised value) → `questionmark.circle`:
    ///   round question mark, visually unrelated to the slashed phone, so
    ///   "couldn't check" can never be misread as "not found" at a glance.
    static func alertSymbol(for result: String) -> String {
        switch result {
        case "FOUND": return "iphone"
        case "NOT_FOUND": return "iphone.slash"
        default: return "questionmark.circle"
        }
    }

    // MARK: Alert channel → symbol

    /// Symbol for one alert channel (`NotifyMethod` rawValue, or the short
    /// names "ntfy" / "Email" / "Telegram"; matching is case-insensitive).
    ///
    /// - ntfy → `bell.badge`: a push subscription bell with its badge dot.
    /// - Email → `envelope`: the universal mail glyph, outline weight to
    ///   match `paperplane`.
    /// - Telegram → `paperplane`: Telegram's own send glyph; instantly
    ///   recognisable and already the mental image for that channel.
    /// - anything else → `bell`: generic alert, no channel claimed.
    static func channelSymbol(for method: String) -> String {
        let m = method.lowercased()
        if m.contains("telegram") { return "paperplane" }
        if m.contains("ntfy") { return "bell.badge" }
        if m.contains("mail") || m.contains("smtp") { return "envelope" }
        return "bell"
    }

    // MARK: Symbol rendering (single rendering path)

    /// Renders an SF Symbol at a point size/weight via `NSImage` +
    /// `SymbolConfiguration`. The returned image carries the symbol's vector
    /// representation, so AppKit rasterises it crisply at 1x and 2x (retina)
    /// instead of upscaling a bitmap. Returns nil only if the resolved
    /// fallback chain also fails — never crashes on a missing symbol name.
    static func symbolImage(_ name: String, pointSize: CGFloat = 13, weight: NSFont.Weight = .regular) -> NSImage? {
        let resolved = resolve(name)
        guard let base = NSImage(systemSymbolName: resolved,
                                  accessibilityDescription: accessibilityDescription(for: resolved)) else {
            return nil
        }
        let configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight, scale: .medium)
        let configured = base.withSymbolConfiguration(configuration) ?? base
        // SF glyphs measure taller than their point size (point size is
        // font-relative). Normalise height to exactly `pointSize`,
        // preserving aspect, so a 16/18/22pt request measures 16/18/22pt
        // and fits the menu bar without the button rescaling it.
        let natural = configured.size
        if natural.height > 0, natural.height != pointSize {
            configured.size = NSSize(width: (natural.width * pointSize / natural.height).rounded(),
                                     height: pointSize)
        }
        return configured
    }

    /// `symbolImage` with `isTemplate = true`: alpha-only drawing that the
    /// system recolours for light/dark appearance and selection highlight.
    /// Use for menu-bar extras; never for multicolour intent.
    static func templateImage(named name: String, pointSize: CGFloat, weight: NSFont.Weight = .regular) -> NSImage? {
        guard let image = symbolImage(name, pointSize: pointSize, weight: weight) else { return nil }
        image.isTemplate = true
        return image
    }

    // MARK: Availability fallback

    /// Symbol name → guaranteed-available fallback, followed as a chain by
    /// `resolve(_:)`. Every name this app requests (its own, UITheme's five
    /// state symbols, and the rejected menu-bar candidates if ever requested)
    /// has an entry; `circle.fill` is the terminal fallback (SF Symbols 1,
    /// macOS 10.15+, so present on every supported OS). Availability is
    /// defined by the macOS 13 floor; the table is belt-and-braces for any
    /// symbol whose availability varies, checked at runtime in `resolve`.
    static let supportedSymbols: [String: String] = [
        // Menu-bar identity + rejected candidates
        "shield.fill": "shield",
        "shield": "circle.fill",
        "shield.lefthalf.filled": "shield.fill",
        "lock.shield": "shield.fill",
        "antenna.radiowaves.left.and.right": "circle.fill",
        // Engine-state symbols (UITheme.statusPalette)
        "checkmark.shield.fill": "shield.fill",
        "magnifyingglass": "circle.fill",
        "exclamationmark.triangle.fill": "exclamationmark.triangle",
        "exclamationmark.triangle": "exclamationmark.circle",
        "exclamationmark.octagon.fill": "exclamationmark.octagon",
        "exclamationmark.octagon": "exclamationmark.circle",
        "exclamationmark.circle": "circle.fill",
        "checkmark.circle.fill": "checkmark.circle",
        "checkmark.circle": "circle.fill",
        // Phone evidence
        "iphone.slash": "iphone",
        "iphone": "phone.fill",
        "phone.fill": "circle.fill",
        "questionmark.circle.fill": "questionmark.circle",
        "questionmark.circle": "questionmark",
        "questionmark": "circle.fill",
        // Alert channels
        "bell.badge.fill": "bell.badge",
        "bell.badge": "bell",
        "bell": "circle.fill",
        "envelope.fill": "envelope",
        "envelope": "circle.fill",
        "paperplane.fill": "paperplane",
        "paperplane": "circle.fill",
        // Terminal
        "circle.fill": "circle.fill",
        "circle": "circle.fill",
    ]

    /// Returns `name` if it resolves on the running OS; otherwise walks
    /// `supportedSymbols` until a name resolves, ending at `circle.fill`.
    /// The `seen` set makes self-maps and cycles terminate.
    static func resolve(_ name: String) -> String {
        var candidate = name
        var seen: Set<String> = []
        while NSImage(systemSymbolName: candidate, accessibilityDescription: nil) == nil {
            guard let next = supportedSymbols[candidate], !seen.contains(candidate) else {
                return "circle.fill"
            }
            seen.insert(candidate)
            candidate = next
        }
        return candidate
    }

    // MARK: Spoken descriptions (icon-only elements)

    /// Plain-language description for an icon-only element, so VoiceOver
    /// speaks a sentence instead of a symbol name. Keyed on the resolved
    /// symbol because meaning here is carried by the glyph the user sees.
    /// Unmapped names fall back to a generic phrase — the symbol name itself
    /// is never spoken. State-specific labels (e.g. alarm vs warning cause)
    /// remain the caller's job; this covers the icon's own meaning.
    static func accessibilityDescription(for symbolName: String) -> String {
        switch symbolName {
        case "shield.fill", "checkmark.shield.fill":
            return "BAT is watching your phone"
        case "shield":
            // Outline shield is the off/snoozed form in `menuBarImage`, so
            // its spoken form must not claim watching.
            return "BAT protection is off"
        case "magnifyingglass":
            return "BAT is checking the phone"
        case "exclamationmark.triangle.fill", "exclamationmark.triangle",
             "exclamationmark.octagon.fill", "exclamationmark.octagon":
            return symbolName.hasPrefix("exclamationmark.octagon")
                ? "Siren is sounding"
                : "BAT warning"
        case "checkmark.circle.fill", "checkmark.circle":
            return "BAT is recovering"
        case "iphone":
            return "Phone nearby"
        case "iphone.slash":
            return "The phone didn't answer"
        case "questionmark.circle", "questionmark.circle.fill", "questionmark":
            return "BAT couldn't check the phone"
        case "bell.badge", "bell.badge.fill":
            return "ntfy alerts"
        case "envelope", "envelope.fill":
            return "Email alerts"
        case "paperplane", "paperplane.fill":
            return "Telegram alerts"
        case "bell":
            return "Alerts"
        default:
            return "BAT status icon"
        }
    }
}
