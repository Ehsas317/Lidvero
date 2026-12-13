import Foundation
import Network

/// Phone notification (spec §6): ntfy web push (no app needed), Gmail SMTP
/// with an app password in Keychain, or Telegram bot (token in Keychain).
/// Failures queue and retry on next wake; the siren is never blocked by
/// notification state.
enum Notifier {
    struct Payload: Codable, Equatable {
        var title: String
        var body: String
        // All optional so legacy queue entries lacking these keys still decode.
        var episodeID: String? = nil
        var kind: String? = nil
        var attemptCount: Int? = nil
        var nextRetryAfter: TimeInterval? = nil
        var queuedAt: TimeInterval? = nil
        var pendingMethods: [String]? = nil // rawValues still owed delivery; nil = legacy (all enabled at flush)
        var attemptsByMethod: [String: Int]? = nil // rawValue -> failed flush attempts for that channel
        var queueID: String? = nil // stable per-entry identity (audit F3)
        var telegramButtons: [[TelegramButton]]? = nil // inline keyboard (Telegram only)
        // Alias for the existing epoch backoff field (computed: not encoded twice).
        var nextRetryAt: TimeInterval? { get { nextRetryAfter } set { nextRetryAfter = newValue } }

        enum CodingKeys: String, CodingKey {
            case title, body, episodeID, kind, attemptCount, nextRetryAfter, queuedAt, pendingMethods, attemptsByMethod, queueID, telegramButtons
        }

        init(title: String, body: String, episodeID: String? = nil, kind: String? = nil,
             attemptCount: Int? = nil, nextRetryAfter: TimeInterval? = nil, queuedAt: TimeInterval? = nil,
             pendingMethods: [String]? = nil, attemptsByMethod: [String: Int]? = nil, queueID: String? = nil,
             telegramButtons: [[TelegramButton]]? = nil) {
            self.title = title; self.body = body; self.episodeID = episodeID; self.kind = kind
            self.attemptCount = attemptCount; self.nextRetryAfter = nextRetryAfter; self.queuedAt = queuedAt
            self.pendingMethods = pendingMethods; self.attemptsByMethod = attemptsByMethod; self.queueID = queueID
            self.telegramButtons = telegramButtons
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            title = try c.decode(String.self, forKey: .title)
            body = try c.decode(String.self, forKey: .body)
            episodeID = try c.decodeIfPresent(String.self, forKey: .episodeID)
            kind = try c.decodeIfPresent(String.self, forKey: .kind)
            attemptCount = try c.decodeIfPresent(Int.self, forKey: .attemptCount)
            // Design-doc key name tolerated on decode (audit F6b).
            enum LegacyKeys: String, CodingKey { case nextRetryAt }
            let legacyRetry = try? decoder.container(keyedBy: LegacyKeys.self).decodeIfPresent(TimeInterval.self, forKey: .nextRetryAt)
            nextRetryAfter = try c.decodeIfPresent(TimeInterval.self, forKey: .nextRetryAfter)
                ?? (legacyRetry ?? nil)
            queuedAt = try c.decodeIfPresent(TimeInterval.self, forKey: .queuedAt)
            pendingMethods = try c.decodeIfPresent([String].self, forKey: .pendingMethods)
            attemptsByMethod = try c.decodeIfPresent([String: Int].self, forKey: .attemptsByMethod)
            queueID = try c.decodeIfPresent(String.self, forKey: .queueID)
            telegramButtons = try c.decodeIfPresent([[TelegramButton]].self, forKey: .telegramButtons)
        }
    }

    struct ChannelOutcome: Equatable {
        var method: NotifyMethod
        var ok: Bool
        var message: String
        var retryAfter: TimeInterval? = nil
    }

    typealias Sender = (NotifyMethod, Payload, @escaping (Bool, String) -> Void) -> Void

    static let maxAttemptsPerChannel = 5

    /// One incoming Telegram message accepted by `pollOnce` (chat-filtered).
    struct RemoteCommand {
        let text: String
        let messageID: Int64
        var updateID: Int64 = 0
    }

    /// One inline-keyboard button (Telegram only). Persisted inside queued
    /// payloads harmlessly: a retried alert simply carries its buttons again.
    struct TelegramButton: Codable, Equatable {
        var text: String
        var data: String
    }

    /// One tapped inline button accepted by `pollOnce` (chat-filtered).
    struct RemoteCallback {
        let queryID: String
        let data: String
        let messageID: Int64
        var updateID: Int64 = 0
    }

    /// One accepted Telegram update, either shape.
    enum ParsedTelegramUpdate {
        case command(RemoteCommand)
        case callback(RemoteCallback)
    }

    /// Actions a button tap or command can trigger. `.snooze` carries
    /// minutes (text `/snooze N`; the button is fixed at 60).
    enum RemoteAction: Equatable {
        case arm, disarm, silence, siren, status, check
        case snooze(minutes: Int)
        case sensors, settings
        case toggleSignal(SensorSignal)
        case toggleRecording, toggleConfirmBeforeSiren
        case toggleCheckOnPowerDisconnect, toggleLanProbe, toggleUsbProbe
        // Set-to-value forms (F4): togset:<key>:<0|1> carries the desired
        // state captured at render time, so a stale/replayed panel tap is
        // idempotent. The toggle* cases above remain only as the legacy
        // `tog:` flip compat for old panels already in chat history.
        case setSignal(SensorSignal, on: Bool)
        case setRecording(Bool), setConfirmBeforeSiren(Bool)
        case setCheckOnPowerDisconnect(Bool), setLanProbe(Bool), setUsbProbe(Bool)
    }

    /// A validated `/set key value` (key whitelisted in parseSetCommand).
    struct RemoteSetCommand: Equatable {
        var key: String
        var rawValue: String
    }

    private static let queueKey = "pendingNotify"
    /// Serializes ALL queue access (enqueue/flush/persist/remove).
    private static let queue = DispatchQueue(label: "com.lidvero.notify.queue")

    /// Compat wrapper: success = ANY active channel succeeded. Empty set keeps the
    /// legacy `.none` behaviour exactly: `(true, "not configured")`, never queued.
    /// One outcome -> that channel's message verbatim (single-channel byte-compat).
    static func send(settings: LidveroSettings, payload: Payload, completion: @escaping (Bool, String) -> Void) {
        guard settings.hasAnyNotifyMethod else { completion(true, "not configured"); return }
        sendDetailed(settings: settings, payload: payload) { outcomes in
            completion(outcomes.contains { $0.ok }, summaryString(outcomes))
        }
    }

    static func sendDetailed(settings: LidveroSettings, payload: Payload, completion: @escaping ([ChannelOutcome]) -> Void) {
        fanOut(settings: settings, payload: payload, methods: settings.notifyMethods,
               sender: makeRealSender(settings: settings), completion: completion)
    }

