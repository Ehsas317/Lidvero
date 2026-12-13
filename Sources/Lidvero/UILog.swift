import AppKit
import Foundation

// MARK: - Log window + reusable state card
//
// The readable diagnostic surface for Lidvero's JSONL event log (redesign brief
// §1/§6 #1: RSSI dBm, check counts and last-alarm time move OUT of the
// dashboard popover INTO here). Replaces the old LogWindowController in
// UI.swift (a plain read-only NSTextView of raw JSONL with no accessible
// name): this window renders one plain-language row per event, filters by
// category, never crashes on a malformed line, and reads the file off the
// main thread. Read-only on the log file — it never truncates, rotates or
// deletes it (EventLog in Settings.swift owns writing/rotation).

// MARK: Event categories + plain-language mapping

/// The filter buckets. Cases are also the segmented-control segments.
enum LogEventCategory: CaseIterable {
    case checks, alerts, siren, recording, system

    var title: String {
        switch self {
        case .checks: return "Checks"
        case .alerts: return "Alerts"
        case .siren: return "Siren"
        case .recording: return "Recording"
        case .system: return "System"
        }
    }
}

/// One parsed log line, rendered. `rawLine` is kept verbatim for Copy.
struct LogEventRow {
    let timeText: String        // "09:41:33" (or the raw ts when unparseable)
    let accessibilityTime: String
    let event: String
    let category: LogEventCategory
    let plainText: String
    let detailText: String      // "event_name · result=FOUND, rssi=-62, …"
    let rawLine: String
}

/// Event name → (category, one plain sentence). Pure Foundation, no views,
/// so it is safe to call from the background reader and unit-testable.
/// UNKNOWN check results are NEVER worded as "not found"/"missing"/"gone"
/// (Lidvero-design §2, brief §2): a check that could not run is "couldn't check".
/// Unknown event names render as the raw name in the System category.
enum LogEventMapper {

    struct Description {
        let category: LogEventCategory
        let plainText: String
    }

    /// Heuristic RSSI bands for the plain sentence (raw dBm stays in the
    /// detail column). No thresholds exist in shipped code yet — the
    /// dashboard band word (brief §8 Q4) must adopt these same numbers.
    static func rssiBand(_ rssi: Int) -> String {
        if rssi >= -55 { return "strong" }
        if rssi >= -70 { return "okay" }
        return "weak"
    }

