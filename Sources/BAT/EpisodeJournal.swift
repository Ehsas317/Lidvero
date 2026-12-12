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
}

/// Atomic JSON journal at `~/Library/Logs/BAT/episode.json` (or
/// `$BAT_LOG_DIR/episode.json` under the same isolation env EventLog uses).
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
        if let dirPath = ProcessInfo.processInfo.environment["BAT_LOG_DIR"] {
            return URL(fileURLWithPath: dirPath).appendingPathComponent("episode.json")
        }
#endif
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        return library.appendingPathComponent("Logs/BAT/episode.json")
    }

    private static var tmpURL: URL {
        let url = fileURL
        return url.deletingLastPathComponent()
            .appendingPathComponent(url.lastPathComponent + ".tmp")
    }

    private static func fsyncDirectory(_ dir: URL) {
        let fd = open(dir.path, O_RDONLY)
        guard fd >= 0 else { return }
        _ = fsync(fd)
        close(fd)
    }

    @discardableResult
    static func write(_ journal: EpisodeJournal) -> Bool {
        let url = fileURL
        let dir = url.deletingLastPathComponent()
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            let data = try JSONEncoder().encode(journal)
            let tmp = tmpURL
            try data.write(to: tmp, options: [])
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tmp.path)
            let handle = try FileHandle(forWritingTo: tmp)
            try handle.synchronize()
            try handle.close()
            guard rename(tmp.path, url.path) == 0 else { return false }
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            fsyncDirectory(dir)
            return true
        } catch {
            return false
        }
    }

    /// nil if absent. Corrupt (decode failure, wrong version, empty ID,
    /// unknown state) ⇒ log + quarantine + nil — never crashes launch.
    /// A leftover `.tmp` from an uncommitted write is deleted silently.
    static func read() -> EpisodeJournal? {
        let url = fileURL
        let fm = FileManager.default
        let tmp = tmpURL
        if fm.fileExists(atPath: tmp.path) { try? fm.removeItem(at: tmp) }
        guard let data = try? Data(contentsOf: url) else { return nil }
        guard let journal = try? JSONDecoder().decode(EpisodeJournal.self, from: data),
              journal.version == 1, !journal.episodeID.isEmpty,
              ["CHECKING", "WARNING", "ALARMING"].contains(journal.state) else {
            EventLog.log(event: "episode_journal_corrupt", fields: ["bytes": data.count])
            quarantineCorruptFile()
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
        fsyncDirectory(url.deletingLastPathComponent())
        return true
    }

    /// Renames the corrupt file to `episode.json.corrupt-<epoch>`;
    /// keeps at most one quarantine file.
    static func quarantineCorruptFile() {
        let url = fileURL
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return }
        let dir = url.deletingLastPathComponent()
        let prefix = url.lastPathComponent + ".corrupt-"
        if let items = try? fm.contentsOfDirectory(atPath: dir.path) {
            for name in items where name.hasPrefix(prefix) {
                try? fm.removeItem(at: dir.appendingPathComponent(name))
            }
        }
        let dest = dir.appendingPathComponent(prefix + "\(Int(Date().timeIntervalSince1970))")
        try? fm.moveItem(at: url, to: dest)
    }
}
