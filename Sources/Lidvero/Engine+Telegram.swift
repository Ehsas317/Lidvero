import Foundation
import CryptoKit
import AppKit
import IOKit.ps
import CoreAudio
import Network
import SystemConfiguration
import IOBluetooth
import DiskArbitration

// MARK: - Telegram remote control

extension Engine {
    /// Armed-only Telegram polling: started from start()/armNow(), cancelled
    /// in disarmNow()/snooze()/shutdown(). Also reconciles on settings
    /// re-apply (armNow after a save): a non-Telegram method stops the loop.
    ///
    /// Polling continues while DISARMED as well: `/arm CODE` must be
    /// reachable, otherwise a remote disarm would be irreversible. The
    /// commands themselves stay code-gated (except `/status`), so the
    /// exposure is the same read-only status view the owner already gets.
    func startTelegramPollingIfNeeded() {
        guard !dryRun, settings.notifyMethods.contains(.telegram), Notifier.telegramIsConfigured(settings: settings) else { stopTelegramPolling(); return }
        guard pollTask == nil else { return }
        // Warm the Keychain cache off-main so no first-read/dialog can
        // stall the main actor during poll/alert paths (audit M7).
        DispatchQueue.global(qos: .utility).async { _ = Keychain.telegramToken() }
        Notifier.registerBotCommands(settings: settings)
        pollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let pollStarted = Date()
                let (newOffset, commands, callbacks, retryAfter) = await Notifier.pollOnce(settings: settings, offset: telegramOffset)
                if Task.isCancelled { return }
                // Offset advances past the whole poll result only when the
                // batch ran to completion (F4): a cancelled batch leaves
                // unexecuted updates to be re-fetched next poll.
                if processTelegramBatch(commands: commands, callbacks: callbacks) {
                    telegramOffset = max(telegramOffset, newOffset)
                }
                // Throttle: 429 retry_after wins; fast paths floor at 2 s.
                let throttle = max(2.0, retryAfter)
                let elapsed = Date().timeIntervalSince(pollStarted)
                if elapsed < throttle, !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: UInt64((throttle - elapsed) * 1_000_000_000))
                }
            }
        }
    }

    func stopTelegramPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    /// Executes one polled batch in update-id order. Commands and callbacks
    /// are merged BEFORE dedupe: processing type-by-type let a later command
    /// watermark-skip an earlier-id callback permanently (red-team RT6).
    /// Persist-BEFORE-execute (F4, at-most-once): per item — dedupe check →
    /// set lastExecutedUpdateID + telegramOffset → synchronize() → execute.
    /// A crash between persist and execute loses at most that one command;
    /// it can never replay. Returns false when cancelled mid-batch so the
    /// poll loop does not advance the offset past unexecuted updates.
    /// Internal: selftest drives batches directly (RT6).
    @discardableResult
    func processTelegramBatch(commands: [Notifier.RemoteCommand], callbacks: [Notifier.RemoteCallback]) -> Bool {
        enum Item {
            case command(Notifier.RemoteCommand)
            case callback(Notifier.RemoteCallback)
            var updateID: Int64 {
                switch self {
                case .command(let c): return c.updateID
                case .callback(let c): return c.updateID
                }
            }
        }
        let merged = (commands.map(Item.command) + callbacks.map(Item.callback))
            .sorted { $0.updateID < $1.updateID }
        for item in merged {
            if Task.isCancelled { return false }
            let uid = item.updateID
            if uid > 0, uid <= lastExecutedUpdateID { continue }
            if uid > 0 {
                lastExecutedUpdateID = uid
                telegramOffset = uid == Int64.max ? uid : uid &+ 1
                LidveroSettings.store.synchronize()
            }
            switch item {
            case .command(let c): handleRemoteCommand(c.text)
            case .callback(let cb): handleRemoteCallback(cb)
            }
            if Task.isCancelled { return false }
        }
        return true
    }

/// Telegram help texts, kept beside the dispatch (move to UICopy once the
/// UI/UX pass settles). Plain sentences only, per house copy rules.
enum RemoteHelp {
    static let full = """
        Lidvero remote control — tap buttons or type commands.

        Protection:
        /arm — protection on
        /disarm — protection off for 1 hour
        /snooze [minutes] — pause protection (default 60 min)
        /silence — stop warning/siren
        /siren — sound the siren now

        Checks:
        /check — check the phone right now
        /status — state, battery, lid, sensors
        /history — recent phone checks

        Sensing & settings:
        /sensors — sensor switches (tap to toggle)
        /settings — switches + values (/set warning 30)
        /log — recent events in plain words
        /test — send a test alert

        When does the siren sound? Only when BOTH: phone doesn't answer AND a lid-close attempt (closing the lid, your picked angle, or the laptop moved while shut). Details: /help siren
        """

