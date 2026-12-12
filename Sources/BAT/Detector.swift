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

protocol PhoneDetector {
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
final class BluetoothPageDetector: PhoneDetector {

    func checkOnce(address: String, timeoutSlots: UInt16, allowAlreadyConnected: Bool = true) -> CheckOutcome {
        let start = Date()
        guard let phone = IOBluetoothDevice(addressString: address) else {
            return .init(result: .unknown, rssi: nil, attempts: 1,
                         elapsed: 0, detail: "bad Bluetooth address '\(address)'")
        }
        // Mac Bluetooth off (or permission denied surfaces here) -> UNKNOWN, not NOT_FOUND.
        let host = IOBluetoothHostController()
        if host.powerState == kBluetoothHCIPowerStateOFF {
            return .init(result: .unknown, rssi: nil, attempts: 1,
                         elapsed: 0, detail: "Mac Bluetooth is off")
        }
        if allowAlreadyConnected, phone.isConnected() {
            // Already connected (e.g. audio): FOUND, and leave the connection alone.
            return .init(result: .found, rssi: Int(phone.rawRSSI()), attempts: 1,
                         elapsed: Date().timeIntervalSince(start),
                         detail: "already connected")
        }
        let code = phone.openConnection(nil, withPageTimeout: timeoutSlots, authenticationRequired: false)
        let elapsed = Date().timeIntervalSince(start)
        if code == kIOReturnSuccess {
            let rssi = phone.isConnected() ? Int(phone.rawRSSI()) : nil
            phone.closeConnection()
            return .init(result: .found, rssi: rssi, attempts: 1, elapsed: elapsed,
                         detail: "page answered")
        }
        return .init(result: Self.classify(code: code, elapsed: elapsed, timeoutSlots: timeoutSlots),
                     rssi: nil, attempts: 1, elapsed: elapsed,
                     detail: "page failed (code \(code))")
    }

    /// Only a genuine page timeout means "absent". Everything else — permission,
    /// controller/hardware errors, interrupted/aborted pages, and non-timeout
    /// errors returned immediately — is UNKNOWN. A generic error returned only
    /// after waiting out (nearly) the full page timeout is treated as a timeout.
    static func classify(code: IOReturn, elapsed: TimeInterval, timeoutSlots: UInt16) -> CheckResult {
        switch code {
        case kIOReturnTimeout, kIOReturnNotResponding, kIOReturnNotFound:
            return .notFound
        // All other codes (permission, controller, hardware, aborted, ...) are
        // UNKNOWN via default below — never proof of absence.
        case kIOReturnError:
            let expected = TimeInterval(timeoutSlots) * 0.000625
            return elapsed >= expected * 0.9 ? .notFound : .unknown
        default:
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
    /// unchanged apart from the name-request fallback below.
    func checkWithRetries(address: String, retries: Int, timeoutSlots: UInt16, allowAlreadyConnected: Bool = true,
                          shouldContinue: (() -> Bool)? = nil) -> CheckOutcome {
        let parsed = address.components(separatedBy: CharacterSet(charactersIn: ",;"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let addresses = parsed.isEmpty ? [address] : parsed
        let total = max(1, retries)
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

        for addr in addresses {
            var last: CheckOutcome?
            for attempt in 1...total {
                if let shouldContinue, !shouldContinue() { return cancelledOutcome(last) }
                let out = checkOnce(address: addr, timeoutSlots: timeoutSlots, allowAlreadyConnected: allowAlreadyConnected)
                totalAttempts += 1
                last = out
                if out.result == .found {
                    var found = out
                    found.attempts = totalAttempts
                    return found
                }
                if out.result == .unknown { break } // retrying a dead controller is pointless
                if attempt < total { Thread.sleep(forTimeInterval: 2.5) }
            }
            guard let out = last else { continue }
            switch out.result {
            case .unknown:
                lastUnknown = out
            case .notFound:
                lastNotFound = out
                if let shouldContinue, !shouldContinue() { return cancelledOutcome(out) }
                // Name-request fallback: a page can fail (e.g. device in sniff /
                // busy serving another link) while a name request still answers.
                // Synchronous (nil target); does not connect, so rssi stays nil.
                // Not counted in attempts (page attempts only). Failure leaves
                // the NOT_FOUND above unchanged.
                if let phone = IOBluetoothDevice(addressString: addr) {
                    let nameStart = Date()
                    if phone.remoteNameRequest(nil, withPageTimeout: timeoutSlots) == kIOReturnSuccess {
                        return .init(result: .found, rssi: nil, attempts: totalAttempts,
                                     elapsed: Date().timeIntervalSince(nameStart),
                                     detail: "name request answered")
                    }
                }
            case .found:
                break // unreachable: handled in the loop
            }
        }
        var result = lastUnknown ?? lastNotFound
            ?? .init(result: .unknown, rssi: nil, attempts: 0, elapsed: 0, detail: "no attempts")
        result.attempts = totalAttempts
        return result
    }
}

/// Fake detector for state-machine tests (spec §10) and `selftest`.
final class FakeDetector: PhoneDetector {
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
