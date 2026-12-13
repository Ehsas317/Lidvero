import Foundation
import CryptoKit
import AppKit
import IOKit.ps
import CoreAudio
import Network
import SystemConfiguration
import IOBluetooth
import DiskArbitration

// MARK: - Episode journal

extension Engine {
    /// Acquires the idle assertion BEFORE the BT page (§1),
    /// snapshots the pre-episode audio baseline (AlarmPlayer exposes no
    /// snapshot API today, so `episodeSavedAudio` stays nil — see
    /// EpisodeJournal.swift), and writes the CHECKING journal (§2).
    func beginEpisode(trigger: String, watchdogSeconds: Double) -> String {
        let id = UUID().uuidString
        episodeID = id
        episodeTrigger = trigger
        episodeStartedWall = Date()
        episodeSavedAudio = nil
        episodeLockConfirmed = nil
        lockFallbackArmed = false
        episodeDeadlineContinuous = nil
        episodeDeadlineContinuousSeconds = nil
        lidClosedAtStart = lidClosedNow
        // Siren rule: adopt a just-recorded lid-close attempt (the
        // lid-close-triggered path sets it moments before this mint);
        // anything older than 10 s is a stale close from an idle moment
        // (snoozed/docked) and must not leak into this episode.
        if let pending = pendingLidCloseAt, Date().timeIntervalSince(pending) <= 10 {
            episodeLidCloseAttempted = true
        } else {
            episodeLidCloseAttempted = false
        }
        pendingLidCloseAt = nil
        episodeInstantSiren = false // decided in runCheck, after this mint
        recoveredRequiresConfirm = false // F3: fresh episodes are never recovered
        acquireEpisodeAssertion(episodeID: id, state: "CHECKING")
        if !dryRun, !hasExternalDisplay() { _ = lid.applyHold() } // episode-start hold (audit S9#2)
        episodeDeadlineWall = episodeStartedWall.addingTimeInterval(watchdogSeconds)
        episodeDurationSeconds = watchdogSeconds
        writeJournal(state: "CHECKING")
        return id
    }

    func acquireEpisodeAssertion(episodeID: String, state: String) {
        let before = lid.idleAssertionRefCount
        let ok = lid.acquireIdleAssertion(reason: "Lidvero episode \(episodeID) \(state)")
        EventLog.log(checkID: episodeID, event: "idle_assertion_acquired", fields: [
            "refCountBefore": before, "refCountAfter": lid.idleAssertionRefCount, "ok": ok,
        ])
    }

    func writeJournal(state: String) {
        guard let id = episodeID else { return }
        let journal = EpisodeJournal(
            episodeID: id, state: state, trigger: episodeTrigger,
            startedWall: episodeStartedWall, deadlineWall: episodeDeadlineWall,
            durationSeconds: episodeDurationSeconds,
            deadlineContinuousSeconds: episodeDeadlineContinuousSeconds,
            lockConfirmed: episodeLockConfirmed, lockFallbackArmed: lockFallbackArmed,
            savedAudio: episodeSavedAudio, lidClosedAtStart: lidClosedAtStart,
            recordCodeHash: currentRecordCodeHash,
            recordCodeExpiresAt: currentRecordCodeExpiresAt?.timeIntervalSince1970,
            lidCloseAttempted: episodeLidCloseAttempted)
        if EpisodeJournalStore.write(journal) {
            EventLog.log(checkID: id, event: "episode_journal_written", fields: ["state": state])
        } else {
            EventLog.log(checkID: id, event: "episode_journal_write_failed", fields: ["state": state])
        }
    }

    // MARK: - Launch reconcile (§2)