    /// Telegram-only path for control codes / command replies: must never fan
    /// out to ntfy/SMTP. Same guards/sender as the normal Telegram path, and
    /// never touches the queue (the caller decides).
    static func sendTelegramOnly(settings: LidveroSettings, payload: Payload, completion: @escaping (Bool, String) -> Void) {
        let creds = telegramCredentials(settings: settings)
        guard creds.token != nil, creds.chatID != nil else { completion(false, creds.error ?? "not configured"); return }
        sendTelegram(settings: settings, payload: payload) { ok, msg in
            if !ok, let retryAfter = parseRetryAfter(msg) {
                // One delayed retry on 429: control codes/replies are never queued.
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + retryAfter + 0.5) {
                    sendTelegram(settings: settings, payload: payload, completion: completion)
                }
            } else {
                completion(ok, msg)
            }
        }
    }

    /// Runs every channel in parallel; outcomes keep `methods` order regardless of
    /// completion order. A failing/slow channel never blocks the others.
    static func fanOut(settings: LidveroSettings, payload: Payload, methods: [NotifyMethod],
                       sender: @escaping Sender, completion: @escaping ([ChannelOutcome]) -> Void) {
        _ = settings // kept for the real sender's construction in callers; fakes may ignore it
        let methodList = methods.filter { $0 != .none }
        guard !methodList.isEmpty else { completion([]); return }
        let group = DispatchGroup()
        let lock = NSLock()
        var slots: [ChannelOutcome?] = Array(repeating: nil, count: methodList.count)
        var finished: [Bool] = Array(repeating: false, count: methodList.count)
        for (index, method) in methodList.enumerated() {
            group.enter()
            sender(method, payload) { ok, message in
                lock.lock()
                guard !finished[index] else { lock.unlock(); return } // exactly-once per channel
                finished[index] = true
                slots[index] = ChannelOutcome(method: method, ok: ok, message: message, retryAfter: Self.parseRetryAfter(message))
                lock.unlock()
                group.leave()
            }
        }
        group.notify(queue: .global(qos: .utility)) {
            lock.lock()
            let outcomes = methodList.enumerated().map { index, method in
                slots[index] ?? ChannelOutcome(method: method, ok: false, message: "no outcome")
            }
            lock.unlock()
            completion(outcomes)
        }
    }

    static func shortName(_ method: NotifyMethod) -> String {
        switch method {
        case .none: return "None"
        case .ntfy: return "ntfy"
        case .smtp: return "Email"
        case .telegram: return "Telegram"
        }
    }

    /// Extracts "retry_after=<seconds>" embedded by finishTelegram (audit #7-2).
    static func parseRetryAfter(_ message: String) -> TimeInterval? {
        guard let range = message.range(of: "retry_after=") else { return nil }
        let digits = message[range.upperBound...].prefix { $0.isNumber }
        return digits.isEmpty ? nil : TimeInterval(String(digits))
    }

    /// Aggregated status built only from per-channel outcome messages (never secrets).
    static func summaryString(_ outcomes: [ChannelOutcome]) -> String {
        guard !outcomes.isEmpty else { return "not configured" }
        if outcomes.count == 1 { return outcomes[0].message }
        let succeeded = outcomes.filter { $0.ok }
        let failed = outcomes.filter { !$0.ok }
        func describe(_ outcome: ChannelOutcome) -> String {
            "\(shortName(outcome.method)) (\(String(outcome.message.prefix(80))))"
        }
        if failed.isEmpty {
            return "sent: " + succeeded.map { shortName($0.method) }.joined(separator: ", ")
        }
        if succeeded.isEmpty {
            return "failed: " + failed.map(describe).joined(separator: "; ")
        }
        return "sent via " + succeeded.map { shortName($0.method) }.joined(separator: ", ")
            + "; failed: " + failed.map(describe).joined(separator: "; ")
    }

    private static func makeRealSender(settings: LidveroSettings) -> Sender {
        { method, payload, done in
            switch method {
            case .none: done(true, "not configured")
            case .ntfy: sendNtfy(settings: settings, payload: payload, completion: done)
            case .smtp: sendSMTP(settings: settings, payload: payload, completion: done)
            case .telegram: sendTelegram(settings: settings, payload: payload, completion: done)
            }
        }
    }

    // MARK: - Queue (retry on next wake / next send)

    static func enqueue(_ payload: Payload) {
        enqueueInternal(payload)
    }

    /// Enqueue only the channels still owed delivery. Empty pending set is a
    /// no-op (nothing is owed). Merge-dedupe: an existing item for the same
    /// episode (or same title+body when no episode) unions its pending set and
    /// keeps its earlier queuedAt/attempts/backoff untouched.
    static func enqueue(_ payload: Payload, pendingMethods: [NotifyMethod]) {
        let canonical = NotifyMethod.allCases.filter { $0 != .none && pendingMethods.contains($0) }
        guard !canonical.isEmpty else {
            EventLog.log(event: "notify_enqueue_no_pending", fields: [:])
            return
        }
        var toEnqueue = payload
        toEnqueue.pendingMethods = canonical.map(\.rawValue)
        enqueueInternal(toEnqueue)
    }

    private static func enqueueInternal(_ payload: Payload) {
        queue.sync {
            var queued = queuedPayloadsLocked()
            let existingIndex = payload.episodeID != nil
                ? queued.firstIndex(where: { $0.episodeID == payload.episodeID && $0.kind == payload.kind })
                : queued.firstIndex(where: { $0.episodeID == nil && $0.title == payload.title && $0.body == payload.body && $0.kind == payload.kind })
            if let idx = existingIndex {
                if let newPending = payload.pendingMethods, !newPending.isEmpty, let existingPending = queued[idx].pendingMethods {
                    var merged = queued[idx]
                    merged.pendingMethods = LidveroSettings.parseNotifyMethods((existingPending + newPending).joined(separator: ",")).map(\.rawValue)
                    queued[idx] = merged
                    persistLocked(queued)
                    var fields: [String: Any] = ["pending": merged.pendingMethods?.count ?? 0]
                    if let episodeID = payload.episodeID { fields["episodeID"] = episodeID }
                    EventLog.log(event: "notify_dedupe_merge", fields: fields)
                } else if payload.pendingMethods == nil || payload.pendingMethods?.isEmpty == true, queued[idx].pendingMethods != nil {
                    // Legacy enqueue (all enabled channels) into a
                    // per-channel entry: widen to an EXPLICIT all-channels
                    // set, never nil (nil reconstructs as only-this-fan-out
                    // channels in applyFlushOutcome and loses obligations).
                    queued[idx].pendingMethods = NotifyMethod.allCases.filter { $0 != .none }.map(\.rawValue)
                    persistLocked(queued)
                    var fields: [String: Any] = ["legacy": true]
                    if let episodeID = payload.episodeID { fields["episodeID"] = episodeID }
                    EventLog.log(event: "notify_dedupe_merge", fields: fields)
                } else if let newPending = payload.pendingMethods, !newPending.isEmpty, queued[idx].pendingMethods == nil {
                    // Per-channel enqueue into a legacy entry: materialize
                    // the union explicitly instead of silently skipping.
                    let all = NotifyMethod.allCases.filter { $0 != .none }
                    queued[idx].pendingMethods = LidveroSettings.parseNotifyMethods((all.map(\.rawValue) + newPending).joined(separator: ",")).map(\.rawValue)
                    persistLocked(queued)
                    var fields: [String: Any] = ["pending": queued[idx].pendingMethods?.count ?? 0]
                    if let episodeID = payload.episodeID { fields["episodeID"] = episodeID }
                    EventLog.log(event: "notify_dedupe_merge", fields: fields)
                } else {
                    var fields: [String: Any] = [:]
                    if let episodeID = payload.episodeID { fields["episodeID"] = episodeID }
                    EventLog.log(event: "notify_dedupe_skip", fields: fields)
                }
                return
            }
            var toEnqueue = payload
            if toEnqueue.queueID == nil { toEnqueue.queueID = UUID().uuidString }
            if toEnqueue.queuedAt == nil { toEnqueue.queuedAt = Date().timeIntervalSince1970 }
            queued.append(toEnqueue)
            if queued.count > 50 {
                // Never trim entries a running flush is sending (audit F4):
                // drop oldest non-in-flight instead.
                var dropped = 0
                var scan = 0
                while queued.count > 50, scan < queued.count {
                    if inFlightQueueIDs.contains(queued[scan].queueID ?? "") { scan += 1; continue }
                    queued.remove(at: scan)
                    dropped += 1
                }
                if dropped > 0 {
                    EventLog.log(event: "notify_queue_trimmed", fields: ["dropped": dropped, "kept": queued.count])
                }
            }
            persistLocked(queued)
        }
    }

    static func flush(settings: LidveroSettings, completion: ((Bool, String) -> Void)? = nil) {
        flush(settings: settings, sender: makeRealSender(settings: settings), completion: completion)
    }

    /// Flush seam (real sender by default; fakes in tests). Legacy items
    /// (pendingMethods nil) resolve to all currently enabled channels;
    /// per-channel items resolve to pending ∩ enabled, and succeeded channels
    /// leave pending so a healthy channel is never re-spammed for a dead one.
    /// Serializes flushes: a second flush while one is in flight is a no-op
    /// instead of double-sending / double-counting the same entry.
    private static let flushLock = NSLock()
    private static var flushInProgress = false
    private static var flushAgain = false
    private static var flushAgainSettings: LidveroSettings?
    private static var flushAgainSender: Sender?
    /// queueIDs a running flush is sending; trim must skip them (audit F4).
    private static var inFlightQueueIDs: Set<String> = []

    static func flush(settings: LidveroSettings, sender: @escaping Sender, completion: ((Bool, String) -> Void)? = nil) {
        flushLock.lock()
        let alreadyRunning = flushInProgress
        if !alreadyRunning { flushInProgress = true }
        flushLock.unlock()
        guard !alreadyRunning else {
            // Coalesce (audit F1): remember the latest request; re-run once
            // when the current flush finishes instead of dropping it.
            flushLock.lock(); flushAgain = true; flushAgainSettings = settings; flushAgainSender = sender; flushLock.unlock()
            completion?(true, "flush already in progress")
            return
        }
        flushInternal(settings: settings, sender: sender) { ok, message in
            flushLock.lock()
            let again = flushAgain
            let againSettings = flushAgainSettings
            let againSender = flushAgainSender
            flushAgain = false; flushAgainSettings = nil; flushAgainSender = nil
            flushInProgress = false
            flushLock.unlock()
            completion?(ok, message)
            if again, let againSettings, let againSender {
                flush(settings: againSettings, sender: againSender)
            }
        }
    }

    private static func flushInternal(settings: LidveroSettings, sender: @escaping Sender, completion: @escaping (Bool, String) -> Void) {
        let now = Date().timeIntervalSince1970
        let queued = queue.sync { queuedPayloadsLocked() }
        guard !queued.isEmpty else { completion(true, "queue empty"); return }
        let enabled = settings.notifyMethods
        guard !enabled.isEmpty else { completion(false, "\(queued.count) queued (no method configured)"); return }

        struct Plan { let payload: Payload; let methods: [NotifyMethod] }
        var plans: [Plan] = []
        var resolvedEmpty: [Payload] = []
        for item in queued {
            guard let pending = item.pendingMethods else { plans.append(Plan(payload: item, methods: enabled)); continue }
            let parsed = LidveroSettings.parseNotifyMethods(pending.joined(separator: ","))
            let resolved = parsed.filter { enabled.contains($0) }
            if resolved.isEmpty { resolvedEmpty.append(item); continue }
            if resolved != parsed {
                var fields: [String: Any] = ["droppedMethods": parsed.filter { !enabled.contains($0) }.map(\.rawValue)]
                if let episodeID = item.episodeID { fields["episodeID"] = episodeID }
                EventLog.log(event: "notify_dropped_disabled", fields: fields)
            }
            plans.append(Plan(payload: item, methods: resolved))
        }
        if !resolvedEmpty.isEmpty {
            queue.sync {
                let liveEnabled = settings.notifyMethods // fresh read (audit F1)
                var current = queuedPayloadsLocked()
                for item in resolvedEmpty {
                    guard let idx = findQueuedIndex(current, item) else { continue }
                    // Re-resolve against the CURRENT entry (audit H1): a
                    // channel merged in after the snapshot must survive.
                    let entry = current[idx]
                    let owed: [NotifyMethod]
                    if let pending = entry.pendingMethods {
                        owed = LidveroSettings.parseNotifyMethods(pending.joined(separator: ",")).filter { liveEnabled.contains($0) }
                    } else {
                        owed = liveEnabled
                    }
                    if owed.isEmpty { current.remove(at: idx) }
                }
                persistLocked(current)
            }
        }
        // Entries still backing off are retained untouched and not attempted.
        // A nextRetryAfter beyond the maximum legit delay (480s + slack)
        // can only be wall-clock skew: treat as due (audit F7).
        let due = plans.filter { !($0.payload.nextRetryAfter ?? 0 > now) || ($0.payload.nextRetryAfter ?? 0) > now + 540 }
        guard !due.isEmpty else {
            if plans.isEmpty { completion(true, "queue empty"); return }
            completion(true, "\(queued.count - resolvedEmpty.count) queued (backoff)")
            return
        }
        // Do NOT wipe the queue up front: each item is updated/removed only
        // after its own fan-out completes, so a crash mid-flush cannot lose mail.
        let inFlightIDs = Set(due.map { $0.payload.queueID ?? "" })
        queue.sync { inFlightQueueIDs.formUnion(inFlightIDs) }
        let lock = NSLock()
        var completed = 0, partial = 0, stillPending = 0
        let group = DispatchGroup()
        for plan in due {
            group.enter()
            fanOut(settings: settings, payload: plan.payload, methods: plan.methods, sender: sender) { outcomes in
                let pending = applyFlushOutcome(plan.payload, outcomes: outcomes)
                if let qid = plan.payload.queueID { queue.sync { _ = inFlightQueueIDs.remove(qid) } }
                lock.lock()
                if pending {
                    stillPending += 1
                    if outcomes.contains(where: { $0.ok }) { partial += 1 }
                } else {
                    completed += 1
                }
                lock.unlock()
                group.leave()
            }
        }
        group.notify(queue: .main) {
            lock.lock(); let done = completed, part = partial, pending = stillPending; lock.unlock()
            let ok = pending == 0
            completion(ok, ok ? "sent" : "\(done) sent, \(part) partial, \(pending) queued")
        }
    }

    private static func findQueuedIndex(_ queued: [Payload], _ snapshot: Payload) -> Int? {
        // Stable per-entry UUID first (audit F3); exact snapshot next;
        // fallback identity only for legacy entries without one.
        if let qid = snapshot.queueID, let idx = queued.firstIndex(where: { $0.queueID == qid }) { return idx }
        return queued.firstIndex(of: snapshot)
            ?? queued.firstIndex(where: { $0.title == snapshot.title && $0.body == snapshot.body && $0.episodeID == snapshot.episodeID && $0.queuedAt == snapshot.queuedAt })
    }

    private static func backoffDelay(_ attempts: Int) -> TimeInterval {
        min(480.0, 60.0 * pow(2.0, Double(max(1, attempts) - 1))) // 60/120/240/480s
    }

    /// Applies one item's fan-out against the CURRENT entry (re-read here, not
    /// the stale snapshot): a channel leaves pending only if it was attempted
    /// in this fan-out and succeeded (or exhausted its attempts). Channels
    /// merged in while the fan-out was in flight were not attempted and stay
    /// pending. Returns true if still queued.
    private static func applyFlushOutcome(_ snapshot: Payload, outcomes: [ChannelOutcome]) -> Bool {
        queue.sync {
            var queued = queuedPayloadsLocked()
            guard let idx = findQueuedIndex(queued, snapshot) else { return !outcomes.isEmpty && !outcomes.allSatisfy { $0.ok } }
            let entry = queued[idx]
            guard !outcomes.isEmpty else { return true }
            var attempts = entry.attemptsByMethod ?? [:]
            // Per-channel counters always start at 0 (audit F6): the legacy
            // scalar belonged to whichever single channel was configured
            // pre-upgrade and must not seed other channels.
            for outcome in outcomes where attempts[outcome.method.rawValue] == nil {
                attempts[outcome.method.rawValue] = 0
            }
            var observedRetryAfter: TimeInterval = 0
            // Failed-and-not-exhausted channels from THIS fan-out.
            var failedRemaining: [NotifyMethod] = []
            for outcome in outcomes where !outcome.ok {
                let raw = outcome.method.rawValue
                if let retryAfter = outcome.retryAfter {
                    // 429: not a delivery failure — burn no attempt (audit #7-2).
                    observedRetryAfter = max(observedRetryAfter, retryAfter)
                    failedRemaining.append(outcome.method)
                    continue
                }
                let count = (attempts[raw] ?? 0) + 1
                attempts[raw] = count
                if count >= maxAttemptsPerChannel {
                    var fields: [String: Any] = ["attemptCount": count, "method": raw]
                    if let episodeID = entry.episodeID { fields["episodeID"] = episodeID }
                    EventLog.log(event: "notify_dropped", fields: fields)
                } else {
                    failedRemaining.append(outcome.method)
                }
            }
            // Owed set from the current entry; legacy (nil) = this fan-out's channels.
            // Channels not attempted here (merged in mid-flush) are preserved.
            let attempted = Set(outcomes.map(\.method))
            let currentPending: [NotifyMethod] = entry.pendingMethods.map {
                LidveroSettings.parseNotifyMethods($0.joined(separator: ","))
            } ?? outcomes.map(\.method)
            let remainingSet = Set(currentPending.filter { !attempted.contains($0) }).union(failedRemaining)
            let remaining = NotifyMethod.allCases.filter { remainingSet.contains($0) }
            if remaining.isEmpty {
                queued.remove(at: idx)
                persistLocked(queued)
                return false
            }
            var updated = entry
            updated.pendingMethods = remaining.map(\.rawValue)
            updated.attemptsByMethod = Dictionary(uniqueKeysWithValues: remaining.compactMap { method in
                attempts[method.rawValue].map { (method.rawValue, $0) }
            })
            updated.attemptCount = nil // per-method map is authoritative now (audit F6)
            guard !failedRemaining.isEmpty else {
                // Everything attempted succeeded; only unattempted legs remain.
                // Keep their attempt state/backoff untouched.
                queued[idx] = updated
                persistLocked(queued)
                return true
            }
            let maxAttempts = failedRemaining.map { attempts[$0.rawValue] ?? 1 }.max() ?? 1
            updated.attemptCount = maxAttempts
            updated.nextRetryAfter = Date().timeIntervalSince1970 + max(backoffDelay(maxAttempts), observedRetryAfter)
            queued[idx] = updated
            persistLocked(queued)
            return true
        }
    }

    private static func queuedPayloadsLocked() -> [Payload] {
        let store = LidveroSettings.store
        guard let data = store.data(forKey: queueKey) else { return [] }
        do {
            var decoded = try JSONDecoder().decode([Payload].self, from: data)
            for i in decoded.indices where decoded[i].queueID == nil { decoded[i].queueID = UUID().uuidString }
            return decoded
        } catch {
            EventLog.log(event: "notify_queue_decode_failed", fields: ["bytes": data.count])
            // B1 salvage: keep individually-valid elements instead of losing
            // the whole queue to one corrupt entry.
            if let array = (try? JSONSerialization.jsonObject(with: data)) as? [Any] {
                var kept: [Payload] = []
                var dropped = 0
                for element in array {
                    if let dict = element as? [String: Any],
                       let elementData = try? JSONSerialization.data(withJSONObject: dict),
                       let payload = try? JSONDecoder().decode(Payload.self, from: elementData) {
                        kept.append(payload)
                    } else { dropped += 1 }
                }
                // Quarantine the raw blob only if absent: never overwrite a previous quarantine.
                if store.object(forKey: "pendingNotifyCorrupt") == nil { store.set(data, forKey: "pendingNotifyCorrupt") }
                persistLocked(kept)
                // Quarantine RETAINED for recovery (audit M1): never deleted here.
                EventLog.log(event: "notify_queue_salvaged", fields: ["kept": kept.count, "dropped": dropped])
                return kept
            }
            // Top level is not an array: fall back to quarantine-all (old behavior).
            if store.object(forKey: "pendingNotifyCorrupt") == nil { store.set(data, forKey: "pendingNotifyCorrupt") }
            store.removeObject(forKey: queueKey)
            return []
        }
    }
    private static func persistLocked(_ list: [Payload]) {
        let store = LidveroSettings.store
        if list.isEmpty { store.removeObject(forKey: queueKey) }
        else if let data = try? JSONEncoder().encode(list) { store.set(data, forKey: queueKey) }
        else {
            EventLog.log(event: "notify_persist_failed", fields: ["count": list.count])
            var sanitized = list
            for i in sanitized.indices {
                if let v = sanitized[i].queuedAt, !v.isFinite { sanitized[i].queuedAt = nil }
                if let v = sanitized[i].nextRetryAfter, !v.isFinite { sanitized[i].nextRetryAfter = nil }
            }
            if let data = try? JSONEncoder().encode(sanitized) { store.set(data, forKey: queueKey) }
        }
    }

    static var queuedCount: Int { queue.sync { queuedPayloadsLocked().count } }

    // MARK: - Sanitization

    static func stripCRLF(_ s: String) -> String {  // internal: SMTPSession (file-scope) uses it
        s.filter { $0 != "\r" && $0 != "\n" && !( $0.unicodeScalars.contains { $0 < " " || $0 == "\u{7f}" }) }
    }
    private static func isValidAddressField(_ s: String) -> Bool {
        guard !s.isEmpty else { return false }
        return !s.unicodeScalars.contains { $0 < " " || $0 == "\u{7f}" || $0 == " " }
            && !s.contains("<") && !s.contains(">")
    }
    // MARK: - ntfy

    /// Refuses cross-host redirects for ntfy POSTs (topic travels in the
    /// path; a compromised/misdirected server must not bounce it elsewhere).
    private final class NtfyRedirectBlocker: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection newRequest: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            let sameHost = newRequest.url?.host?.lowercased() == task.originalRequest?.url?.host?.lowercased()
            completionHandler(sameHost ? newRequest : nil)
        }
    }

    private static let ntfySession: URLSession = {
        URLSession(configuration: .default, delegate: NtfyRedirectBlocker(), delegateQueue: nil)
    }()

    /// Same-host-only redirects for Telegram too: the bot token travels in
    /// the URL path and must never follow a cross-host bounce (audit #7-4).
    private static let telegramSession: URLSession = {
        URLSession(configuration: .default, delegate: NtfyRedirectBlocker(), delegateQueue: nil)
    }()

    private static func sendNtfy(settings: LidveroSettings, payload: Payload, completion: @escaping (Bool, String) -> Void) {
        let topic = settings.ntfyTopic.trimmingCharacters(in: .whitespaces)
        guard !topic.isEmpty else { completion(false, "ntfy topic not set"); return }
        let base = settings.ntfyServer.trimmingCharacters(in: .whitespaces)
        guard let baseURL = URL(string: base), let host = baseURL.host?.lowercased() else {
            completion(false, "bad ntfy URL"); return
        }
        guard let comps = URLComponents(string: base), comps.user == nil, comps.password == nil,
              comps.query == nil, comps.fragment == nil else {
            completion(false, "bad ntfy URL"); return
        }
        let isLocalhost = host == "localhost" || host == "127.0.0.1" || host == "::1"
        guard baseURL.scheme?.lowercased() == "https" || isLocalhost else {
            completion(false, "ntfy server must use https (localhost excepted)"); return
        }
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#")
        guard let encodedTopic = topic.addingPercentEncoding(withAllowedCharacters: allowed) else {
            completion(false, "bad ntfy topic"); return
        }
        let baseTrimmed = base.hasSuffix("/") ? String(base.dropLast()) : base
        guard let url = URL(string: "\(baseTrimmed)/\(encodedTopic)") else {
            completion(false, "bad ntfy URL"); return
        }
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.httpMethod = "POST"
        req.setValue(stripCRLF(payload.title), forHTTPHeaderField: "Title")
        req.setValue("high", forHTTPHeaderField: "Priority")
        req.setValue("warning", forHTTPHeaderField: "Tags")
        req.httpBody = Data(payload.body.utf8)
        ntfySession.dataTask(with: req) { _, resp, error in
            if let error { completion(false, "ntfy network error \((error as? URLError)?.code.rawValue ?? -1)"); return } // never localizedDescription: may embed URL/topic
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            completion((200..<300).contains(code), "ntfy HTTP \(code)")
        }.resume()
    }

    // MARK: - Telegram Bot API

    /// Shared Telegram token + chat guards for sendMessage / sendAudio /
    /// getUpdates. `error` is a sanitized, token-free message for callers
    /// that surface failures; polling callers ignore it and stay silent.
    /// True only when a poll loop can succeed (token + chat configured).
    /// Gates the poll task so an enabled-but-unconfigured method can't
    /// spin the 2s-floor loop forever (energy audit #6).
    static func telegramIsConfigured(settings: LidveroSettings) -> Bool {
        telegramCredentials(settings: settings).token != nil
    }

    private static func telegramCredentials(settings: LidveroSettings) -> (token: String?, chatID: String?, error: String?) {
        guard settings.notifyMethods.contains(.telegram) else { return (nil, nil, "Telegram not enabled") }
        // Token format: <numeric bot id>:<secret >=30 chars in [A-Za-z0-9_-]>.
        guard let token = Keychain.telegramToken(), !token.isEmpty else {
            return (nil, nil, "Telegram bot token missing/invalid in Keychain")
        }
        let parts = token.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2,
              !parts[0].isEmpty, parts[0].allSatisfy({ $0 >= "0" && $0 <= "9" }),
              parts[1].count >= 30,
              parts[1].allSatisfy({ $0 == "_" || $0 == "-" || ($0 >= "0" && $0 <= "9") || ($0 >= "A" && $0 <= "Z") || ($0 >= "a" && $0 <= "z") })
        else { return (nil, nil, "Telegram bot token missing/invalid in Keychain") }
        let rawChatID = settings.telegramChatID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawChatID.isEmpty, rawChatID.count <= 64,
              !rawChatID.unicodeScalars.contains(where: { $0 < " " || $0 == "\u{7f}" || $0.properties.isWhitespace }),
              let chatNumber = Int64(rawChatID)
        else { return (nil, nil, "Telegram chat ID not set/invalid") }
        // Canonical decimal form: inbound comparison uses Telegram's
        // numeric id string, so "0123" configs must not silently drop
        // every inbound command (audit #7-5).
        return (token, String(chatNumber), nil)
    }

    /// Shared Telegram completion mapping: sanitized network error / HTTP
    /// code / `ok:false` description. Never embeds the request URL (token).
    /// A present body must be Telegram's JSON envelope with genuine
    /// `ok:true` and a `result` object — a captive-portal 200/HTML or
    /// numeric-ok body is a failure, not a silent success (callers delete
    /// incident recordings on success). Empty body is a FAILURE (audit M4).
    private static func finishTelegram(data: Data?, resp: URLResponse?, error: Error?, successMessage: String,
                                       completion: @escaping (Bool, String, Int64?) -> Void) {
        if let error { completion(false, "Telegram network error \((error as? URLError)?.code.rawValue ?? -1)", nil); return } // never localizedDescription: may embed bot token URL
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let obj = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let retryAfter = obj.flatMap(Self.telegramRetryAfter)
        let retrySuffix = retryAfter.map { " retry_after=\(Int($0))" } ?? ""
        guard (200..<300).contains(code) else { completion(false, "Telegram HTTP \(code)\(retrySuffix)", nil); return }
        guard let obj, Self.telegramOKIsTrue(obj), obj["result"] is [String: Any] else {
            completion(false, "Telegram: unexpected response\(retrySuffix)", nil); return
        }
        let messageID = (obj["result"] as? [String: Any])?["message_id"].flatMap { ($0 as? NSNumber)?.int64Value }
        completion(true, successMessage, messageID)
    }

    /// Genuine JSON `true` only — numeric 1 must not pass as delivered (audit #7-6).
    static func telegramOKIsTrue(_ obj: [String: Any]) -> Bool {
        guard let ok = obj["ok"] as? NSNumber else { return false }
        return CFGetTypeID(ok) == CFBooleanGetTypeID() && ok.boolValue
    }

    static func telegramRetryAfter(_ obj: [String: Any]) -> TimeInterval? {
        guard let params = obj["parameters"] as? [String: Any],
              let retry = (params["retry_after"] as? NSNumber)?.doubleValue, retry > 0 else { return nil }
        return retry
    }

    /// Truncate to a UTF-16 budget on grapheme boundaries (Telegram counts
    /// UTF-16 units; Swift prefix counts graphemes — audit #7-7).
    static func truncateUTF16(_ s: String, limit: Int) -> String {
        guard s.utf16.count > limit else { return s }
        var out = ""
        var used = 0
        for ch in s {
            let w = ch.utf16.count
            if used + w > limit { break }
            out.append(ch); used += w
        }
        return out
    }

    private static func sendTelegram(settings: LidveroSettings, payload: Payload, completion: @escaping (Bool, String) -> Void) {
        let creds = telegramCredentials(settings: settings)
        guard let token = creds.token, let chatID = creds.chatID else {
            completion(false, creds.error ?? "Telegram bot token missing/invalid in Keychain"); return
        }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.telegram.org"
        components.path = "/bot\(token)/sendMessage"
        guard let url = components.url else { completion(false, "Telegram: bad URL"); return }
        let text = truncateUTF16(stripCRLF(payload.title) + "\n\n" + stripCRLF(payload.body), limit: 4096)
        var bodyObject: [String: Any] = ["chat_id": chatID, "text": text, "disable_web_page_preview": true]
        if let buttons = payload.telegramButtons, !buttons.isEmpty {
            bodyObject["reply_markup"] = ["inline_keyboard": buttons.map { row in row.map { ["text": $0.text, "callback_data": $0.data] } }]
        }
        guard let bodyData = try? JSONSerialization.data(withJSONObject: bodyObject) else { completion(false, "Telegram: bad message encoding"); return }
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = bodyData
        telegramSession.dataTask(with: req) { data, resp, error in
            finishTelegram(data: data, resp: resp, error: error, successMessage: "Telegram sent") { ok, msg, messageID in
                // Track episode alerts so cleanup can annotate the message
                // with the outcome and strip its buttons (one-shot take).
                if ok, let messageID, let episodeID = payload.episodeID {
                    Self.storeAlertMessage(episodeID: episodeID, messageID: messageID, text: text)
                }
                completion(ok, msg)
            }
        }.resume()
    }

    // MARK: - Alert message lifecycle (edit on resolution, button answers)

    private static var alertMessages: [String: (messageID: Int64, text: String)] = [:]
    private static let alertMessagesLock = NSLock()

    private static func storeAlertMessage(episodeID: String, messageID: Int64, text: String) {
        alertMessagesLock.lock(); alertMessages[episodeID] = (messageID, text); alertMessagesLock.unlock()
    }

    /// Removes and returns the tracked alert message for an episode (one-shot).
    static func takeAlertMessage(episodeID: String) -> (messageID: Int64, text: String)? {
        alertMessagesLock.lock(); defer { alertMessagesLock.unlock() }
        return alertMessages.removeValue(forKey: episodeID)
    }

    /// editMessageText, fire-and-forget. `buttons == nil` leaves the
    /// keyboard untouched; an empty array strips it (episode over); a
    /// non-empty array replaces it (toggle panels edit in place).
    static func editTelegramMessage(settings: LidveroSettings, messageID: Int64, text: String, buttons: [[TelegramButton]]?) {
        let creds = telegramCredentials(settings: settings)
        guard let token = creds.token, let chatID = creds.chatID else { return }
        var components = URLComponents()
        components.scheme = "https"; components.host = "api.telegram.org"
        components.path = "/bot\(token)/editMessageText"
        guard let url = components.url else { return }
        var body: [String: Any] = ["chat_id": chatID, "message_id": messageID,
                                   "text": truncateUTF16(stripCRLF(text), limit: 4096),
                                   "disable_web_page_preview": true]
        if let buttons {
            body["reply_markup"] = ["inline_keyboard": buttons.map { row in row.map { ["text": $0.text, "callback_data": $0.data] } }]
        }
        guard let bodyData = try? JSONSerialization.data(withJSONObject: body) else { return }
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = bodyData
        telegramSession.dataTask(with: req) { data, resp, error in
            finishTelegram(data: data, resp: resp, error: error, successMessage: "Telegram edited") { ok, msg, _ in
                if !ok { EventLog.log(event: "telegram_edit_failed", fields: ["msg": msg]) }
            }
        }.resume()
    }

    /// answerCallbackQuery: the toast that stops the client's spinner.
    /// Fire-and-forget; a failed toast is cosmetic only.
    static func answerTelegramCallback(settings: LidveroSettings, queryID: String, text: String) {
        let creds = telegramCredentials(settings: settings)
        guard let token = creds.token else { return }
        var components = URLComponents()
        components.scheme = "https"; components.host = "api.telegram.org"
        components.path = "/bot\(token)/answerCallbackQuery"
        guard let url = components.url else { return }
        guard let bodyData = try? JSONSerialization.data(withJSONObject: [
            "callback_query_id": queryID,
            "text": truncateUTF16(stripCRLF(text), limit: 200),
        ]) else { return }
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = bodyData
        telegramSession.dataTask(with: req) { _, _, _ in }.resume()
    }

    /// Sends an audio file to the configured Telegram chat (multipart/form-data).
    /// Used for incident recordings only; the file is deleted by the caller
    /// after a successful send.
    static func sendTelegramAudio(settings: LidveroSettings, fileURL: URL, caption: String, completion: @escaping (Bool, String) -> Void) {
        sendTelegramAudioOnce(settings: settings, fileURL: fileURL, caption: caption, allowRetry: true, completion: completion)
    }

    private static func sendTelegramAudioOnce(settings: LidveroSettings, fileURL: URL, caption: String, allowRetry: Bool, completion: @escaping (Bool, String) -> Void) {
        let creds = telegramCredentials(settings: settings)
        guard let token = creds.token, let chatID = creds.chatID else {
            completion(false, creds.error ?? "Telegram bot token missing/invalid in Keychain"); return
        }
        // Size-check from attributes BEFORE reading (audit H2), then read +
        // build the multipart body off the calling (main-actor) thread.
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              let size = attrs[.size] as? NSNumber else {
            completion(false, "recording unreadable"); return
        }
        guard size.uint64Value <= 20 * 1024 * 1024 else {
            completion(false, "recording too large"); return
        }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.telegram.org"
        components.path = "/bot\(token)/sendAudio"
        guard let url = components.url else { completion(false, "Telegram: bad URL"); return }
        DispatchQueue.global(qos: .utility).async {
            guard let handle = try? FileHandle(forReadingFrom: fileURL) else {
                completion(false, "recording unreadable"); return
            }
            defer { try? handle.close() }
            guard let fileData = try? handle.read(upToCount: 20 * 1024 * 1024 + 1), !fileData.isEmpty, fileData.count <= 20 * 1024 * 1024 else {
                completion(false, "recording too large"); return
            }
            let boundary = "LidveroBoundary\(UUID().uuidString)"
            var body = Data()
            func appendField(_ name: String, _ value: String) {
                body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
            }
            appendField("chat_id", chatID)
            appendField("caption", truncateUTF16(stripCRLF(caption), limit: 1024))
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"audio\"; filename=\"recording.m4a\"\r\nContent-Type: audio/mp4\r\n\r\n".utf8))
            body.append(fileData)
            body.append(Data("\r\n--\(boundary)--\r\n".utf8))
            var req = URLRequest(url: url, timeoutInterval: 30)
            req.httpMethod = "POST"
            req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            req.httpBody = body
            telegramSession.dataTask(with: req) { data, resp, error in
                finishTelegram(data: data, resp: resp, error: error, successMessage: "Telegram audio sent") { ok, msg, _ in
                    if !ok, allowRetry, let retryAfter = parseRetryAfter(msg) {
                        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + retryAfter + 0.5) {
                            sendTelegramAudioOnce(settings: settings, fileURL: fileURL, caption: caption, allowRetry: false, completion: completion)
                        }
                    } else {
                        completion(ok, msg)
                    }
                }
            }.resume()
        }
    }

    /// Register the command menu with Telegram (setMyCommands) so the bot
    /// client shows /status /siren /silence /arm /disarm /help. Once per
    /// process, fire-and-forget; failures are logged once and retried next
    /// launch (polling itself does not depend on this).
    private static var didRegisterCommands = false
    private static let registerLock = NSLock()
    static func registerBotCommands(settings: LidveroSettings) {
        registerLock.lock()
        let already = didRegisterCommands
        registerLock.unlock()
        guard !already else { return }
        // Reuse the shared validator (token format + chat) — audit L2.
        // The one-shot flag is claimed only on verified success (audit M2).
        guard let token = telegramCredentials(settings: settings).token else { return }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.telegram.org"
        components.path = "/bot\(token)/setMyCommands"
        guard let url = components.url else { return }
        let commands: [[String: String]] = [
            ["command": "status", "description": "Show Lidvero status"],
            ["command": "check", "description": "Check the phone now"],
            ["command": "siren", "description": "Start the siren now"],
            ["command": "silence", "description": "Stop the siren"],
            ["command": "arm", "description": "Arm protection"],
            ["command": "disarm", "description": "Disarm for 1 hour"],
            ["command": "snooze", "description": "Pause protection (minutes)"],
            ["command": "sensors", "description": "Extra sensors on/off"],
            ["command": "settings", "description": "Lidvero settings and switches"],
            ["command": "log", "description": "Recent Lidvero events"],
            ["command": "history", "description": "Recent phone checks"],
            ["command": "test", "description": "Send a test alert"],
            ["command": "help", "description": "Show Lidvero commands"],
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: ["commands": commands]) else { return }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = body
        telegramSession.dataTask(with: req) { data, resp, error in
            // Require Telegram's ok:true envelope (audit M3), like sends.
            let registered = error == nil
                && ((resp as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? false)
                && (data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["ok"] as? NSNumber)?.boolValue == true
            registerLock.lock(); didRegisterCommands = registered; registerLock.unlock()
            if !registered { EventLog.log(event: "bot_commands_register_failed") }
        }.resume()
    }

    /// Pure whitelist predicate (unit-tested in selftest): private chat +
    /// exact configured chat ID. The chat IS the credential for codeless
    /// commands, so this filter is security-critical.
    static func chatIsWhitelisted(chatID: String, configuredChatID: String, type: String?) -> Bool {
        type == "private" && !configuredChatID.isEmpty && chatID == configuredChatID
    }

    /// Sender binding (F6): the update's `from.id` must equal the configured
    /// chat ID exactly (Int64 compare). Fail-closed: a missing from/id or a
    /// non-numeric configured ID never matches.
    private static func senderMatches(_ from: Any?, configuredChatID: String) -> Bool {
        guard let expected = Int64(configuredChatID),
              let id = (from as? [String: Any])?["id"] as? NSNumber else { return false }
        return id.int64Value == expected
    }

    /// Parses one raw Telegram update into a whitelisted command or button
    /// tap. Pure (clock injected) so the security filter is unit-tested
    /// without the network. Offset advancement stays in pollOnce: every
    /// update is consumed whether accepted or not.
    static func parseTelegramUpdate(_ update: [String: Any], configuredChatID: String, now: TimeInterval) -> ParsedTelegramUpdate? {
        let uid = (update["update_id"] as? NSNumber)?.int64Value ?? 0
        if let message = update["message"] as? [String: Any],
           let chat = message["chat"] as? [String: Any],
           let chatNumber = chat["id"] as? NSNumber,
           let text = message["text"] as? String,
           chatIsWhitelisted(chatID: String(chatNumber.int64Value), configuredChatID: configuredChatID, type: chat["type"] as? String),
           senderMatches(message["from"], configuredChatID: configuredChatID),
           text.count <= 200,
           let rawDate = (message["date"] as? NSNumber)?.doubleValue {
            // Freshness fail-closed (audit #7-3): numeric date required,
            // ms normalized, future skew beyond 120 s rejected.
            let sentAt = rawDate > 1e11 ? rawDate / 1000 : rawDate
            let age = now - sentAt
            guard age <= 600, age >= -120 else { return nil }
            return .command(RemoteCommand(text: text, messageID: (message["message_id"] as? NSNumber)?.int64Value ?? 0, updateID: uid))
        }
        if let query = update["callback_query"] as? [String: Any],
           let queryID = query["id"] as? String,
           let data = query["data"] as? String, data.count <= 64,
           let message = query["message"] as? [String: Any],
           let chat = message["chat"] as? [String: Any],
           let chatNumber = chat["id"] as? NSNumber,
           chatIsWhitelisted(chatID: String(chatNumber.int64Value), configuredChatID: configuredChatID, type: chat["type"] as? String),
           senderMatches(query["from"], configuredChatID: configuredChatID) {
            // No freshness check: callback_query carries no date; replay
            // protection is the executed-update-id dedupe in Engine.
            return .callback(RemoteCallback(queryID: queryID, data: data, messageID: (message["message_id"] as? NSNumber)?.int64Value ?? 0, updateID: uid))
        }
        return nil
    }

    // MARK: - Remote actions, argument parsers (pure)

    /// Button callback_data -> action. Unknown data is nil (toast only).
    static func remoteAction(fromCallbackData data: String) -> RemoteAction? {
        switch data {
        case "act:arm": return .arm
        case "act:disarm": return .disarm
        case "act:silence": return .silence
        case "act:siren": return .siren
        case "act:status": return .status
        case "act:check": return .check
        case "act:snooze60": return .snooze(minutes: 60)
        case "act:sensors": return .sensors
        case "act:settings": return .settings
        case "tog:recording": return .toggleRecording
        case "tog:confirmbefore": return .toggleConfirmBeforeSiren
        case "tog:powerdisconnect": return .toggleCheckOnPowerDisconnect
        case "tog:lanprobe": return .toggleLanProbe
        case "tog:usbprobe": return .toggleUsbProbe
        default:
            // togset:<key>:<0|1> — set-to-value (F4). Malformed shapes nil.
            if data.hasPrefix("togset:") {
                let parts = data.dropFirst("togset:".count).split(separator: ":", omittingEmptySubsequences: false)
                guard parts.count == 2, let on = ["0": false, "1": true][String(parts[1])] else { return nil }
                switch String(parts[0]) {
                case "recording": return .setRecording(on)
                case "confirmbefore": return .setConfirmBeforeSiren(on)
                case "powerdisconnect": return .setCheckOnPowerDisconnect(on)
                case "lanprobe": return .setLanProbe(on)
                case "usbprobe": return .setUsbProbe(on)
                default:
                    if let signal = SensorSignal(rawValue: String(parts[0])) {
                        return .setSignal(signal, on: on)
                    }
                    return nil
                }
            }
            // Legacy tog:<key> — flip (compat for panels already in history).
            if data.hasPrefix("tog:"), let signal = SensorSignal(rawValue: String(data.dropFirst(4))) {
                return .toggleSignal(signal)
            }
            return nil
        }
    }

    /// /snooze minutes: explicit value clamped to 10...720; absent,
    /// garbage or negative falls back to 60 (the /disarm duration).
    static func parseSnoozeMinutes(_ args: [String]) -> Int {
        guard let first = args.first, let value = Int(first), value >= 0 else { return 60 }
        return min(720, max(10, value))
    }

    /// /log and /history count argument: default when absent/garbage,
    /// clamped to 1...maxCount.
    static func parseCountArg(_ args: [String], defaultCount: Int, maxCount: Int) -> Int {
        guard let first = args.first, let value = Int(first) else { return defaultCount }
        return min(maxCount, max(1, value))
    }

    /// Numeric settings writable via /set (values are clamped again in
    /// LidveroSettings' own setters, so Telegram can never store out-of-range).
    static let remoteSettableKeys: Set<String> = ["warning", "retries", "timeout", "batteryfloor", "alarmseconds", "idleguard", "recordingminutes", "lidangle", "unlockpause", "instantsiren"]

    static func parseSetCommand(_ parts: [String]) -> RemoteSetCommand? {
        guard parts.count >= 3, parts[0].lowercased() == "/set", remoteSettableKeys.contains(parts[1].lowercased()) else { return nil }
        return RemoteSetCommand(key: parts[1].lowercased(), rawValue: parts[2])
    }

    // MARK: - Inline keyboards (labels live in UICopy)

    static func alarmKeyboard() -> [[TelegramButton]] {
        [[TelegramButton(text: UICopy.Notifications.btnSilenceSiren, data: "act:silence")],
         [TelegramButton(text: UICopy.Notifications.btnDisarm, data: "act:disarm"),
          TelegramButton(text: UICopy.Notifications.btnStatus, data: "act:status")]]
    }

    static func statusKeyboard(armed: Bool, snoozed: Bool) -> [[TelegramButton]] {
        var rows: [[TelegramButton]] = []
        if snoozed || !armed {
            rows.append([TelegramButton(text: UICopy.Notifications.btnArm, data: "act:arm")])
        } else {
            rows.append([TelegramButton(text: UICopy.Notifications.btnDisarm, data: "act:disarm"),
                         TelegramButton(text: UICopy.Notifications.btnSnooze1h, data: "act:snooze60")])
        }
        rows.append([TelegramButton(text: UICopy.Notifications.btnCheckPhone, data: "act:check"),
                     TelegramButton(text: UICopy.Notifications.btnStatus, data: "act:status")])
        rows.append([TelegramButton(text: UICopy.Notifications.btnSensors, data: "act:sensors"),
                     TelegramButton(text: UICopy.Notifications.btnSettings, data: "act:settings")])
        return rows
    }

    static func sensorSignalTitle(_ signal: SensorSignal) -> String {
        switch signal {
        case .motion: return UICopy.Notifications.sensorTitleMotion
        case .imu: return UICopy.Notifications.sensorTitleImu
        case .light: return UICopy.Notifications.sensorTitleLight
        case .camera: return UICopy.Notifications.sensorTitleCamera
        case .microphone: return UICopy.Notifications.sensorTitleMicrophone
        case .remoteSession: return UICopy.Notifications.sensorTitleRemoteSession
        case .diskAttach: return UICopy.Notifications.sensorTitleDiskAttach
        }
    }

    static func sensorsKeyboard(enabled: Set<SensorSignal>) -> [[TelegramButton]] {
        SensorSignal.allCases.map { signal in
            let on = enabled.contains(signal)
            // togset carries the desired state (!current at render), F4.
            return [TelegramButton(text: "\(sensorSignalTitle(signal)) — \(on ? "on" : "off")", data: "togset:\(signal.rawValue):\(on ? 0 : 1)")]
        }
    }

    static func settingsKeyboard(recording: Bool, confirmBeforeSiren: Bool,
                                 checkOnPowerDisconnect: Bool, lanProbe: Bool, usbProbe: Bool) -> [[TelegramButton]] {
        func row(_ title: String, _ on: Bool, _ data: String) -> [TelegramButton] {
            [TelegramButton(text: "\(title) — \(on ? "on" : "off")", data: data)]
        }
        // togset carries the desired state (!current at render), F4.
        return [
            row(UICopy.Notifications.settingTitleRecording, recording, "togset:recording:\(recording ? 0 : 1)"),
            row(UICopy.Notifications.settingTitleConfirm, confirmBeforeSiren, "togset:confirmbefore:\(confirmBeforeSiren ? 0 : 1)"),
            row(UICopy.Notifications.settingTitlePowerDisconnect, checkOnPowerDisconnect, "togset:powerdisconnect:\(checkOnPowerDisconnect ? 0 : 1)"),
            row(UICopy.Notifications.settingTitleLanProbe, lanProbe, "togset:lanprobe:\(lanProbe ? 0 : 1)"),
            row(UICopy.Notifications.settingTitleUsbProbe, usbProbe, "togset:usbprobe:\(usbProbe ? 0 : 1)"),
        ]
    }

    // MARK: - Remote status/log formatting (pure)

    static func snoozeRemainingText(_ seconds: TimeInterval) -> String {
        if seconds < 60 { return "under a minute left" }
        if seconds < 3600 { return "\(Int((seconds / 60).rounded(.up))) min left" }
        let hours = Int(seconds / 3600)
        let minutes = Int(seconds.truncatingRemainder(dividingBy: 3600) / 60)
        return minutes > 0 ? "\(hours) h \(minutes) min left" : "\(hours) h left"
    }

    static func checkAgeText(_ seconds: TimeInterval) -> String {
        if seconds < 60 { return "just now" }
        if seconds < 3600 { return "\(Int(seconds / 60)) min ago" }
        if seconds < 86_400 { return "\(Int(seconds / 3600)) h ago" }
        return "\(Int(seconds / 86_400)) d ago"
    }

    static func sensorsStatusLine(_ enabled: Set<SensorSignal>) -> String? {
        let names = SensorSignal.allCases.filter { enabled.contains($0) }.map { sensorSignalTitle($0).lowercased() }
        guard !names.isEmpty else { return nil }
        return "Extra sensors on: \(names.joined(separator: ", "))"
    }

    /// Maps raw event-log JSONL lines to plain one-liners for /log.
    /// Newest lines last; garbage lines skipped.
    static func remoteLogLines(fromJSONLines lines: [String], limit: Int) -> [String] {
        var out: [String] = []
        for line in lines {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let event = obj["event"] as? String else { continue }
            let desc = LogEventMapper.describe(event: event, fields: obj)
            let time = (obj["ts"] as? String).map { remoteClockText($0) } ?? "--:--:--"
            out.append("\(time) — \(desc.plainText)")
        }
        return Array(out.suffix(max(0, limit)))
    }

    static func remoteHistoryText(_ results: [(ts: String, result: String)]) -> String {
        guard !results.isEmpty else { return "No phone checks yet." }
        return results.map { result in
            "\(remoteClockText(result.ts, short: true)) — \(LogEventMapper.describe(event: "check_result", fields: ["result": result.result]).plainText)"
        }.joined(separator: "\n")
    }

    /// ISO8601 log timestamp -> local clock text (HH:mm:ss, or HH:mm short).
    static func remoteClockText(_ iso: String, short: Bool = false) -> String {
        guard let date = ISO8601DateFormatter().date(from: iso) else { return "--:--:--" }
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = short ? "HH:mm" : "HH:mm:ss"
        return fmt.string(from: date)
    }

    /// One long-poll of Telegram `getUpdates`. Returns only commands and
    /// button taps that came from the configured chat; the offset advances
    /// past every update seen so foreign-chat messages are never re-read.
    /// Token errors stay silent.
    static func pollOnce(settings: LidveroSettings, offset: Int64) async -> (offset: Int64, commands: [RemoteCommand], callbacks: [RemoteCallback], retryAfter: TimeInterval) {
        let creds = telegramCredentials(settings: settings)
        guard let token = creds.token, let chatID = creds.chatID else { return (offset, [], [], 0) }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.telegram.org"
        components.path = "/bot\(token)/getUpdates"
        components.queryItems = [
            URLQueryItem(name: "offset", value: String(offset)),
            URLQueryItem(name: "timeout", value: "20"),
        ]
        guard let url = components.url else { return (offset, [], [], 0) }
        var req = URLRequest(url: url, timeoutInterval: 30)
        req.httpMethod = "GET"
        guard let (data, resp) = try? await telegramSession.data(for: req) else { return (offset, [], [], 0) }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let retryAfter = obj.flatMap(Self.telegramRetryAfter) ?? 0
        guard (200..<300).contains(code), let obj, Self.telegramOKIsTrue(obj), let rawResult = obj["result"] as? [Any] else { return (offset, [], [], retryAfter) }
        var newOffset = offset
        var commands: [RemoteCommand] = []
        var callbacks: [RemoteCallback] = []
        let now = Date().timeIntervalSince1970
        for element in rawResult {
            guard let update = element as? [String: Any] else { continue }
            let uid = (update["update_id"] as? NSNumber)?.int64Value ?? 0
            if uid > 0 { newOffset = max(newOffset, uid == Int64.max ? uid : uid &+ 1) }
            // Poison-pill guard (F4): updates without a positive id are
            // dropped, never executed and never advance the offset.
            guard uid > 0, let parsed = Self.parseTelegramUpdate(update, configuredChatID: chatID, now: now) else { continue }
            switch parsed {
            case .command(let c): commands.append(c)
            case .callback(let c): callbacks.append(c)
            }
        }
        return (newOffset, commands, callbacks, retryAfter)
    }

    // MARK: - SMTP (implicit TLS, Gmail submission port 465)

    private static func sendSMTP(settings: LidveroSettings, payload: Payload, completion: @escaping (Bool, String) -> Void) {
        // Hard guard FIRST: never touch the Keychain for any other destination.
        guard settings.smtpHost == "smtp.gmail.com", settings.smtpPort == 465 else {
            completion(false, "SMTP refused: only smtp.gmail.com:465 is allowed (got \(stripCRLF(settings.smtpHost)):\(settings.smtpPort))")
            return
        }
        guard isValidAddressField(settings.smtpUser), isValidAddressField(settings.smtpTo) else {
            completion(false, "SMTP user/recipient invalid (CR/LF/control/space/<> not allowed)")
            return
        }
        guard let password = Keychain.password(), !password.isEmpty else {
            completion(false, "SMTP app password not in Keychain"); return
        }
        let host = settings.smtpHost
        let port = NWEndpoint.Port(rawValue: UInt16(settings.smtpPort)) ?? 465
        let conn = NWConnection(host: NWEndpoint.Host(host), port: port, using: .tls)
        let finishLock = NSLock()
        var finished = false
        func finish(_ ok: Bool, _ msg: String) {
            finishLock.lock()
            guard !finished else { finishLock.unlock(); return }
            finished = true
            finishLock.unlock()
            conn.stateUpdateHandler = nil // break session↔connection cycle (audit SMTP#5)
            conn.cancel()
            completion(ok, msg)
        }
        let session = SMTPSession(conn: conn, settings: settings, password: password, payload: payload, finish: finish)
        conn.stateUpdateHandler = { state in
            switch state {
            case .ready: session.start()
            case .failed(let err): finish(false, "SMTP connect: error \(sanitizedNWErrorCode(err))")
            default: break
            }
        }
        conn.start(queue: .global(qos: .utility))
        DispatchQueue.global().asyncAfter(deadline: .now() + 15) { finish(false, "SMTP timeout") }
    }
}

