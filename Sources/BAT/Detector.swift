import Foundation
import IOBluetooth

enum CheckResult: String {
    case found = "FOUND"
    case notFound = "NOT_FOUND"
    case unknown = "UNKNOWN"
}

struct CheckOutcome {
    var result: CheckResult
    var rssi: Int?
    var attempts: Int
    var elapsed: TimeInterval
    var detail: String
}

protocol PhoneDetector: Sendable {
    /// Synchronous. Call off the main thread — a page blocks up to the timeout.
    func checkOnce(address: String, timeoutSlots: UInt16, allowAlreadyConnected: Bool) -> CheckOutcome
    func checkWithRetries(address: String, retries: Int, timeoutSlots: UInt16, allowAlreadyConnected: Bool) -> CheckOutcome
}

extension PhoneDetector {
    // 3-arg convenience is load-bearing: existential dispatch (Engine) calls it.
    func checkWithRetries(address: String, retries: Int, timeoutSlots: UInt16) -> CheckOutcome {
        checkWithRetries(address: address, retries: retries, timeoutSlots: timeoutSlots, allowAlreadyConnected: true)
    }
}

/// Primary detector: Bluetooth Classic page by known address (spec §3).
/// UNKNOWN is never reported as absent: only a genuine page timeout (the
/// remote simply did not answer in time) is NOT_FOUND; permission, controller,
/// hardware and interrupted errors are UNKNOWN.
// @unchecked Sendable: sole stored state is ioLock, which serializes all IO.
final class BluetoothPageDetector: PhoneDetector, @unchecked Sendable {
    /// Serializes singleton-device operations (one IOBluetoothDevice per
    /// address per process; concurrent page/close races corrupt verdicts).
    private let ioLock = NSRecursiveLock()

    func checkOnce(address: String, timeoutSlots: UInt16, allowAlreadyConnected: Bool = true) -> CheckOutcome {
        ioLock.lock(); defer { ioLock.unlock() }
        let start = Date()
        guard timeoutSlots > 0 else {
            return .init(result: .unknown, rssi: nil, attempts: 0, elapsed: 0, detail: "zero page timeout")
        }
        // Validate shape first: IOBluetoothDevice(addressString:) is a
        // lenient nibble-stream parser that pages the WRONG device on
        // malformed input (audit #13). Exactly 12 hex digits required.
        let cleaned = address.components(separatedBy: CharacterSet(charactersIn: ":-").union(.whitespacesAndNewlines)).joined()
        guard cleaned.count == 12, cleaned.allSatisfy({ "0123456789abcdefABCDEF".contains($0) }),
              let phone = IOBluetoothDevice(addressString: address) else {
            return .init(result: .unknown, rssi: nil, attempts: 1,
                         elapsed: 0, detail: "bad Bluetooth address")
        }
        // Mac Bluetooth off (or permission denied surfaces here) -> UNKNOWN, not NOT_FOUND.
        let host = IOBluetoothHostController()
        if host.powerState == kBluetoothHCIPowerStateOFF {
            return .init(result: .unknown, rssi: nil, attempts: 1,
                         elapsed: 0, detail: "Mac Bluetooth is off")
        }
        let wasConnected = phone.isConnected()
        if allowAlreadyConnected, wasConnected {
            // Already connected (e.g. audio): FOUND, and leave the connection alone.
            let rawRSSI = phone.rawRSSI()
            return .init(result: .found, rssi: rawRSSI != 127 ? Int(rawRSSI) : nil, attempts: 1,
                         elapsed: Date().timeIntervalSince(start),
                         detail: "already connected")
        }
        let pageStart = Date()
        let code = phone.openConnection(nil, withPageTimeout: timeoutSlots, authenticationRequired: false)
        let pageElapsed = Date().timeIntervalSince(pageStart)
        let elapsed = Date().timeIntervalSince(start)
        if code == kIOReturnSuccess {
            // Header semantics (≥10.7): success means THIS call created the
            // link ("connection exists" is an error), so always tear down
            // what we created; verify + retry once (audit #13).
            let rawRSSI = phone.rawRSSI()
            let rssi = (phone.isConnected() && rawRSSI != 127) ? Int(rawRSSI) : nil
            var detail = wasConnected ? "already connected" : "page answered"
            if phone.closeConnection() != kIOReturnSuccess {
                _ = phone.closeConnection()
                detail += " (close failed)"
            }
            return .init(result: .found, rssi: rssi, attempts: 1, elapsed: elapsed, detail: detail)
        }
        return .init(result: Self.classify(code: code, elapsed: pageElapsed, timeoutSlots: timeoutSlots),
                     rssi: nil, attempts: 1, elapsed: elapsed,
                     detail: "page failed (code \(code))")
    }

