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
    }

    private static let queueKey = "pendingNotify"
    /// Serializes ALL queue access (enqueue/flush/persist/remove).
    private static let queue = DispatchQueue(label: "com.bat.notify.queue")

    static func send(settings: BATSettings, payload: Payload, completion: @escaping (Bool, String) -> Void) {
        switch settings.notifyMethod {
        case .none:
            completion(true, "not configured")
        case .ntfy:
            sendNtfy(settings: settings, payload: payload, completion: completion)
        case .smtp:
            sendSMTP(settings: settings, payload: payload, completion: completion)
        case .telegram:
            sendTelegram(settings: settings, payload: payload, completion: completion)
        }
    }

    // MARK: - Queue (retry on next wake / next send)

    static func enqueue(_ payload: Payload) {
        queue.sync {
            var queued = queuedPayloadsLocked()
            if let episodeID = payload.episodeID,
               queued.contains(where: { $0.episodeID == episodeID }) {
                EventLog.log(event: "notify_dedupe_skip", fields: ["episodeID": episodeID])
                return
            }
            var toEnqueue = payload
            if toEnqueue.queuedAt == nil { toEnqueue.queuedAt = Date().timeIntervalSince1970 }
            queued.append(toEnqueue)
            if queued.count > 50 {
                let dropped = queued.count - 50
                queued.removeFirst(dropped)
                EventLog.log(event: "notify_queue_trimmed", fields: ["dropped": dropped, "kept": queued.count])
            }
            persistLocked(queued)
        }
    }

    static func flush(settings: BATSettings, completion: ((Bool, String) -> Void)? = nil) {
        let now = Date().timeIntervalSince1970
        let queued = queue.sync { queuedPayloadsLocked() }
        guard !queued.isEmpty else { completion?(true, "queue empty"); return }
        guard settings.notifyMethod != .none else { completion?(false, "\(queued.count) queued (no method configured)"); return }
        // Entries still backing off are retained untouched and not attempted.
        let eligible = queued.filter { !($0.nextRetryAfter ?? 0 > now) }
        guard !eligible.isEmpty else { completion?(true, "\(queued.count) queued (backoff)"); return }
        // Do NOT wipe the queue up front: each payload is removed only after
        // its own send succeeds, so a crash mid-flush cannot lose mail.
        let lock = NSLock()
        var results: [Bool] = []
        let group = DispatchGroup()
        for payload in eligible {
            group.enter()
            send(settings: settings, payload: payload) { ok, _ in
                if ok { removeOne(payload) } else { recordFailure(payload) }
                lock.lock(); results.append(ok); lock.unlock()
                group.leave()
            }
        }
        group.notify(queue: .main) {
            lock.lock(); let snapshot = results; lock.unlock()
            completion?(snapshot.allSatisfy { $0 }, eligible.count == 1 ? "sent" : "\(snapshot.filter { $0 }.count)/\(eligible.count) sent")
        }
    }

    /// Failure bookkeeping for one attempted entry: bump attempts, schedule
    /// exponential backoff (60/120/240/480s), drop once attempts reach 5.
    private static func recordFailure(_ snapshot: Payload) {
        queue.sync {
            var queued = queuedPayloadsLocked()
            // Exact snapshot first; fall back to stable identity in case a
            // concurrent flush already mutated this entry's attempt state.
            guard let idx = queued.firstIndex(of: snapshot)
                ?? queued.firstIndex(where: { $0.title == snapshot.title && $0.body == snapshot.body && $0.episodeID == snapshot.episodeID && $0.queuedAt == snapshot.queuedAt })
            else { return }
            let entry = queued[idx]
            let attempts = (entry.attemptCount ?? 0) + 1
            if attempts >= 5 {
                queued.remove(at: idx)
                persistLocked(queued)
                var fields: [String: Any] = ["attemptCount": attempts]
                if let episodeID = entry.episodeID { fields["episodeID"] = episodeID }
                EventLog.log(event: "notify_dropped", fields: fields)
                return
            }
            var updated = entry
            updated.attemptCount = attempts
            updated.nextRetryAfter = Date().timeIntervalSince1970 + min(480.0, 60.0 * pow(2.0, Double(attempts - 1)))
            queued[idx] = updated
            persistLocked(queued)
        }
    }

    private static func removeOne(_ payload: Payload) {
        queue.sync {
            var queued = queuedPayloadsLocked()
            if let idx = queued.firstIndex(of: payload) {
                queued.remove(at: idx)
                persistLocked(queued)
            }
        }
    }

    private static func queuedPayloadsLocked() -> [Payload] {
        let store = BATSettings.store
        guard let data = store.data(forKey: queueKey) else { return [] }
        do {
            return try JSONDecoder().decode([Payload].self, from: data)
        } catch {
            EventLog.log(event: "notify_queue_decode_failed", fields: ["bytes": data.count])
            // B1 salvage: keep individually-valid elements instead of losing
            // the whole queue to one corrupt entry.
            if let array = (try? JSONSerialization.jsonObject(with: data)) as? [Any] {
                var kept: [Payload] = []
                var dropped = 0
                for element in array {
                    if let elementData = try? JSONSerialization.data(withJSONObject: element),
                       let payload = try? JSONDecoder().decode(Payload.self, from: elementData) {
                        kept.append(payload)
                    } else { dropped += 1 }
                }
                // Quarantine the raw blob only if absent: never overwrite a previous quarantine.
                if store.object(forKey: "pendingNotifyCorrupt") == nil { store.set(data, forKey: "pendingNotifyCorrupt") }
                persistLocked(kept)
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
        let store = BATSettings.store
        if list.isEmpty { store.removeObject(forKey: queueKey) }
        else if let data = try? JSONEncoder().encode(list) { store.set(data, forKey: queueKey) }
    }

    static var queuedCount: Int { queue.sync { queuedPayloadsLocked().count } }

    // MARK: - Sanitization

    private static func stripCRLF(_ s: String) -> String {
        s.filter { $0 != "\r" && $0 != "\n" && !( $0.unicodeScalars.contains { $0 < " " || $0 == "\u{7f}" }) }
    }
    private static func isValidAddressField(_ s: String) -> Bool {
        guard !s.isEmpty else { return false }
        return !s.unicodeScalars.contains { $0 < " " || $0 == "\u{7f}" || $0 == " " }
            && !s.contains("<") && !s.contains(">")
    }
    // MARK: - ntfy

    private static func sendNtfy(settings: BATSettings, payload: Payload, completion: @escaping (Bool, String) -> Void) {
        let topic = settings.ntfyTopic.trimmingCharacters(in: .whitespaces)
        guard !topic.isEmpty else { completion(false, "ntfy topic not set"); return }
        let base = settings.ntfyServer.trimmingCharacters(in: .whitespaces)
        guard let baseURL = URL(string: base), let host = baseURL.host?.lowercased() else {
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
        URLSession.shared.dataTask(with: req) { _, resp, error in
            if let error { completion(false, "ntfy network error \((error as? URLError)?.code.rawValue ?? -1)"); return } // never localizedDescription: may embed URL/topic
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            completion((200..<300).contains(code), "ntfy HTTP \(code)")
        }.resume()
    }

    // MARK: - Telegram Bot API

    private static func sendTelegram(settings: BATSettings, payload: Payload, completion: @escaping (Bool, String) -> Void) {
        // Token format: <numeric bot id>:<secret >=30 chars in [A-Za-z0-9_-]>.
        guard let token = Keychain.telegramToken(), !token.isEmpty else {
            completion(false, "Telegram bot token missing/invalid in Keychain"); return
        }
        let parts = token.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2,
              !parts[0].isEmpty, parts[0].allSatisfy({ $0 >= "0" && $0 <= "9" }),
              parts[1].count >= 30,
              parts[1].allSatisfy({ $0 == "_" || $0 == "-" || ($0 >= "0" && $0 <= "9") || ($0 >= "A" && $0 <= "Z") || ($0 >= "a" && $0 <= "z") })
        else { completion(false, "Telegram bot token missing/invalid in Keychain"); return }
        let chatID = settings.telegramChatID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !chatID.isEmpty, chatID.count <= 64,
              !chatID.unicodeScalars.contains(where: { $0 < " " || $0 == "\u{7f}" || $0.properties.isWhitespace })
        else { completion(false, "Telegram chat ID not set/invalid"); return }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.telegram.org"
        components.path = "/bot\(token)/sendMessage"
        guard let url = components.url else { completion(false, "Telegram: bad URL"); return }
        let text = stripCRLF(payload.title) + "\n\n" + stripCRLF(payload.body)
        guard let bodyData = try? JSONSerialization.data(withJSONObject: [
            "chat_id": chatID, "text": text, "disable_web_page_preview": true
        ]) else { completion(false, "Telegram: bad message encoding"); return }
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = bodyData
        URLSession.shared.dataTask(with: req) { data, resp, error in
            if let error { completion(false, "Telegram network error \((error as? URLError)?.code.rawValue ?? -1)"); return } // never localizedDescription: may embed bot token URL
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(code) else { completion(false, "Telegram HTTP \(code)"); return }
            if let data,
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let ok = (obj["ok"] as? NSNumber)?.boolValue, !ok {
                var message = "Telegram failed"
                if let errCode = (obj["error_code"] as? NSNumber)?.intValue {
                    message += ": error_code \(errCode)"
                }
                if let desc = obj["description"] as? String, !desc.isEmpty {
                    message += ": \(stripCRLF(desc))"
                }
                completion(false, message); return
            }
            completion(true, "Telegram sent")
        }.resume()
    }

    // MARK: - SMTP (implicit TLS, Gmail submission port 465)

    private static func sendSMTP(settings: BATSettings, payload: Payload, completion: @escaping (Bool, String) -> Void) {
        // Hard guard FIRST: never touch the Keychain for any other destination.
        guard settings.smtpHost == "smtp.gmail.com", settings.smtpPort == 465 else {
            completion(false, "SMTP refused: only smtp.gmail.com:465 is allowed (got \(settings.smtpHost):\(settings.smtpPort))")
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
            conn.cancel()
            completion(ok, msg)
        }
        let session = SMTPSession(conn: conn, settings: settings, password: password, payload: payload, finish: finish)
        conn.stateUpdateHandler = { state in
            switch state {
            case .ready: session.start()
            case .failed(let err): finish(false, "SMTP connect: \(err)")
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
    private let settings: BATSettings
    private let password: String
    private let payload: Notifier.Payload
    private let finish: (Bool, String) -> Void
    private var buffer = Data()
    private let lock = NSLock()

    init(conn: NWConnection, settings: BATSettings, password: String, payload: Notifier.Payload,
         finish: @escaping (Bool, String) -> Void) {
        self.conn = conn; self.settings = settings; self.password = password
        self.payload = payload; self.finish = finish
    }

    func start() { readReply(expect: 220, stage: "greeting") { self.ehlo() } }

    private func ehlo() {
        send("EHLO bat.local\r\n", stage: "EHLO") {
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
        let title = payload.title.filter { $0 != "\r" && $0 != "\n" }
        let body = dotStuffBody(payload.body)
        let message = "Subject: \(title)\r\n\r\n\(body)\r\n.\r\n"
        send(message, stage: "BODY") {
            self.readReply(expect: 250, stage: "end of DATA") { self.quit() }
        }
    }
    private func quit() {
        send("QUIT\r\n", stage: "QUIT") {
            self.readReply(expect: 221, stage: "QUIT") { self.finish(true, "SMTP sent") }
        }
    }

    private func send(_ text: String, stage: String, next: @escaping () -> Void) {
        conn.send(content: Data(text.utf8), completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            if let error { self.finish(false, "SMTP \(stage) send: \(error)"); return }
            next()
        })
    }

    /// Accumulates until a complete reply arrives; multiline replies
    /// (continuation lines "250-...") are consumed until the final "250 " line.
    private func readReply(expect: Int, stage: String, next: @escaping () -> Void) {
        if let code = consumeCompleteReply() {
            if code == expect { next() }
            else { finish(false, "SMTP \(stage): expected \(expect), got \(code)") }
            return
        }
        conn.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let error { self.finish(false, "SMTP \(stage) receive: \(error)"); return }
            if let data, !data.isEmpty {
                self.lock.lock(); self.buffer.append(data); self.lock.unlock()
            }
            if let code = self.consumeCompleteReply() {
                if code == expect { next() }
                else { self.finish(false, "SMTP \(stage): expected \(expect), got \(code)") }
                return
            }
            if isComplete { self.finish(false, "SMTP \(stage): connection closed"); return }
            self.readReply(expect: expect, stage: stage, next: next)
        }
    }

    /// Returns the reply code once a final line is buffered, else nil.
    /// Leftover bytes after the reply stay in the buffer for the next stage.
    private func consumeCompleteReply() -> Int? {
        lock.lock(); defer { lock.unlock() }
        guard let text = String(data: buffer, encoding: .utf8) else { return nil }
        let lines = text.components(separatedBy: "\r\n")
        // Need a trailing empty element => last line terminated.
        guard let last = lines.last, last.isEmpty, lines.count >= 2 else { return nil }
        let complete = Array(lines.dropLast())
        var code: Int?
        for (i, line) in complete.enumerated() {
            guard line.count >= 3, let c = Int(line.prefix(3)) else { return nil }
            code = c
            let sep = line.count >= 4 ? line[line.index(line.startIndex, offsetBy: 3)] : " "
            if sep == "-" && i < complete.count - 1 { continue } // continuation
            // Final line must use space (or be bare code); consume through it.
            let consumed = complete[0...i].joined(separator: "\r\n") + "\r\n"
            buffer = Data(buffer.dropFirst(consumed.utf8.count))
            return c
        }
        return code
    }
}

private func dotStuffBody(_ body: String) -> String {
    let normalized = body.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    return normalized.split(separator: "\n", omittingEmptySubsequences: false)
        .map { $0.hasPrefix(".") ? ".\($0)" : String($0) }
        .joined(separator: "\r\n")
}