    static func describe(event: String, fields: [String: Any]) -> Description {
        func plainResult(_ raw: String) -> String {
            switch raw.uppercased() {
            case "FOUND": return UICopy.TestResults.phoneFound
            case "NOT_FOUND": return UICopy.TestResults.phoneDidNotAnswer
            case "UNKNOWN": return UICopy.TestResults.couldNotCheck
            default: return "Check result: \(raw)"
            }
        }
        func signalSuffix() -> String {
            guard let rssi = intValue(fields["rssi"]) else { return "" }
            return " — signal \(rssi) dBm (\(rssiBand(rssi)))"
        }
        let result = stringValue(fields["result"]) ?? ""

        switch event {
        // MARK: Checks (phone paging)
        case "check_started":
            return .init(category: .checks,
                         plainText: "Checking the phone (\(stringValue(fields["trigger"]) ?? "trigger unknown"))")
        case "check_result":
            return .init(category: .checks, plainText: plainResult(result) + signalSuffix())
        case "phone_found":
            return .init(category: .checks, plainText: "Phone answered — it is nearby")
        case "phone_found_weak":
            let rssi = intValue(fields["rssi"])
            return .init(category: .system, plainText: "Phone answered weakly — signal \(rssi.map { "\($0) dBm" } ?? "weak")")
        case "phone_found_unmeasured":
            return .init(category: .system, plainText: "Phone answered — signal not measured")
        case "confirm_found":
            return .init(category: .checks, plainText: "Phone answered on the confirm check")
        case "confirm_not_found":
            let base = result.uppercased() == "UNKNOWN"
                ? UICopy.TestResults.couldNotCheck
                : "Phone didn't answer on the confirm check"
            return .init(category: .checks, plainText: base)
        case "check_watchdog_timeout":
            return .init(category: .checks, plainText: "Check timed out — could not tell whether the phone is nearby")
        case "check_cancelled_lid_opened":
            return .init(category: .checks, plainText: "Check cancelled — lid opened")
        case "check_cancelled_unlock":
            return .init(category: .checks, plainText: "Check cancelled — Mac unlocked")
        case "check_interrupted_by_wake":
            return .init(category: .checks, plainText: "Check interrupted — Mac woke")
        case "deadline_recheck":
            return .init(category: .checks, plainText: "Checking the phone again before the siren")
        case "skipped_snoozed":
            return .init(category: .checks, plainText: "Check skipped — protection is snoozed")
        case "skipped_docked", "skipped_docked_recovered":
            return .init(category: .checks, plainText: "Check skipped — Mac is docked")

        // MARK: Alerts (notification delivery + queue)
        case "notify_attempt":
            return .init(category: .alerts,
                         plainText: "Sending alert (\(stringValue(fields["kind"]) ?? "alert"))")
        case "notify_test":
            let ok = boolValue(fields["ok"]) ?? false
            return .init(category: .alerts,
                         plainText: (ok ? "Test alert sent" : "Test alert failed")
                             + suffix(stringValue(fields["msg"])))
        case "notify_not_configured":
            return .init(category: .alerts,
                         plainText: "No alert method is set up — only the Mac's chime or siren (in siren mode) can sound")
        case "notify_dropped":
            return .init(category: .alerts, plainText: "Alert was not sent" + suffix(detailOf(fields)))
        case "notify_dropped_disabled":
            return .init(category: .alerts, plainText: "Alert dropped — that method is off" + suffix(detailOf(fields)))
        case "notify_dedupe_merge":
            return .init(category: .alerts, plainText: "Duplicate alert merged into the pending alert")
        case "notify_dedupe_skip":
            return .init(category: .alerts, plainText: "Duplicate alert skipped — one is already pending")
        case "notify_enqueue_no_pending":
            return .init(category: .alerts, plainText: "Alert queue skipped — nothing pending")
        case "notify_queue_trimmed":
            return .init(category: .alerts,
                         plainText: "Saved-alert queue trimmed (\(intValue(fields["dropped"]) ?? -1) dropped, \(intValue(fields["kept"]) ?? -1) kept)")
        case "notify_queue_decode_failed":
            return .init(category: .alerts, plainText: "Saved alerts could not be read")
        case "notify_queue_salvaged":
            return .init(category: .alerts,
                         plainText: "Saved-alert queue repaired (\(intValue(fields["kept"]) ?? -1) kept, \(intValue(fields["dropped"]) ?? -1) dropped)")
        case "battery_low_notified":
            let pct = intValue(fields["percent"])
            return .init(category: .alerts,
                         plainText: "Low-battery alert sent" + (pct.map { " (\($0)%)" } ?? ""))
        case "remote_command":
            let cmd = stringValue(fields["command"]) ?? "unknown"
            let ok = boolValue(fields["ok"]) ?? false
            return .init(category: .alerts,
                         plainText: "Telegram command \(cmd) \(ok ? "accepted" : "rejected")")

        // MARK: Siren + warning episode
        case "warning_started":
            let couldNotCheck = stringValue(fields["result"]) == "UNKNOWN"
            return .init(category: .siren, plainText: "Warning started — \(couldNotCheck ? "Lidvero couldn't check the phone" : "the phone didn't answer")")
        case "panic_started":
            return .init(category: .siren, plainText: "Siren sounded manually")
        case "siren_started":
            let secs = intValue(fields["seconds"])
            return .init(category: .siren,
                         plainText: "Siren started" + (secs.map { " (\($0) s)" } ?? ""))
        case "siren_instant_started":
            return .init(category: .siren, plainText: "Siren started right away (still checking the phone)")
        case "siren_stopped_phone_found":
            return .init(category: .siren, plainText: "Phone answered — siren stopped")
        case "siren_kept_unknown":
            return .init(category: .siren, plainText: "Couldn't check the phone — siren kept sounding")
        case "siren_kept_after_confirm":
            return .init(category: .siren, plainText: "Phone still didn't answer — siren kept sounding")
        case "siren_limit_reached":
            return .init(category: .siren, plainText: "Siren stopped (pre-cap-removal log)")
        case "siren_battery_floor":
            let pct = intValue(fields["percent"])
            return .init(category: .siren,
                         plainText: "Siren stopped — Mac battery low" + (pct.map { " (\($0)%)" } ?? ""))
        case "siren_degraded":
            return .init(category: .siren, plainText: "Siren may not be audible" + suffix(detailOf(fields)))
        case "siren_degraded_layer":
            return .init(category: .siren, plainText: "One siren sound failed to play" + suffix(detailOf(fields)))
        case "siren_failed":
            return .init(category: .siren, plainText: "Siren failed to play" + suffix(detailOf(fields)))
        case "siren_output_verified":
            return .init(category: .siren,
                         plainText: "Siren output verified" + (intValue(fields["volume"]).map { " (volume \($0))" } ?? ""))
        case "chime_failed":
            return .init(category: .siren, plainText: "Warning chime failed" + suffix(detailOf(fields)))
        case "custom_siren_rejected":
            return .init(category: .siren, plainText: "Custom siren sound rejected" + suffix(detailOf(fields)))
        case "alarm_cancelled_unlock":
            return .init(category: .siren, plainText: "Alarm cancelled — Mac unlocked")
        case "alarm_suppressed_chime_only":
            return .init(category: .siren, plainText: "Siren suppressed — chime only")
        case "lock_unconfirmed_at_warning":
            return .init(category: .siren, plainText: "Couldn't confirm the Mac was locked at warning")

        // MARK: Recording + remote-control codes
        case "recording_sent":
            return .init(category: .recording, plainText: UICopy.Notifications.recordingSent)
        case "recording_send_failed":
            return .init(category: .recording, plainText: "Recording couldn't be sent" + suffix(detailOf(fields)))
        case "recording_failed":
            return .init(category: .recording,
                         plainText: "Recording failed" + suffix(stringValue(fields["reason"])))
        case "record_code_minted":
            let valid = intValue(fields["validSeconds"])
            return .init(category: .recording,
                         plainText: "Remote-control code created" + (valid.map { " (valid \($0) s)" } ?? ""))
        case "record_code_locked":
            let attempts = intValue(fields["attempts"])
            return .init(category: .recording,
                         plainText: "Remote control locked" + (attempts.map { " after \($0) wrong codes" } ?? ""))
        case "record_code_retained":
            return .init(category: .recording, plainText: "Remote-control code kept briefly after the episode")

        // MARK: System (lifecycle, lid/power, episode bookkeeping)
        case "started":
            let armed = boolValue(fields["armed"]) ?? false
            return .init(category: .system, plainText: armed ? "Lidvero started, protection on" : "Lidvero started, protection off")
        case "snoozed":
            let mins = intValue(fields["minutes"])
            return .init(category: .system, plainText: "Snoozed" + (mins.map { " for \($0) minutes" } ?? ""))
        case "snooze_cleared":
            return .init(category: .system, plainText: "Snooze cleared")
        case "disarmed_snoozed":
            return .init(category: .system, plainText: "Protection turned off (snoozed)")
        case "lid_opened":
            return .init(category: .system, plainText: "Lid opened")
        case "lid_opened_during_episode_ignored":
            return .init(category: .system, plainText: "Lid opened during an episode — ignored")
        case "lid_close_ignored_latched":
            return .init(category: .system, plainText: "Lid close ignored — already handling an episode")
        case "woke", "wake":
            return .init(category: .system, plainText: "Mac woke")
        case "idle":
            return .init(category: .system, plainText: "Mac went idle")
        case "idle_guard_triggered":
            return .init(category: .system, plainText: "Idle check triggered")
        case "power":
            return .init(category: .system, plainText: "Power changed" + suffix(detailOf(fields)))
        case "battery_floor_sleep":
            return .init(category: .system, plainText: "Sleeping — Mac battery at the floor")
        case "recovering_sleep":
            return .init(category: .system, plainText: "Recovering, then sleeping" + suffix(stringValue(fields["reason"])))
        case "sleep_failed", "sleep_retry_failed":
            return .init(category: .system, plainText: "Sleep failed" + suffix(stringValue(fields["reason"])))
        case "screenlock_not_immediate":
            return .init(category: .system, plainText: "Screen lock is not set to Immediately")
        case "episode_cancelled_lid_open_lock_unconfirmed":
            return .init(category: .system, plainText: "Episode ended — lid opened without a confirmed unlock")

        case "lid_peek_check":
            return .init(category: .checks, plainText: "Lid started opening — checking the phone right away")
        case "lid_peek_escalate":
            return .init(category: .siren, plainText: "Lid started opening during the warning — acting now instead of waiting")
        case "lid_peek_ignored":
            return .init(category: .system, plainText: "Lid moved a little — no new check")

        case "input_poke_check":
            return .init(category: .checks, plainText: "Keyboard or mouse used while the screen was locked — checking the phone")
        case "input_poke_ignored":
            return .init(category: .system, plainText: "Keyboard or mouse used while locked — recorded")
        case "screen_lock_check":
            return .init(category: .checks, plainText: "Screen stayed locked — checking the phone")
        case "clock_changed":
            return .init(category: .system, plainText: "System clock changed")
        case "timezone_changed":
            return .init(category: .system, plainText: "System time zone changed")
        case "system_will_sleep":
            return .init(category: .system, plainText: "Mac is about to sleep")
        case "system_will_power_off":
            return .init(category: .system, plainText: "Mac is shutting down or restarting")
        case "display_sleep":
            return .init(category: .system, plainText: "Display turned off")
        case "display_wake":
            return .init(category: .system, plainText: "Display turned on")

        case "audio_route_changed":
            return .init(category: .system, plainText: "Audio device or volume changed")
        case "network_changed":
            return .init(category: .system, plainText: "Network changed while Lidvero was watching")
        case "bt_new_paired":
            return .init(category: .checks, plainText: "A new Bluetooth device was paired")
        case "bt_connected_changed":
            return .init(category: .system, plainText: "Bluetooth device connection changed")
        case "display_added":
            return .init(category: .checks, plainText: "A display was connected")
        case "display_removed":
            return .init(category: .system, plainText: "A display was disconnected")
        case "display_reconfigured":
            return .init(category: .system, plainText: "Display configuration changed")

        case "device_plugged":
            return .init(category: .checks, plainText: "A device was plugged in")
        case "port_unplugged":
            return .init(category: .checks, plainText: "A cable was unplugged")
        case "port_plugged":
            return .init(category: .system, plainText: "A cable was plugged in")
        case "port_plug_event":
            return .init(category: .system, plainText: "Cable plug events changed")
        case "adapter_changed":
            return .init(category: .checks, plainText: "Charger changed")

        case "remote_session":
            return .init(category: .checks, plainText: "A remote login appeared")
        case "disk_appeared":
            return .init(category: .checks, plainText: "A disk was connected")
        case "disk_disappeared":
            return .init(category: .system, plainText: "A disk was disconnected")
        case "wake_reason":
            return .init(category: .system, plainText: "Wake reason recorded")

        case "motion_moving":
            return .init(category: .checks, plainText: "The Mac was moved")
        case "motion_recent":
            return .init(category: .system, plainText: "The Mac settled after moving")
        case "imu_jolt":
            return .init(category: .checks, plainText: "A jolt was detected")
        case "ambient_dark":
            return .init(category: .checks, plainText: "The light around the Mac went out")
        case "mic_in_use":
            return .init(category: .checks, plainText: "The microphone was switched on")
        case "mic_idle":
            return .init(category: .system, plainText: "The microphone went idle")
        case "camera_in_use":
            return .init(category: .checks, plainText: "The camera was switched on")
        case "camera_idle":
            return .init(category: .system, plainText: "The camera went idle")
        case "lid_angle_close_check":
            return .init(category: .checks, plainText: "The lid was closing (angle \(stringValue(fields["angle"]) ?? "?")°)")
        case "lid_angle_close_marked":
            return .init(category: .checks, plainText: "Lid closing counted for the siren rule")
        case "lid_angle_close_ignored":
            return .init(category: .system, plainText: "Lid angle movement ignored")
        case "hold_retained_armed_closed":
            return .init(category: .system, plainText: "Staying awake while armed with the lid shut")
        case "siren_suppressed_no_lid_close":
            return .init(category: .system, plainText: "No siren: phone away but no lid-close attempt")
        case "remote_toggle", "remote_set":
            return .init(category: .system, plainText: "Changed from Telegram (\(detailOf(fields) ?? ""))")
        case "telegram_edit_failed":
            return .init(category: .system, plainText: "Couldn't update the Telegram alert")

        default:
            // Known-but-internal events get a short sentence by prefix; truly
            // unknown names fall through to the raw name (never a crash).
            if let known = LogEventMapper.internalSystemPlain(event) {
                return .init(category: .system, plainText: known + suffix(detailOf(fields)))
            }
            return .init(category: .system, plainText: event)
        }
    }

