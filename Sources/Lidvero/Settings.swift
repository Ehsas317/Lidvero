import Foundation
import Security

// MARK: - Settings (UserDefaults) + secrets (Keychain)

enum AlarmMode: String, CaseIterable {
    case chimeOnly = "Chime only (test week)"
    case siren = "Siren enabled"
}

// rawValues are persisted (notifyMethod + notifyMethods + queued payloads) — never rename, and never add a comma.
enum NotifyMethod: String, CaseIterable {
    case none = "None"
    case ntfy = "ntfy web push"
    case smtp = "Email (Gmail SMTP)"
    case telegram = "Telegram bot"
}

/// Per-signal switches for the optional Mac-signal watches.
/// Noisy/new sensors default OFF; the shipped Wave-A/B watches stay ON
/// so enabling a new sensor can never silently disable an existing one.
enum SensorSignal: String, CaseIterable {
    case motion = "motion"      // CMA core-motion activity
    case imu = "imu"            // accelerometer + gyroscope
    case light = "light"        // ambient light sensor
    case camera = "camera"      // CMIO camera in use
    case microphone = "microphone" // CMIO microphone in use
    case remoteSession = "remoteSession" // utmpx remote-login watch
    case diskAttach = "diskAttach"       // DiskArbitration attach watch
}

struct LidveroSettings {
    /// Explicit app suite (was .standard). All settings + the notify queue live here.
    // Test/chaos isolation override (unset in production): LIDVERO_DEFAULTS_SUITE
    // redirects the suite; $HOME does NOT (cfprefsd ignores it). The pre-rename
    // LIDVERO_DEFAULTS_SUITE name is still honored as an alias so existing chaos
    // harnesses keep working unchanged.
    // forcedSuiteName (selftest only) outranks even the DEBUG env override, so
    // `Lidvero selftest` can never write the owner's real suite in any build.
    static var forcedSuiteName: String?
    /// DEBUG suite-selector env (primary + legacy alias), nil when unset.
    static var envSuiteOverride: String? {
        ProcessInfo.processInfo.environment["LIDVERO_DEFAULTS_SUITE"]
            ?? ProcessInfo.processInfo.environment["LIDVERO_DEFAULTS_SUITE"]
    }
    static var suiteName: String {
        var raw: String?
        if let forcedSuiteName { raw = forcedSuiteName }
        else {
            #if DEBUG
            raw = envSuiteOverride
            #endif
        }
        // Empty/whitespace names black-hole into an orphan domain: default.
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "com.lidvero.app" : trimmed // env overrides DEBUG-only (release never redirects)
    }
    /// Resolved once: per-access suite creation + fallback logging on the
    /// poll path was wasteful and noisy (audit F8).
    private static let resolvedStore: UserDefaults = {
        _ = migrateOnce
        if let suite = UserDefaults(suiteName: suiteName) { return suite }
        EventLog.log(event: "defaults_suite_fallback_standard", fields: ["suite": suiteName])
        return .standard
    }()
    static var store: UserDefaults { resolvedStore }
    // One-time copy-if-absent migration from the legacy suites (literals must
    // stay). Copy-not-delete: the legacy suites are left intact. Priority:
    // pre-rename com.lidvero.app first (most recent state), then the older
    // com.sentinel.app chain fills only keys still absent.
    private static let migrateOnce: Void = migrateIfNeeded()
    private static func migrateIfNeeded() {
        if forcedSuiteName != nil { return } // selftest suite: start clean, never migrate real legacy data in
#if DEBUG
        if envSuiteOverride != nil { return } // isolated test suite: never migrate real legacy data in
#endif
        let newDefaults = UserDefaults(suiteName: suiteName) ?? .standard
        let alreadyMigrated = newDefaults.bool(forKey: "__lidveroMigrated")
        // Full copy-if-absent (every key in the legacy domains, not an explicit
        // list) so keys added after the old stage-2 list — telegram offsets,
        // keychain gen/present flags, motion prefs — survive the rename.
        // Idempotent: re-running also picks up keys a partial first run missed.
        for legacyName in ["com.lidvero.app", "com.sentinel.app"] where legacyName != suiteName {
            guard let legacy = UserDefaults(suiteName: legacyName) else { continue }
            for (key, value) in legacy.dictionaryRepresentation() {
                if key.hasPrefix("__lidveroMigrated") || key == "__lidveroMigrated" { continue }
                // Volatile keys must not resurrect after intentional clearing (audit F6):
                // after the first migration they are never recopied.
                if alreadyMigrated, ["snoozedUntil", "lastNotifyTestAt", "pendingNotify"].contains(key) { continue }
                if newDefaults.object(forKey: key) == nil,
                   value is String || value is NSNumber || value is Data || value is [Any] || value is [String: Any] {
                    newDefaults.set(value, forKey: key)
                }
            }
        }
        newDefaults.set(true, forKey: "__lidveroMigrated")
        newDefaults.set(true, forKey: "__lidveroMigratedStage2") // downgrade compat: pre-rename builds read this flag in their own suite only; harmless here
    }

