import Foundation
import Security

// MARK: - Settings (UserDefaults) + secrets (Keychain)

enum AlarmMode: String, CaseIterable {
    case chimeOnly = "Chime only (test week)"
    case siren = "Siren enabled"
}

enum NotifyMethod: String, CaseIterable {
    case none = "None"
    case ntfy = "ntfy web push"
    case smtp = "Email (Gmail SMTP)"
    case telegram = "Telegram bot"
}

struct BATSettings {
    /// Explicit app suite (was .standard). All settings + the notify queue live here.
    // Test/chaos isolation override (unset in production): BAT_DEFAULTS_SUITE
    // redirects the suite; $HOME does NOT (cfprefsd ignores it).
    static var suiteName: String {
#if DEBUG
        ProcessInfo.processInfo.environment["BAT_DEFAULTS_SUITE"] ?? "com.bat.app"
#else
        "com.bat.app" // env overrides are DEBUG-only: release must never silently redirect state
#endif
    }
    static var store: UserDefaults {
        _ = migrateOnce
        return UserDefaults(suiteName: suiteName) ?? .standard
    }
    // One-time copy-if-absent migration from the legacy Sentinel suite (literal must stay).
    // Copy-not-delete: the legacy suite is left intact.
    private static let migrateOnce: Void = migrateIfNeeded()
    private static func migrateIfNeeded() {
#if DEBUG
        if ProcessInfo.processInfo.environment["BAT_DEFAULTS_SUITE"] != nil { return } // isolated test suite: never migrate real legacy data in
#endif
        let newDefaults = UserDefaults(suiteName: suiteName) ?? .standard
        guard !newDefaults.bool(forKey: "__batMigratedStage2") else { return }
        if let legacy = UserDefaults(suiteName: "com.sentinel.app") {
            for key in ["phoneAddress", "retries", "pageTimeout", "warningSeconds", "alarmSeconds", "batteryFloor", "alarmMode", "unknownSirens", "checkOnLidOpen", "notifyMethod", "ntfyServer", "smtpUser", "smtpTo", "smtpHost", "smtpPort", "telegramChatID", "recordingEnabled", "recordingMinutes", "customSirenPath", "pendingNotify"] {
                if newDefaults.object(forKey: key) == nil, let value = legacy.object(forKey: key) {
                    newDefaults.set(value, forKey: key)
                }
            }
        }
        newDefaults.set(true, forKey: "__batMigratedStage2")
    }

    private var d: UserDefaults { Self.store }

    var phoneAddress: String { get { d.string(forKey: "phoneAddress") ?? "" } set { d.set(newValue, forKey: "phoneAddress") } }
    var retries: Int { get { guard d.object(forKey: "retries") != nil else { return 3 }; return min(5, max(1, d.integer(forKey: "retries"))) } set { d.set(min(5, max(1, newValue)), forKey: "retries") } }
    var pageTimeoutSeconds: Int { get { guard d.object(forKey: "pageTimeout") != nil else { return 5 }; return min(10, max(1, d.integer(forKey: "pageTimeout"))) } set { d.set(min(10, max(1, newValue)), forKey: "pageTimeout") } }
    var warningSeconds: Int { get { guard d.object(forKey: "warningSeconds") != nil else { return 10 }; return min(300, max(0, d.integer(forKey: "warningSeconds"))) } set { d.set(min(300, max(0, newValue)), forKey: "warningSeconds") } }
    var alarmSeconds: Int { get { guard d.object(forKey: "alarmSeconds") != nil else { return 180 }; return min(3600, max(0, d.integer(forKey: "alarmSeconds"))) } set { d.set(min(3600, max(0, newValue)), forKey: "alarmSeconds") } }
    var batteryFloorPercent: Int { get { guard d.object(forKey: "batteryFloor") != nil else { return 10 }; return min(100, max(0, d.integer(forKey: "batteryFloor"))) } set { d.set(min(100, max(0, newValue)), forKey: "batteryFloor") } }

