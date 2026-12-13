import AppKit

/// A compact sensor-fusion panel for the dashboard popover: one line per
/// signal with a state dot, a value and a short explanation.
///
/// Design rules (from the UI audits):
/// - The state is never colour alone: the value text always carries it.
/// - Each row is ONE accessibility element (the subviews are excluded) so a
///   screen reader reads "Title: value. Detail" instead of three fragments.
/// - Rows are diffed by id: existing row views are reused and only their
///   texts and dot colour change, so the panel never flickers.
final class SensorPanelView: NSView {
    enum State {
        case ok
        case warn
        case bad
        case unavailable
    }

    struct Row: Equatable {
        var id: String
        var title: String
        var value: String
        var detail: String
        var state: State
    }

    private struct RowViews {
        let container: NSView
        let dot: NSView
        let title: NSTextField
        let value: NSTextField
        let detail: NSTextField
        let heightConstraint: NSLayoutConstraint
        let titleRowHeightConstraint: NSLayoutConstraint
    }

    private let stack = NSStackView()
    private var rowViews: [String: RowViews] = [:]
    private var rowOrder: [String] = []
    private(set) var rows: [Row] = []

    /// Panel width: the dashboard content is 320 pt wide with 16 pt margins.
    static let panelWidth: CGFloat = 288
    /// Two text lines (title row + detail) need more than the 28 pt a single
    /// line would: measure the fonts instead of clipping descenders.
    /// Computed (was a launch-time `static let`) so a text-size change is
    /// picked up on the next access — see `refreshFonts()`.
    private static var rowHeight: CGFloat {
        func lineHeight(_ font: NSFont) -> CGFloat { font.ascender - font.descender + font.leading }
        let titleLine = max(lineHeight(UITheme.rowLabelFont), lineHeight(UITheme.valueFont))
        return max(28, ceil(titleLine + 1 + lineHeight(UITheme.captionFont)))
    }

    private static func titleRowHeight() -> CGFloat {
        func lineHeight(_ font: NSFont) -> CGFloat { font.ascender - font.descender + font.leading }
        return ceil(max(lineHeight(UITheme.rowLabelFont), lineHeight(UITheme.valueFont)))
    }

