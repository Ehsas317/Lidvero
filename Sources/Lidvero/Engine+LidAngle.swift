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
    func handleLidAngleSample(_ angle: Int?) { // internal: selftest drives crossings directly
        guard let angle else { return }
        let prev = lastLidAngle
        lastLidAngle = angle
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
    /// The 0.25s watcher tick only earns its wakeups while armed and not
    /// snoozed (pollLidAngle early-returns otherwise), so invalidate the
    /// timer itself: zero wakeups and ~zero RAM while off/disarmed, and
    /// the picked-angle watch costs nothing extra until the angle moves.
    func reconcileAngleTimer() {
        let wanted = !dryRun && armed && !snoozed
        guard wanted != angleTimerWanted else { return }
        angleTimerWanted = wanted
        if wanted {
            guard lidAngleTimer == nil else { return }
            let tick = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.pollLidAngle() }
            }
            tick.tolerance = 0.05
            RunLoop.main.add(tick, forMode: .common)
            lidAngleTimer = tick
        } else {
            lidAngleTimer?.invalidate(); lidAngleTimer = nil
        }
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
        guard pokeRelevant || angleRelevant else { return }
        if pokeRelevant { sampleInputCounters() }
        guard angleRelevant else { return }
        // lidAngleDegrees is lock-serialized inside LidController (its own doc).
        nonisolated(unsafe) let lid = self.lid
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let angle = lid.lidAngleDegrees()
            Task { @MainActor in self?.handleLidAngleSample(angle) }
        }
    }

}