    /// Prefix sentences for the internal bookkeeping events (episode
    /// journal, holds, cleanup, keychain, shell). Returns nil for names
    /// that are not any known prefix, so the caller can use the raw name.
    static func internalSystemPlain(_ event: String) -> String? {
        switch true {
        case event.hasPrefix("episode_journal_written"): return "Episode record saved"
        case event.hasPrefix("episode_journal_write_failed"): return "Episode record couldn't be saved"
        case event.hasPrefix("episode_journal_corrupt"): return "Episode record was unreadable"
        case event.hasPrefix("episode_journal_stale"): return "Old episode record found at startup"
        case event.hasPrefix("episode_journal_cleared"): return "Episode record cleared"
        case event.hasPrefix("episode_journal_clear_skipped"): return "Episode record kept"
        case event.hasPrefix("episode_recovered_"): return "Episode recovered after restart"
        case event.hasPrefix("episode_hold_released"),
             event.hasPrefix("episode_holds_reapplied"),
             event.hasPrefix("hold_not_released"): return "Sleep hold updated"
        case event.hasPrefix("idle_assertion_"): return "Sleep-prevention hold updated"
        case event.hasPrefix("cleanup_"): return "Episode cleaned up"
        case event.hasPrefix("woke_"): return "Mac woke"
        case event.hasPrefix("lock_fallback_disarmed"): return "Protection off — unlock couldn't be confirmed"
        case event.hasPrefix("screen_lock_api_available"): return "Screen-lock check available"
        case event.hasPrefix("clamshellCausesSleepAtLaunch"): return "Lid-close sleep setting at launch"
        case event.hasPrefix("launch_reconcile"): return "Launch state reconciled"
        case event.hasPrefix("pmset_hold_"): return "Sleep setting updated"
        case event.hasPrefix("release_hold_failed"): return "Sleep hold couldn't be released"
        case event.hasPrefix("audio_"): return "Audio output changed"
        case event.hasPrefix("keychain_"): return "Keychain update failed"
        case event.hasPrefix("ntfy_topic_migration_failed"): return "Saved-alert topic couldn't be migrated"
        case event.hasPrefix("shell_"): return "Helper command failed"
        case event.hasPrefix("wall_deadline_clamped"): return "Warning deadline adjusted (clock changed)"
        case event.hasPrefix("sleep_observed"): return "Sleep confirmed"
        case event.hasPrefix("sleep_verify_unavailable"): return "Couldn't verify sleep"
        case event.hasPrefix("lid_notify_failed"), event.hasPrefix("lid_state_read_failed"): return "Lid state couldn't be read"
        default: return nil
        }
    }

    // MARK: Field helpers (JSONSerialization values: String/NSNumber/Bool/NSNull)

    static func stringValue(_ v: Any?) -> String? {
        if let s = v as? String { return s }
        if let n = v as? NSNumber, !(v is Bool) { return n.stringValue }
        return nil
    }

    static func intValue(_ v: Any?) -> Int? {
        if let n = v as? NSNumber, !(v is Bool) { return n.intValue }
        if let s = v as? String { return Int(s) }
        return nil
    }

    static func boolValue(_ v: Any?) -> Bool? {
        if let b = v as? Bool { return b }
        if let n = v as? NSNumber { return n.boolValue }
        return nil
    }

    static func suffix(_ detail: String?) -> String {
        guard let detail, !detail.isEmpty else { return "" }
        return " (\(detail))"
    }

    static func detailOf(_ fields: [String: Any]) -> String? {
        stringValue(fields["detail"]) ?? stringValue(fields["error"]) ?? stringValue(fields["reason"])
    }

    /// Stable technical detail: "event · key=value, …" over the line's own
    /// fields (ts/event/check/episodeID omitted — identifiers add noise;
    /// the verbatim line is still available via Copy).
    static func detailText(event: String, fields: [String: Any]) -> String {
        let skip: Set<String> = ["ts", "event", "check"] // episodeID appended short below
        let parts = fields.keys.sorted().compactMap { key -> String? in
            guard !skip.contains(key), !(fields[key] is NSNull) else { return nil }
            let value: String
            if let s = stringValue(fields[key]) {
                value = s
            } else if let b = boolValue(fields[key]) {
                value = b ? "true" : "false"
            } else {
                return nil
            }
            return "\(key)=\(value)"
        }
        var base = parts.isEmpty ? event : "\(event) · \(parts.joined(separator: ", "))"
        if let ep = fields["episodeID"] as? String, !ep.isEmpty {
            base += " · ep \(ep.prefix(6))"
        }
        return base
    }
}

// MARK: - JSONL parsing (pure; background-safe)

enum LogParser {

    struct Result {
        var rows: [LogEventRow] = []   // chronological, capped at the last 500 valid
        var totalValid: Int = 0        // valid events in the loaded chunk, before the cap
        var malformedLines: Int = 0    // lines skipped (not JSON / no event name)
        var fileMissing: Bool = false
    }

    static let maxRenderedRows = 500
    /// Tail window read from disk: a 5 MB log (EventLog rotates at 5 MB)
    /// is read whole; anything larger still only ever costs this much.
    static let maxTailBytes: UInt64 = 2 * 1024 * 1024

