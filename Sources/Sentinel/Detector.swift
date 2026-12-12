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
    func checkOnce(address: String, timeoutSlots: UInt16) -> CheckOutcome {
        checkOnce(address: address, timeoutSlots: timeoutSlots, allowAlreadyConnected: true)
    }
    /// Enrollment/test pages must be real pages, not the already-connected shortcut.
    func checkOnceForEnrollment(address: String, timeoutSlots: UInt16) -> CheckOutcome {
        checkOnce(address: address, timeoutSlots: timeoutSlots, allowAlreadyConnected: false)
    }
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
        case kIOReturnNotPermitted, kIOReturnNotPrivileged, kIOReturnNoDevice,
             kIOReturnOffline, kIOReturnNotReady, kIOReturnNotAttached, kIOReturnNoPower,
             kIOReturnDeviceError, kIOReturnAborted, kIOReturnBusy, kIOReturnExclusiveAccess,
             kIOReturnUnsupported, kIOReturnInternalError, kIOReturnIOError,
             kIOReturnNoResources, kIOReturnNoMemory, kIOReturnBadArgument:
            return .unknown
        case kIOReturnError:
            let expected = TimeInterval(timeoutSlots) * 0.000625
            return elapsed >= expected * 0.9 ? .notFound : .unknown
        default:
            return .unknown
        }
    }

    func checkWithRetries(address: String, retries: Int, timeoutSlots: UInt16, allowAlreadyConnected: Bool = true) -> CheckOutcome {
        var last: CheckOutcome?
        let total = max(1, retries)
        var attemptsMade = 0
        for attempt in 1...total {
            attemptsMade = attempt
            let out = checkOnce(address: address, timeoutSlots: timeoutSlots, allowAlreadyConnected: allowAlreadyConnected)
            last = out
            if out.result == .found { break }
            if out.result == .unknown { break } // retrying a dead controller is pointless
            if attempt < total { Thread.sleep(forTimeInterval: 2.5) }
        }
        guard var result = last else {
            return .init(result: .unknown, rssi: nil, attempts: 0, elapsed: 0, detail: "no attempts")
        }
        result.attempts = attemptsMade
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
                ? .init(result: .found, rssi: -50, attempts: 1, elapsed: 0.1, detail: "fake default")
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
