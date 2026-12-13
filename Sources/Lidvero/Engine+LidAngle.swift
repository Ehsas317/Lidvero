import Foundation
import CryptoKit
import AppKit
import IOKit.ps
import CoreAudio
import Network
import SystemConfiguration
import IOBluetooth
import DiskArbitration

// MARK: - Lid angle

extension Engine {
    /// Adaptive poll interval: fast (0.25 s) until 8 consecutive unchanged
    /// samples, then slow (1.0 s). Any change resets the count (snap back).
    static func anglePollInterval(stableSamples: Int) -> TimeInterval {
        stableSamples >= 8 ? 1.0 : 0.25
    }

    func handleLidAngleSample(_ angle: Int?) { // internal: selftest drives crossings directly
        guard let angle else { angleStableCount += 1; reconcileAngleTimer(); return }
        let prev = lastLidAngle
        // Unchanged = identical degrees (samples are Int; the 0.2 tolerance
        // is the slowed timer's, in reconcileAngleTimer).
        if let prev, prev == angle { angleStableCount += 1 } else { angleStableCount = 0 }
        lastLidAngle = angle
        reconcileAngleTimer() // slow down when stable / snap back on any change
        guard let prev else { return }
        // Picked close-angle: falling through it is a close attempt (the
        // siren rule's second condition). Sampled only while watching
        // (gated poller) — zero cost while off/disarmed/snoozed.
        let threshold = settings.lidCloseAngleDegrees
        if threshold > 0, prev > threshold, angle <= threshold {
            handleLidAngleClose(degrees: angle)
        }
        guard prev <= 10, angle > 10 else { return }
        handleLidAnglePeek(degrees: angle)
    }

    /// Lid angle fell through the picked close-angle. Mid-episode it only
    /// marks the siren rule; idle it starts the same check a binary close
    /// would (runCheck locks the screen for this trigger too).
    func handleLidAngleClose(degrees: Int) { // internal: selftest drives crossings directly
        if episodeID != nil {
            episodeLidCloseAttempted = true
            EventLog.log(checkID: episodeID, event: "lid_angle_close_marked", fields: ["angle": degrees, "threshold": settings.lidCloseAngleDegrees])
            return
        }
        guard !snoozed, !awaitingLidOpenAfterEpisode, state == .idle, !hasExternalDisplay() else {
            EventLog.log(event: "lid_angle_close_ignored", fields: ["state": state.rawValue, "angle": degrees])
            return
        }
        EventLog.log(event: "lid_angle_close_check", fields: ["angle": degrees, "threshold": settings.lidCloseAngleDegrees])
        pendingLidCloseAt = Date() // adopted by beginEpisode for the siren rule
        runCheck(trigger: "lid_angle_close")
    }

