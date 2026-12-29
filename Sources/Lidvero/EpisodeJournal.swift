import Foundation

/// Saved pre-episode audio state (RECOVERY-DESIGN §2). `AlarmPlayer` does
/// not currently expose a snapshot/restore-by-value API (its saved device/
/// volume/mute are private), so the journal's `savedAudio` is written nil
/// today and only consumed if a future Alarm API populates it. Nil-safe by
/// design: reconcile treats a missing snapshot as "nothing to adopt".
struct JournalSavedAudio: Codable, Equatable {
    var deviceID: UInt32
    var deviceName: String
    var volume: Float
    var muted: Bool
}

/// Persisted in-flight episode, reconciled at launch (RECOVERY-DESIGN §2).
/// Deliberately excludes phone address, BT details, credentials and settings
/// snapshots — episode identity only. `state` is CHECKING | WARNING |
/// ALARMING only; IDLE/RECOVERING are never journalled (treated as corrupt).
struct EpisodeJournal: Codable, Equatable {
    var version: Int = 1
    var episodeID: String            // == EventLog checkID value for the episode
    var state: String                // "CHECKING" | "WARNING" | "ALARMING"
    var trigger: String              // "lid_close" | "lid_open" | "panic" | …
    var startedWall: Date
    var deadlineWall: Date?          // WARNING/ALARMING cap; CHECKING: watchdog deadline
    var durationSeconds: Double?     // nominal cap, for clamping after relaunch (§4)
    var deadlineContinuousSeconds: UInt64? // mach_continuous_time() at deadline set (diagnostic)
    var lockConfirmed: Bool?         // nil = unknown/unconfirmed; set at WARNING entry (§3)
    var lockFallbackArmed: Bool      // lid-open cancels this episode (§3)
    var savedAudio: JournalSavedAudio?
    var lidClosedAtStart: Bool
    // Remote-control episode code (Rec-3). Optional with defaults so
    // legacy journals lacking these keys decode nil (synthesized
    // Decodable uses decodeIfPresent for optionals; same pattern as
    // Notifier.Payload's legacy-queue optionals in Notify.swift).
    /// SHA-256 hash of the episode's remote-control code — NEVER the code
    /// itself: the journal is a crash-recovery file, the code is a credential.
    var recordCodeHash: String? = nil
    var recordCodeExpiresAt: TimeInterval? = nil // seconds since 1970
    // Siren rule (owner, 2026-12-13): persisted so a recovered WARNING
    // episode keeps its lid-close-attempt fact across relaunch. Optional
    // for legacy journals (nil = no attempt recorded).
    var lidCloseAttempted: Bool? = nil
}

/// Atomic JSON journal at `~/Library/Logs/Lidvero/episode.json` (or
/// `$LIDVERO_LOG_DIR/episode.json` under the same isolation env EventLog uses;
/// pre-rename LIDVERO_LOG_DIR still honored as an alias).
/// Write = tmp file in the same directory → fsync → rename(2) over the
/// destination → fsync the directory; a torn write can only strand a stale
/// `.tmp`, never a torn `episode.json`. 0o600 file, 0o700 directory.
/// Writes happen only on @MainActor (Engine confinement).
enum EpisodeJournalStore {
    /// Test-only override; must be nil in the app.
    static var fileURLOverride: URL?