    /// Reads the tail of `url` and parses it. Never throws, never writes.
    static func readTail(url: URL, tailBytes: UInt64 = maxTailBytes) -> Result {
        guard let handle = FileHandle(forReadingAtPath: url.path) else {
            return Result(rows: [], totalValid: 0, malformedLines: 0, fileMissing: true)
        }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        // Always rewind to the tail start: seekToEnd leaves the offset at
        // EOF, and readToEnd from there would return nothing.
        try? handle.seek(toOffset: size > tailBytes ? size - tailBytes : 0)
        guard let data = try? handle.readToEnd(), !data.isEmpty else {
            return Result(rows: [], totalValid: 0, malformedLines: 0, fileMissing: false)
        }
        var text = String(decoding: data, as: UTF8.self)
        // Tail-window start can land mid-line: drop the fragment (audit L6).
        if size > tailBytes, let nl = text.firstIndex(of: "\n") { text = String(text[text.index(after: nl)...]) }
        return parse(lines: text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init))
    }

    /// Parses JSON Lines. Malformed lines (bad JSON, or JSON without a
    /// string "event") are counted and skipped — a torn final line from a
    /// crash mid-append must never take the window down.
    static func parse(lines: [String]) -> Result {
        var result = Result()
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoPlain = ISO8601DateFormatter()
        let timeFmt = DateFormatter()
        timeFmt.locale = Locale(identifier: "en_US_POSIX")
        timeFmt.dateFormat = "HH:mm:ss"
        let dayFmt = DateFormatter()
        dayFmt.locale = Locale(identifier: "en_US_POSIX")
        dayFmt.dateFormat = "d MMM "

        var rows: [LogEventRow] = []
        for line in lines {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let event = obj["event"] as? String, !event.isEmpty else {
                result.malformedLines += 1
                continue
            }
            let ts = obj["ts"] as? String ?? ""
            let date = iso.date(from: ts) ?? isoPlain.date(from: ts)
            let description = LogEventMapper.describe(event: event, fields: obj)
            rows.append(LogEventRow(
                timeText: date.map { (Calendar.current.isDateInToday($0) ? "" : dayFmt.string(from: $0)) + timeFmt.string(from: $0) } ?? fallbackTime(ts),
                accessibilityTime: date.map {
                    DateFormatter.localizedString(from: $0, dateStyle: .medium, timeStyle: .medium)
                } ?? ts,
                event: event,
                category: description.category,
                plainText: description.plainText,
                detailText: LogEventMapper.detailText(event: event, fields: obj),
                rawLine: line))
        }
        result.totalValid = rows.count
        result.rows = Array(rows.suffix(maxRenderedRows))
        return result
    }

    /// Unparseable ts (should not happen — EventLog writes ISO8601): show
    /// the HH:mm:ss slice of the raw string, else the raw string itself.
    static func fallbackTime(_ ts: String) -> String {
        if ts.count >= 19, let t = ts.range(of: "T") {
            let tail = ts[ts.index(after: t.lowerBound)...]
            return String(tail.prefix(8))
        }
        return ts.isEmpty ? "—" : ts
    }
}

// MARK: - StateCardView (reusable labelled fact)

/// One labelled fact — a small grouped card with a title, a value, an
/// optional caption and an optional SF Symbol + tint. Built for the log
/// header's diagnostics row (last check / signal / last alarm / alerts),
/// but usable anywhere a single fact needs a calm home.
final class StateCardView: NSView {

    private let titleLabel = NSTextField(labelWithString: "")
    private let valueLabel = NSTextField(wrappingLabelWithString: "")
    private let captionLabel = NSTextField(wrappingLabelWithString: "")
    private let iconView = NSImageView()

    /// - visual: `title` (caption, secondary), `value` (section size),
    ///   `caption` (caption, secondary, wraps to 2 lines); `symbolName`
    ///   is an SF Symbol name (missing glyphs are simply omitted),
    ///   `tint` colours the symbol only — meaning is never colour alone.
    init(title: String, value: String, caption: String? = nil,
         symbolName: String? = nil, tint: NSColor? = nil) {
        super.init(frame: .zero)
        build(symbolName: symbolName, tint: tint)
        update(title: title, value: value, caption: caption)
        translatesAutoresizingMaskIntoConstraints = false
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        build(symbolName: nil, tint: nil)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        build(symbolName: nil, tint: nil)
    }

    private func build(symbolName: String?, tint: NSColor?) {
        UITheme.styleGroupedView(self)
        translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = UITheme.captionFont
        titleLabel.textColor = UITheme.secondaryLabel
        titleLabel.lineBreakMode = .byTruncatingTail

        valueLabel.font = UITheme.cardValueFont
        valueLabel.textColor = UITheme.labelColor
        valueLabel.lineBreakMode = .byWordWrapping // full timestamp wraps to 2 lines
        valueLabel.maximumNumberOfLines = 2

        captionLabel.font = UITheme.captionFont
        captionLabel.textColor = UITheme.secondaryLabel
        captionLabel.lineBreakMode = .byWordWrapping
        captionLabel.maximumNumberOfLines = 3 // recentSummary fits; no silent clip at supported widths

        let textStack = NSStackView(views: [titleLabel, valueLabel, captionLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = UITheme.spacingXS
        textStack.setHuggingPriority(.required, for: .vertical)

        var arranged: [NSView] = []
        if let symbolName, let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil) {
            iconView.image = image.withSymbolConfiguration(
                NSImage.SymbolConfiguration(pointSize: 14, weight: .semibold))
            iconView.contentTintColor = tint ?? UITheme.secondaryLabel
            iconView.imageScaling = .scaleProportionallyDown
            iconView.setContentHuggingPriority(.required, for: .horizontal)
            iconView.widthAnchor.constraint(equalToConstant: 18).isActive = true
            iconView.heightAnchor.constraint(equalToConstant: 18).isActive = true
            arranged.append(iconView)
        }
        arranged.append(textStack)

        let stack = NSStackView(views: arranged)
        stack.orientation = .horizontal
        stack.alignment = .top
        stack.spacing = UITheme.spacingS
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: UITheme.spacingM),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -UITheme.spacingM),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: UITheme.spacingM),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -UITheme.spacingM),
        ])
        A11y.role(self, .staticText)
        // Container speaks the composed label once (see update()).
        titleLabel.setAccessibilityElement(false)
        valueLabel.setAccessibilityElement(false)
        captionLabel.setAccessibilityElement(false)
        iconView.setAccessibilityElement(false)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        UITheme.styleGroupedView(self) // layer CGColors snapshot the old appearance
    }

    /// Re-apply the computed theme fonts (captured once in build()).
    /// Called from the log's refreshHeader, which present(), refresh()
    /// and the display-options observer all drive.
    func refreshFonts() {
        titleLabel.font = UITheme.captionFont
        valueLabel.font = UITheme.cardValueFont
        captionLabel.font = UITheme.captionFont
    }

    /// Sets all three texts and the spoken label ("Title: value, caption").
    func update(title: String, value: String, caption: String? = nil) {
        titleLabel.stringValue = title
        valueLabel.stringValue = value
        captionLabel.stringValue = caption ?? ""
        captionLabel.isHidden = (caption?.isEmpty ?? true)
        toolTip = [title, value, caption ?? ""].filter { !$0.isEmpty }.joined(separator: " — ")
        var spokenParts = [title, value]
        if let caption, !caption.isEmpty { spokenParts.append(caption) }
        A11y.label(self, spokenParts.joined(separator: ", "))
    }

    /// Value-only refresh (same title/caption pattern as `update`).
    func update(value: String, caption: String? = nil) {
        update(title: titleLabel.stringValue, value: value, caption: caption)
    }
}

