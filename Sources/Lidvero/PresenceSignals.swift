import Foundation
import Darwin
import IOKit

/// Additional, independent phone-presence signals (corroborating only).
///
/// Bluetooth Classic paging stays the primary signal. These probes exist so a
/// Bluetooth miss does not, by itself, become a theft alarm: a positive LAN or
/// USB result proves _something_ phone-like is on the same network / plugged
/// into this Mac right now (see `fuse(...)`).
///
/// Privacy/safety contract (docs/MULTI-SIGNAL-DESIGN.md):
/// - LAN: exactly one ICMPv4 echo to each explicitly supplied, validated IPv4
///   literal. No subnet sweep, no port scan, no hostnames (no DNS), no other
///   destinations, nothing logged. Broadcast/multicast/unspecified rejected.
/// - USB: read-only local IOKit registry enumeration. No subprocess, no
///   privileges, no device I/O (nothing is opened or talked to).
/// - Learning: one timestamp in memory + UserDefaults. No timers, no polling.
/// - No continuous/background probing anywhere in this file: every probe runs
///   only when the caller (Engine) invokes it, inside an existing check.
/// - Every probe fails safe: any error/timeout ⇒ `false` / `nil`, never a
///   crash, never a hang beyond its stated budget, never a false positive.
enum PresenceSignals {

    // MARK: - LAN probe (ICMP echo to supplied IPv4 literals only)

    /// True if any supplied IP answers one ICMPv4 echo within `timeout`.
    ///
    /// Method: Darwin unprivileged ICMP "ping socket"
    /// (`SOCK_DGRAM`/`IPPROTO_ICMP`) — the same mechanism `/sbin/ping` uses on
    /// macOS, with no subprocess, no root (`SOCK_RAW` would need root, and
    /// the Network framework has no ICMP API). One socket per IP, all echoes
    /// sent up front, then `poll()` until the deadline; the first reply whose
    /// source, ICMP id/sequence and checksum all match wins.
    ///
    /// - Parameters:
    ///   - knownIPs: dotted-quad IPv4 literals only (whitespace trimmed,
    ///     duplicates dropped). Hostnames and IPv6 literals are ignored.
    ///     shortcut: IPv4 literals only — upgrade if the LAN goes IPv6-only.
    ///   - timeout: total budget for the whole probe (all IPs in parallel,
    ///     not per-IP), hard-capped at 5 s. `<= 0` or an empty/invalid list
    ///     ⇒ `false` immediately, no packets sent.
    /// - Note: synchronous and may block up to `timeout`. Call off the main
    ///   thread (Engine's existing check path already is).
    static func phonePresentOnLAN(knownIPs: [String], timeout: TimeInterval = 1.0) -> Bool {
        guard timeout > 0 else { return false }
        let budget = min(timeout, 5.0)
        let targets = validatedIPv4(knownIPs)
        guard !targets.isEmpty else { return false }

        let identifier = UInt16.random(in: 1...UInt16.max)
        var fds: [Int32] = []
        var expectedSeq: [Int32: UInt16] = [:]

        for (index, target) in targets.enumerated() {
            let seq = UInt16(index &+ 1)
            let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_ICMP)
            guard fd >= 0 else { continue }
            var dest = sockaddr_in()
            dest.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            dest.sin_family = sa_family_t(AF_INET)
            dest.sin_port = 0 // ICMP has no ports; the ping socket ignores this
            dest.sin_addr = target
            let connected = withUnsafePointer(to: &dest) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard connected == 0 else { Darwin.close(fd); continue }
            let packet = icmpEcho(identifier: identifier, sequence: seq)
            let sent = packet.withUnsafeBufferPointer { Darwin.send(fd, $0.baseAddress, $0.count, 0) }
            guard sent == packet.count else { Darwin.close(fd); continue }
            fds.append(fd)
            expectedSeq[fd] = seq
        }
        guard !fds.isEmpty else { return false }
        defer { fds.forEach { Darwin.close($0) } }

