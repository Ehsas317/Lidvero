import AppKit
import QuartzCore

/// Motion/micro-interaction layer for Lidvero's AppKit UI (dashboard popover +
/// settings window). Nothing here starts at import time or on a timer:
/// every helper is caller-driven, main-thread only (AppKit animations
/// requirement), and cancellable. Presentation-only helpers
/// (`presentDashboard`, `dismissDashboard`, `alarmPulse`) never mutate the
/// view's model alpha/frame, so a view is never left invisible by an
/// interrupted animation; `fadeIn`/`fadeOut`/`transitionState` mutate model
/// alpha/text and the caller owns resetting them.
enum Motion {

    // MARK: - Tokens

    /// Duration tokens. `fast` for exits/presses, `standard` for entrances
    /// and state changes, `slow` for readouts that change text in place.
    enum Token {
        case fast, standard, slow

        var duration: TimeInterval {
            switch self {
            case .fast: return 0.12
            case .standard: return 0.22
            case .slow: return 0.35
            }
        }
    }

    /// macOS-feeling ease-out for entrances (same curve UI.swift's
    /// `fadeInChanged` already uses: easeOutQuint, 0.22/1/0.36/1).
    static var easeOut: CAMediaTimingFunction {
        CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
    }

    /// Ease-in-out for state changes (tint swaps, cross-fades).
    static var easeInOut: CAMediaTimingFunction {
        CAMediaTimingFunction(name: .easeInEaseOut)
    }

    /// Ease-in for exits (dismissals accelerate away).
    static var easeIn: CAMediaTimingFunction {
        CAMediaTimingFunction(name: .easeIn)
    }

    // MARK: - Reduce Motion

    /// The system's "Reduce Motion" accessibility setting, read fresh on
    /// every access (the owner can toggle it while Lidvero runs).
    /// `accessibilityDisplayShouldReduceMotion` is available since
    /// macOS 10.12 (NSAccessibility.h) and this package targets macOS 13,
    /// so it is read directly — no UserDefaults fallback needed. This is
    /// the same API UI.swift's `reduceMotion` already uses.
    static var reducedMotionEnabled: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// Re-reads Reduce Motion now and returns the fresh value. The
    /// `reducedMotionEnabled` property above is always fresh; this exists
    /// for call sites that snapshot the setting once per refresh cycle
    /// (e.g. `DashboardViewController.refresh()`).
    @discardableResult
    static func refreshReducedMotion() -> Bool {
        reducedMotionEnabled
    }

    // MARK: - Generic animation

    /// Runs `changes` inside an `NSAnimationContext` (ease-in-out, so it
    /// suits state changes). When Reduce Motion is on — or when the caller
    /// passes `reducedMotion: true` — applies `changes` instantly with no
    /// animation. Call site: any UI.swift mutation that should animate,
    /// e.g. `DashboardViewController.refresh()` label/tint updates or
    /// `SettingsWindowController.notifyChanged()` visibility toggles made
    /// through `animator()`.
    static func animate(_ changes: @escaping () -> Void,
                        duration: Token = .standard,
                        reducedMotion: Bool? = nil) {
        if reducedMotion ?? reducedMotionEnabled {
            changes()
            return
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = duration.duration
            ctx.timingFunction = easeInOut
            changes()
        }
    }

    // MARK: - Fade (dashboard popover content)

    /// Animates the view's alpha to 1 from its current value (ease-out).
    /// Does not snap to 0 first: set `alphaValue = 0` before calling if you
    /// want a blank-to-visible entrance, or use `presentDashboard` for the
    /// popover's built-in entrance. Call site:
    /// `DashboardViewController.setLabel`/`setText` (replaces the inline
    /// `fadeInChanged`) and `SettingsWindowController.showWindow` for an
    /// optional content fade-in.
    static func fadeIn(_ view: NSView, duration: Token = .standard) {
        guard !reducedMotionEnabled else { view.alphaValue = 1; return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = duration.duration
            ctx.timingFunction = easeOut
            view.animator().alphaValue = 1
        }
    }