// MARK: - LogPanelWindowController

/// The Lidvero event-log window: current-state header, a diagnostics row of
/// `StateCardView`s, a category filter, a readable newest-first event
/// table, and a footer with the file path, Reveal in Finder and Copy.
/// Self-contained (code-only AppKit); the caller owns the controller and
/// calls `present()` / `refresh()`. Reads `logURL` (normally
/// `EventLog.fileURL`) on a background queue; never writes to it.
@MainActor
final class LogPanelWindowController: NSWindowController {

    // MARK: Configuration

    private let engine: Engine
    let logURL: URL

    // MARK: View tree (internal so tests/tools can introspect)

    let eventsTableView = NSTableView()
    private let eventsScrollView = NSScrollView()
    private let segmentedFilter = NSSegmentedControl()
    private let searchField = NSSearchField()
    private let updatedLabel = NSTextField(labelWithString: "")
    private var copyLogButton: NSButton?
    private var revealLogButton: NSButton?
    private var refreshLogButton: NSButton?
    private var lastAutoRefresh = Date.distantPast
    private let summaryLabel = UITheme.captionLabel("")
    private let pillSlot = NSView()
    private var lastPillTuple: (state: EngineState, armed: Bool, snoozed: Bool, pillFontSize: CGFloat)?
    private var pillWidthConstraint: NSLayoutConstraint?
    private var pillHeightConstraint: NSLayoutConstraint?
    private let pathLabel = UITheme.captionLabel("")
    private let countLabel = UITheme.captionLabel("")
    private let emptyContainer = NSView()
    private var emptyView: NSView?

    private let lastCheckCard = StateCardView(title: "", value: "")
    private let signalCard = StateCardView(title: "", value: "")
    private let lastAlarmCard = StateCardView(title: "", value: "")
    private let alertsCard = StateCardView(title: "", value: "")

    private let readQueue = DispatchQueue(label: "lidvero.uilog.read", qos: .utility)
    private var generation = 0
    private var announceOnApply = false

    // MARK: Rendered state (internal getters for tests/harnesses)

    private(set) var rows: [LogEventRow] = []          // chronological, capped at 500
    private(set) var totalValidEvents = 0
    private(set) var malformedLineCount = 0
    private(set) var fileMissing = false
    /// Category filter: nil = All.
    private(set) var selectedCategory: LogEventCategory?
    /// Rows actually shown (filtered, newest first).
    private(set) var visibleRows: [LogEventRow] = []

    var isShowingEmptyState: Bool { !(emptyView?.isHidden ?? true) }

    // MARK: Init