    private var d: UserDefaults { Self.store }

    var phoneAddress: String { get { d.string(forKey: "phoneAddress") ?? "" } set { d.set(newValue, forKey: "phoneAddress") } }
    /// Typed numeric read (audit fuzz #1): only genuine finite NSNumbers
    /// count; junk/array/bool/NaN yields the absent-default and is cleared,
    /// never coerced to a range bound.
    private func typedInt(_ key: String, default value: Int, range: ClosedRange<Int>) -> Int {
        guard let obj = d.object(forKey: key) else { return value }
        guard let num = obj as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID(), num.doubleValue.isFinite else {
            d.removeObject(forKey: key); return value
        }
        return min(range.upperBound, max(range.lowerBound, Int(num.int64Value)))
    }

    /// Typed bool read (audit fuzz #2): only CFBoolean counts.
    private func typedBool(_ key: String, default value: Bool) -> Bool {
        guard let obj = d.object(forKey: key) else { return value }
        if let num = obj as? NSNumber, CFGetTypeID(num) == CFBooleanGetTypeID() { return num.boolValue }
        d.removeObject(forKey: key); return value
    }

    var retries: Int { get { typedInt("retries", default: 3, range: 1...5) } set { d.set(min(5, max(1, newValue)), forKey: "retries") } }
    var pageTimeoutSeconds: Int { get { typedInt("pageTimeout", default: 5, range: 1...10) } set { d.set(min(10, max(1, newValue)), forKey: "pageTimeout") } }
    var warningSeconds: Int { get { typedInt("warningSeconds", default: 0, range: 0...300) } set { d.set(min(300, max(0, newValue)), forKey: "warningSeconds") } }
    var alarmSeconds: Int { get { typedInt("alarmSeconds", default: 180, range: 0...3600) } set { d.set(min(3600, max(0, newValue)), forKey: "alarmSeconds") } }
    var batteryFloorPercent: Int { get { typedInt("batteryFloor", default: 10, range: 0...100) } set { d.set(min(100, max(0, newValue)), forKey: "batteryFloor") } }

    var alarmModeRaw: String { get { d.string(forKey: "alarmMode") ?? AlarmMode.chimeOnly.rawValue } set { d.set(newValue, forKey: "alarmMode") } }
    var checkOnLidOpen: Bool { get { typedBool("checkOnLidOpen", default: false) } set { d.set(newValue, forKey: "checkOnLidOpen") } }
    /// Quiet menu bar: icon only, no status word (a11y label/tooltip unchanged).
    var quietMenuBar: Bool { get { typedBool("quietMenuBar", default: false) } set { d.set(newValue, forKey: "quietMenuBar") } }
    /// Picked lid-close angle in degrees (0 = only fully shut counts, the
    /// binary behavior). Above 0, the lid angle falling through this value
    /// is a close attempt for checks and the siren rule. Watched only
    /// while armed and not snoozed (see Engine.reconcileAngleTimer).
    var lidCloseAngleDegrees: Int { get { typedInt("lidCloseAngleDegrees", default: 0, range: 0...90) } set { d.set(min(90, max(0, newValue)), forKey: "lidCloseAngleDegrees") } }
    /// Minutes of stand-down after the owner unlocks (0 = off). Lets the
    /// owner fetch the phone / move the Mac without a siren (2026-12-13).
    var unlockPauseMinutes: Int { get { typedInt("unlockPauseMinutes", default: 5, range: 0...60) } set { d.set(min(60, max(0, newValue)), forKey: "unlockPauseMinutes") } }