    /// Animates the view's alpha to 0 (ease-in) and calls `completion`
    /// when done. Under Reduce Motion the alpha is set to 0 immediately
    /// and `completion` runs synchronously. The model alpha stays 0 after
    /// this returns — the caller hides/removes the view or restores alpha.
    /// Call site: `DashboardViewController.viewWillDisappear` if the parent
    /// wants the content faded before `popover.performClose`, or clearing
    /// `SettingsWindowController.errorLabel`.
    static func fadeOut(_ view: NSView, duration: Token = .standard,
                        completion: (() -> Void)? = nil) {
        guard !reducedMotionEnabled else { view.alphaValue = 0; completion?(); return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration.duration
            ctx.timingFunction = easeIn
            view.animator().alphaValue = 0
        }, completionHandler: completion)
    }

    // MARK: - Dashboard popover entrance/exit
    //
    // The NSPopover window already animates itself; these helpers animate
    // the *content* inside it (presentation-layer only, model alpha/frame
    // untouched) so the two animations complement rather than fight.
    // Scale 0.96 -> 1.0 is anchored to the popover's top-left corner via a
    // translate-scale-translate transform about that corner.

    private static let dashboardKey = "motion.dashboard"
    private static let alarmPulseKey = "motion.alarmPulse"
    private static let stateTintKey = "motion.stateTint"
    private static let layerColorKey = "motion.layerColor"

    // Per-view `transitionState` generation counters (main-thread only,
    // like every helper here): each swap bumps its view's generation and
    // the exit completion captures it, no-oping when stale — so a rapid
    // A→B→C sequence can never let B's completion swap text or strip C's
    // transforms. Keys are never pruned; pill views are long-lived and one
    // Int per view is the whole cost.
    private static var transitionGenerations: [ObjectIdentifier: Int] = [:]

    private static func bumpTransitionGeneration(for view: NSView) -> Int {
        let id = ObjectIdentifier(view)
        let next = (transitionGenerations[id] ?? 0) + 1
        transitionGenerations[id] = next
        return next
    }

    /// Presentation-only transform scaling about the layer's top-left
    /// corner (non-flipped layer coords, matching the dashboard's plain
    /// NSView root; `b.maxY` is the top edge).
    private static func dashboardTransform(for layer: CALayer, scale: CGFloat) -> CATransform3D {
        let b = layer.bounds
        var t = CATransform3DIdentity
        t = CATransform3DTranslate(t, b.minX, b.maxY, 0)
        t = CATransform3DScale(t, scale, scale, 1)
        t = CATransform3DTranslate(t, -b.minX, -b.maxY, 0)
        return t
    }

    /// Subtle entrance for the dashboard content: fade 0 -> 1 with a
    /// 0.96 -> 1.0 scale anchored top-left, ease-out over `standard`.
    /// Presentation-only: model alpha/frame are never touched, so
    /// `refresh()` state is unaffected and a reopened popover is never
    /// stuck scaled/faded. Call site: `DashboardViewController.viewDidAppear`
    /// right after `super.viewDidAppear()` (replaces the inline
    /// spring group currently there). No-op under Reduce Motion.
    static func presentDashboard(_ view: NSView, duration: Token = .standard) {
        guard !reducedMotionEnabled else { return }
        view.wantsLayer = true
        guard let layer = view.layer else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.0
        fade.toValue = 1.0
        fade.timingFunction = easeOut
        let scale = CABasicAnimation(keyPath: "transform")
        scale.fromValue = NSValue(caTransform3D: dashboardTransform(for: layer, scale: 0.96))
        scale.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        scale.timingFunction = easeOut
        let group = CAAnimationGroup()
        group.animations = [fade, scale]
        group.duration = duration.duration
        layer.removeAnimation(forKey: dashboardKey)
        layer.add(group, forKey: dashboardKey)
    }

    /// Matching exit: fade 1 -> 0 with a 1.0 -> 0.96 scale anchored
    /// top-left, ease-in over `fast`. Presentation-only (model values
    /// untouched), so if the popover is reopened mid-dismiss the content
    /// is still at full alpha/scale once the presentation animation is
    /// removed. `completion` fires when the exit finishes (synchronously
    /// under Reduce Motion). Call site: `UIController.togglePopover`'s
    /// close path or `DashboardViewController.viewWillDisappear` — call
    /// `popover.performClose(nil)` inside `completion` for a sequential
    /// fade-then-close, or immediately after this call for parallel.
    static func dismissDashboard(_ view: NSView, duration: Token = .fast,
                                 completion: (() -> Void)? = nil) {
        guard !reducedMotionEnabled else { completion?(); return }
        view.wantsLayer = true
        guard let layer = view.layer else { completion?(); return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1.0
        fade.toValue = 0.0
        fade.timingFunction = easeIn
        let scale = CABasicAnimation(keyPath: "transform")
        scale.fromValue = NSValue(caTransform3D: CATransform3DIdentity)
        scale.toValue = NSValue(caTransform3D: dashboardTransform(for: layer, scale: 0.96))
        scale.timingFunction = easeIn
        let group = CAAnimationGroup()
        group.animations = [fade, scale]
        group.duration = duration.duration
        CATransaction.begin()
        CATransaction.setCompletionBlock { completion?() }
        layer.removeAnimation(forKey: dashboardKey)
        layer.add(group, forKey: dashboardKey)
        CATransaction.commit()
    }

    // MARK: - Status pill / state label

    /// Animates a layer's `backgroundColor` to `color` with an explicit
    /// CABasicAnimation (ease-in-out, `standard` by default): measured —
    /// `NSAnimationContext` does NOT animate `layer.backgroundColor`, so a
    /// plain animator set snaps. Starts from the current presentation
    /// colour when an animation is in flight, else the model colour
    /// (mirrors `transitionState`'s tint branch). Under Reduce Motion the
    /// model colour is set instantly. Call site:
    /// `DashboardPanelViewController.refresh()`'s pill tint, guarded by a
    /// last-colour cache so unchanged tints never restart the animation.
    static func animateLayerColor(_ color: CGColor, in view: NSView, duration: Token = .standard) {
        view.wantsLayer = true
        guard let layer = view.layer else { return }
        guard !reducedMotionEnabled else { layer.backgroundColor = color; return }
        let anim = CABasicAnimation(keyPath: "backgroundColor")
        anim.fromValue = layer.presentation()?.backgroundColor ?? layer.backgroundColor
        anim.toValue = color
        anim.duration = duration.duration
        anim.timingFunction = easeInOut
        layer.add(anim, forKey: layerColorKey)
        layer.backgroundColor = color
    }

    /// Cross-fades a status pill/state label to a new state: the tint
    /// (`backgroundColor` on its layer, when layer-backed) animates
    /// ease-in-out while the text dips out, swaps at the midpoint, and
    /// dips back in — no bouncing. `nil` text/tint leaves that aspect
    /// unchanged (pass `.clear` to clear a tint). Under Reduce Motion
    /// both apply instantly. Call site: `DashboardViewController.refresh()`'s
    /// pill block — `Motion.transitionState(to: pillText, tint: pillFill, in: pill)`
    /// (replaces `setText(pill, ...)` plus the inline `pillFill`
    /// CABasicAnimation) and likewise for `statusLabel`.
    ///
    /// Text-swap drift (transitions.dev #04 "Text states swap", adapted):
    /// the old text also drifts up 4 pt as it dips and the new text settles
    /// from 4 pt below — same ±4 pt / ease-in-out values; their 2 px blur
    /// is dropped (a CIFilter on a text layer costs more than it reads at
    /// pill size, and Lidvero's no-custom-chrome rule). Presentation-only:
    /// layer transforms never touch the model frame `layout()` owns.
    static func transitionState(to text: String? = nil, tint: NSColor? = nil,
                                in view: NSTextField, duration: Token = .standard) {
        if reducedMotionEnabled {
            _ = bumpTransitionGeneration(for: view) // invalidate any pending animated swap
            if let text { view.stringValue = text }
            if let tint { view.backgroundColor = tint }
            view.alphaValue = 1
            return
        }
        if let tint {
            if let layer = view.layer {
                let anim = CABasicAnimation(keyPath: "backgroundColor")
                anim.fromValue = (view.backgroundColor ?? .clear).cgColor
                anim.toValue = tint.cgColor
                anim.duration = duration.duration
                anim.timingFunction = easeInOut
                layer.add(anim, forKey: stateTintKey)
            }
            view.backgroundColor = tint
        }
        guard let text, view.stringValue != text else { return }
        // Bump only once a swap actually starts: a tint-only/same-text call
        // must not strand a pending completion at the exit alpha.
        let generation = bumpTransitionGeneration(for: view)
        view.wantsLayer = true
        let drift: CGFloat = 4 // transitions.dev --text-swap-translate-y
        let exitDuration = duration.duration * 0.4
        let enterDuration = duration.duration * 0.6
        if let layer = view.layer {
            let exit = CABasicAnimation(keyPath: "transform")
            exit.fromValue = NSValue(caTransform3D: CATransform3DIdentity)
            exit.toValue = NSValue(caTransform3D: CATransform3DMakeTranslation(0, drift, 0))
            exit.duration = exitDuration
            exit.timingFunction = easeInOut
            exit.fillMode = .forwards
            exit.isRemovedOnCompletion = true
            layer.add(exit, forKey: "motion.textSwapExit")
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = exitDuration
            ctx.timingFunction = easeInOut
            view.animator().alphaValue = 0.15
        }, completionHandler: { [weak view] in
            guard let view, transitionGenerations[ObjectIdentifier(view)] == generation else { return }
            view.stringValue = text
            if let layer = view.layer {
                layer.removeAnimation(forKey: "motion.textSwapExit")
                let enter = CABasicAnimation(keyPath: "transform")
                enter.fromValue = NSValue(caTransform3D: CATransform3DMakeTranslation(0, -drift, 0))
                enter.toValue = NSValue(caTransform3D: CATransform3DIdentity)
                enter.duration = enterDuration
                enter.timingFunction = easeInOut
                layer.add(enter, forKey: "motion.textSwapEnter")
            }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = enterDuration
                ctx.timingFunction = easeInOut
                view.animator().alphaValue = 1
            }
        })
    }

    private static let iconSwapKey = "motion.iconSwap"

    /// Scale-in for a swapped SF Symbol (transitions.dev #09 "Icon swap",
    /// adapted): the new glyph grows 0.6 → 1.0 while fading in, ease-in-out
    /// over `standard`. Their 0.25 start scale + 2 px blur are dropped — at
    /// Lidvero's 12 pt pill glyph 0.25 reads as a smudge (their own CSS warns
    /// scaling a rasterised icon up blurs); 0.6 keeps the glyph legible
    /// throughout. Presentation-only; no-op under Reduce Motion.
    /// Call site: `DashboardPanelViewController.setPillSymbol`.
    static func iconSwapIn(_ imageView: NSImageView, duration: Token = .standard) {
        guard !reducedMotionEnabled else { return }
        imageView.wantsLayer = true
        guard let layer = imageView.layer else { return }
        // Centre-pivot scale (dashboardTransform technique): translate to
        // the bounds centre, scale, translate back — a bare MakeScale
        // drifts the glyph ~2.4pt toward a corner as it grows.
        let bounds = layer.bounds
        var centreScale = CATransform3DIdentity
        centreScale = CATransform3DTranslate(centreScale, bounds.midX, bounds.midY, 0)
        centreScale = CATransform3DScale(centreScale, 0.6, 0.6, 1)
        centreScale = CATransform3DTranslate(centreScale, -bounds.midX, -bounds.midY, 0)
        let scale = CABasicAnimation(keyPath: "transform")
        scale.fromValue = NSValue(caTransform3D: centreScale)
        scale.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        scale.timingFunction = easeInOut
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.3
        fade.toValue = 1.0
        fade.timingFunction = easeInOut
        let group = CAAnimationGroup()
        group.animations = [scale, fade]
        group.duration = duration.duration
        layer.removeAnimation(forKey: iconSwapKey)
        layer.add(group, forKey: iconSwapKey)
    }

    // MARK: - Button press feedback

    /// Tiny alpha dip on mouse-down (0.02 s to 0.72 alpha). Pair with
    /// `pressFeedbackUp` on mouse-up — the action handler alone fires too
    /// late (on mouse-up) to show the dip. Call site: an `NSButton`
    /// subclass (or tracking in `mouseDown`/`mouseUp`) wired for the
    /// dashboard buttons (`testButton`, `armButton`, `panicButton`,
    /// `snoozeButton`, `testNotifyButton`). No-op under Reduce Motion.
    static func pressFeedbackDown(_ button: NSButton) {
        guard !reducedMotionEnabled else { return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.02
            ctx.timingFunction = easeOut
            button.animator().alphaValue = 0.72
        }
    }

    /// Restores full alpha (0.08 s) after `pressFeedbackDown`. Call site:
    /// the matching mouse-up/action path for the same button. No-op under
    /// Reduce Motion (nothing was dipped).
    static func pressFeedbackUp(_ button: NSButton) {
        guard !reducedMotionEnabled else { button.alphaValue = 1; return } // never strand a dipped alpha (audit #22-6)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.08
            ctx.timingFunction = easeOut
            button.animator().alphaValue = 1
        }
    }

    /// One-shot dip-and-restore (down, then restore chained off the dip's
    /// completion — no timer) for programmatic/keyboard activation where
    /// there is no mouse-down to hook. Prefer the Down/Up pair for real
    /// mouse presses. Call site: dashboard button action handlers.
    /// No-op under Reduce Motion.
    static func pressFeedback(_ button: NSButton) {
        guard !reducedMotionEnabled else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.02
            ctx.timingFunction = easeOut
            button.animator().alphaValue = 0.72
        }, completionHandler: { [weak button] in
            guard let button else { return }
            pressFeedbackUp(button)
        })
    }

    // MARK: - Alarm pulse (opt-in, alarming only)

    /// Slow, subtle pulse (layer opacity 1.0 -> 0.82 -> 1.0 over ~1.2 s,
    /// repeating, ease-in-out) for use ONLY while the siren is alarming.
    /// Presentation-only: the view's model alpha stays 1.0, so stopping
    /// the pulse can never strand the view faded. Opt-in and caller-driven
    /// — nothing starts it automatically, it is a no-op under Reduce
    /// Motion, and it must be cancelled with `stopAlarmPulse` the moment
    /// the alarm stops. Returns whether the pulse actually started
    /// (false under Reduce Motion / without a layer) so callers never
    /// record a phantom "running" flag. Call site: `UIController.refresh()`'s edge where
    /// `engine.state` enters `.alarming` (start on the dashboard pill),
    /// stopped on the edge leaving `.alarming` (the same place
    /// `lastAnnouncedState` changes).
    @discardableResult
    static func alarmPulse(_ view: NSView) -> Bool {
        guard !reducedMotionEnabled else { return false }
        view.wantsLayer = true
        guard let layer = view.layer else { return false }
        layer.removeAnimation(forKey: alarmPulseKey)
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1.0
        pulse.toValue = 0.82 // label stays legible at trough (audit #22-7)
        pulse.duration = 0.6 // 0.6 s each way = ~1.2 s full cycle
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = easeInOut
        layer.add(pulse, forKey: alarmPulseKey)
        return true
    }

    /// Cancels `alarmPulse` and restores the view to full opacity
    /// (model and layer). Safe to call when no pulse is running.
    /// Call site: paired with every `alarmPulse` start — `UIController.refresh()`
    /// on leaving `.alarming`, and `DashboardViewController.viewWillDisappear`
    /// as a belt-and-braces stop.
    static func stopAlarmPulse(_ view: NSView) {
        view.layer?.removeAnimation(forKey: alarmPulseKey)
        view.layer?.opacity = 1.0
        view.alphaValue = 1.0
    }
}