    init(engine: Engine, logURL: URL) {
        self.engine = engine
        self.logURL = logURL
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 540),
                               styleMask: [.titled, .closable, .resizable, .miniaturizable],
                               backing: .buffered, defer: false)
        window.title = UICopy.LogWindow.title
        window.isReleasedWhenClosed = false
        UITheme.applyDefaults(to: window, minSize: NSSize(width: 680, height: 480))
        window.center()
        super.init(window: window)
        buildContent()
        NotificationCenter.default.addObserver(forName: NSTextField.textDidChangeNotification, object: searchField, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.searchChanged() } }
        // Text-size/display-option changes: refresh() re-applies fonts
        // (refreshHeader + cell configure) and reloads the table.
        // present()->refresh() covers changes made while hidden.
        A11y.observeDisplayOptionsChanged { [weak self] in self?.refresh() }
        window.initialFirstResponder = segmentedFilter
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    static func make(engine: Engine, logURL: URL) -> LogPanelWindowController {
        LogPanelWindowController(engine: engine, logURL: logURL)
    }

    // MARK: Layout

    private func buildContent() {
        guard let content = window?.contentView else { return }
        content.wantsLayer = false

        // Header: state pill + one-line summary.
        summaryLabel.lineBreakMode = .byTruncatingTail
        summaryLabel.toolTip = ""
        pillSlot.translatesAutoresizingMaskIntoConstraints = false
        let header = NSStackView(views: [pillSlot, summaryLabel])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = UITheme.spacingM
        header.translatesAutoresizingMaskIntoConstraints = false
        summaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        pillSlot.setContentHuggingPriority(.required, for: .horizontal)

        // Diagnostics row: the facts the dashboard no longer shows.
        let cards = NSStackView(views: [lastCheckCard, signalCard, lastAlarmCard, alertsCard])
        cards.orientation = .horizontal
        cards.distribution = .fillEqually
        cards.alignment = .height // equal card heights (was: centred, ragged bottoms)
        cards.spacing = UITheme.spacingS
        cards.translatesAutoresizingMaskIntoConstraints = false
        cards.heightAnchor.constraint(greaterThanOrEqualToConstant: 72).isActive = true

        // Filter row.
        segmentedFilter.segmentCount = 1 + LogEventCategory.allCases.count
        segmentedFilter.setLabel("All", forSegment: 0)
        for (index, category) in LogEventCategory.allCases.enumerated() {
            segmentedFilter.setLabel(category.title, forSegment: index + 1)
        }
        segmentedFilter.trackingMode = .selectOne
        segmentedFilter.selectedSegment = 0
        segmentedFilter.target = self
        segmentedFilter.action = #selector(filterChanged)
        segmentedFilter.controlSize = .regular
        A11y.label(segmentedFilter, "Filter events by type")
        segmentedFilter.translatesAutoresizingMaskIntoConstraints = false
        searchField.target = self
        searchField.action = #selector(searchChanged)
        searchField.placeholderString = "Search events…"
        A11y.label(searchField, "Search events")
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let filterRow = NSStackView(views: [segmentedFilter, searchField])
        filterRow.orientation = .horizontal
        filterRow.alignment = .centerY
        filterRow.translatesAutoresizingMaskIntoConstraints = false

        // Events table (view-based, two columns: Time | Event).
        eventsTableView.dataSource = self
        eventsTableView.delegate = self
        eventsTableView.allowsMultipleSelection = false
        eventsTableView.rowHeight = 36
        eventsTableView.intercellSpacing = NSSize(width: UITheme.spacingS, height: UITheme.spacingXS)
        let timeColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("time"))
        timeColumn.title = "Time"
        timeColumn.width = 92
        timeColumn.minWidth = 92
        timeColumn.maxWidth = 92
        timeColumn.resizingMask = []
        timeColumn.isEditable = false
        let eventColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("event"))
        eventColumn.title = "Event"
        eventColumn.isEditable = false
        eventsTableView.addTableColumn(timeColumn)
        eventsTableView.addTableColumn(eventColumn)
        A11y.label(eventsTableView, "Event log",
                   help: "Recent Lidvero events, newest first. Use the filter above to show one type of event.")

        let scrollView = eventsScrollView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = UITheme.controlBackground
        scrollView.documentView = eventsTableView
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        emptyContainer.translatesAutoresizingMaskIntoConstraints = false
        emptyContainer.isHidden = true

        // Footer: path + counts (left), actions (right).
        pathLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.stringValue = logURL.path
        pathLabel.toolTip = logURL.path
        pathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        A11y.label(pathLabel, "Log file: \(logURL.path)")
        let revealButton = UITheme.secondaryButton("Reveal in Finder",
                                                     action: #selector(revealInFinder), target: self)
        let copyButton = UITheme.secondaryButton("Copy", action: #selector(copyVisibleRaw), target: self)
        copyLogButton = copyButton
        copyButton.isEnabled = false
        A11y.label(copyButton, "Copy", help: "Copy the raw log lines for the events shown")
        let refreshButton = UITheme.secondaryButton("Refresh", action: #selector(refreshButtonClicked), target: self)
        revealLogButton = revealButton
        refreshLogButton = refreshButton
        updatedLabel.font = UITheme.captionFont
        updatedLabel.textColor = UITheme.labelColor
        let footer = NSStackView(views: [pathLabel, countLabel, updatedLabel, refreshButton, revealButton, copyButton])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = UITheme.spacingS
        footer.translatesAutoresizingMaskIntoConstraints = false
        countLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let separator = UITheme.separatorLine()
        separator.translatesAutoresizingMaskIntoConstraints = false

        // Explicit keyboard / VoiceOver order: filter → table → buttons.
        segmentedFilter.nextKeyView = searchField
        searchField.nextKeyView = eventsTableView
        eventsTableView.nextKeyView = refreshButton
        refreshButton.nextKeyView = revealButton
        revealButton.nextKeyView = copyButton

        let m = UITheme.spacingL
        for view in [header, cards, filterRow, scrollView, emptyContainer, separator, footer] {
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: m),
            header.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -m),
            header.topAnchor.constraint(equalTo: content.topAnchor, constant: m),

            cards.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: m),
            cards.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -m),
            cards.topAnchor.constraint(equalTo: header.bottomAnchor, constant: UITheme.spacingM),

            filterRow.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: m),
            filterRow.topAnchor.constraint(equalTo: cards.bottomAnchor, constant: UITheme.spacingM),

            scrollView.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: m),
            scrollView.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -m),
            scrollView.bottomAnchor.constraint(equalTo: separator.topAnchor, constant: -UITheme.spacingS),

            emptyContainer.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor),
            emptyContainer.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor),
            emptyContainer.topAnchor.constraint(equalTo: scrollView.topAnchor),
            emptyContainer.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor),

            separator.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: m),
            separator.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -m),
            separator.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -UITheme.spacingS),
            separator.heightAnchor.constraint(equalToConstant: 1),

            footer.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: m),
            footer.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -m),
            footer.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -m),
        ])
        // The scroll view fills whatever height remains between filter and footer.
        scrollView.topAnchor.constraint(equalTo: filterRow.bottomAnchor, constant: UITheme.spacingS).isActive = true
    }

    // MARK: Presentation

    /// Shows the window (creating its content already built) and reloads.
    /// Minimal entrance via Motion; Reduce Motion makes it instant.
    func present() {
        guard let window, !window.isVisible else { return } // already up: no re-fade blink, no redundant reload
        refresh()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if let content = window.contentView {
            content.alphaValue = 0
            Motion.fadeIn(content)
        }
    }

    /// Reloads the header/cards from the engine and re-reads the log file
    /// on a background queue, then re-renders on the main thread.
    func refresh(announce: Bool = false) {
        announceOnApply = announce
        refreshHeader()
        generation += 1
        let gen = generation
        let url = logURL
        readQueue.async { [weak self] in
            let result = LogParser.readTail(url: url)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == gen else { return }
                self.apply(result)
            }
        }
    }

    private func apply(_ result: LogParser.Result) {
        updatedLabel.stringValue = "Updated " + DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        rows = result.rows
        totalValidEvents = result.totalValid
        malformedLineCount = result.malformedLines
        fileMissing = result.fileMissing
        rebuildVisible()
        updateCounts()
        if announceOnApply {
            announceOnApply = false
            A11y.announce("Log refreshed, \(visibleRows.count) events shown.")
        }
    }

    private func rebuildVisible() {
        var filtered = selectedCategory.map { cat in rows.filter { $0.category == cat } } ?? rows
        let needle = searchField.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
        if !needle.isEmpty {
            filtered = filtered.filter {
                $0.plainText.lowercased().contains(needle)
                    || $0.detailText.lowercased().contains(needle)
                    || $0.rawLine.lowercased().contains(needle)
            }
        }
        visibleRows = filtered.reversed()   // newest first, like the old window
        copyLogButton?.isEnabled = !visibleRows.isEmpty
        updateEmptyState()
        eventsTableView.reloadData()
    }

    @objc private func searchChanged() {
        rebuildVisible()
        updateCounts()
        if !searchField.stringValue.isEmpty {
            Interaction.announce("\(visibleRows.count) matching events")
        }
    }

    /// Debounced auto-refresh from UIController (visible only).
    func refreshWhenVisible() {
        guard window?.isVisible == true else { return }
        let now = Date()
        guard now.timeIntervalSince(lastAutoRefresh) > 1 else { return }
        lastAutoRefresh = now
        refresh()
    }

    private func updateEmptyState() {
        let showEmpty = visibleRows.isEmpty
        eventsScrollView.isHidden = showEmpty
        emptyContainer.isHidden = !showEmpty
        guard showEmpty else { return }
        emptyView?.removeFromSuperview()
        let view: NSView
        if rows.isEmpty {
            if fileMissing {
                view = Self.emptyState(title: "No log file yet", message: "Events will appear here after the first check.", symbolName: "tray")
            } else if malformedLineCount > 0 {
                view = Self.emptyState(title: "No readable events", message: "\(malformedLineCount) line\(malformedLineCount == 1 ? "" : "s") couldn't be read. The log file exists but none of its lines parsed.", symbolName: "exclamationmark.triangle")
            } else {
                view = Self.emptyLogView()
            }
        } else {
            view = Self.emptyState(
                title: "No \(selectedCategory?.title.lowercased() ?? "") events".replacingOccurrences(of: "  ", with: " "),
                message: "No events of this type in the loaded log.",
                symbolName: "tray")
        }
        emptyView = view
        view.translatesAutoresizingMaskIntoConstraints = false
        emptyContainer.addSubview(view)
        guard let container = view.superview else { return }
        NSLayoutConstraint.activate([
            view.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            view.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            view.widthAnchor.constraint(lessThanOrEqualTo: container.widthAnchor, constant: -UITheme.spacingXXL),
        ])
    }

    private func updateCounts() {
        var text = ""
        if fileMissing {
            text = "No log file yet"
        } else if totalValidEvents == 0 {
            text = UICopy.LogWindow.emptyText
        } else {
            text = "Showing \(visibleRows.count) of \(rows.count) recent events"
        }
        if malformedLineCount > 0 {
            text += " · \(malformedLineCount) line\(malformedLineCount == 1 ? "" : "s") couldn't be read"
        }
        text += ". Older events are not loaded."
        countLabel.stringValue = text
        A11y.label(countLabel, text)
    }

    // MARK: Header + cards (engine facts the dashboard dropped)

    private func refreshHeader() {
        // Re-apply fonts captured once at build (theme fonts are
        // computed, so this picks up text-size changes on every
        // refresh/present/display-options notification).
        summaryLabel.font = UITheme.captionFont
        pathLabel.font = UITheme.captionFont
        countLabel.font = UITheme.captionFont
        updatedLabel.font = UITheme.captionFont
        for button in [copyLogButton, revealLogButton, refreshLogButton] { button?.font = UITheme.buttonFont }
        for card in [lastCheckCard, signalCard, lastAlarmCard, alertsCard] {
            UITheme.styleGroupedView(card) // re-resolve CGColors per appearance (audit #22-2)
            card.refreshFonts()
        }
        // Pill: engine-state axis via the house palette; SNOOZED text is
        // kept honest even though the palette tint has no snoozed style
        // (see docs/UI-LOG.md, known limits).
        let pillInfo = A11y.statusPillAccessibility(state: engine.state, armed: engine.armed)
        let pillText = (engine.snoozed && engine.state == .idle) ? UICopy.Dashboard.pillSnoozed : pillInfo.text
        // Rebuild only when the (state, armed, snoozed, pillFontSize)
        // tuple — which fully determines the pill's text, style and
        // font — changed since last build. The font size is in the
        // tuple so a text-size change rebuilds the pill (its factory
        // captures pillFont) at the new size.
        let pillTuple = (state: engine.state, armed: engine.armed, snoozed: engine.snoozed,
                         pillFontSize: UITheme.pillFont.pointSize)
        let pillChanged = lastPillTuple.map {
            !($0.state == pillTuple.state && $0.armed == pillTuple.armed && $0.snoozed == pillTuple.snoozed
              && $0.pillFontSize == pillTuple.pillFontSize)
        } ?? true
        if pillChanged {
            lastPillTuple = pillTuple
            pillSlot.subviews.forEach { $0.removeFromSuperview() }
            let pill = UITheme.statusPill(text: pillText, state: engine.state, armed: engine.armed)
            pill.setContentHuggingPriority(.required, for: .horizontal)
            pill.setContentCompressionResistancePriority(.required, for: .horizontal)
            pillSlot.addSubview(pill)
            pill.translatesAutoresizingMaskIntoConstraints = false
            // UITheme.statusPill sizes itself by frame only (no intrinsic size),
            // so give the slot the same width math the factory used. The slot
            // constraints are created once and updated, never re-added.
            let labelWidth = ceil((pillText as NSString).size(withAttributes: [.font: UITheme.pillFont]).width)
            let pillWidth = UITheme.spacingS * 2 + 12 + UITheme.spacingXS + labelWidth
            // Factory height math: max(20, label line height + 6).
            let pillFont = UITheme.pillFont
            let pillHeight = max(20, ceil(pillFont.ascender - pillFont.descender + pillFont.leading) + 6)
            if let pillWidthConstraint {
                pillWidthConstraint.constant = pillWidth
                pillHeightConstraint?.constant = pillHeight
            } else {
                pillWidthConstraint = pillSlot.widthAnchor.constraint(equalToConstant: pillWidth)
                pillWidthConstraint?.isActive = true
                pillHeightConstraint = pillSlot.heightAnchor.constraint(equalToConstant: pillHeight)
                pillHeightConstraint?.isActive = true
            }
            NSLayoutConstraint.activate([
                pill.leadingAnchor.constraint(equalTo: pillSlot.leadingAnchor),
                pill.topAnchor.constraint(equalTo: pillSlot.topAnchor),
                pill.widthAnchor.constraint(equalToConstant: pillWidth),
                pill.heightAnchor.constraint(equalToConstant: pillHeight),
            ])
        }

        // One-line summary: protection, last check, last alarm, alerts.
        var parts: [String] = []
        if engine.snoozed {
            parts.append(UICopy.Dashboard.pillSnoozed.capitalized)
        } else {
            parts.append(engine.armed ? "Protection on" : "Protection off")
        }
        if engine.lastCheckAt != "never", engine.lastResult != "—" {
            parts.append("Last check \(engine.lastCheckAt) (\(plainResultCaption(engine.lastResult)))")
        }
        if engine.lastAlarmAt != "never" {
            parts.append("Last alarm \(engine.lastAlarmAt)")
        }
        if Notifier.queuedCount > 0 {
            parts.append("Alerts: \(Notifier.queuedCount) saved to send again")
        } else if engine.settings.notifyMethods.isEmpty {
            parts.append("Alerts: not set up")
        }
        let summary = parts.joined(separator: " · ")
        summaryLabel.stringValue = summary
        summaryLabel.toolTip = summary
        A11y.label(summaryLabel, summary)

        // Diagnostics cards (brief §1: these numbers live in the Log now).
        let lastCheckValue = engine.lastCheckAt == "never" ? UICopy.EmptyStates.lastCheckNotYet : engine.lastCheckAt
        let lastCheckParts = [engine.lastResult == "—" ? nil : plainResultCaption(engine.lastResult),
                              engine.recentSummary.isEmpty ? nil : engine.recentSummary].compactMap { $0 }
        let lastCheckCaption: String? = lastCheckParts.isEmpty ? nil : lastCheckParts.joined(separator: " · ")
        lastCheckCard.update(title: UICopy.Dashboard.rowLastCheck, value: lastCheckValue,
                             caption: lastCheckCaption)

        let rssi = Int(engine.lastRSSI.trimmingCharacters(in: .whitespaces))
        signalCard.update(title: UICopy.Dashboard.rowSignal,
                          value: rssi.map { UICopy.Dashboard.signalValue("\($0)") } ?? "—",
                          caption: rssi.map { LogEventMapper.rssiBand($0) })

        let alarmValue = engine.lastAlarmAt == "never" ? UICopy.Dashboard.lastAlarmNone : engine.lastAlarmAt
        lastAlarmCard.update(title: UICopy.Dashboard.rowLastAlarm, value: alarmValue,
                             caption: engine.lastAlarmAt == "never" ? "No alarm yet" : "Most recent alarm episode")

        let queuedNow = Notifier.queuedCount
        alertsCard.update(title: UICopy.Dashboard.rowNotification, value: engine.notifyStatus,
                          caption: queuedNow > 0 ? "\(queuedNow) saved — will retry" : nil)
    }

    /// FOUND / NOT_FOUND / UNKNOWN → the dashboard's plain result words.
    private func plainResultCaption(_ raw: String) -> String {
        switch raw.uppercased() {
        case "FOUND": return UICopy.TestResults.phoneFound
        case "NOT_FOUND": return UICopy.TestResults.phoneDidNotAnswer
        case "UNKNOWN": return UICopy.TestResults.couldNotCheck
        default: return raw
        }
    }

    // MARK: Actions

    @objc private func refreshButtonClicked() { refresh(announce: true) }

    @objc private func filterChanged(_ sender: NSSegmentedControl) {
        let segment = sender.selectedSegment
        selectedCategory = segment == 0 ? nil : LogEventCategory.allCases[segment - 1]
        rebuildVisible()
        updateCounts()
        A11y.announce("\(visibleRows.count) events shown")
    }

    /// Read-only: selects the log file in Finder. Never opens for writing.
    @objc private func revealInFinder() {
        if FileManager.default.fileExists(atPath: logURL.path) {
            NSWorkspace.shared.activateFileViewerSelecting([logURL])
        } else {
            NSWorkspace.shared.open(logURL.deletingLastPathComponent())
        }
    }

    /// Copies the verbatim JSONL lines for the rows currently shown.
    @objc private func copyVisibleRaw() {
        guard !visibleRows.isEmpty else { return }
        let filterName = selectedCategory?.title ?? "All"
        let header = "# Lidvero log export — filter: \(filterName), window: last 2 MB (\(rows.count) events), generated \(DateFormatter.localizedString(from: Date(), dateStyle: .medium, timeStyle: .medium)), file: \(logURL.path)\n"
        let text = header + visibleRows.reversed().map(\.rawLine).joined(separator: "\n")
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        A11y.announce("Copied \(visibleRows.count) log lines.")
    }

    // MARK: Empty states
    //
    // UIInteraction.swift exists, so the generic empty state is delegated
    // to Interaction.emptyStateView (per task preference). If that file is
    // ever removed, restore a local implementation behind these wrappers.

    /// Empty state for "no events yet" (missing or empty log file).
    static func emptyLogView() -> NSView {
        emptyState(title: UICopy.EmptyStates.noEventsYet,
                   message: "Events will appear here after the first phone check.",
                   symbolName: "tray")
    }

    /// Generic centred empty state: symbol, title, one-line message.
    static func emptyState(title: String, message: String, symbolName: String) -> NSView {
        Interaction.emptyStateView(title: title, message: message, symbolName: symbolName)
    }
}