    // Compat shim (legacy single-method key): the setter also syncs "notifyMethods"
    // (single-element set, or "" for none) so pre-multi callers/tests keep working
    // even after the multi key exists. Prefer notifyMethodsRaw for new code.
    var notifyMethodRaw: String {
        get { d.string(forKey: "notifyMethod") ?? NotifyMethod.none.rawValue }
        set {
            d.set(newValue, forKey: "notifyMethod")
            if let method = NotifyMethod(rawValue: newValue), method != .none {
                d.set(method.rawValue, forKey: "notifyMethods")
            } else {
                d.set("", forKey: "notifyMethods")
            }
        }
    }
    // Multi-method set: comma-joined rawValues ("notifyMethods" key). Getter falls
    // back to the legacy single key when the multi key is absent (pre-multi installs).
    // Setter normalizes to canonical allCases order and dual-writes the legacy key
    // (first enabled, or "None") for downgrade safety. Empty is stored as "", never
    // removed — removal would resurrect the legacy fallback.
    var notifyMethodsRaw: String {
        get {
            // Non-string/empty multi value must not mask a valid legacy key (audit F4).
            if let multi = d.string(forKey: "notifyMethods"), !multi.isEmpty { return multi }
            if let legacy = d.string(forKey: "notifyMethod"), legacy != NotifyMethod.none.rawValue { return legacy }
            return ""
        }
        set {
            let canonical = Self.parseNotifyMethods(newValue)
            d.set(canonical.map(\.rawValue).joined(separator: ","), forKey: "notifyMethods")
            d.set(canonical.first?.rawValue ?? NotifyMethod.none.rawValue, forKey: "notifyMethod")
        }
    }
    var notifyMethods: [NotifyMethod] {
        get { Self.parseNotifyMethods(notifyMethodsRaw) }
        set { notifyMethodsRaw = newValue.map(\.rawValue).joined(separator: ",") }
    }
    /// Single source of truth for the sender/UI: every active channel, canonical order.
    var activeNotifyMethods: [NotifyMethod] {
        get { notifyMethods }
        set { notifyMethods = newValue }
    }
    var hasAnyNotifyMethod: Bool { !notifyMethods.isEmpty }
    static func parseNotifyMethods(_ raw: String) -> [NotifyMethod] {
        var parsed: [NotifyMethod] = []
        for part in raw.split(separator: ",") {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            guard let method = NotifyMethod(rawValue: trimmed), method != .none, !parsed.contains(method) else { continue }
            parsed.append(method)
        }
        return NotifyMethod.allCases.filter { parsed.contains($0) }
    }
    private static var lastNtfyMigrationAttempt = Date.distantPast