        let deadline = Date().addingTimeInterval(budget)
        var deadFDs = Set<Int32>()
        while Date() < deadline {
            let liveFDs = fds.filter { !deadFDs.contains($0) }
            if liveFDs.isEmpty { break }
            var pollfds = liveFDs.map { Darwin.pollfd(fd: $0, events: Int16(POLLIN), revents: 0) }
            let remainingMs = Int32(max(0, deadline.timeIntervalSinceNow) * 1000)
            let ready = Darwin.poll(&pollfds, nfds_t(pollfds.count), remainingMs)
            if ready < 0 {
                if errno == EINTR { continue }
                break
            }
            if ready == 0 { break } // budget spent
            for pfd in pollfds where pfd.revents != 0 {
                if pfd.revents & Int16(POLLERR | POLLHUP) != 0 { deadFDs.insert(pfd.fd); continue }
                guard let seq = expectedSeq[pfd.fd] else { continue }
                var buffer = [UInt8](repeating: 0, count: 2048)
                let received = buffer.withUnsafeMutableBufferPointer {
                    Darwin.recv(pfd.fd, $0.baseAddress, $0.count, 0)
                }
                if received <= 0 {
                    if errno != EINTR { deadFDs.insert(pfd.fd) }
                    continue
                }
                guard isEchoReply(buffer, count: received, identifier: identifier, sequence: seq) else { continue }
                return true
            }
        }
        return false
    }

    /// Keep only dotted-quad IPv4 literals: trim, dedupe, drop unspecified /
    /// broadcast / multicast. Anything else (hostnames → no DNS, IPv6,
    /// flags — would be argument injection for a subprocess probe) is dropped.
    private static func validatedIPv4(_ strings: [String]) -> [in_addr] {
        var seen = Set<UInt32>()
        var out: [in_addr] = []
        for raw in strings {
            let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !s.isEmpty else { continue }
            var addr = in_addr()
            guard Darwin.inet_pton(AF_INET, s, &addr) == 1 else { continue }
            let hostOrder = UInt32(bigEndian: addr.s_addr)
            guard hostOrder != 0, hostOrder != 0xFFFF_FFFF, (hostOrder >> 24) < 224 else { continue }
            guard seen.insert(addr.s_addr).inserted else { continue }
            out.append(addr)
        }
        return out
    }

    private static func icmpEcho(identifier: UInt16, sequence: UInt16) -> [UInt8] {
        var packet: [UInt8] = [8, 0, 0, 0,
                               UInt8(identifier >> 8), UInt8(identifier & 0xFF),
                               UInt8(sequence >> 8), UInt8(sequence & 0xFF)]
        packet += Array("BATPRES1".utf8)
        let sum = internetChecksum(packet) // checksum field still zero here
        packet[2] = UInt8(sum >> 8)
        packet[3] = UInt8(sum & 0xFF)
        return packet
    }

    /// True only for an ICMP Echo Reply (type 0, code 0) matching our
    /// id/sequence with a valid checksum. Darwin ping sockets return the
    /// full IPv4 packet (header included); tolerate header-less replies too.
    private static func isEchoReply(_ buffer: [UInt8], count: Int, identifier: UInt16, sequence: UInt16) -> Bool {
        guard count >= 8 else { return false }
        var offset = 0
        if buffer[0] >> 4 == 4 {
            let ihl = Int(buffer[0] & 0x0F) * 4
            guard ihl >= 20, count >= ihl + 8 else { return false }
            offset = ihl
        }
        guard buffer[offset] == 0, buffer[offset + 1] == 0 else { return false }
        let replyID = UInt16(buffer[offset + 4]) << 8 | UInt16(buffer[offset + 5])
        let replySeq = UInt16(buffer[offset + 6]) << 8 | UInt16(buffer[offset + 7])
        guard replyID == identifier, replySeq == sequence else { return false }
        return internetChecksum(Array(buffer[offset..<count])) == 0
    }

    /// RFC 1071 one's-complement checksum; 0 means "valid" for a received segment.
    private static func internetChecksum(_ bytes: [UInt8]) -> UInt16 {
        var sum: UInt32 = 0
        var i = 0
        while i + 1 < bytes.count {
            sum += UInt32(bytes[i]) << 8 | UInt32(bytes[i + 1])
            i += 2
        }
        if i < bytes.count { sum += UInt32(bytes[i]) << 8 }
        while sum >> 16 != 0 { sum = (sum & 0xFFFF) + (sum >> 16) }
        return UInt16(~sum & 0xFFFF)
    }

    // MARK: - USB probe (attached phone-class device)

    /// True if a phone-class USB device is currently attached to this Mac.
    ///
    /// Method: read-only IOKit registry walk (`IOServiceMatching("IOUSBDevice")`,
    /// which also matches `IOUSBHostDevice` on Apple Silicon), checking each
    /// entry's `idVendor` plus product/vendor name strings and registry entry
    /// name. Cheaper and sturdier than shelling out to `system_profiler` and
    /// parsing text; IOKit is already linked, so no new framework/dependency.
    /// Nothing is opened — no device I/O, no privileges needed.
    ///
    /// Match rule: product/vendor/entry name contains a phone-class token
    /// ("iphone"/"ipad"/"android"/"pixel"/"galaxy"). Vendor IDs alone never
    /// match — a Samsung SSD/dock shares the phone vendor ID. Mass-storage
    /// class devices (bDeviceClass 8) are excluded outright.
    ///
    /// Runs on a global queue with a 0.5 s hard wait, so the caller never
    /// blocks longer than that (the walk itself is normally milliseconds);
    /// on timeout the answer is `false` (fail safe). Still synchronous:
    /// prefer calling off the main thread.
    static func usbPhoneAttached() -> Bool {
        let box = USBProbeBox()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            box.present = probeUSBAttached()
            done.signal()
        }
        guard done.wait(timeout: .now() + 0.5) == .success else { return false }
        return box.present // semaphore signal/wait gives the happens-before edge
    }

    private final class USBProbeBox { var present = false }

    private static func probeUSBAttached() -> Bool {
        // Apple Silicon may expose only IOUSBHostDevice; walk both classes.
        for className in ["IOUSBDevice", "IOUSBHostDevice"] {
            if probeUSBClass(className) { return true }
        }
        return false
    }

    private static func probeUSBClass(_ className: String) -> Bool {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(className), &iterator) == KERN_SUCCESS,
              iterator != 0 else { return false }
        defer { IOObjectRelease(iterator) }
        while true {
            let entry = IOIteratorNext(iterator)
            guard entry != 0 else { break }
            let matched = isPhoneUSBEntry(entry)
            IOObjectRelease(entry)
            if matched { return true }
        }
        return false
    }

    private static func isPhoneUSBEntry(_ entry: io_registry_entry_t) -> Bool {
        var names = ""
        for key in ["USB Product Name", "kUSBProductString", "USB Vendor Name", "kUSBVendorString"] {
            if let s = usbString(entry, key) { names += " " + s.lowercased() }
        }
        var nameBuffer = [CChar](repeating: 0, count: 256)
        var entryName = ""
        nameBuffer.withUnsafeMutableBufferPointer { buf in
            if IORegistryEntryGetName(entry, buf.baseAddress!) == KERN_SUCCESS {
                entryName = String(cString: buf.baseAddress!)
            }
        }
        if !entryName.isEmpty { names += " " + entryName.lowercased() }
        if let devClass = usbInt(entry, "bDeviceClass"), devClass == 8 { return false } // mass storage, never a phone data link
        return names.contains("iphone") || names.contains("ipad") || names.contains("android")
            || names.contains("pixel") || names.contains("galaxy")
    }

    private static func usbInt(_ entry: io_registry_entry_t, _ key: String) -> UInt32? {
        guard let prop = IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0) else { return nil }
        let value = prop.takeRetainedValue()
        if let number = value as? NSNumber { return number.uint32Value }
        if let int = value as? Int { return UInt32(truncatingIfNeeded: int) }
        return nil
    }

    private static func usbString(_ entry: io_registry_entry_t, _ key: String) -> String? {
        guard let prop = IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0) else { return nil }
        return prop.takeRetainedValue() as? String
    }

    // MARK: - Last-seen learning (opportunistic, no timers)

    private static let lastSeenKey = "phoneLastSeenAt"
    private static let lastSeenLock = NSLock()
    private static var memoryLastSeen: Date?

    /// Records that the phone was just confirmed present: stamps memory and
    /// the shared UserDefaults suite, so it survives relaunch. Cheap; call
    /// whenever any signal (Bluetooth or corroborating) confirms presence.
    static func notePhoneSeen() {
        let now = Date()
        lastSeenLock.lock()
        memoryLastSeen = now
        lastSeenLock.unlock()
        LidveroSettings.store.set(now.timeIntervalSinceReferenceDate, forKey: lastSeenKey)
    }

    /// Seconds since the phone was last confirmed present; `nil` if never
    /// seen. Reads memory first, then the persisted timestamp (cached into
    /// memory on first read). A future/corrupt stored value ⇒ `nil`/0, never
    /// negative, never a crash.
    static var secondsSinceLastSeen: Double? {
        lastSeenLock.lock()
        let memory = memoryLastSeen
        lastSeenLock.unlock()
        if let memory { return max(0, Date().timeIntervalSince(memory)) }
        let store = LidveroSettings.store
        guard store.object(forKey: lastSeenKey) != nil else { return nil }
        let raw = store.double(forKey: lastSeenKey)
        guard raw > 0 else { return nil }
        let date = Date(timeIntervalSinceReferenceDate: raw)
        lastSeenLock.lock()
        if memoryLastSeen == nil { memoryLastSeen = date }
        let cached = memoryLastSeen
        lastSeenLock.unlock()
        guard let cached else { return nil }
        return max(0, Date().timeIntervalSince(cached))
    }

    // MARK: - Fusion rule (pure; unit-testable by the parent)

    /// Fusion: Bluetooth verdict + corroborating signals → final verdict.
    ///
    /// Any positive corroborating signal (LAN or USB) proves the phone is
    /// nearby right now, so it upgrades both NOT_FOUND and UNKNOWN to FOUND.
    /// With no corroborating positive, Bluetooth's verdict passes through
    /// unchanged. Encoding precondition: `bluetoothFound`/`bluetoothUnknown`
    /// come from the tri-state Bluetooth result (both false = NOT_FOUND);
    /// if both were somehow true, FOUND wins.
    static func fuse(bluetoothFound: Bool, bluetoothUnknown: Bool, lanPresent: Bool, usbPresent: Bool) -> CheckResult {
        if bluetoothFound || lanPresent || usbPresent { return .found }
        if bluetoothUnknown { return .unknown }
        return .notFound
    }
}