/// Sequential SMTP dialogue over a NWConnection. Reads accumulate into a
/// buffer so split/coalesced packets and multiline replies are handled.
/// Every stage checks its reply code; any mismatch or I/O error fails.
private final class SMTPSession {
    private let conn: NWConnection
    private let settings: LidveroSettings
    private let password: String
    private let payload: Notifier.Payload
    private let finish: (Bool, String) -> Void
    private var buffer = Data()
    private let lock = NSLock()

    init(conn: NWConnection, settings: LidveroSettings, password: String, payload: Notifier.Payload,
         finish: @escaping (Bool, String) -> Void) {
        self.conn = conn; self.settings = settings; self.password = password
        self.payload = payload; self.finish = finish
    }

    func start() { readReply(expect: 220, stage: "greeting") { self.ehlo() } }

    private func ehlo() {
        send("EHLO lidvero.local\r\n", stage: "EHLO") {
            self.readReply(expect: 250, stage: "EHLO") { self.auth() }
        }
    }
    private func auth() {
        let token = Data([0] + Array(settings.smtpUser.utf8) + [0] + Array(password.utf8)).base64EncodedString()
        send("AUTH PLAIN \(token)\r\n", stage: "AUTH") {
            self.readReply(expect: 235, stage: "AUTH") { self.mailFrom() }
        }
    }
    private func mailFrom() {
        send("MAIL FROM: <\(settings.smtpUser)>\r\n", stage: "MAIL") {
            self.readReply(expect: 250, stage: "MAIL") { self.rcptTo() }
        }
    }
    private func rcptTo() {
        send("RCPT TO: <\(settings.smtpTo)>\r\n", stage: "RCPT") {
            self.readReply(expect: 250, stage: "RCPT") { self.dataCommand() }
        }
    }
    private func dataCommand() {
        send("DATA\r\n", stage: "DATA") {
            self.readReply(expect: 354, stage: "DATA") { self.sendBody() }
        }
    }
    private func sendBody() {
        let title = Notifier.stripCRLF(payload.title) // scalar-based: grapheme CRLF clusters cannot bypass (audit SMTP#1)
        let body = dotStuffBody(payload.body)
        let message = "Subject: \(title)\r\n\r\n\(body)\r\n.\r\n"
        send(message, stage: "BODY") {
            self.readReply(expect: 250, stage: "end of DATA") { self.quit() }
        }
    }
    private func quit() {
        // DATA 250 already accepted the mail: QUIT outcome is best-effort
        // and must never flip success to failure (duplicate-send, audit SMTP#2).
        send("QUIT\r\n", stage: "QUIT") {
            self.readReply(expect: 221, stage: "QUIT") { self.finish(true, "SMTP sent") }
        }
    }