    var ntfyTopic: String {
        get {
            // Test isolation (chaos F7): never touch the real Keychain or
            // purge defaults outside the owner's suite — mirrors
            // migrateIfNeeded's guards. Forced suite = selftest.
            if LidveroSettings.forcedSuiteName != nil { return d.string(forKey: "ntfyTopic") ?? "" }
            #if DEBUG
            if LidveroSettings.envSuiteOverride != nil { return d.string(forKey: "ntfyTopic") ?? "" }
            #endif
            if let stored = Keychain.ntfyTopic(), !stored.isEmpty { return stored }
            // One-time migration into Keychain. Sources, in order: current-suite
            // defaults, then the pre-rename suite, then the legacy suite
            // (read-only there: copy-not-delete, the legacy value is left intact).
            let candidate = d.string(forKey: "ntfyTopic") ?? ""
            let source = !candidate.isEmpty ? candidate
                : (UserDefaults(suiteName: "com.lidvero.app")?.string(forKey: "ntfyTopic")
                    ?? UserDefaults(suiteName: "com.sentinel.app")?.string(forKey: "ntfyTopic") ?? "")
            guard !source.isEmpty else { return "" }
            // Negative-cache attempts (audit F3): a failing migration must
            // not retry SecItem write + logs on every read.
            if Date().timeIntervalSince(Self.lastNtfyMigrationAttempt) < 300 { return source }
            Self.lastNtfyMigrationAttempt = Date()
            if Keychain.setNtfyTopic(source) {
                d.removeObject(forKey: "ntfyTopic") // secret now lives only in Keychain
                UserDefaults(suiteName: "com.lidvero.app")?.removeObject(forKey: "ntfyTopic") // purge pre-rename defaults copy too
                UserDefaults(suiteName: "com.sentinel.app")?.removeObject(forKey: "ntfyTopic") // purge legacy copy too (audit M2)
                return Keychain.ntfyTopic() ?? source // verify-back: rotation may have won the race (audit F2)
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
    var smtpPort: Int { get { typedInt("smtpPort", default: 465, range: 1...65535) } set { d.set(min(65535, max(1, newValue)), forKey: "smtpPort") } }
    var telegramChatID: String { get { d.string(forKey: "telegramChatID") ?? "" } set { d.set(newValue, forKey: "telegramChatID") } }
    var recordingEnabled: Bool { get { typedBool("recordingEnabled", default: false) } set { d.set(newValue, forKey: "recordingEnabled") } }
    /// Single bucket rule for getter+setter (audit F7): nearest allowed
    /// value, ties down; corrupt reads fall to the 3-minute default.
    static func recordingMinutesBucket(_ v: Int) -> Int {
        // Clamp before abs(): stored Int.min-adjacent garbage trapped the
        // subtraction (chaos F1, SIGTRAP in Settings/recorder paths).
        let clamped = min(10, max(0, v))
        let allowed = [1, 2, 3, 5, 10]
        return allowed.min(by: { a, b in
            let da = abs(clamped - a), db = abs(clamped - b)
            return da != db ? da < db : a < b
        }) ?? 3
    }
    var recordingMinutes: Int {
        get {
            guard let obj = d.object(forKey: "recordingMinutes"),
                  let num = obj as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID(), num.doubleValue.isFinite else { return 3 }
            return Self.recordingMinutesBucket(Int(num.int64Value))
        }
        set { d.set(Self.recordingMinutesBucket(newValue), forKey: "recordingMinutes") }
    }
    var customSirenPath: String { get { d.string(forKey: "customSirenPath") ?? "" } set { d.set(newValue, forKey: "customSirenPath") } }

    var snoozedUntil: Date? {
        get {
            guard d.object(forKey: "snoozedUntil") != nil else { return nil }
            let raw = d.double(forKey: "snoozedUntil")
            let date = Date(timeIntervalSinceReferenceDate: raw)
            // Corrupt/far-future values fail toward ARMED (audit M2/F3).
            guard raw.isFinite, date.timeIntervalSinceNow <= 86_400, date.timeIntervalSinceNow >= -3_600 else { d.removeObject(forKey: "snoozedUntil"); return nil }
            return date
        }
        set { if let newValue { d.set(newValue.timeIntervalSinceReferenceDate, forKey: "snoozedUntil") } else { d.removeObject(forKey: "snoozedUntil") } }
    }
    var lastNotifyTestAt: Date? {
        get {
            guard d.object(forKey: "lastNotifyTestAt") != nil else { return nil }
            let raw = d.double(forKey: "lastNotifyTestAt")
            let date = Date(timeIntervalSinceReferenceDate: raw)
            guard raw.isFinite, date.timeIntervalSinceNow <= 3_600, date.timeIntervalSinceNow >= -2_592_000 else { d.removeObject(forKey: "lastNotifyTestAt"); return nil }
            return date
        }
        set { if let newValue { d.set(newValue.timeIntervalSinceReferenceDate, forKey: "lastNotifyTestAt") } else { d.removeObject(forKey: "lastNotifyTestAt") } }
    }
    var idleGuardMinutes: Int { get { typedInt("idleGuardMinutes", default: 5, range: 0...60) } set { d.set(min(60, max(0, newValue)), forKey: "idleGuardMinutes") } }
    var confirmBeforeSiren: Bool { get { typedBool("confirmBeforeSiren", default: true) } set { d.set(newValue, forKey: "confirmBeforeSiren") } }
    /// Owner-ordered instant siren (2026-12-13): lid-close-attempt episodes
    /// sound the siren at episode birth while verification runs in the
    /// background; FOUND stops it, NOT_FOUND/UNKNOWN keep it running.
    /// Default ON per owner order. Ignored in chime-only mode and during
    /// unlock pause (see Engine.runCheck).
    var instantSiren: Bool { get { typedBool("instantSiren", default: true) } set { d.set(newValue, forKey: "instantSiren") } }
    var checkOnPowerDisconnect: Bool { get { typedBool("checkOnPowerDisconnect", default: true) } set { d.set(newValue, forKey: "checkOnPowerDisconnect") } }
    var lanProbeEnabled: Bool { get { typedBool("lanProbeEnabled", default: false) } set { d.set(newValue, forKey: "lanProbeEnabled") } }
    var lanKnownIPs: String { get { d.string(forKey: "lanKnownIPs") ?? "" } set { d.set(newValue, forKey: "lanKnownIPs") } }
    var usbProbeEnabled: Bool { get { typedBool("usbProbeEnabled", default: false) } set { d.set(newValue, forKey: "usbProbeEnabled") } }

    /// Per-signal switches for the optional Mac-signal watches.
    /// Noisy/new sensors default OFF; the shipped Wave-A/B watches stay ON
    /// so enabling a new sensor can never silently disable an existing one.
    static let defaultEnabledSignals: Set<SensorSignal> = [.remoteSession, .diskAttach]
    /// Stored as a comma-joined list of rawValues ("" = user turned all off).
    /// An absent key means "defaults"; a non-empty but unparseable value is
    /// corrupt and also falls back to defaults.
    var enabledSignals: Set<SensorSignal> {
        get {
            guard let raw = d.string(forKey: "sensorSignals") else { return Self.defaultEnabledSignals }
            if raw.isEmpty { return [] }
            let parsed = raw.split(separator: ",")
                .compactMap { SensorSignal(rawValue: $0.trimmingCharacters(in: .whitespaces)) }
            return parsed.isEmpty ? Self.defaultEnabledSignals : Set(parsed)
        }
        set {
            let canonical = SensorSignal.allCases.filter { newValue.contains($0) }.map(\.rawValue).joined(separator: ",")
            d.set(canonical, forKey: "sensorSignals")
        }
    }
    func isSignalEnabled(_ signal: SensorSignal) -> Bool { enabledSignals.contains(signal) }

    var alarmMode: AlarmMode { AlarmMode(rawValue: alarmModeRaw) ?? .chimeOnly }
    var notifyMethod: NotifyMethod { notifyMethods.first ?? .none } // compat shim: first active channel

    var pageTimeoutSlots: UInt16 { let v = Int64(pageTimeoutSeconds) * 8000 / 5; return UInt16(min(Int64(UInt16.max), max(1, v))) } // 0.625 ms slots per spec §3
}

// Keychain helpers for the SMTP app password.
enum Keychain {
    static let service = "com.lidvero.app"
    // DO NOT rename these literals: fallback services for pre-rename installs
    // (read fallback + copy-to-new only; the com.lidvero.app copy is NEVER deleted).
    static let lidveroService = "com.lidvero.app"
    static let legacyService = "com.sentinel.app"
    static let account = "smtp-app-password"
    static let telegramAccount = "telegram-bot-token"
    static let ntfyTopicAccount = "ntfy-topic"

    // Process-lifetime secret cache: SecItemCopyMatching against an item
    // whose ACL does not yet trust this (ad-hoc) signature can raise a
    // Keychain dialog — and the poll loop reads the token every cycle,
    // which made dialogs erupt mid-episode. Cache after first read;
    // setters update the cache. At most one dialog per launch remains
    // (click "Always Allow"); afterwards none for this signature.
    private static let cacheLock = NSRecursiveLock()
    private static var cache: [String: String] = [:]
    private static var cacheLoaded: Set<String> = []
    private static var cacheLoadedAt: [String: TimeInterval] = [:] // systemUptime seconds (monotonic)
    private static var cacheGeneration: [String: Int] = [:]
    /// Bounded staleness (security audit M3): external rotation/deletion
    /// is picked up within this window; dialog storms cannot recur inside it.
    private static let cacheTTL: TimeInterval = 300

    /// Cross-process generation: bumped in defaults on every store/delete
    /// here, so another process's rotation/deletion invalidates our cache
    /// instead of serving a revoked secret for up to the TTL (audit F4).
    private static func secretGeneration(_ account: String) -> Int {
        LidveroSettings.store.integer(forKey: "keychain.gen." + account)
    }

    private static func bumpGeneration(_ account: String) {
        let key = "keychain.gen." + account
        // Saturating wrap (chaos F5): Int.max + 1 would trap; wrapping to
        // Int.min still differs from any cached generation, forcing refetch.
        LidveroSettings.store.set(LidveroSettings.store.integer(forKey: key) &+ 1, forKey: key)
    }

    private static func cachedFetch(_ account: String, _ fetch: () -> (value: String?, status: OSStatus, cacheable: Bool)) -> String? {
        cacheLock.lock(); defer { cacheLock.unlock() }
        if cacheLoaded.contains(account), let at = cacheLoadedAt[account],
           ProcessInfo.processInfo.systemUptime - at < cacheTTL,
           cacheGeneration[account] == secretGeneration(account) { return cache[account] }
        let result = fetch()
        if result.status != errSecSuccess, result.status != errSecItemNotFound {
            // Transient (locked keychain, ACL): serve uncached, retry next
            // read, never negative-cache as "absent" (audit F5).
            EventLog.log(event: "keychain_fetch_failed", fields: ["account": account, "status": Int(result.status)])
            return result.value
        }
        guard result.cacheable else { return result.value }
        cacheLoaded.insert(account)
        cache[account] = result.value
        cacheLoadedAt[account] = ProcessInfo.processInfo.systemUptime
        cacheGeneration[account] = secretGeneration(account)
        mirrorSecretFlag(account, result.value != nil)
        return result.value
    }

    /// Non-secret presence flag for placeholder rendering, so opening
    /// Settings never performs a Keychain read (audit H2).
    static func secretPresent(_ account: String) -> Bool {
        LidveroSettings.store.bool(forKey: "keychain.present." + account)
    }

    private static func mirrorSecretFlag(_ account: String, _ present: Bool) {
        if present { LidveroSettings.store.set(true, forKey: "keychain.present." + account) }
        else { LidveroSettings.store.removeObject(forKey: "keychain.present." + account) }
    }

    private static func cacheStore(_ account: String, _ value: String?) {
        cacheLock.lock(); defer { cacheLock.unlock() }
        cacheLoaded.insert(account)
        cache[account] = value
        cacheLoadedAt[account] = ProcessInfo.processInfo.systemUptime
        bumpGeneration(account)
        cacheGeneration[account] = secretGeneration(account)
        mirrorSecretFlag(account, value != nil)
    }

    @discardableResult
    static func setPassword(_ value: String) -> Bool {
        if value.isEmpty { return deleteSecret(account) } // uniform empty=delete (audit F6)
        return setValue(value, account: account)
    }

    /// Shared delete path: success only on errSecSuccess/notFound; the
    /// cache+flag clear only then, or the item resurrects at next fetch (audit F7).
    @discardableResult
    private static func deleteSecret(_ account: String) -> Bool {
        cacheLock.lock(); defer { cacheLock.unlock() }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            EventLog.log(event: "keychain_delete_failed", fields: ["account": account, "status": Int(status)])
            return false
        }
        // Tombstone: the pre-rename copy is never deleted, so without this the
        // fallback would resurrect a secret the owner just cleared. Set on
        // successful delete, cleared by any successful store (setValue).
        LidveroSettings.store.set(true, forKey: "keychain.deleted." + account)
        cacheStore(account, nil)
        return true
    }

    /// Primary fetch with pre-rename fallback: new service first; on absent,
    /// copy the com.lidvero.app value into the new service (never deleting the
    /// old copy) and serve it. Copy failure serves the old value uncached so
    /// the next read retries. Tombstoned (owner-cleared) accounts never fall back.
    private static func fetchWithBatFallback(_ account: String) -> (value: String?, status: OSStatus, cacheable: Bool) {
        let (value, status) = fetchTyped(service: service, account: account)
        if status == errSecSuccess { return (value, status, true) }
        if status != errSecItemNotFound { return (nil, status, false) }
        if LidveroSettings.store.bool(forKey: "keychain.deleted." + account) { return (nil, errSecItemNotFound, true) }
        let (lidveroValue, lidveroStatus) = fetchTyped(service: lidveroService, account: account)
        guard lidveroStatus == errSecSuccess, let lidveroValue else { return (nil, lidveroStatus, lidveroStatus == errSecItemNotFound) }
        let copied = setValue(lidveroValue, account: account)
        return (lidveroValue, errSecSuccess, copied)
    }

    static func password() -> String? {
        cachedFetch(account) {
            let primary = fetchWithBatFallback(account)
            if primary.value != nil || primary.status != errSecItemNotFound { return primary }
            let (legacy, legacyStatus) = fetchTyped(service: legacyService, account: account)
            guard legacyStatus == errSecSuccess, let legacy else { return (nil, legacyStatus, legacyStatus == errSecItemNotFound) }
            let copied = setValue(legacy, account: account)
            if copied {
                // Purge the legacy-service copy once migrated (audit M2).
                let purgeStatus = SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: legacyService, kSecAttrAccount as String: account] as CFDictionary)
                if purgeStatus != errSecSuccess, purgeStatus != errSecItemNotFound {
                    EventLog.log(event: "keychain_legacy_purge_failed", fields: ["status": Int(purgeStatus)])
                }
            }
            // Copy failed: serve legacy uncached so the next read retries (audit F1).
            return (legacy, errSecSuccess, copied)
        }
    }