    static var fileURL: URL {
        if let fileURLOverride { return fileURLOverride }
#if DEBUG
        if let dirPath = ProcessInfo.processInfo.environment["LIDVERO_LOG_DIR"] ?? ProcessInfo.processInfo.environment["LIDVERO_LOG_DIR"] {
            return URL(fileURLWithPath: dirPath).appendingPathComponent("episode.json")
        }
#endif
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        let dest = library.appendingPathComponent("Logs/Lidvero/episode.json")
        // One-time copy-if-absent of a journal stranded by the rename
        // (pre-rename Logs/Lidvero first; best-effort, never blocks launch).
        // Reached from inside withJournalLock via lockURL, so no race with
        // our own writer; a concurrent old-binary writer is gone by upgrade.
        if !FileManager.default.fileExists(atPath: dest.path) {
            let legacy = library.appendingPathComponent("Logs/Lidvero/episode.json")
            if FileManager.default.fileExists(atPath: legacy.path) {
                try? FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try? FileManager.default.copyItem(at: legacy, to: dest)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dest.path)
            }
        }
        return dest
    }

    /// Unique per-process tmp names: concurrent writers can never splice
    /// each other's bytes (audit #11-1).
    private static var tmpURL: URL {
        let url = fileURL
        return url.deletingLastPathComponent()
            .appendingPathComponent(url.lastPathComponent + ".tmp-\(getpid())-\(UUID().uuidString)")
    }

    private static var lockURL: URL {
        fileURL.appendingPathExtension("lock")
    }

    /// Cross-process serialization for write/clear/quarantine/read-cleanup:
    /// a flock sidecar held for the whole read-modify-write (audit #11-1/2).
    /// Fails open to unlocked only if the lock file cannot be opened.
    private static func withJournalLock<T>(_ body: () -> T) -> T {
        let fd = Darwin.open(lockURL.path, Darwin.O_CREAT | Darwin.O_RDWR | Darwin.O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return body() }
        defer { Darwin.close(fd) }
        while flock(fd, LOCK_EX) != 0, errno == EINTR {}
        defer { flock(fd, LOCK_UN) }
        return body()
    }

    private static func fsyncDirectory(_ dir: URL) -> Bool {
        let fd = open(dir.path, O_RDONLY)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        while fsync(fd) != 0 {
            if errno != EINTR { return false }
        }
        return true
    }

    private static func decodeValid(_ data: Data) -> EpisodeJournal? {
        guard let journal = try? JSONDecoder().decode(EpisodeJournal.self, from: data),
              journal.version == 1,
              // ID shape only (audit #11/M3): no path traversal via a
              // tampered journal; test IDs need not be UUIDs.
              !journal.episodeID.isEmpty, !journal.episodeID.contains("/"), !journal.episodeID.contains(".."),
              journal.episodeID.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }),
              ["CHECKING", "WARNING", "ALARMING"].contains(journal.state),
              journal.durationSeconds.map({ $0.isFinite && $0 >= 0 && $0 <= 3600 }) ?? true,
              journal.deadlineWall.map({ $0 >= journal.startedWall.addingTimeInterval(-120) }) ?? true,
              journal.recordCodeExpiresAt.map({ $0.isFinite }) ?? true,
              journal.recordCodeHash.map({ $0.count == 64 && $0.allSatisfy { "0123456789abcdef".contains($0) } }) ?? true
        else { return nil }
        return journal
    }

    @discardableResult
    static func write(_ journal: EpisodeJournal) -> Bool {
        withJournalLock { writeLocked(journal) }
    }

    private static func writeLocked(_ journal: EpisodeJournal) -> Bool {
        let url = fileURL
        let dir = url.deletingLastPathComponent()
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
            let data = try JSONEncoder().encode(journal)
            let tmp = tmpURL
            // Create tmp at 0600 from birth (no umask window), fsync, rename,
            // then directory fsync immediately (audit #11-7).
            let fd = Darwin.open(tmp.path, Darwin.O_WRONLY | Darwin.O_CREAT | Darwin.O_EXCL | Darwin.O_NOFOLLOW, 0o600)
            guard fd >= 0 else { return false }
            var writeOK = true
            data.withUnsafeBytes { ptr in
                var off = 0
                while off < data.count {
                    let n = Darwin.write(fd, ptr.baseAddress!.advanced(by: off), data.count - off)
                    if n < 0, errno == EINTR { continue }
                    if n <= 0 { writeOK = false; break }
                    off += n
                }
            }
            if writeOK {
                while fsync(fd) != 0 {
                    if errno != EINTR { writeOK = false; break }
                }
            }
            Darwin.close(fd)
            guard writeOK else { try? fm.removeItem(at: tmp); return false }
            // A directory squatting on the journal path wedges every write
            // (rename onto a dir always fails) — clear it first (chaos F3).
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                try? fm.removeItem(at: url)
            }
            guard rename(tmp.path, url.path) == 0 else { try? fm.removeItem(at: tmp); return false }
            return fsyncDirectory(dir)
        } catch {
            return false
        }
    }

    /// nil if absent. Corrupt (decode failure, wrong version, bad ID,
    /// unknown state, incoherent numerics) ⇒ log + quarantine + nil —
    /// never crashes launch. Leftover per-process tmps are deleted under
    /// the lock (writers hold it while their tmp exists, so any tmp seen
    /// here is orphaned). Unreadable-but-present is logged distinctly.
    static func read() -> EpisodeJournal? {
        withJournalLock { readLocked() }
    }

    private static func readLocked() -> EpisodeJournal? {
        let url = fileURL
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        if let items = try? fm.contentsOfDirectory(atPath: dir.path) {
            let tmpPrefix = url.lastPathComponent + ".tmp-"
            let legacyTmp = url.lastPathComponent + ".tmp"
            for name in items where name.hasPrefix(tmpPrefix) || name == legacyTmp {
                try? fm.removeItem(at: dir.appendingPathComponent(name))
            }
        }
        guard let data = try? Data(contentsOf: url) else {
            if fm.fileExists(atPath: url.path) {
                if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                    try? fm.removeItem(at: url)
                    EventLog.log(event: "episode_journal_directory_removed")
                } else {
                    EventLog.log(event: "episode_journal_unreadable")
                    quarantineCorruptFileLocked()
                }
            }
            return nil
        }
        guard let journal = decodeValid(data) else {
            EventLog.log(event: "episode_journal_corrupt", fields: ["bytes": data.count])
            quarantineCorruptFileLocked()
            return nil
        }
        return journal
    }

    /// Deletes the file only if its on-disk episodeID matches. Returns true
    /// if no file for this episode remains owned afterward (deleted or
    /// already absent); false on ID mismatch (a newer episode owns it) or
    /// an unreadable/corrupt file (left for launch quarantine).
    @discardableResult
    static func clear(episodeID: String) -> Bool {
        withJournalLock { clearLocked(episodeID: episodeID) }
    }

    private static func clearLocked(episodeID: String) -> Bool {
        let url = fileURL
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return true }
        guard let data = try? Data(contentsOf: url),
              let journal = try? JSONDecoder().decode(EpisodeJournal.self, from: data) else {
            return false
        }
        guard journal.episodeID == episodeID else { return false }
        try? fm.removeItem(at: url)
        if fm.fileExists(atPath: url.path) { return false }
        return fsyncDirectory(url.deletingLastPathComponent())
    }

    /// Renames the corrupt file to `episode.json.corrupt-<epoch>-<pid>-<uuid>`;
    /// keeps at most one quarantine file. Revalidates under the lock first:
    /// a concurrent writer's fresh valid journal is never quarantined.
    static func quarantineCorruptFile() {
        withJournalLock { quarantineCorruptFileLocked() }
    }

    private static func quarantineCorruptFileLocked() {
        let url = fileURL
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              decodeValid(data) == nil else { return }
        let dir = url.deletingLastPathComponent()
        let prefix = url.lastPathComponent + ".corrupt-"
        if let items = try? fm.contentsOfDirectory(atPath: dir.path) {
            for name in items where name.hasPrefix(prefix) {
                try? fm.removeItem(at: dir.appendingPathComponent(name))
            }
        }
        let dest = dir.appendingPathComponent(prefix + "\(Int(Date().timeIntervalSince1970))-\(getpid())-\(UUID().uuidString.prefix(8))")
        try? fm.moveItem(at: url, to: dest)
        _ = fsyncDirectory(dir)
    }
}