// MARK: - NSTableView data source / delegate

extension LogPanelWindowController: NSTableViewDataSource, NSTableViewDelegate {

    nonisolated func numberOfRows(in tableView: NSTableView) -> Int {
        MainActor.assumeIsolated { visibleRows.count }
    }

    nonisolated func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        MainActor.assumeIsolated {
            guard let item = visibleRows[safe: row] else { return nil }
            let isTime = tableColumn?.identifier.rawValue == "time"
            let cell = reusableCell(in: tableView, timeColumn: isTime)
            configure(cell: cell, with: item, timeColumn: isTime)
            return cell
        }
    }

    nonisolated func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        MainActor.assumeIsolated {
            guard let item = visibleRows[safe: row] else { return 36 }
            // Actual text-stack width: event column minus fixed time column
            // (92) and spacings — heights must match the laid-out cell (audit #19-1).
            let eventColWidth = tableView.column(withIdentifier: NSUserInterfaceItemIdentifier("event")) >= 0
                ? tableView.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("event"))?.width ?? 400
                : 400
            let availableWidth = max(120, eventColWidth - 92 - UITheme.spacingS * 3)
            let plainHeight = textHeight(item.plainText, font: UITheme.valueFont, width: availableWidth)
            let lineHeight = ("Ag" as NSString).size(withAttributes: [.font: UITheme.captionFont]).height
            let detailHeight = min(textHeight(item.detailText, font: UITheme.captionFont, width: availableWidth), lineHeight * 2 + UITheme.spacingXS)
            return max(36, ceil(plainHeight + detailHeight + UITheme.spacingS * 2 + UITheme.spacingXS))
        }
    }

    // MARK: Cells (one reusable container; subviews tagged 1/2/3)

    private func reusableCell(in tableView: NSTableView, timeColumn: Bool) -> NSView {
        let identifier = NSUserInterfaceItemIdentifier(timeColumn ? "timeCell" : "eventCell")
        if let reused = tableView.makeView(withIdentifier: identifier, owner: self) {
            return reused
        }
        let cell = NSView()
        cell.identifier = identifier
        cell.translatesAutoresizingMaskIntoConstraints = false

        let timeLabel = NSTextField(labelWithString: "")
        timeLabel.identifier = NSUserInterfaceItemIdentifier("timeLabel")
        timeLabel.font = NSFont.monospacedDigitSystemFont(ofSize: UITheme.captionFont.pointSize, weight: .regular)
        timeLabel.textColor = UITheme.secondaryLabel
        timeLabel.lineBreakMode = .byTruncatingMiddle
        timeLabel.translatesAutoresizingMaskIntoConstraints = false

        let plainLabel = NSTextField(wrappingLabelWithString: "")
        plainLabel.identifier = NSUserInterfaceItemIdentifier("plainLabel")
        plainLabel.font = UITheme.valueFont
        plainLabel.textColor = UITheme.labelColor
        plainLabel.lineBreakMode = .byWordWrapping
        plainLabel.translatesAutoresizingMaskIntoConstraints = false

        let detailLabel = NSTextField(wrappingLabelWithString: "")
        detailLabel.identifier = NSUserInterfaceItemIdentifier("detailLabel")
        detailLabel.font = UITheme.captionFont
        detailLabel.textColor = UITheme.secondaryLabel
        detailLabel.lineBreakMode = .byWordWrapping
        detailLabel.maximumNumberOfLines = 2
        detailLabel.translatesAutoresizingMaskIntoConstraints = false

        // Direct constraints instead of a nested NSStackView: inside a
        // reused table cell the stack's labels drew with descender glyphs
        // overlapping the following letter (a/g/p cases, both bitmap and
        // composited captures) — direct pins render cleanly.
        cell.addSubview(timeLabel)
        cell.addSubview(plainLabel)
        cell.addSubview(detailLabel)
        // C2: the plain NSView cell must itself be an AX element or
        // VoiceOver may never land on the row (sublabels are excluded;
        // the cell speaks the composed label once, like StateCardView).
        A11y.role(cell, .staticText)
        NSLayoutConstraint.activate([
            timeLabel.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: UITheme.spacingS),
            timeLabel.topAnchor.constraint(equalTo: cell.topAnchor, constant: UITheme.spacingS),
            timeLabel.widthAnchor.constraint(equalToConstant: 84),

            plainLabel.leadingAnchor.constraint(equalTo: timeLabel.trailingAnchor, constant: UITheme.spacingS),
            plainLabel.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -UITheme.spacingS),
            plainLabel.topAnchor.constraint(equalTo: cell.topAnchor, constant: UITheme.spacingS),

            detailLabel.leadingAnchor.constraint(equalTo: plainLabel.leadingAnchor),
            detailLabel.trailingAnchor.constraint(equalTo: plainLabel.trailingAnchor),
            detailLabel.topAnchor.constraint(equalTo: plainLabel.bottomAnchor, constant: UITheme.spacingXS),
            detailLabel.bottomAnchor.constraint(lessThanOrEqualTo: cell.bottomAnchor, constant: -UITheme.spacingS),
        ])
        return cell
    }

    private func configure(cell: NSView, with item: LogEventRow, timeColumn: Bool) {
        guard let timeLabel = cell.subviews.first(where: { $0.identifier?.rawValue == "timeLabel" }) as? NSTextField,
              let plainLabel = cell.subviews.first(where: { $0.identifier?.rawValue == "plainLabel" }) as? NSTextField,
              let detailLabel = cell.subviews.first(where: { $0.identifier?.rawValue == "detailLabel" }) as? NSTextField else { return }

        // Fonts re-applied per configure (cells are reused; theme fonts
        // are computed, so this is the live text-size path for cells).
        timeLabel.font = NSFont.monospacedDigitSystemFont(ofSize: UITheme.captionFont.pointSize, weight: .regular)
        plainLabel.font = UITheme.valueFont
        detailLabel.font = UITheme.captionFont

        if timeColumn {
            timeLabel.stringValue = item.timeText
            plainLabel.stringValue = ""
            detailLabel.stringValue = ""
        } else {
            timeLabel.stringValue = ""
            plainLabel.stringValue = item.plainText
            detailLabel.stringValue = item.detailText
        }
        // One spoken label per row on the cell only; sublabels excluded
        // so VoiceOver reads each row once (audit #19-7).
        // Time column speaks only the time; event column the sentence —
        // each row read once across both cells (audit #29).
        // A11y.role makes the cell an element (C2); set in both creation
        // (reusableCell) and here so reused cells can never lose it.
        let spoken = timeColumn ? item.accessibilityTime : "\(item.plainText). \(item.detailText)"
        A11y.role(cell, .staticText)
        A11y.label(cell, spoken)
        timeLabel.setAccessibilityElement(false)
        plainLabel.setAccessibilityElement(false)
        detailLabel.setAccessibilityElement(false)
        cell.toolTip = item.detailText
    }

    private func textHeight(_ text: String, font: NSFont, width: CGFloat) -> CGFloat {
        let rect = (text as NSString).boundingRect(
            with: NSSize(width: max(10, width - UITheme.spacingS * 3), height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font])
        return ceil(rect.height)
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