    static func telegramToken() -> String? {
        cachedFetch(telegramAccount) { fetchWithBatFallback(telegramAccount) }
    }

    @discardableResult
    static func setTelegramToken(_ value: String) -> Bool {
        if value.isEmpty { return deleteSecret(telegramAccount) }
        return setValue(value, account: telegramAccount)
    }

    static func ntfyTopic() -> String? {
        cachedFetch(ntfyTopicAccount) { fetchWithBatFallback(ntfyTopicAccount) }
    }

    @discardableResult
    static func setNtfyTopic(_ value: String) -> Bool {
        if value.isEmpty { return deleteSecret(ntfyTopicAccount) }
        return setValue(value, account: ntfyTopicAccount)
    }

    @discardableResult
    private static func setValue(_ value: String, account: String) -> Bool {
        // Hold the cache lock across SecItem op + cacheStore so cache and
        // Keychain can never disagree (security audit L2; lock is recursive).
        cacheLock.lock(); defer { cacheLock.unlock() }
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
        if updStatus == errSecSuccess {
            LidveroSettings.store.removeObject(forKey: "keychain.deleted." + account) // a live store clears any tombstone
            cacheStore(account, value); return true
        }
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
        LidveroSettings.store.removeObject(forKey: "keychain.deleted." + account) // a live store clears any tombstone
        cacheStore(account, value)
        return true
    }