    /// <=10° -> >10° crossing: someone is physically cracking the lid.
    /// Idle + locked/unknown starts an early check; a lock-confirmed
    /// WARNING escalates through the normal confirm/alarm path now
    /// instead of at warning expiry. Unlocked warning peeks never
    /// escalate (owner likely opening to unlock).
    func handleLidAnglePeek(degrees: Int) { // internal: selftest drives it directly
        switch state {
        case .idle:
            guard settings.checkOnLidOpen, !snoozed, currentLockState() != false else {
                EventLog.log(event: "lid_peek_ignored", fields: ["state": state.rawValue, "angle": degrees])
                return
            }
            if hasExternalDisplay() {
                EventLog.log(event: "lid_peek_ignored", fields: ["state": state.rawValue, "angle": degrees, "detail": "docked"])
                return
            }
            EventLog.log(event: "lid_peek_check", fields: ["angle": degrees])
            runCheck(trigger: "lid_peek")
        case .warning:
            guard let id = episodeID, currentLockState() == true else {
                EventLog.log(event: "lid_peek_ignored", fields: ["state": state.rawValue, "angle": degrees])
                return
            }
            EventLog.log(checkID: id, event: "lid_peek_escalate", fields: ["angle": degrees])
            warningWork?.cancel()
            enterAlarmingOrChimeEnd(episodeID: id)
        case .checking, .alarming, .recovering:
            // Locked peek mid-check must not cancel (same rule as binary
            // lid-open); alarming is already sounding. Evidence only.
            EventLog.log(checkID: episodeID, event: "lid_peek_ignored", fields: ["state": state.rawValue, "angle": degrees])
        }
    }
    /// The watcher tick only earns its wakeups while armed and not
    /// snoozed (pollLidAngle early-returns otherwise), so invalidate the
    /// timer itself: zero wakeups and ~zero RAM while off/disarmed, and
    /// the picked-angle watch costs nothing extra until the angle moves.
    /// Adaptive interval: 0.25 s while the angle is changing / recently
    /// changed, 1.0 s (tolerance 0.2) after 8 consecutive unchanged
    /// samples; any change snaps back to 0.25 s. Trade: while stable, a
    /// lid peek or close-angle crossing can be seen up to ~1 s late —
    /// bounded well inside the check timelines that follow it.
    func reconcileAngleTimer() {
        let wanted = !dryRun && armed && !snoozed
        if !wanted {
            guard angleTimerWanted || lidAngleTimer != nil else { return }
            angleTimerWanted = false
            lidAngleTimer?.invalidate(); lidAngleTimer = nil
            angleStableCount = 0 // next arm starts fast
            return
        }
        angleTimerWanted = true
        let interval = Self.anglePollInterval(stableSamples: angleStableCount)
        if let timer = lidAngleTimer, timer.timeInterval == interval { return }
        lidAngleTimer?.invalidate()
        let tick = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.pollLidAngle() }
        }
        tick.tolerance = interval >= 1.0 ? 0.2 : 0.05
        RunLoop.main.add(tick, forMode: .common)
        lidAngleTimer = tick
    }

    private func pollLidAngle() {
        guard armed, !snoozed else { return }
        // Paired-BT baseline tracks continuously while armed (pairing
        // happens unlocked); the action is lock-gated in the handler.
        if Date().timeIntervalSince(lastBTSampleAt) > 5 {
            lastBTSampleAt = Date()
            let sample = pairedBTProvider?() ?? currentPairedBT()
            handlePairedBTSample(paired: sample.paired, connected: sample.connected)
        }
        if Date().timeIntervalSince(lastPortSampleAt) > 5 {
            lastPortSampleAt = Date()
            handlePortSnapshot(portSnapshotProvider?() ?? currentPortSnapshot())
            handleAdapterFingerprint(adapterFingerprintProvider?() ?? currentAdapterSerial())
        }
        if Date().timeIntervalSince(lastUtmpxSweepAt) > 5 {
            lastUtmpxSweepAt = Date()
            sweepUtmpx()
        }
        // Angle only matters with the lid shut / episode live, or while a
        // picked close-angle is being watched (lid open + idle); input-poke
        // counters also matter at idle+lid-open+locked (login screen).
        let pokeRelevant = lidClosedNow || state != .idle || currentLockState() == true
        let angleRelevant = lidClosedNow || state != .idle || settings.lidCloseAngleDegrees > 0
        // No angle sample will arrive on these paths: count the tick as
        // unchanged so the adaptive poll still slows to 1.0 s at idle.
        guard pokeRelevant || angleRelevant else { angleStableCount += 1; reconcileAngleTimer(); return }
        if pokeRelevant { sampleInputCounters() }
        guard angleRelevant else { angleStableCount += 1; reconcileAngleTimer(); return }
        // lidAngleDegrees is lock-serialized inside LidController (its own doc).
        nonisolated(unsafe) let lid = self.lid
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let angle = lid.lidAngleDegrees()
            Task { @MainActor in self?.handleLidAngleSample(angle) }
        }
    }

}
