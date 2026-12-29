import Foundation

// DEBUG-only control plane.
//
// Why this exists: macOS 27 no longer exposes menu-bar items via
// Accessibility, so QA cannot drive the live app through the UI. A DEBUG
// build launched with LIDVERO_CONTROL=1 (alias LIDVERO_CONTROL=1) registers for
// "com.lidvero.control" distributed notifications (posted by
// `lidvero control <verb>`, see main.swift) and writes a JSON status file
// after every verb, so the lead can drive check/lid/settings flows
// end-to-end against the real running app.
//
// Why DEBUG+env gated: same-user local processes are trusted for QA, but a
// release build must have ZERO control surface. Release therefore never
// registers the observer (the registration code is compiled out below) and
// `controlEnabled` is false, so `writeControlStatus()` never writes and no
// notification can reach `handleControlCommand`. The handler and status
// dictionary are compiled in both builds only so the selftest (which calls
// them directly on a fresh dry-run engine, gate off) can cover them; in
// release nothing calls them. The CLI poster works in any build — it only
// posts; without a DEBUG listener nothing happens.

/// Computed once (static let): DEBUG builds only, env opt-in, alias honored.
private enum ControlGate {
    static let enabled: Bool = {
        #if DEBUG
        return ProcessInfo.processInfo.environment["LIDVERO_CONTROL"] == "1"
            || ProcessInfo.processInfo.environment["LIDVERO_CONTROL"] == "1"
        #else
        return false
        #endif
    }()
}

extension Engine {
    /// True only in DEBUG builds launched with LIDVERO_CONTROL=1
    /// (LIDVERO_CONTROL=1 alias). Always false in release.
    var controlEnabled: Bool { ControlGate.enabled }

    /// Registers the control observer when enabled. In release this body
    /// compiles out entirely, so a release binary cannot be driven by
    /// control notifications no matter what the environment says.
    func installControlObserverIfEnabled() {
        #if DEBUG
        guard controlEnabled, controlObserverToken == nil else { return }
        controlObserverToken = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.lidvero.control"), object: nil, queue: nil) { [weak self] note in
            guard let verb = note.userInfo?["command"] as? String, !verb.isEmpty else { return }
            Task { @MainActor in self?.handleControlCommand(verb) }
        }
        #endif
    }

    func removeControlObserver() {
        guard let token = controlObserverToken else { return }
        DistributedNotificationCenter.default().removeObserver(token)
        controlObserverToken = nil
    }

    /// Runs one control verb against the live engine, then writes the
    /// status file. Works with the gate off (selftest calls it directly);
    /// only the file write is gated (see writeControlStatus).
    func handleControlCommand(_ verb: String) {
        lastControlVerb = verb
        let logUnknown = { EventLog.log(event: "control_unknown_verb", fields: ["verb": verb]) }
        switch verb {
        case "status":
            break // write-only: the status write after the switch is the action
        case "check":
            executeRemoteAction(.check)
        case "arm":
            executeRemoteAction(.arm)
        case "disarm":
            executeRemoteAction(.disarm)
        case "silence":
            executeRemoteAction(.silence)
        case "lidclose":
            handleLidClosed()
        case "lidopen":
            handleLidOpened()
        case "unlock":
            handleUnlock()
        case "siren":
            panicNow()
        case let v where v.hasPrefix("snooze:"):
            if let minutes = Int(v.dropFirst("snooze:".count)) {
                executeRemoteAction(.snooze(minutes: minutes))
            } else {
                logUnknown()
            }
        case let v where v.hasPrefix("toggle:"):
            if let signal = SensorSignal(rawValue: String(v.dropFirst("toggle:".count))) {
                executeRemoteAction(.setSignal(signal, on: !settings.isSignalEnabled(signal)))
            } else {
                logUnknown()
            }
        case let v where v.hasPrefix("set:"):
            let parts = v.dropFirst("set:".count).split(separator: "=", maxSplits: 1)
            var applied = false
            if parts.count == 2 {
                applied = applySetCommand(Notifier.RemoteSetCommand(
                    key: String(parts[0]).lowercased(), rawValue: String(parts[1]))) != nil
            }
            if !applied { logUnknown() }
        default:
            logUnknown()
        }
        writeControlStatus()
    }

    /// Status snapshot for the control file / CLI poster. Independent of
    /// the gate: always describes the engine as it is right now.
    func controlStatusDictionary() -> [String: Any] {
        let angle: Any = sensorState().lidAngle.map { NSNumber(value: $0) } ?? NSNull()
        return [
            "state": state.rawValue,
            "armed": armed,
            "snoozed": snoozed,
            "lastResult": lastResult,
            "lastRSSI": lastRSSI,
            "lastCheckAt": lastCheckAt,
            "lidClosed": lidClosedNow,
            "lidAngle": angle,
            "trigger": episodeTrigger,
            "telegramOffset": NSNumber(value: telegramOffset),
            "enabledSignals": settings.enabledSignals.map(\.rawValue).sorted(),
            "warningSeconds": settings.warningSeconds,
            "lidCloseAngleDegrees": settings.lidCloseAngleDegrees,
            "unlockPauseMinutes": settings.unlockPauseMinutes,
            "alarmModeRaw": settings.alarmModeRaw,
            "timestamp": ISO8601DateFormatter().string(from: Date()),
            "lastVerb": lastControlVerb,
        ]
    }

    /// Best-effort atomic write of the status JSON to
    /// ~/Library/Application Support/Lidvero/control-status.json (dir 0700).
    /// No-op unless the control gate is on — the gate is what keeps release
    /// builds from having any file/notification surface at all.
    func writeControlStatus() {
        guard controlEnabled else { return }
        guard let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first else { return }
        let dir = library.appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("Lidvero", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let data = try? JSONSerialization.data(withJSONObject: controlStatusDictionary(), options: [.sortedKeys]) else { return }
        try? data.write(to: dir.appendingPathComponent("control-status.json"), options: .atomic)
    }
}