    /// Only a genuine page timeout means "absent". Everything else — permission,
    /// controller/hardware errors, interrupted/aborted pages, and non-timeout
    /// errors returned immediately — is UNKNOWN. A generic error returned only
    /// after waiting out (nearly) the full page timeout is treated as a timeout.
    static func classify(code: IOReturn, elapsed: TimeInterval, timeoutSlots: UInt16) -> CheckResult {
        // `elapsed` is page-only (measured around openConnection by caller).
        guard timeoutSlots > 0 else { return .unknown }
        switch code {
        case kIOReturnTimeout:
            return .notFound
        case kIOReturnNotResponding, kIOReturnNotFound, kIOReturnError:
            // Only counts as a timeout if the page actually waited it out.
            let expected = TimeInterval(timeoutSlots) * 0.000625
            return elapsed >= expected * 0.9 ? .notFound : .unknown
        default:
            // All other codes (permission, controller, hardware, aborted)
            // are UNKNOWN — never proof of absence.
            return .unknown
        }
    }

    // Protocol witness: the 5-arg overload below (with `shouldContinue`) cannot
    // witness the 4-arg requirement, so this forwards with shouldContinue = nil.
    func checkWithRetries(address: String, retries: Int, timeoutSlots: UInt16, allowAlreadyConnected: Bool) -> CheckOutcome {
        checkWithRetries(address: address, retries: retries, timeoutSlots: timeoutSlots,
                         allowAlreadyConnected: allowAlreadyConnected, shouldContinue: nil)
    }

