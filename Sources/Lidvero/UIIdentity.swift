import AppKit

// MARK: - Lidvero iconography + visual identity
//
// One source of truth for every SF Symbol Lidvero draws. State → symbol/tint is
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
    /// busy at 16–18pt, and a padlock claims a locked-down certainty Lidvero has
    /// not proven — Gate B), and `antenna.radiowaves.left.and.right` (thin
    /// arcs fade at 16pt and imply continuous broadcast/Bluetooth presence).
    /// A solid silhouette is the only candidate that stays legible as a
    /// template at 16, 18 and 22pt in both appearances. The off/snoozed form
    /// is its outline counterpart `shield` (see `menuBarImage`).
    static let menuBarSymbolName: String = "shield.fill"

    /// Snoozed form: the same shield with a slash (`shield.slash.fill`).
    /// Snoozed has no `EngineState` (it is a `DisplayState` in UI.swift), so
    /// this one lives here rather than in UITheme. The slash makes the shape
    /// differ from both armed (`shield.fill`) and off (`shield` outline) —
    /// snoozed must not look identical to disarmed. Falls back to outline
    /// `shield` where unavailable (see `supportedSymbols`).
    static let snoozedSymbolName: String = "shield.slash.fill"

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
    /// One glyph, no glued-on badge/dot (a dot at 16–18pt reads as dust),
    /// but the glyph's *shape* changes with state — never colour alone.
    /// Probe-measured at 18pt@2x (macOS 27.2): the previous mapping rendered
    /// armed/checking/warning/alarming/recovering as pixel-identical
    /// `shield.fill` and snoozed identical to disarmed, so shape carried
    /// only armed-vs-off. Alert/checking shapes swap to the UITheme-owned
    /// glyphs (`statusSymbol(for:)`, the same ones the pill shows) because
    /// their silhouettes/exclamation cutouts survive 18pt where interior
    /// detail inside a shield (e.g. `exclamationmark.shield.fill`'s `!`
    /// collapses to a 2px smudge at 1x) does not:
    ///
    /// | State                            | Glyph                              | Why this shape |
    /// |----------------------------------|-------------------------------------|----------------|
    /// | `.alarming`                      | `exclamationmark.octagon.fill`     | Octagon = stop/siren; silhouette unlike every other form |
    /// | `.warning`                       | `exclamationmark.triangle.fill`    | Triangle = caution; wide `!` cutout, readable at 1x and 2x |
    /// | `.checking`                      | `magnifyingglass` (bold)           | Bold thickens its outline strokes for 18pt; UITheme's checking glyph |
    /// | snoozed (idle/recovering)        | `shield.slash.fill`                | Shield family kept; slash ≠ armed solid ≠ off outline |
    /// | armed idle/recovering            | `shield.fill` (`menuBarSymbolName`)| The logo mark; solid silhouette, crispest at 16–18pt |
    /// | not armed idle/recovering        | `shield` (semibold)                | Outline counterpart; semibold strokes survive 16pt |
    ///
    /// Priority mirrors UI.swift's `DisplayState` chain (alarming > warning
    /// > snoozed): alarming/warning/checking win over the snoozed/armed
    /// forms. All forms are template (`isTemplate = true`) so the system
    /// inverts them in light/dark menu bars and on selection highlight;
    /// the caller's `contentTintColor`, title word, and accessibility
    /// label remain as redundant coding, not the only coding.
    /// Bundled custom template (owner-approved exception, docs §7): the
    /// pre-rasterised PNG set in Resources/MenuBar (masters in
    /// `assets/logo/lidvero/`). Nil when the asset is missing (dev runs without a
    /// bundle) — callers fall back to the SF Symbols path.
    private static func bundledMenuBarTemplate(state: EngineState, armed: Bool, snoozed: Bool) -> NSImage? {
        let base: String
        switch state {
        case .alarming: base = "alarming"
        case .warning: base = "warning"
        case .checking: base = "checking"
        case .idle, .recovering: base = snoozed ? "snoozed" : (armed ? "armed" : "off")
        }
        guard let dir = Bundle.main.path(forResource: "MenuBar", ofType: nil) else { return nil }
        for scale in [54, 36, 18] {
            let path = "\(dir)/\(base)-\(scale).png"
            if let image = NSImage(contentsOfFile: path) {
                image.size = NSSize(width: 18, height: 18)
                image.isTemplate = true
                return image
            }
        }
        return nil
    }

    private struct MenuBarImageKey: Hashable {
        var state: EngineState
        var armed: Bool
        var snoozed: Bool
        var pointSize: CGFloat
    }

    // Main-thread only (both callers are `UIController`, @MainActor, and
    // only assign the result — never mutate it), so a plain dictionary
    // needs no lock. Built once per (state, armed, snoozed, pointSize)
    // variant, bundled-template and SF-fallback alike; the shared instance
    // is returned thereafter.
    private static var menuBarImageCache: [MenuBarImageKey: NSImage] = [:]

    static func menuBarImage(state: EngineState, armed: Bool, snoozed: Bool, pointSize: CGFloat = 18) -> NSImage {
        let key = MenuBarImageKey(state: state, armed: armed, snoozed: snoozed, pointSize: pointSize)
        if let cached = menuBarImageCache[key] { return cached }
        let image: NSImage
        if pointSize == 18, let custom = bundledMenuBarTemplate(state: state, armed: armed, snoozed: snoozed) {
            image = custom
        } else {
            let name: String
            let weight: NSFont.Weight
            switch state {
            case .alarming, .warning:
                name = statusSymbol(for: state)
                weight = .semibold
            case .checking:
                name = statusSymbol(for: state)
                weight = .bold
            case .idle, .recovering:
                if snoozed {
                    name = snoozedSymbolName
                    weight = .semibold
                } else if armed {
                    name = menuBarSymbolName
                    weight = .regular
                } else {
                    name = "shield"
                    weight = .semibold
                }
            }
            // `circle.fill` is available on every macOS ≥ 13, so this cannot fail
            // in practice; the empty image is the never-crash last resort.
            image = templateImage(named: name, pointSize: pointSize, weight: weight)
                ?? templateImage(named: "circle.fill", pointSize: pointSize)
                ?? NSImage()
        }
        menuBarImageCache[key] = image
        return image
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
        // Snoozed slash must never degrade to armed `shield.fill`; outline
        // `shield` (protection off) is the honest fallback.
        "shield.slash.fill": "shield",
        "shield.slash": "shield",
        "shield": "circle.fill",
        "shield.lefthalf.filled": "shield.fill",
        "lock.shield": "shield.fill",
        "antenna.radiowaves.left.and.right": "circle.fill",
        // Engine-state symbols (UITheme.statusPalette)
        "checkmark.shield.fill": "shield.fill",
        // Checking detail lost ≠ protection state lost: fall back to the
        // armed shield, not a meaning-free dot.
        "magnifyingglass": "shield.fill",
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
            return "Lidvero is watching your phone"
        case "shield":
            // Outline shield is the off form in `menuBarImage`, so its
            // spoken form must not claim watching.
            return "Lidvero protection is off"
        case "shield.slash.fill", "shield.slash":
            return "Lidvero protection is snoozed"
        case "magnifyingglass":
            return "Lidvero is checking the phone"
        case "exclamationmark.triangle.fill", "exclamationmark.triangle",
             "exclamationmark.shield.fill", "exclamationmark.shield",
             "exclamationmark.octagon.fill", "exclamationmark.octagon":
            return symbolName.hasPrefix("exclamationmark.octagon")
                ? "Siren is sounding"
                : "Lidvero warning"
        case "checkmark.circle.fill", "checkmark.circle":
            return "Lidvero is recovering"
        case "iphone":
            return "Phone nearby"
        case "iphone.slash":
            return "The phone didn't answer"
        case "questionmark.circle", "questionmark.circle.fill", "questionmark":
            return "Lidvero couldn't check the phone"
        case "bell.badge", "bell.badge.fill":
            return "ntfy alerts"
        case "envelope", "envelope.fill":
            return "Email alerts"
        case "paperplane", "paperplane.fill":
            return "Telegram alerts"
        case "bell":
            return "Alerts"
        default:
            return "Lidvero status icon"
        }
    }
}