    var alarmModeRaw: String { get { d.string(forKey: "alarmMode") ?? AlarmMode.chimeOnly.rawValue } set { d.set(newValue, forKey: "alarmMode") } }
    var unknownSirens: Bool { get { d.bool(forKey: "unknownSirens") } set { d.set(newValue, forKey: "unknownSirens") } }
    var checkOnLidOpen: Bool { get { d.bool(forKey: "checkOnLidOpen") } set { d.set(newValue, forKey: "checkOnLidOpen") } }

    var notifyMethodRaw: String { get { d.string(forKey: "notifyMethod") ?? NotifyMethod.none.rawValue } set { d.set(newValue, forKey: "notifyMethod") } }
    var ntfyTopic: String {
        get {
            if let stored = Keychain.ntfyTopic(), !stored.isEmpty { return stored }
            // One-time migration into Keychain. Sources, in order: current-suite
            // defaults, then the legacy suite (read-only there: copy-not-delete,
            // the legacy value is intentionally left intact).
            let candidate = d.string(forKey: "ntfyTopic") ?? ""
            let source = !candidate.isEmpty ? candidate : (UserDefaults(suiteName: "com.sentinel.app")?.string(forKey: "ntfyTopic") ?? "")
            guard !source.isEmpty else { return "" }
            if Keychain.setNtfyTopic(source) {
                d.removeObject(forKey: "ntfyTopic") // secret now lives only in Keychain
                return source
            }
            EventLog.log(event: "ntfy_topic_migration_failed", fields: ["source": !candidate.isEmpty ? "defaults" : "legacy"])
            return source // leave defaults untouched; the topic keeps working and migration retries next read
        }
        set {
            // Empty is a NO-OP, not a delete: the settings UI writes blank to
            // mean "keep current topic". Deletion path is Keychain.setNtfyTopic("").
            guard !newValue.isEmpty else { return }
            _ = Keychain.setNtfyTopic(newValue) // ignore result; never mirror the secret into defaults
        }
    }
    var ntfyServer: String { get { d.string(forKey: "ntfyServer") ?? "https://ntfy.sh" } set { d.set(newValue, forKey: "ntfyServer") } }
    var smtpUser: String { get { d.string(forKey: "smtpUser") ?? "" } set { d.set(newValue, forKey: "smtpUser") } }
    var smtpTo: String { get { d.string(forKey: "smtpTo") ?? "" } set { d.set(newValue, forKey: "smtpTo") } }
    var smtpHost: String { get { d.string(forKey: "smtpHost") ?? "smtp.gmail.com" } set { d.set(newValue, forKey: "smtpHost") } }
    var smtpPort: Int { get { guard d.object(forKey: "smtpPort") != nil else { return 465 }; return min(65535, max(1, d.integer(forKey: "smtpPort"))) } set { d.set(min(65535, max(1, newValue)), forKey: "smtpPort") } }
    var telegramChatID: String { get { d.string(forKey: "telegramChatID") ?? "" } set { d.set(newValue, forKey: "telegramChatID") } }
    var recordingEnabled: Bool { get { d.bool(forKey: "recordingEnabled") } set { d.set(newValue, forKey: "recordingEnabled") } }
    var recordingMinutes: Int { get { let v = d.integer(forKey: "recordingMinutes"); return [1, 2, 3, 5, 10].contains(v) ? v : 3 } set { d.set(newValue <= 1 ? 1 : newValue <= 2 ? 2 : newValue <= 3 ? 3 : newValue <= 5 ? 5 : 10, forKey: "recordingMinutes") } }
    var customSirenPath: String { get { d.string(forKey: "customSirenPath") ?? "" } set { d.set(newValue, forKey: "customSirenPath") } }