    /// Typed fetch: distinguishes absent from transient failure; an empty
    /// stored string is normalized to absent (audit F5/F6).
    private static func fetchTyped(service: String, account: String) -> (String?, OSStatus) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return (nil, status) }
        guard let text = String(data: data, encoding: .utf8), !text.isEmpty else { return (nil, errSecItemNotFound) }
        return (text, errSecSuccess)
    }
}

// MARK: - JSON Lines event log

enum EventLog {
    private static let lock = NSLock()
    private static let maxBytes: UInt64 = 5 * 1024 * 1024
    /// Test-only override (selftest hermeticity, audit H2); nil in the app.
    static var fileURLOverride: URL?
    private static var resolvedFileURL: URL?
    private static var resolvedLockFD: Int32 = -1

    static var fileURL: URL {
        if let fileURLOverride { return fileURLOverride }
        if let resolvedFileURL { return resolvedFileURL }
#if DEBUG
        if let dirPath = ProcessInfo.processInfo.environment["LIDVERO_LOG_DIR"] ?? ProcessInfo.processInfo.environment["LIDVERO_LOG_DIR"] {
            let dir = URL(fileURLWithPath: dirPath)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            return dir.appendingPathComponent("events.jsonl")
        }
#endif
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        let dir = library.appendingPathComponent("Logs/Lidvero", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path) // tighten pre-existing dirs too
        let dest = dir.appendingPathComponent("events.jsonl")
        // One-time copy-if-absent of the pre-rename log, then the legacy
        // Sentinel log — priority Lidvero > Sentinel (best-effort, never blocks;
        // originals kept so a failed copy can never orphan history).
        if !FileManager.default.fileExists(atPath: dest.path) {
            for name in ["Lidvero", "Sentinel"] {
                let legacy = library.appendingPathComponent("Logs/\(name)/events.jsonl")
                if FileManager.default.fileExists(atPath: legacy.path) {
                    try? FileManager.default.copyItem(at: legacy, to: dest)
                    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dest.path)
                    break
                }
            }
        }
        resolvedFileURL = dest
        return dest
    }

    static func log(checkID: String? = nil, event: String, fields: [String: Any] = [:]) {
        var row: [String: Any] = [
            "ts": ISO8601DateFormatter().string(from: Date()),
            "event": event,
        ]
        if let checkID { row["check"] = checkID }
        row.merge(fields) { _, new in new }
        // Cap line size (audit #11-6): drop longest string fields until the
        // serialized line fits; a split write can then only corrupt a
        // bounded fragment, terminated below.
        guard var data = try? JSONSerialization.data(withJSONObject: row) else { return }
        if data.count > 8192 { row["truncated"] = true }
        while data.count > 8192 {
            let removable = row.keys.filter { !["ts", "event", "check", "truncated"].contains($0) }
                .max(by: { (String(describing: row[$0] ?? "").count < String(describing: row[$1] ?? "").count) })
            guard let victim = removable else { return }
            row.removeValue(forKey: victim)
            guard let shrunk = try? JSONSerialization.data(withJSONObject: row) else { return }
            data = shrunk
        }
        var line = String(decoding: data, as: UTF8.self)
        line += "\n"
        let url = fileURL // resolved+cached before locking (audit S2#4)
        lock.lock(); defer { lock.unlock() }
        let fm = FileManager.default
        // Cross-process flock on a sidecar fd held across rotate+append, so
        // two processes can never rotate-delete each other's segment (audit #11-5).
        let lockFD = Self.lockFD(for: url)
        if lockFD >= 0 {
            while flock(lockFD, LOCK_EX) != 0, errno == EINTR {}
        }
        defer { if lockFD >= 0 { flock(lockFD, LOCK_UN) } }
        if let size = try? fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber, size.uint64Value >= maxBytes {
            let backup = url.appendingPathExtension("1")
            try? fm.removeItem(at: backup)
            try? fm.moveItem(at: url, to: backup)
            Self.fsyncDirectory(url.deletingLastPathComponent())
        }
        if !fm.fileExists(atPath: url.path) {
            _ = fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
            Self.fsyncDirectory(url.deletingLastPathComponent())
        }
        // O_APPEND: kernel positions at EOF per write, so concurrent processes
        // cannot splice each other's line heads (chaos T4). Single write call
        // for the whole line; loop only absorbs partial writes.
        let fd = Darwin.open(url.path, Darwin.O_WRONLY | Darwin.O_CREAT | Darwin.O_APPEND | Darwin.O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return }
        defer { Darwin.close(fd) }
        let bytes = [UInt8](Data(line.utf8))
        var written = 0
        while written < bytes.count {
            let n = bytes.withUnsafeBufferPointer { Darwin.write(fd, UnsafeRawPointer($0.baseAddress!.advanced(by: written)), bytes.count - written) }
            if n < 0, errno == EINTR { continue }
            if n <= 0 { break }
            written += n
        }
        if written < bytes.count {
            // Terminate the salvaged fragment so the next line starts clean.
            var nl: UInt8 = 10
            _ = Darwin.write(fd, &nl, 1)
            return
        }
        // fsync the events that carry crash-recovery meaning (audit #11-8);
        // routine lines stay writeback-only for speed.
        if event == "check_result" || event.hasPrefix("episode_") || event == "siren_started" || event == "panic_started" {
            while fsync(fd) != 0, errno == EINTR {}
        }
    }

    private static func lockFD(for url: URL) -> Int32 {
        if resolvedLockFD >= 0 { return resolvedLockFD }
        let fd = Darwin.open(url.appendingPathExtension("lock").path, Darwin.O_CREAT | Darwin.O_RDWR | Darwin.O_NOFOLLOW, 0o600)
        resolvedLockFD = fd
        return fd
    }

    private static func fsyncDirectory(_ dir: URL) {
        let fd = open(dir.path, O_RDONLY)
        guard fd >= 0 else { return }
        defer { close(fd) }
        while fsync(fd) != 0, errno == EINTR {}
    }

    static func recentLines(limit: Int = 200) -> [String] {
        let url = fileURL
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        let tailBytes: UInt64 = 256 * 1024
        let size = (try? handle.seekToEnd()) ?? 0
        // Always rewind: seekToEnd leaves offset at EOF (audit M1 — small
        // logs previously read empty, "No checks yet" forever).
        try? handle.seek(toOffset: size > tailBytes ? size - tailBytes : 0)
        guard let data = try? handle.readToEnd() else { return [] }
        // CRLF logs (externally converted/tampered) must still parse:
        // "\r\n" is one grapheme cluster and never matches "\n" (chaos F4).
        let text = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")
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