    private func send(_ text: String, stage: String, next: @escaping () -> Void) {
        conn.send(content: Data(text.utf8), completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            if let error {
                if stage == "QUIT" { self.finish(true, "SMTP sent") }
                else { self.finish(false, "SMTP \(stage) send: error \(sanitizedNWErrorCode(error))") }
                return
            }
            next()
        })
    }

    /// Accumulates until a complete reply arrives; multiline replies
    /// (continuation lines "250-...") are consumed until the final "250 " line.
    private func readReply(expect: Int, stage: String, next: @escaping () -> Void) {
        if let code = consumeCompleteReply() {
            if code == expect { next() }
            else if stage == "QUIT" { finish(true, "SMTP sent") }
            else if code < 0 { finish(false, "SMTP \(stage): malformed reply") }
            else { finish(false, "SMTP \(stage): expected \(expect), got \(code)") }
            return
        }
        conn.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let error {
                if stage == "QUIT" { self.finish(true, "SMTP sent") }
                else { self.finish(false, "SMTP \(stage) receive: error \(sanitizedNWErrorCode(error))") }
                return
            }
            if let data, !data.isEmpty {
                self.lock.lock(); self.buffer.append(data); self.lock.unlock()
            }
            if let code = self.consumeCompleteReply() {
                if code == expect { next() }
                else if stage == "QUIT" { self.finish(true, "SMTP sent") }
                else if code < 0 { self.finish(false, "SMTP \(stage): malformed reply") }
                else { self.finish(false, "SMTP \(stage): expected \(expect), got \(code)") }
                return
            }
            if isComplete {
                if stage == "QUIT" { self.finish(true, "SMTP sent") }
                else { self.finish(false, "SMTP \(stage): connection closed") }
                return
            }
            self.readReply(expect: expect, stage: stage, next: next)
        }
    }

    /// Returns the reply code once a final line is buffered, else nil.
    /// Leftover bytes after the reply stay in the buffer for the next stage.
    private func consumeCompleteReply() -> Int? {
        lock.lock(); defer { lock.unlock() }
        if buffer.count > 64 * 1024 { return -3 } // unbounded guard (audit SMTP#3)
        guard let text = String(data: buffer, encoding: .utf8) else {
            // Invalid UTF-8 before first CRLF = malformed, not incomplete.
            if buffer.contains(13) || buffer.count > 4096 { return -1 }
            return nil
        }
        let lines = text.components(separatedBy: "\r\n")
        // Need a trailing empty element => last line terminated.
        guard let last = lines.last, last.isEmpty, lines.count >= 2 else { return nil }
        let complete = Array(lines.dropLast())
        for (i, line) in complete.enumerated() {
            guard line.count >= 3, let c = Int(line.prefix(3)) else { return -1 } // malformed complete line (audit SMTP#4)
            let sep = line.count >= 4 ? line[line.index(line.startIndex, offsetBy: 3)] : " "
            if sep == "-" { continue } // continuation: never final, even if last buffered (packet split)
            guard sep == " " || line.count == 3 else { return -1 }
            // Final line must use space (or be bare code); consume through it.
            let consumed = complete[0...i].joined(separator: "\r\n") + "\r\n"
            buffer = Data(buffer.dropFirst(consumed.utf8.count))
            if !buffer.isEmpty { return -2 } // leftover desync (audit SMTP#6)
            return c
        }
        return nil // only continuations buffered: wait for the rest
    }
}

/// Numeric code only: NWError's full description must never reach the log/UI.
private func sanitizedNWErrorCode(_ error: NWError) -> Int { (error as NSError).code }

private func dotStuffBody(_ body: String) -> String {
    let normalized = body.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    return normalized.split(separator: "\n", omittingEmptySubsequences: false)
        .map { $0.hasPrefix(".") ? ".\($0)" : String($0) }
        .joined(separator: "\r\n")
}