    var snoozedUntil: Date? { get { guard d.object(forKey: "snoozedUntil") != nil else { return nil }; return Date(timeIntervalSinceReferenceDate: d.double(forKey: "snoozedUntil")) } set { if let newValue { d.set(newValue.timeIntervalSinceReferenceDate, forKey: "snoozedUntil") } else { d.removeObject(forKey: "snoozedUntil") } } }
    var lastNotifyTestAt: Date? { get { guard d.object(forKey: "lastNotifyTestAt") != nil else { return nil }; return Date(timeIntervalSinceReferenceDate: d.double(forKey: "lastNotifyTestAt")) } set { if let newValue { d.set(newValue.timeIntervalSinceReferenceDate, forKey: "lastNotifyTestAt") } else { d.removeObject(forKey: "lastNotifyTestAt") } } }
    var idleGuardMinutes: Int { get { guard d.object(forKey: "idleGuardMinutes") != nil else { return 5 }; return min(60, max(0, d.integer(forKey: "idleGuardMinutes"))) } set { d.set(min(60, max(0, newValue)), forKey: "idleGuardMinutes") } }
    var confirmBeforeSiren: Bool { get { d.object(forKey: "confirmBeforeSiren") != nil ? d.bool(forKey: "confirmBeforeSiren") : true } set { d.set(newValue, forKey: "confirmBeforeSiren") } }
    var checkOnPowerDisconnect: Bool { get { d.object(forKey: "checkOnPowerDisconnect") != nil ? d.bool(forKey: "checkOnPowerDisconnect") : true } set { d.set(newValue, forKey: "checkOnPowerDisconnect") } }

    var alarmMode: AlarmMode { AlarmMode(rawValue: alarmModeRaw) ?? .chimeOnly }
    var notifyMethod: NotifyMethod { NotifyMethod(rawValue: notifyMethodRaw) ?? .none }

    var pageTimeoutSlots: UInt16 { let v = Int64(pageTimeoutSeconds) * 8000 / 5; return UInt16(min(Int64(UInt16.max), max(1, v))) } // 0.625 ms slots per spec §3
}

// Keychain helpers for the SMTP app password.
enum Keychain {
    static let service = "com.bat.app"
    // DO NOT rename this literal: legacy Keychain service for pre-BAT installs.
    // A later stage-2 rename must never touch it (read fallback + copy only).
    static let legacyService = "com.sentinel.app"
    static let account = "smtp-app-password"
    static let telegramAccount = "telegram-bot-token"
    static let ntfyTopicAccount = "ntfy-topic"

    @discardableResult
    static func setPassword(_ value: String) -> Bool {
        setValue(value, account: account)
    }

    static func password() -> String? {
        if let value = fetch(service: service, account: account) { return value }
        guard let legacy = fetch(service: legacyService, account: account) else { return nil }
        _ = setPassword(legacy) // best-effort copy to the new service; ignore failure
        return legacy
    }

    static func telegramToken() -> String? {
        fetch(service: service, account: telegramAccount)
    }

