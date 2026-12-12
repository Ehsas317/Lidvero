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
}

struct SentinelSettings {
    private var d: UserDefaults { .standard }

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
    var ntfyTopic: String { get { d.string(forKey: "ntfyTopic") ?? "" } set { d.set(newValue, forKey: "ntfyTopic") } }
    var ntfyServer: String { get { d.string(forKey: "ntfyServer") ?? "https://ntfy.sh" } set { d.set(newValue, forKey: "ntfyServer") } }
    var smtpUser: String { get { d.string(forKey: "smtpUser") ?? "" } set { d.set(newValue, forKey: "smtpUser") } }
    var smtpTo: String { get { d.string(forKey: "smtpTo") ?? "" } set { d.set(newValue, forKey: "smtpTo") } }
    var smtpHost: String { get { d.string(forKey: "smtpHost") ?? "smtp.gmail.com" } set { d.set(newValue, forKey: "smtpHost") } }
    var smtpPort: Int { get { guard d.object(forKey: "smtpPort") != nil else { return 465 }; return min(65535, max(1, d.integer(forKey: "smtpPort"))) } set { d.set(min(65535, max(1, newValue)), forKey: "smtpPort") } }

    var alarmMode: AlarmMode { AlarmMode(rawValue: alarmModeRaw) ?? .chimeOnly }
    var notifyMethod: NotifyMethod { NotifyMethod(rawValue: notifyMethodRaw) ?? .none }

    var pageTimeoutSlots: UInt16 { let v = Int64(pageTimeoutSeconds) * 8000 / 5; return UInt16(min(Int64(UInt16.max), max(1, v))) } // 0.625 ms slots per spec §3
}

// Keychain helpers for the SMTP app password.
enum Keychain {
    static let service = "com.sentinel.app"
    static let account = "smtp-app-password"

    @discardableResult
    static func setPassword(_ value: String) -> Bool {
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

    static func password() -> String? {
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
        let dir = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/Sentinel", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return dir.appendingPathComponent("events.jsonl")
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
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))
        } else {
            try? line.write(to: url, atomically: true, encoding: .utf8)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }

    static func recentLines(limit: Int = 200) -> [String] {
        let url = fileURL
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        let tailBytes: UInt64 = 256 * 1024
        let size = (try? handle.seekToEnd()) ?? 0
        if size > tailBytes { try? handle.seek(toOffset: size - tailBytes) }
        guard let data = try? handle.readToEnd(), let text = String(data: data, encoding: .utf8) else { return [] }
        return Array(text.split(separator: "\n").suffix(limit)).map(String.init)
    }
}

// MARK: - Small process helper

enum Shell {
    @discardableResult
    static func runAsync(_ path: String, _ args: [String]) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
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
        try? p.run()
        p.waitUntilExit()
        return p.terminationStatus
    }
    static func output(_ path: String, _ args: [String]) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        try? p.run()
        p.waitUntilExit()
        return String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    }
}