    /// Re-apply the (computed) theme fonts and the font-derived row
    /// heights to every existing row. `update(rows:)` early-outs on
    /// unchanged rows, so a text-size change needs this explicit pass.
    func refreshFonts() {
        for views in rowViews.values {
            views.title.font = UITheme.rowLabelFont
            views.value.font = UITheme.valueFont
            views.detail.font = UITheme.captionFont
            views.heightConstraint.constant = Self.rowHeight
            views.titleRowHeightConstraint.constant = Self.titleRowHeight()
        }
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = UITheme.spacingS
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.widthAnchor.constraint(equalToConstant: Self.panelWidth),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Maps the engine's sensor snapshot to panel rows. Pure, so the
    /// honesty rules ("off" / "unavailable" / live value) are testable.
    static func rows(from state: Engine.SensorState, settings: LidveroSettings) -> [Row] {
        var rows: [Row] = []

        // Lid angle (always on — the hinge sensor is part of the lid logic).
        if let angle = state.lidAngle {
            rows.append(Row(id: "lid", title: UICopy.Dashboard.sensorLidAngle,
                            value: UICopy.Dashboard.sensorDegrees(angle),
                            detail: (angle <= 10 ? UICopy.Dashboard.sensorShut : UICopy.Dashboard.sensorOpen)
                                + (settings.lidCloseAngleDegrees > 0 ? " · closes at \(settings.lidCloseAngleDegrees)°" : ""),
                            state: angle <= 10 ? .warn : .ok))
        } else {
            rows.append(Row(id: "lid", title: UICopy.Dashboard.sensorLidAngle,
                            value: UICopy.Dashboard.sensorUnavailable,
                            detail: UICopy.Dashboard.sensorNotOnThisMac, state: .unavailable))
        }

        // Movement (CMA).
        if settings.isSignalEnabled(.motion) {
            if state.motionAvailable, let motion = state.motionState {
                let (value, detail, rowState): (String, String, State) =
                    switch motion {
                    case 4: ("\(UICopy.Dashboard.sensorMoving)", "The Mac is moving right now", .bad)
                    case 2: ("\(UICopy.Dashboard.sensorMovedRecently)", "The Mac moved a moment ago", .warn)
                    default: ("\(UICopy.Dashboard.sensorStill)", "The Mac has not moved", .ok)
                    }
                rows.append(Row(id: "motion", title: UICopy.Dashboard.sensorMotion,
                                value: value, detail: detail, state: rowState))
            } else {
                rows.append(Row(id: "motion", title: UICopy.Dashboard.sensorMotion,
                                value: UICopy.Dashboard.sensorUnavailable,
                                detail: UICopy.Dashboard.sensorNotOnThisMac, state: .unavailable))
            }
        } else {
            rows.append(Row(id: "motion", title: UICopy.Dashboard.sensorMotion,
                            value: UICopy.Dashboard.sensorOff,
                            detail: UICopy.Dashboard.sensorTurnOnInSettings, state: .unavailable))
        }

        // Light (ALS).
        if settings.isSignalEnabled(.light) {
            if state.lightAvailable, let lux = state.lux {
                let kelvin = state.kelvin.map { "\(Int($0.rounded())) K" } ?? ""
                rows.append(Row(id: "light", title: UICopy.Dashboard.sensorLight,
                                value: UICopy.Dashboard.sensorLux(lux),
                                detail: kelvin.isEmpty ? "Ambient light" : "Ambient light, \(kelvin)",
                                state: .ok))
            } else {
                rows.append(Row(id: "light", title: UICopy.Dashboard.sensorLight,
                                value: UICopy.Dashboard.sensorUnavailable,
                                detail: UICopy.Dashboard.sensorNotOnThisMac, state: .unavailable))
            }
        } else {
            rows.append(Row(id: "light", title: UICopy.Dashboard.sensorLight,
                            value: UICopy.Dashboard.sensorOff,
                            detail: UICopy.Dashboard.sensorTurnOnInSettings, state: .unavailable))
        }

        // Jolt (accelerometer + gyroscope).
        if settings.isSignalEnabled(.imu) {
            if state.imuAvailable {
                let detail: String
                if let accel = state.accel {
                    detail = "Gravity reading \(String(format: "%.2f", SPUSensors.magnitude(accel))) g"
                } else {
                    detail = "Waiting for the first reading"
                }
                rows.append(Row(id: "jolt", title: UICopy.Dashboard.sensorJolt,
                                value: UICopy.Dashboard.sensorIdle, detail: detail, state: .ok))
            } else {
                rows.append(Row(id: "jolt", title: UICopy.Dashboard.sensorJolt,
                                value: UICopy.Dashboard.sensorUnavailable,
                                detail: UICopy.Dashboard.sensorNotOnThisMac, state: .unavailable))
            }
        } else {
            rows.append(Row(id: "jolt", title: UICopy.Dashboard.sensorJolt,
                            value: UICopy.Dashboard.sensorOff,
                            detail: UICopy.Dashboard.sensorTurnOnInSettings, state: .unavailable))
        }

        // Microphone (CMIO).
        rows.append(cmioRow(id: "mic", title: UICopy.Dashboard.sensorMicrophone,
                             enabled: settings.isSignalEnabled(.microphone),
                             active: state.micInUse, available: state.micInUse != nil))
        // Camera (CMIO). This macOS exposes no camera through CMIO, so the
        // row says so instead of pretending to watch it.
        rows.append(cmioRow(id: "camera", title: UICopy.Dashboard.sensorCamera,
                             enabled: settings.isSignalEnabled(.camera),
                             active: state.cameraInUse, available: state.cameraAvailable))
        return rows
    }

    private static func cmioRow(id: String, title: String, enabled: Bool, active: Bool?, available: Bool) -> Row {
        guard enabled else {
            return Row(id: id, title: title, value: UICopy.Dashboard.sensorOff,
                       detail: UICopy.Dashboard.sensorTurnOnInSettings, state: .unavailable)
        }
        guard available else {
            return Row(id: id, title: title, value: UICopy.Dashboard.sensorUnavailable,
                       detail: UICopy.Dashboard.sensorNotOnThisMac, state: .unavailable)
        }
        let isActive = active ?? false
        return Row(id: id, title: title,
                   value: isActive ? UICopy.Dashboard.sensorInUse : UICopy.Dashboard.sensorIdle,
                   detail: isActive ? "Another app has it open" : "Nothing is using it",
                   state: isActive ? .bad : .ok)
    }

    func update(rows newRows: [Row]) {
        guard newRows != rows else { return }
        rows = newRows
        let incomingIDs = Set(newRows.map(\.id))
        for id in rowOrder where !incomingIDs.contains(id) {
            rowViews[id]?.container.removeFromSuperview()
            rowViews[id] = nil
        }
        rowOrder = newRows.map(\.id)
        for row in newRows {
            let views: RowViews
            if let existing = rowViews[row.id] {
                views = existing
            } else {
                views = makeRow()
                rowViews[row.id] = views
                stack.addArrangedSubview(views.container)
            }
            views.title.stringValue = row.title
            views.value.stringValue = row.value
            views.detail.stringValue = row.detail
            views.dot.layer?.backgroundColor = color(for: row.state).cgColor
            A11y.label(views.container, row.detail.isEmpty
                ? "\(row.title): \(row.value)"
                : "\(row.title): \(row.value). \(row.detail)")
        }
        // The order in the stack follows rowOrder (add/remove/move).
        for (index, id) in rowOrder.enumerated() {
            guard let views = rowViews[id] else { continue }
            if stack.arrangedSubviews.firstIndex(of: views.container) != index {
                stack.insertArrangedSubview(views.container, at: index)
            }
        }
        isHidden = newRows.isEmpty
        A11y.order(newRows.compactMap { rowViews[$0.id]?.container })
        invalidateIntrinsicContentSize()
    }

    override var intrinsicContentSize: NSSize {
        guard !rows.isEmpty else { return NSSize(width: Self.panelWidth, height: 0) }
        let height = CGFloat(rows.count) * Self.rowHeight + UITheme.spacingS * CGFloat(max(0, rows.count - 1))
        return NSSize(width: Self.panelWidth, height: height)
    }

    private func color(for state: State) -> NSColor {
        switch state {
        case .ok: return UITheme.success
        case .warn: return UITheme.warning
        case .bad: return UITheme.danger
        case .unavailable: return UITheme.tertiaryLabel
        }
    }

    private func makeRow() -> RowViews {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        let heightConstraint = container.heightAnchor.constraint(equalToConstant: Self.rowHeight)
        heightConstraint.isActive = true
        container.widthAnchor.constraint(equalToConstant: Self.panelWidth).isActive = true

        let dot = NSView()
        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3
        dot.layer?.backgroundColor = UITheme.tertiaryLabel.cgColor
        dot.setAccessibilityElement(false)
        container.addSubview(dot)

        let title = NSTextField(labelWithString: "")
        title.font = UITheme.rowLabelFont
        title.textColor = UITheme.labelColor
        title.lineBreakMode = .byTruncatingTail
        title.setAccessibilityElement(false)

        let value = NSTextField(labelWithString: "")
        value.font = UITheme.valueFont
        value.textColor = UITheme.labelColor
        value.alignment = .right
        value.lineBreakMode = .byTruncatingTail
        value.setAccessibilityElement(false)

        let detail = NSTextField(labelWithString: "")
        detail.font = UITheme.captionFont
        detail.textColor = UITheme.secondaryLabel
        detail.lineBreakMode = .byTruncatingTail
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detail.setAccessibilityElement(false)

        // Title/value row as a plain container (not a nested stack): the
        // stack ignored width pins, leaving the value hugging the title
        // instead of sitting flush right. Baselines stay aligned.
        let titleRow = NSView()
        titleRow.translatesAutoresizingMaskIntoConstraints = false
        titleRow.addSubview(title)
        titleRow.addSubview(value)
        // Frame-created labelWithString fields keep autoresizing layout
        // unless flipped (the old stack did this implicitly).
        title.translatesAutoresizingMaskIntoConstraints = false
        value.translatesAutoresizingMaskIntoConstraints = false
        let titleRowHeightConstraint = titleRow.heightAnchor.constraint(equalToConstant: Self.titleRowHeight())
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: titleRow.leadingAnchor),
            title.topAnchor.constraint(equalTo: titleRow.topAnchor),
            titleRowHeightConstraint,
            value.trailingAnchor.constraint(equalTo: titleRow.trailingAnchor),
            value.firstBaselineAnchor.constraint(equalTo: title.firstBaselineAnchor),
            value.topAnchor.constraint(greaterThanOrEqualTo: titleRow.topAnchor),
            value.bottomAnchor.constraint(lessThanOrEqualTo: titleRow.bottomAnchor),
            title.trailingAnchor.constraint(lessThanOrEqualTo: value.leadingAnchor, constant: -UITheme.spacingS),
        ])

        let column = NSStackView(views: [titleRow, detail])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 1
        column.translatesAutoresizingMaskIntoConstraints = false

        container.addSubview(column)
        NSLayoutConstraint.activate([
            dot.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            dot.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 6),
            dot.heightAnchor.constraint(equalToConstant: 6),
            column.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
            column.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            column.topAnchor.constraint(equalTo: container.topAnchor),
            column.bottomAnchor.constraint(lessThanOrEqualTo: container.bottomAnchor),
        ])
        titleRow.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        detail.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        title.setContentHuggingPriority(.defaultLow, for: .horizontal)
        value.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        value.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        // One accessibility element per row.
        A11y.role(container, .staticText)
        A11y.label(container, "")
        return RowViews(container: container, dot: dot, title: title, value: value, detail: detail,
                        heightConstraint: heightConstraint,
                        titleRowHeightConstraint: titleRowHeightConstraint)
    }
}