    private func adoptJournal(_ journal: EpisodeJournal) {
        episodeID = journal.episodeID
        episodeTrigger = journal.trigger
        episodeStartedWall = journal.startedWall
        lidClosedAtStart = journal.lidClosedAtStart
        // Siren rule: restore the lid-close fact; a journal already in
        // ALARMING legitimately passed the gate before the crash.
        episodeLidCloseAttempted = journal.lidCloseAttempted ?? (journal.state == "ALARMING")
        episodeLockConfirmed = journal.lockConfirmed
        lockFallbackArmed = journal.lockFallbackArmed
        episodeSavedAudio = journal.savedAudio
        // The journal stores only the code's HASH: a relaunch can still
        // validate a candidate (hash comparison) but cannot recover the
        // plaintext code, so it is never written to disk.
        currentRecordCode = nil
        currentRecordCodeHash = journal.recordCodeHash
        currentRecordCodeExpiresAt = journal.recordCodeExpiresAt.map { Date(timeIntervalSince1970: $0) }
        episodeDeadlineWall = journal.deadlineWall
        episodeDurationSeconds = journal.durationSeconds
        episodeDeadlineContinuousSeconds = journal.deadlineContinuousSeconds
        if let remaining = effectiveRemaining() {
            episodeDeadlineContinuous = ContinuousClock.now + remaining
        } else {
            episodeDeadlineContinuous = nil
        }
    }

    /// Journal savedAudio cannot be applied: AlarmPlayer has no
    /// snapshot/restore-by-value API today. Logged, never silently dropped.
    private func noteSavedAudioUnavailable(_ journal: EpisodeJournal) {
        guard journal.savedAudio != nil else { return }
        EventLog.log(checkID: journal.episodeID, event: "episode_recovered_audio_restore_unavailable", fields: [
            "detail": "journal savedAudio present but AlarmPlayer exposes no restore-by-value API",
        ])
    }