    /// `shouldContinue` is concrete-only (protocol unchanged; Engine passes nil
    /// via the existential). Checked between attempts and before the name-request
    /// fallback; when it returns false the last outcome is returned with
    /// " (cancelled)" appended to its detail.
    ///
    /// `address` may list several addresses separated by commas/semicolons; each
    /// is tried in order with the full retry loop. Precedence across addresses:
    /// FOUND if any address is found; else UNKNOWN if any address is UNKNOWN
    /// (absence cannot be proven); else NOT_FOUND. Single-address behavior is
    /// unchanged apart from the name-request fallback below. A single-address
    /// budget (retries × page + inter-attempt sleeps + one page for the name
    /// request) caps the whole multi-address check: probing stops before a new
    /// address or the name fallback once it is exceeded (checked only after
    /// `shouldContinue`), falling through to the precedence return with
    /// " (budget)" appended to its detail.
    func checkWithRetries(address: String, retries: Int, timeoutSlots: UInt16, allowAlreadyConnected: Bool = true,
                          shouldContinue: (() -> Bool)? = nil) -> CheckOutcome {
        let parsed = address.components(separatedBy: CharacterSet(charactersIn: ",;"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let addresses = parsed.isEmpty ? [address] : parsed
        let total = max(1, retries)
        let start = Date()
        // Single-address budget. 0.000625 s/slot is classify's conversion above.
        // Measured wall-clock floor on this stack is ~15-20 s per page
        // regardless of slots (audit #13) — budget to reality, not slots.
        let pageTimeoutSeconds = max(TimeInterval(timeoutSlots) * 0.000625, 20.0)
        let interAttemptSleepSeconds: TimeInterval = 2.5
        let budget = Double(total) * pageTimeoutSeconds
            + interAttemptSleepSeconds * Double(max(0, total - 1))
            + pageTimeoutSeconds // name-request allowance
        var budgetExceeded = false
        var triedAddresses = 0
        var totalAttempts = 0
        var lastNotFound: CheckOutcome?
        var lastUnknown: CheckOutcome?

        func cancelledOutcome(_ base: CheckOutcome?) -> CheckOutcome {
            var out = base ?? lastUnknown ?? lastNotFound
                ?? .init(result: .unknown, rssi: nil, attempts: 0, elapsed: 0, detail: "no attempts")
            out.attempts = totalAttempts
            out.detail += " (cancelled)"
            return out
        }

        var isFirstAddress = true
        addressLoop: for addr in addresses {
            if !isFirstAddress {
                if let shouldContinue, !shouldContinue() { return cancelledOutcome(nil) }
                if Date().timeIntervalSince(start) > budget {
                    budgetExceeded = true
                    break addressLoop
                }
            }
            isFirstAddress = false
            triedAddresses += 1
            var last: CheckOutcome?
            for attempt in 1...total {
                if let shouldContinue, !shouldContinue() { return cancelledOutcome(last) }
                if Date().timeIntervalSince(start) >= budget {
                    budgetExceeded = true
                    break addressLoop
                }
                let out = checkOnce(address: addr, timeoutSlots: timeoutSlots, allowAlreadyConnected: allowAlreadyConnected)
                totalAttempts += 1
                last = out
                if out.result == .found {
                    var found = out
                    found.attempts = totalAttempts
                    return found
                }
                if out.result == .unknown { break } // retrying a dead controller is pointless
                if attempt < total { Thread.sleep(forTimeInterval: interAttemptSleepSeconds) }
            }
            guard let out = last else { continue }
            switch out.result {
            case .unknown:
                lastUnknown = out
            case .notFound:
                lastNotFound = out
                if let shouldContinue, !shouldContinue() { return cancelledOutcome(out) }
                if Date().timeIntervalSince(start) > budget {
                    budgetExceeded = true
                    break addressLoop
                }
                // Name-request fallback: a page can fail (e.g. device in sniff /
                // busy serving another link) while a name request still answers.
                // Synchronous (nil target); does not connect, so rssi stays nil.
                // Not counted in attempts (page attempts only). Failure leaves
                // the NOT_FOUND above unchanged.
                if let phone = IOBluetoothDevice(addressString: addr) {
                    // remoteNameRequest can return instant cached success
                    // WITHOUT paging on this macOS (audit #13 CRITICAL):
                    // accept only a name freshly fetched during this call.
                    let nameBefore = phone.name ?? ""
                    let nameStampBefore = phone.lastNameUpdate ?? .distantPast
                    let fallbackStart = Date()
                    ioLock.lock()
                    let nameCode = phone.remoteNameRequest(nil, withPageTimeout: timeoutSlots)
                    let fetchedName = phone.name
                    let fetchedStamp = phone.lastNameUpdate
                    ioLock.unlock()
                    if nameCode == kIOReturnSuccess,
                       let fetchedName, !fetchedName.isEmpty, fetchedName != nameBefore,
                       let stamp = fetchedStamp, stamp >= fallbackStart, stamp >= nameStampBefore {
                        return .init(result: .found, rssi: nil, attempts: totalAttempts,
                                     elapsed: Date().timeIntervalSince(start),
                                     detail: "name request answered")
                    }
                }
            case .found:
                break // unreachable: handled in the loop
            }
        }
        var result = lastUnknown ?? lastNotFound
            ?? .init(result: .unknown, rssi: nil, attempts: 0, elapsed: 0, detail: "no attempts")
        if budgetExceeded, lastUnknown == nil, lastNotFound != nil, triedAddresses < addresses.count {
            // Budget stopped us before every address was tried: absence is
            // unproven for the untried ones — UNKNOWN, never NOT_FOUND.
            result = .init(result: .unknown, rssi: nil, attempts: totalAttempts,
                           elapsed: Date().timeIntervalSince(start),
                           detail: "budget stopped before all addresses tried")
        }
        result.attempts = totalAttempts
        if budgetExceeded { result.detail += " (budget)" }
        return result
    }
}

/// Fake detector for state-machine tests (spec §10) and `selftest`.
/// @unchecked Sendable: all mutable state (script, _calls) is lock-protected.
final class FakeDetector: PhoneDetector, @unchecked Sendable {
    private let lock = NSLock()
    private var script: [CheckOutcome]
    private var _calls = 0
    var scripted: [CheckOutcome] {
        get { lock.withLock { script } }
        set { lock.withLock { script = newValue } }
    }
    var calls: Int { lock.withLock { _calls } }
    init(_ scripted: [CheckOutcome]) { script = scripted }

    func checkOnce(address: String, timeoutSlots: UInt16, allowAlreadyConnected: Bool = true) -> CheckOutcome {
        lock.withLock {
            _calls += 1
            return script.isEmpty
                ? .init(result: .unknown, rssi: nil, attempts: 1, elapsed: 0, detail: "fake script exhausted")
                : script.removeFirst()
        }
    }
    func checkWithRetries(address: String, retries: Int, timeoutSlots: UInt16, allowAlreadyConnected: Bool = true) -> CheckOutcome {
        let total = max(1, retries)
        var last: CheckOutcome?
        var attemptsMade = 0
        for attempt in 1...total {
            attemptsMade = attempt
            let out = checkOnce(address: address, timeoutSlots: timeoutSlots, allowAlreadyConnected: allowAlreadyConnected)
            last = out
            if out.result != .notFound { break }
        }
        guard var result = last else {
            return .init(result: .unknown, rssi: nil, attempts: 0, elapsed: 0, detail: "no attempts")
        }
        result.attempts = attemptsMade
        return result
    }
}