    @discardableResult
    static func setTelegramToken(_ value: String) -> Bool {
        if value.isEmpty {
            let base: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: telegramAccount,
            ]
            _ = SecItemDelete(base as CFDictionary)
            return true
        }
        return setValue(value, account: telegramAccount)
    }

    static func ntfyTopic() -> String? {
        fetch(service: service, account: ntfyTopicAccount)
    }

    @discardableResult
    static func setNtfyTopic(_ value: String) -> Bool {
        if value.isEmpty {
            let base: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: ntfyTopicAccount,
            ]
            _ = SecItemDelete(base as CFDictionary)
            return true
        }
        return setValue(value, account: ntfyTopicAccount)
    }

    @discardableResult
    private static func setValue(_ value: String, account: String) -> Bool {
        let data = Data(value.utf8)
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        // Update in place so the old secret survives until a write succeeds.
        let update: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecAttrSynchronizable as String: false,
        ]
        let updStatus = SecItemUpdate(base as CFDictionary, update as CFDictionary)
        if updStatus == errSecSuccess { return true }
        if updStatus != errSecItemNotFound {
            EventLog.log(event: "keychain_update_failed", fields: ["status": Int(updStatus)])
        }
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        add[kSecAttrSynchronizable as String] = false
        let addStatus = SecItemAdd(add as CFDictionary, nil)
        if addStatus != errSecSuccess {
            EventLog.log(event: "keychain_add_failed", fields: ["status": Int(addStatus)])
            return false
        }
        return true
    }

    private static func fetch(service: String, account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

// MARK: - JSON Lines event log

enum EventLog {
    private static let lock = NSLock()
    private static let maxBytes: UInt64 = 5 * 1024 * 1024
    static var fileURL: URL {
#if DEBUG
        if let dirPath = ProcessInfo.processInfo.environment["BAT_LOG_DIR"] {
            let dir = URL(fileURLWithPath: dirPath)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            return dir.appendingPathComponent("events.jsonl")
        }
#endif
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        let dir = library.appendingPathComponent("Logs/BAT", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let bat = dir.appendingPathComponent("events.jsonl")
        // One-time move of the legacy Sentinel log (best-effort, never blocks).
        let legacy = library.appendingPathComponent("Logs/Sentinel/events.jsonl")
        if FileManager.default.fileExists(atPath: legacy.path), !FileManager.default.fileExists(atPath: bat.path) {
            try? FileManager.default.moveItem(at: legacy, to: bat)
        }
        return bat
    }

    static func log(checkID: String? = nil, event: String, fields: [String: Any] = [:]) {
        var row: [String: Any] = [
            "ts": ISO8601DateFormatter().string(from: Date()),
            "event": event,
        ]
        if let checkID { row["check"] = checkID }
        row.merge(fields) { _, new in new }
        guard let data = try? JSONSerialization.data(withJSONObject: row),
              var line = String(data: data, encoding: .utf8) else { return }
        line += "\n"
        lock.lock(); defer { lock.unlock() }
        let url = fileURL
        let fm = FileManager.default
        if let size = try? fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber, size.uint64Value >= maxBytes {
            let backup = url.appendingPathExtension("1")
            try? fm.removeItem(at: backup)
            try? fm.moveItem(at: url, to: backup)
        }
        if !fm.fileExists(atPath: url.path) {
            _ = fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        // O_APPEND: kernel positions at EOF per write, so concurrent processes
        // cannot splice each other's line heads (chaos T4). Single write call
        // for the whole line; loop only absorbs partial writes.
        let fd = Darwin.open(url.path, Darwin.O_WRONLY | Darwin.O_CREAT | Darwin.O_APPEND, 0o600)
        guard fd >= 0 else { return }
        defer { Darwin.close(fd) }
        let bytes = [UInt8](Data(line.utf8))
        var written = 0
        while written < bytes.count {
            let n = bytes.withUnsafeBufferPointer { Darwin.write(fd, UnsafeRawPointer($0.baseAddress!.advanced(by: written)), bytes.count - written) }
            if n <= 0 { break }
            written += n
        }
    }

    static func recentLines(limit: Int = 200) -> [String] {
        let url = fileURL
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        let tailBytes: UInt64 = 256 * 1024
        let size = (try? handle.seekToEnd()) ?? 0
        if size > tailBytes { try? handle.seek(toOffset: size - tailBytes) }
        guard let data = try? handle.readToEnd() else { return [] }
        let text = String(decoding: data, as: UTF8.self)
        return Array(text.split(separator: "\n").suffix(limit)).map(String.init)
    }

    static func checkResults(limit: Int = 10) -> [(ts: String, result: String)] {
        var out: [(ts: String, result: String)] = []
        for line in recentLines(limit: 400) {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  (obj["event"] as? String) == "check_result",
                  let ts = obj["ts"] as? String,
                  let result = obj["result"] as? String else { continue }
            out.append((ts: ts, result: result))
        }
        return Array(out.suffix(max(0, limit)))
    }
}

// MARK: - Small process helper

enum Shell {
    @discardableResult
    static func runAsync(_ path: String, _ args: [String]) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.terminationHandler = { proc in
            if proc.terminationStatus != 0 {
                EventLog.log(event: "shell_exit_nonzero", fields: ["path": path, "status": Int(proc.terminationStatus)])
            }
        }
        do {
            try p.run()
            return true
        } catch {
            EventLog.log(event: "shell_run_failed", fields: ["path": path])
            return false
        }
    }
    @discardableResult
    static func run(_ path: String, _ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        do {
            try p.run()
        } catch {
            EventLog.log(event: "shell_run_failed", fields: ["path": path])
            return -1
        }
        p.waitUntilExit()
        return p.terminationStatus
    }
    static func output(_ path: String, _ args: [String]) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        do {
            try p.run()
        } catch {
            EventLog.log(event: "shell_run_failed", fields: ["path": path])
            return ""
        }
        // Read before waitUntilExit so a chatty child cannot deadlock on a full pipe.
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(data: data, encoding: .utf8) ?? ""
    }
}