    /// Returns true when a persisted episode was handled (resumed or
    /// terminated); false ⇒ missing/corrupt journal, caller runs the
    /// existing launch behaviour. CHECKING recovery is terminal UNKNOWN —
    /// never a siren, never a fresh BT page (§2 owner decision).
    func reconcilePersistedEpisodeAtLaunch() -> Bool {
        // §2 step 0: does the selector-12 bit survive process death?
        EventLog.log(event: "clamshellCausesSleepAtLaunch", fields: ["causesSleep": lid.clamshellCausesSleep()])
        let locked = currentLockState()
        EventLog.log(event: "screen_lock_api_available", fields: ["available": locked != nil])
        guard let journal = EpisodeJournalStore.read() else { return false }
        let id = journal.episodeID

        let age = Date().timeIntervalSince(journal.startedWall)
        let watchdogApprox = max(30.0, Double(settings.retries * settings.pageTimeoutSeconds) + Double(max(0, settings.retries - 1) * 3) + 10.0)
        if age > (journal.durationSeconds ?? 0) + watchdogApprox + 600 {
            EventLog.log(checkID: id, event: "episode_journal_stale", fields: ["ageSeconds": age])
        }

        // Docked wins over every resume branch (§2 step 3).
        if hasExternalDisplay() {
            alarm.stopSiren()
            noteSavedAudioUnavailable(journal)
            _ = EpisodeJournalStore.clear(episodeID: id)
            EventLog.log(checkID: id, event: "skipped_docked_recovered")
            return true
        }

        adoptJournal(journal)
        // F3: an adopted WARNING/ALARMING journal must re-verify by phone
        // page before any siren (even with the confirm setting off).
        if journal.state == "WARNING" || journal.state == "ALARMING" {
            recoveredRequiresConfirm = true
        }
        let expired = (effectiveRemaining() ?? .zero) <= .zero

        switch journal.state {
        case "CHECKING":
            lastResult = CheckResult.unknown.rawValue
            lastRSSI = "—"
            let now = Date(); lastCheckDate = now; lastCheckAt = DateFormatter.localizedString(from: now, dateStyle: .medium, timeStyle: .medium)
            EventLog.log(checkID: id, event: "episode_recovered_checking_unknown")
            if !endSilentlySingleCondition(episodeID: id) {
                if !dryRun { alarm.playChime() }
                sendNotification(episodeID: id, kind: "unknown", enableSiren: false, generation: generation)
                captureIncidentRecordingIfAvailable(episodeID: id)
                approveIncidentRecording(episodeID: id)
                cleanup(episodeID: id, reason: "recovered_checking_unknown",
                        destination: lidClosedNow ? .sleep : .idle)
            }
        case "WARNING":
            if locked == false {
                EventLog.log(checkID: id, event: "episode_recovered_unlocked")
                alarm.stopSiren()
                noteSavedAudioUnavailable(journal)
                cleanup(episodeID: id, reason: "recovered_unlocked", destination: .idle)
                return true
            }
            acquireEpisodeAssertion(episodeID: id, state: "WARNING")
            if lidClosedNow { reapplyEpisodeHolds(episodeID: id, event: "launch_reconcile") }
            if locked == nil {
                episodeLockConfirmed = nil
                lockFallbackArmed = true
            } else {
                episodeLockConfirmed = true
                lockFallbackArmed = false
            }
            state = .warning
            if expired {
                // Deadline passed while dead: expiry logic, fresh ALARMING
                // deadline if siren mode — never restart WARNING (§2). But
                // lid already open + lock unconfirmed = owner back: cancel
                // like the ALARMING branch below (red-team RT4b).
                if !lidClosedNow, locked == nil, lockFallbackArmed {
                    alarm.stopSiren()
                    noteSavedAudioUnavailable(journal)
                    EventLog.log(checkID: id, event: "episode_recovered_lid_open_lock_unconfirmed")
                    cleanup(episodeID: id, reason: "recovered_lid_open_lock_unconfirmed", destination: .idle)
                    return true
                }
                enterAlarmingOrChimeEnd(episodeID: id)
            } else {
                writeJournal(state: "WARNING")
                let rem = remainingContinuous() ?? .zero
                scheduleWarningWork(episodeID: id, after: rem)
                EventLog.log(checkID: id, event: "episode_recovered_warning", fields: [
                    "remainingSeconds": Self.durationSecondsValue(rem),
                ])
            }
        case "ALARMING":
            if locked == false {
                EventLog.log(checkID: id, event: "episode_recovered_unlocked")
                alarm.stopSiren()
                noteSavedAudioUnavailable(journal)
                cleanup(episodeID: id, reason: "recovered_unlocked", destination: .idle)
                return true
            }
            if journal.lidCloseAttempted == false {
                // Explicitly no lid-close attempt recorded: the two-condition
                // rule forbids resuming a siren on this journal (red-team RT4).
                alarm.stopSiren()
                noteSavedAudioUnavailable(journal)
                EventLog.log(checkID: id, event: "episode_recovered_no_lid_close")
                cleanup(episodeID: id, reason: "recovered_no_lid_close", destination: lidClosedNow ? .sleep : .idle)
                return true
            }
            // No siren time cap (owner requirement): an expired journal
            // deadline must NOT stop a recovered alarm — resume below.
            if locked == true, journal.lockFallbackArmed {
                // Fresh locked read beats the journaled fallback (audit S9#4).
                lockFallbackArmed = false
                episodeLockConfirmed = true
            }
            if !lidClosedNow, locked == nil, journal.lockFallbackArmed {
                alarm.stopSiren()
                noteSavedAudioUnavailable(journal)
                EventLog.log(checkID: id, event: "episode_recovered_lid_open_lock_unconfirmed")
                cleanup(episodeID: id, reason: "recovered_lid_open_lock_unconfirmed", destination: .idle)
                return true
            }
            // F3 re-page: a recovered ALARMING journal must NOT resume the
            // siren unverified. Holds/assertion as before, then drop to
            // .warning (lock disposition mirrors the WARNING branch),
            // rewrite the journal WARNING, and let the confirm branch
            // decide: FOUND cancels, NOT_FOUND proceeds, UNKNOWN/watchdog
            // proceed (recoveredRequiresConfirm fail-noisy exception).
            acquireEpisodeAssertion(episodeID: id, state: "ALARMING")
            if lidClosedNow { reapplyEpisodeHolds(episodeID: id, event: "launch_reconcile") }
            noteSavedAudioUnavailable(journal)
            state = .warning
            if locked == nil {
                episodeLockConfirmed = nil
                lockFallbackArmed = true
            } else {
                episodeLockConfirmed = true
                lockFallbackArmed = false
            }
            writeJournal(state: "WARNING")
            EventLog.log(checkID: id, event: "episode_recovered_alarming_repage")
            enterAlarmingOrChimeEnd(episodeID: id)
        default:
            return false // unreachable: EpisodeJournalStore.read validates state
        }
        return true
    }
}