    static func topic(_ raw: String) -> String? {
        switch raw.lowercased() {
        case "siren", "alarm": return siren
        case "sensors", "sensor": return sensors
        case "settings", "set": return settings
        case "snooze", "pause": return snooze
        case "check": return check
        case "status": return status
        case "log", "history": return log
        default: return nil
        }
    }

    static let siren = "The siren sounds only when BOTH happen: (1) your phone doesn't answer Lidvero's Bluetooth check, and (2) someone tries to close the lid — closing it, closing to your picked angle, or moving the laptop while it's shut. Either one alone never sirens. Unlocking the Mac or /silence stops it anytime. Right before the siren, Lidvero silently pages the phone once more (confirm) so a transient Bluetooth miss can't false-alarm. With instant siren on (the default; /set instantsiren 0|1), a lid-close attempt starts the siren right away and the phone check runs after: the phone answering stops it, and if the check can't be completed the siren keeps sounding until you unlock or /silence. Expect a brief burst on an innocent lid close."
    static let sensors = "Extra sensors are opt-in watches: movement, jolt, light, microphone/camera in use, remote logins, disk attach. They only add phone checks — the siren still needs both conditions (/help siren). Tap a sensor in /sensors to turn it on/off. Nothing is recorded or uploaded by sensors; their data never leaves the Mac."
    static let settings = "Tap the switches in /settings, or type /set <key> <value>. Keys: warning (seconds; 0 = no warning), retries, timeout, batteryfloor (%), alarmseconds, idleguard (minutes), recordingminutes, lidangle (degrees; 0 = fully shut), unlockpause (minutes), instantsiren (0/1). Values clamp to safe ranges; Lidvero replies with the stored value."
    static let snooze = "Pause turns protection off for a while without changing your setup. /snooze = 60 minutes; /snooze 30 = 30 minutes (10–720). /arm resumes instantly. Unlocking the Mac also starts a short stand-down (unlock pause, default 5 minutes — /set unlockpause <minutes> changes it, 0 disables)."
    static let check = "/check pages your phone right now and replies with the result (found + signal, didn't answer, or couldn't check). While a check is already running, Lidvero just says so."
    static let status = "/status shows protection state, battery, lid angle and your picked close angle, last check result/signal/age, recording, and which extra sensors are on. Tap the buttons under it to act without typing."
    static let log = "/log [count] shows the newest Lidvero events in plain words (default 10, max 25). /history [count] shows recent phone-check results. UNKNOWN always means couldn't check — never 'gone'."
}

    func handleRemoteCommand(_ text: String) { // internal: selftest drives it directly
        let parts = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        // Tolerate "/siren@bat_alerts_374228_bot" (clients append the bot
        // name) and case: normalize to the bare command token.
        let command = parts.first.map { $0.lowercased().split(separator: "@").first.map(String.init) ?? $0.lowercased() }
        guard let command else {
            replyToOwner(RemoteHelp.full, buttons: currentStatusKeyboard())
            return
        }
        switch command {
        case "/start", "/help":
            EventLog.log(checkID: episodeID, event: "remote_command", fields: ["command": command, "ok": true])
            let topicText = parts.dropFirst().first.flatMap { RemoteHelp.topic($0) }
            replyToOwner(topicText ?? RemoteHelp.full, buttons: currentStatusKeyboard())
        case "/status":
            EventLog.log(checkID: episodeID, event: "remote_command", fields: ["command": "/status", "ok": true])
            replyToOwner(buildStatusReply(), buttons: currentStatusKeyboard())
        case "/check":
            EventLog.log(checkID: episodeID, event: "remote_command", fields: ["command": "/check", "ok": true])
            replyToOwner(executeRemoteAction(.check), buttons: currentStatusKeyboard())
        case "/snooze":
            let minutes = Notifier.parseSnoozeMinutes(Array(parts.dropFirst()))
            EventLog.log(checkID: episodeID, event: "remote_command", fields: ["command": "/snooze", "ok": true, "minutes": minutes])
            replyToOwner(executeRemoteAction(.snooze(minutes: minutes)), buttons: currentStatusKeyboard())
        case "/sensors":
            EventLog.log(checkID: episodeID, event: "remote_command", fields: ["command": "/sensors", "ok": true])
            replyToOwner(executeRemoteAction(.sensors), buttons: Notifier.sensorsKeyboard(enabled: settings.enabledSignals))
        case "/settings":
            EventLog.log(checkID: episodeID, event: "remote_command", fields: ["command": "/settings", "ok": true])
            replyToOwner(executeRemoteAction(.settings), buttons: settingsKeyboard())
        case "/set":
            if let cmd = Notifier.parseSetCommand(parts), let reply = applySetCommand(cmd) {
                EventLog.log(checkID: episodeID, event: "remote_command", fields: ["command": "/set", "ok": true])
                replyToOwner(reply)
            } else {
                EventLog.log(checkID: episodeID, event: "remote_command", fields: ["command": "/set", "ok": false])
                replyToOwner(UICopy.Notifications.remoteSettingHint)
            }
        case "/log":
            let logCount = Notifier.parseCountArg(Array(parts.dropFirst()), defaultCount: 10, maxCount: 25)
            EventLog.log(checkID: episodeID, event: "remote_command", fields: ["command": "/log", "ok": true])
            let lines = Notifier.remoteLogLines(fromJSONLines: EventLog.recentLines(limit: 300), limit: logCount)
            replyToOwner(lines.isEmpty ? "No events yet." : "Recent Lidvero events:\n" + lines.joined(separator: "\n"))
        case "/history":
            let histCount = Notifier.parseCountArg(Array(parts.dropFirst()), defaultCount: 10, maxCount: 25)
            EventLog.log(checkID: episodeID, event: "remote_command", fields: ["command": "/history", "ok": true])
            replyToOwner(Notifier.remoteHistoryText(EventLog.checkResults(limit: histCount)))
        case "/test":
            EventLog.log(checkID: episodeID, event: "remote_command", fields: ["command": "/test", "ok": true])
            sendTestNotification { [weak self] ok, _ in
                Task { @MainActor in
                    self?.replyToOwner(ok ? UICopy.Notifications.remoteTestSent : UICopy.Notifications.remoteTestFailed)
                }
            }
        case "/silence", "/stop", "/siren", "/panic", "/disarm", "/arm":
            // pollOnce only delivers messages from the configured private
            // chat, so that chat IS the credential: codeless commands are
            // accepted (owner requirement, 2026-12-13). A supplied code is
            // still validated (wrong code rejected + counted toward
            // lockout), and a valid one is consumed below as before.
            var suppliedValidCode = false
            if parts.count >= 2 {
                guard validRecordCode(parts[1]) else {
                    EventLog.log(checkID: episodeID, event: "remote_command", fields: ["command": command, "ok": false])
                    noteFailedRecordCode()
                    replyToOwner(UICopy.Notifications.remoteInvalidCode)
                    return
                }
                suppliedValidCode = true
            }
            recordCodeFailedAttempts = 0
            // Consume BEFORE dispatch: panicNow mints/reuses codes, and a
            // code consumed only afterwards would be advertised dead.
            if suppliedValidCode { consumeRecordCode() }
            EventLog.log(checkID: episodeID, event: "remote_command", fields: ["command": command, "ok": true])
            let action: Notifier.RemoteAction
            switch command {
            case "/silence", "/stop": action = .silence
            case "/siren", "/panic": action = .siren
            case "/disarm": action = .disarm
            default: action = .arm // "/arm"
            }
            let reply = executeRemoteAction(action)
            let buttons = action == .siren ? Notifier.alarmKeyboard() : currentStatusKeyboard()
            replyToOwner(reply, buttons: buttons)
            // (Supplied code consumed before dispatch, above.)
        default:
            EventLog.log(checkID: episodeID, event: "remote_command", fields: ["command": "unknown", "ok": false])
            replyToOwner(RemoteHelp.full, buttons: currentStatusKeyboard())
        }
    }

    /// Button tap from the whitelisted chat (pollOnce filtered). Always
    /// answers the callback (stops the client spinner); toggles edit their
    /// panel message in place; other actions get a fresh reply (except
    /// silence — cleanup annotates the alert message itself — and check,
    /// whose completion sends the result). Internal: selftest drives it.
    func handleRemoteCallback(_ callback: Notifier.RemoteCallback) {
        guard let action = Notifier.remoteAction(fromCallbackData: callback.data) else {
            Notifier.answerTelegramCallback(settings: settings, queryID: callback.queryID, text: UICopy.Notifications.remoteCallbackInvalid)
            return
        }
        let reply = executeRemoteAction(action)
        let toast = action == .status ? "Status sent." : reply
        Notifier.answerTelegramCallback(settings: settings, queryID: callback.queryID, text: toast)
        switch action {
        case .toggleSignal, .toggleRecording, .toggleConfirmBeforeSiren,
             .toggleCheckOnPowerDisconnect, .toggleLanProbe, .toggleUsbProbe,
             .setSignal(_, _), .setRecording(_), .setConfirmBeforeSiren(_),
             .setCheckOnPowerDisconnect(_), .setLanProbe(_), .setUsbProbe(_):
            let (text, buttons) = panelReply(for: action)
            Notifier.editTelegramMessage(settings: settings, messageID: callback.messageID, text: text, buttons: buttons)
        case .silence, .check:
            break // silence: cleanup annotates the alert; check: completion replies
        case .sensors:
            replyToOwner(reply, buttons: Notifier.sensorsKeyboard(enabled: settings.enabledSignals))
        case .settings:
            replyToOwner(reply, buttons: settingsKeyboard())
        default:
            replyToOwner(reply, buttons: currentStatusKeyboard())
        }
    }

    /// Runs one remote action (typed command or button tap) and returns
    /// the short confirmation/reply text. Delivery (toast vs chat reply,
    /// keyboards) is the caller's job. Internal: selftests drive both doors.
    @discardableResult
    func executeRemoteAction(_ action: Notifier.RemoteAction) -> String {
        switch action {
        case .arm:
            armNow()
            return UICopy.Notifications.remoteArmed
        case .disarm:
            disarmNow()
            return UICopy.Notifications.remoteDisarmed
        case .snooze(let minutes):
            snoozeNow(minutes: minutes)
            return UICopy.Notifications.remoteSnoozed(minutes: minutes)
        case .silence:
            if state == .warning || state == .alarming, let id = episodeID {
                let wasWarning = state == .warning
                cleanup(episodeID: id, reason: "remote_silence", destination: .idle)
                return wasWarning ? UICopy.Notifications.remoteWarningSilenced : UICopy.Notifications.remoteSilenced
            }
            return UICopy.Notifications.remoteNoSiren
        case .siren:
            panicNow()
            return UICopy.Notifications.remoteSirenStarted
        case .status:
            return buildStatusReply()
        case .check:
            return runRemoteCheck()
        case .sensors:
            return sensorsPanelText()
        case .settings:
            return settingsPanelText()
        // Legacy tog: flip compat — resolve to an absolute set against
        // current state, then run the set-to-value path (F4).
        case .toggleSignal(let signal):
            return executeRemoteAction(.setSignal(signal, on: !settings.isSignalEnabled(signal)))
        case .toggleRecording:
            return executeRemoteAction(.setRecording(!settings.recordingEnabled))
        case .toggleConfirmBeforeSiren:
            return executeRemoteAction(.setConfirmBeforeSiren(!settings.confirmBeforeSiren))
        case .toggleCheckOnPowerDisconnect:
            return executeRemoteAction(.setCheckOnPowerDisconnect(!settings.checkOnPowerDisconnect))
        case .toggleLanProbe:
            return executeRemoteAction(.setLanProbe(!settings.lanProbeEnabled))
        case .toggleUsbProbe:
            return executeRemoteAction(.setUsbProbe(!settings.usbProbeEnabled))
        case .setSignal(let signal, let on):
            var signals = settings.enabledSignals
            if on { signals.insert(signal) } else { signals.remove(signal) }
            settings.enabledSignals = signals
            if !dryRun { reconcileSensors() }
            EventLog.log(event: "remote_toggle", fields: ["signal": signal.rawValue, "on": on])
            return UICopy.Notifications.remoteToggled(title: Notifier.sensorSignalTitle(signal), on: on)
        case .setRecording(let on):
            settings.recordingEnabled = on
            if !dryRun {
                if on { startRecorderIfEnabled() } else { stopRecorder() }
            }
            EventLog.log(event: "remote_toggle", fields: ["key": "recording", "on": on])
            return UICopy.Notifications.remoteToggled(title: UICopy.Notifications.settingTitleRecording, on: on)
        case .setConfirmBeforeSiren(let on):
            settings.confirmBeforeSiren = on
            EventLog.log(event: "remote_toggle", fields: ["key": "confirmBeforeSiren", "on": on])
            return UICopy.Notifications.remoteToggled(title: UICopy.Notifications.settingTitleConfirm, on: on)
        case .setCheckOnPowerDisconnect(let on):
            settings.checkOnPowerDisconnect = on
            EventLog.log(event: "remote_toggle", fields: ["key": "checkOnPowerDisconnect", "on": on])
            return UICopy.Notifications.remoteToggled(title: UICopy.Notifications.settingTitlePowerDisconnect, on: on)
        case .setLanProbe(let on):
            settings.lanProbeEnabled = on
            EventLog.log(event: "remote_toggle", fields: ["key": "lanProbe", "on": on])
            return UICopy.Notifications.remoteToggled(title: UICopy.Notifications.settingTitleLanProbe, on: on)
        case .setUsbProbe(let on):
            settings.usbProbeEnabled = on
            EventLog.log(event: "remote_toggle", fields: ["key": "usbProbe", "on": on])
            return UICopy.Notifications.remoteToggled(title: UICopy.Notifications.settingTitleUsbProbe, on: on)
        }
    }

    /// /check + button: manual phone check with a result reply. Returns
    /// the immediate text; the result goes out from the completion.
    private func runRemoteCheck() -> String {
        guard !settings.phoneAddress.trimmingCharacters(in: .whitespaces).isEmpty else {
            return UICopy.Notifications.remoteCheckNoPhone
        }
        guard state != .checking, state != .warning, state != .alarming else {
            return UICopy.Notifications.remoteCheckBusy
        }
        testPageNow { [weak self] outcome in
            Task { @MainActor in
                guard let self else { return }
                let text: String
                switch outcome.result {
                case .found: text = UICopy.Notifications.remoteCheckFound(rssi: outcome.rssi)
                case .notFound: text = UICopy.Notifications.remoteCheckNotFound
                case .unknown: text = UICopy.Notifications.remoteCheckUnknown
                }
                self.replyToOwner(text, buttons: self.currentStatusKeyboard())
            }
        }
        return UICopy.Notifications.remoteChecking
    }

    /// /status body: the one-line core plus honest extras (snooze
    /// countdown, lid angle + picked angle, signal, check age, sensors).
    private func buildStatusReply() -> String {
        let battery = Self.batteryPercent().map { "\($0)%" } ?? "unknown"
        let recording = settings.recordingEnabled
            ? (recorder.isRecording ? UICopy.Notifications.recordingOnBufferedSeconds(Int(recorder.bufferedSeconds)) : UICopy.Notifications.recordingOnNotRecording)
            : UICopy.Notifications.recordingOff
        let stateWord: String
        switch state {
        case .idle: stateWord = snoozed ? "snoozed (protection off)" : (armed ? "armed" : "not armed")
        case .checking: stateWord = "checking phone"
        case .warning: stateWord = "warning"
        case .alarming: stateWord = "alarming"
        case .recovering: stateWord = "wrapping up"
        }
        let lastWord: String
        switch lastResult {
        case "FOUND": lastWord = "phone found"
        case "NOT_FOUND": lastWord = "phone didn't answer"
        case "UNKNOWN": lastWord = "couldn't check"
        default: lastWord = "no check yet"
        }
        var lines = [UICopy.Notifications.remoteStatus(state: stateWord, armed: armed, battery: battery, lidClosed: lidClosedNow, lastCheck: lastWord, recording: recording)]
        if snoozed, let until = settings.snoozedUntil {
            lines.append("Snoozed: \(Notifier.snoozeRemainingText(until.timeIntervalSinceNow))")
        }
        if unlockPauseActive, let until = unlockPauseUntil {
            lines.append("Unlock pause: \(Notifier.snoozeRemainingText(until.timeIntervalSinceNow))")
        }
        let snapshot = sensorState()
        if let angle = snapshot.lidAngle {
            lines.append("Lid angle: \(angle)°")
        }
        if settings.lidCloseAngleDegrees > 0 {
            lines.append("Lid-close angle: \(settings.lidCloseAngleDegrees)°")
        }
        if lastResult == "FOUND", lastRSSI != "—" {
            lines.append("Phone signal: \(lastRSSI) dBm")
        }
        if let last = EventLog.checkResults(limit: 1).first,
           let date = ISO8601DateFormatter().date(from: last.ts) {
            lines.append("Last checked: \(Notifier.checkAgeText(Date().timeIntervalSince(date)))")
        }
        if let line = Notifier.sensorsStatusLine(settings.enabledSignals) {
            lines.append(line)
        }
        lines.append("Siren needs: phone not answering + lid-close attempt.")
        return lines.joined(separator: "\n")
    }

    private func currentStatusKeyboard() -> [[Notifier.TelegramButton]] {
        Notifier.statusKeyboard(armed: armed, snoozed: snoozed)
    }

    private func settingsKeyboard() -> [[Notifier.TelegramButton]] {
        Notifier.settingsKeyboard(recording: settings.recordingEnabled,
                                  confirmBeforeSiren: settings.confirmBeforeSiren,
                                  checkOnPowerDisconnect: settings.checkOnPowerDisconnect,
                                  lanProbe: settings.lanProbeEnabled,
                                  usbProbe: settings.usbProbeEnabled)
    }

    private func sensorsPanelText() -> String {
        var lines = ["Extra sensors — tap to turn on/off. They only add phone checks; the siren still needs both conditions (/help siren):"]
        for signal in SensorSignal.allCases {
            lines.append("\(Notifier.sensorSignalTitle(signal)): \(settings.isSignalEnabled(signal) ? "on" : "off")")
        }
        return lines.joined(separator: "\n")
    }

    private func settingsPanelText() -> String {
        let s = settings
        return [
            "Lidvero settings (tap a switch to change it):",
            "Warning time: \(s.warningSeconds)s · retries ×\(s.retries) · wait \(s.pageTimeoutSeconds)s",
            "Battery floor: \(s.batteryFloorPercent)% · alarm: \(s.alarmModeRaw)",
            "Instant siren: \(s.instantSiren ? "on" : "off")",
            "Idle guard: \(s.idleGuardMinutes) min · recording: \(s.recordingEnabled ? "on" : "off") (\(s.recordingMinutes) min)",
            "Change numbers with /set warning 30 (see /help).",
        ].joined(separator: "\n")
    }

    /// Fresh panel content for an in-place toggle edit.
    private func panelReply(for action: Notifier.RemoteAction) -> (text: String, buttons: [[Notifier.TelegramButton]]) {
        switch action {
        case .toggleSignal, .setSignal(_, _):
            return (sensorsPanelText(), Notifier.sensorsKeyboard(enabled: settings.enabledSignals))
        default:
            return (settingsPanelText(), settingsKeyboard())
        }
    }

    /// Applies a validated /set command. Values clamp in LidveroSettings'
    /// setters; the confirmation reports what is actually stored.
    func applySetCommand(_ cmd: Notifier.RemoteSetCommand) -> String? { // internal: Engine+Control DEBUG plane drives it too
        guard let value = Int(cmd.rawValue) else { return nil }
        let label: String
        switch cmd.key {
        case "warning": settings.warningSeconds = value; label = "Warning time"
        case "retries": settings.retries = value; label = "Retries"
        case "timeout": settings.pageTimeoutSeconds = value; label = "Wait per try"
        case "batteryfloor": settings.batteryFloorPercent = value; label = "Battery floor"
        case "alarmseconds": settings.alarmSeconds = value; label = "Alarm length"
        case "idleguard": settings.idleGuardMinutes = value; label = "Idle guard"
        case "recordingminutes": settings.recordingMinutes = value; label = "Recording length"
        case "lidangle": settings.lidCloseAngleDegrees = value; label = "Lid-close angle"
        case "unlockpause": settings.unlockPauseMinutes = value; label = "Unlock pause"
        case "instantsiren": settings.instantSiren = value != 0; label = "Instant siren"
        default: return nil
        }
        EventLog.log(event: "remote_set", fields: ["key": cmd.key, "value": cmd.rawValue])
        let stored: String
        switch cmd.key {
        case "warning": stored = "\(settings.warningSeconds)s"
        case "retries": stored = "\(settings.retries)"
        case "timeout": stored = "\(settings.pageTimeoutSeconds)s"
        case "batteryfloor": stored = "\(settings.batteryFloorPercent)%"
        case "alarmseconds": stored = "\(settings.alarmSeconds)s"
        case "idleguard": stored = "\(settings.idleGuardMinutes) min"
        case "recordingminutes": stored = "\(settings.recordingMinutes) min"
        case "lidangle": stored = "\(settings.lidCloseAngleDegrees)°"
        case "unlockpause": stored = "\(settings.unlockPauseMinutes) min"
        case "instantsiren": stored = settings.instantSiren ? "on" : "off"
        default: stored = cmd.rawValue
        }
        return UICopy.Notifications.remoteSettingSet(label: label, value: stored)
    }
}
