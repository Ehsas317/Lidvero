import Foundation
import IOKit.hid
import IOKit

/// Decoders for the MacBook Pro SPU (Sensor Processing Unit) HID sensors and
/// the minimal HID plumbing to read them.
///
/// PAYLOAD LAYOUTS — verified on this machine (MacBookPro18,1, macOS 27.2.1)
/// with live probes (see docs/MAC-SIGNALS.md, "Wave C"):
///
///   cma    page 0xFF0C usage 1, 5-byte input reports, NO root needed.
///          Type 0x03 carries the activity state in byte 4
///          (1 = still, 2 = recently moved, 4 = moving now).
///          Type 0x50 = motion-start event. Other types observed at rest
///          (0x02) carry a counter in byte 4, NOT a state.
///   accel  page 0xFF00 usage 3, VID 0x05AC PID 0x8104, 22-byte reports.
///          int32LE x/y/z at bytes 6/10/14, divide by 65536 -> g.
///          Live: (0.008, -0.011, -1.005) -> |a| = 1.0057 g at rest.
///   gyro   page 0xFF00 usage 9, same VID/PID, 22-byte reports, same layout
///          -> deg/s. Live at rest: |w| = 0.58 deg/s (noise floor).
///   als    page 0xFF00 usage 4 (no VID/PID), 122-byte reports.
///          5 raw u32 channels at bytes 20..39, f32 lux at byte 40,
///          f32 kelvin at byte 69. Live on a lit desk: lux 56.17, kelvin 3978.
///
/// The accel/gyro/als devices only stream after the AppleSPUHIDDriver
/// reporting/power properties are raised (probe: 0 reports before, 401/400/79
/// after). CMA streams on its own.
enum SPUSensors {
    struct ALSReading: Equatable, CustomStringConvertible {
        var lux: Double
        var kelvin: Double
        var rawChannels: [UInt32]
        var description: String { "lux=\(lux) kelvin=\(kelvin) raw=\(rawChannels)" }
    }

    /// Euclidean length of a SIMD3 sample (SIMD3 has no `magnitude` in Swift).
    static func magnitude(_ vector: SIMD3<Double>) -> Double {
        sqrt(vector.x * vector.x + vector.y * vector.y + vector.z * vector.z)
    }

    /// CMA activity state (1 still, 2 recently moved, 4 moving now), or nil
    /// when the report does not carry a state.
    static func decodeCMAState(_ bytes: [UInt8]) -> Int? {
        guard bytes.count >= 5 else { return nil }
        let type = bytes[0]
        if type == 0x50 { return 4 }              // motion-start event
        guard type == 0x03 else { return nil }   // 0x02 = counter report
        let activity = Int(bytes[4])
        return (activity == 1 || activity == 2 || activity == 4) ? activity : nil
    }

    /// Accelerometer in g (page 0xFF00 usage 3).
    static func decodeAccel(_ bytes: [UInt8]) -> SIMD3<Double>? { decodeTriplet(bytes) }

    /// Gyroscope in deg/s (page 0xFF00 usage 9).
    static func decodeGyro(_ bytes: [UInt8]) -> SIMD3<Double>? { decodeTriplet(bytes) }

    private static func decodeTriplet(_ bytes: [UInt8]) -> SIMD3<Double>? {
        guard bytes.count >= 18 else { return nil }
        func int32LE(_ offset: Int) -> Int32 {
            var raw: UInt32 = 0
            for i in 0..<4 { raw |= UInt32(bytes[offset + i]) << (8 * UInt32(i)) }
            return Int32(bitPattern: raw)
        }
        return SIMD3(Double(int32LE(6)) / 65536.0,
                     Double(int32LE(10)) / 65536.0,
                     Double(int32LE(14)) / 65536.0)
    }

    /// Ambient light reading (page 0xFF00 usage 4).
    static func decodeALS(_ bytes: [UInt8]) -> ALSReading? {
        guard bytes.count >= 73 else { return nil }
        func uint32LE(_ offset: Int) -> UInt32 {
            var raw: UInt32 = 0
            for i in 0..<4 { raw |= UInt32(bytes[offset + i]) << (8 * UInt32(i)) }
            return raw
        }
        let lux = Double(Float(bitPattern: uint32LE(40)))
        let kelvin = Double(Float(bitPattern: uint32LE(69)))
        guard lux.isFinite, kelvin.isFinite, lux >= 0, lux < 100_000 else { return nil }
        let raws = (0..<5).map { uint32LE(20 + $0 * 4) }
        return ALSReading(lux: lux, kelvin: kelvin, rawChannels: raws)
    }
}

// MARK: - HID stream

/// Minimal HID input-report stream for one vendor-page device family.
/// The manager is scheduled on the main run loop (like Lidvero's DiskArbitration
/// session) so callbacks arrive on the main thread with no extra thread to
/// leak. Every failure degrades to "no sensor": no crash, no force-unwrap.
final class SPUHIDStream {
    private let name: String
    private let match: [String: Any]
    private let onReport: (_ page: Int, _ usage: Int, _ bytes: [UInt8]) -> Void
    private var manager: IOHIDManager?
    private(set) var matchedDevices = 0
    private(set) var isAvailable = false

    init(name: String, match: [String: Any], onReport: @escaping (Int, Int, [UInt8]) -> Void) {
        self.name = name
        self.match = match
        self.onReport = onReport
    }

    private static let callback: IOHIDReportCallback = { context, result, sender, type, reportID, report, length in
        guard let context else { return }
        let stream = Unmanaged<SPUHIDStream>.fromOpaque(context).takeUnretainedValue()
        guard let sender else { return }
        let device = Unmanaged<IOHIDDevice>.fromOpaque(sender).takeUnretainedValue() as IOHIDDevice
        func intProperty(_ key: String) -> Int {
            (IOHIDDeviceGetProperty(device, key as CFString) as? NSNumber)?.intValue ?? -1
        }
        let page = intProperty(kIOHIDPrimaryUsagePageKey as String)
        let usage = intProperty(kIOHIDPrimaryUsageKey as String)
        let bytes = Array(UnsafeBufferPointer(start: report, count: length))
        stream.onReport(page, usage, bytes)
    }

    func start() {
        guard manager == nil else { return }
        let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(mgr, match as CFDictionary)
        IOHIDManagerRegisterInputReportCallback(mgr, Self.callback, Unmanaged.passUnretained(self).toOpaque())
        guard IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else {
            IOHIDManagerClose(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
            return
        }
        if let devices = IOHIDManagerCopyDevices(mgr) as? Set<IOHIDDevice> {
            matchedDevices = devices.count
        }
        IOHIDManagerScheduleWithRunLoop(mgr, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        manager = mgr
        isAvailable = matchedDevices > 0
    }

    func stop() {
        guard let mgr = manager else { return }
        manager = nil
        IOHIDManagerUnscheduleFromRunLoop(mgr, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerClose(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
        matchedDevices = 0
        isAvailable = false
    }

    deinit { stop() }
}

// MARK: - SPU wake properties

/// AppleSPUHIDDriver reporting/power properties. The IMU and ALS sensors do
/// not stream until these are raised; CMA does not need them. The previous
/// values are captured so they can be restored exactly (including removing a
/// property that did not exist before).
enum SPUWake {
    struct Snapshot {
        let service: io_service_t
        let reporting: Int?
        let power: Int?
        let interval: Int?
    }

    private static func readInt(_ service: io_service_t, _ key: String) -> Int? {
        guard let value = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() else { return nil }
        return (value as? NSNumber)?.intValue
    }

    @discardableResult
    static func enable() -> [Snapshot] {
        var snapshots: [Snapshot] = []
        guard let matching = IOServiceMatching("AppleSPUHIDDriver") else { return snapshots }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else { return snapshots }
        while true {
            let service = IOIteratorNext(iterator)
            if service == 0 { break }
            snapshots.append(Snapshot(service: service,
                                      reporting: readInt(service, "SensorPropertyReportingState"),
                                      power: readInt(service, "SensorPropertyPowerState"),
                                      interval: readInt(service, "ReportInterval")))
            IORegistryEntrySetCFProperty(service, "SensorPropertyReportingState" as CFString, (1 as CFNumber))
            IORegistryEntrySetCFProperty(service, "SensorPropertyPowerState" as CFString, (1 as CFNumber))
            IORegistryEntrySetCFProperty(service, "ReportInterval" as CFString, (20000 as CFNumber))
        }
        IOObjectRelease(iterator)
        return snapshots
    }

    static func restore(_ snapshots: [Snapshot]) {
        for snapshot in snapshots {
            restore(snapshot.service, "SensorPropertyReportingState", snapshot.reporting)
            restore(snapshot.service, "SensorPropertyPowerState", snapshot.power)
            restore(snapshot.service, "ReportInterval", snapshot.interval)
            IOObjectRelease(snapshot.service)
        }
    }

    private static func restore(_ service: io_service_t, _ key: String, _ value: Int?) {
        guard let value else {
            IORegistryEntrySetCFProperty(service, key as CFString, nil)
            return
        }
        IORegistryEntrySetCFProperty(service, key as CFString, (value as CFNumber))
    }
}

// MARK: - Sensors

/// Core-motion activity sensor (CMA): still / recently moved / moving now.
final class CmaSensor {
    var onState: ((Int) -> Void)?
    private(set) var currentState: Int?
    private(set) var isAvailable = false
    private var stream: SPUHIDStream?

    func start() {
        guard stream == nil else { return }
        let sensor = SPUHIDStream(name: "cma", match: [
            kIOHIDPrimaryUsagePageKey as String: 0xFF0C,
            kIOHIDPrimaryUsageKey as String: 1,
        ]) { [weak self] page, usage, bytes in
            guard page == 0xFF0C, usage == 1 else { return }
            guard let state = SPUSensors.decodeCMAState(bytes) else { return }
            self?.currentState = state
            self?.onState?(state)
        }
        sensor.start()
        stream = sensor
        isAvailable = sensor.isAvailable
    }

    func stop() {
        stream?.stop()
        stream = nil
        isAvailable = false
        currentState = nil
    }
}

/// Accelerometer + gyroscope (needs the SPU wake properties).
final class ImuSensor {
    var onSample: ((_ accel: SIMD3<Double>, _ gyro: SIMD3<Double>) -> Void)?
    private(set) var lastAccel: SIMD3<Double>?
    private(set) var lastGyro: SIMD3<Double>?
    private(set) var isAvailable = false
    private var accelStream: SPUHIDStream?
    private var gyroStream: SPUHIDStream?
    private var wake: [SPUWake.Snapshot] = []

    func start() {
        guard accelStream == nil, gyroStream == nil else { return }
        wake = SPUWake.enable()
        // Two usage-scoped streams: a page-wide match also matched the
        // als-temp sibling (usage 5), burning ~48 callbacks/s on a
        // default-break (energy audit #2).
        let accel = SPUHIDStream(name: "accel", match: [
            kIOHIDVendorIDKey as String: 0x05AC,
            kIOHIDProductIDKey as String: 0x8104,
            kIOHIDPrimaryUsagePageKey as String: 0xFF00,
            kIOHIDPrimaryUsageKey as String: 3,
        ]) { [weak self] page, usage, bytes in
            guard page == 0xFF00, usage == 3 else { return }
            guard let value = SPUSensors.decodeAccel(bytes) else { return }
            self?.lastAccel = value
            self?.onSample?(value, self?.lastGyro ?? SIMD3(0, 0, 0))
        }
        let gyro = SPUHIDStream(name: "gyro", match: [
            kIOHIDVendorIDKey as String: 0x05AC,
            kIOHIDProductIDKey as String: 0x8104,
            kIOHIDPrimaryUsagePageKey as String: 0xFF00,
            kIOHIDPrimaryUsageKey as String: 9,
        ]) { [weak self] page, usage, bytes in
            guard page == 0xFF00, usage == 9 else { return }
            guard let value = SPUSensors.decodeGyro(bytes) else { return }
            self?.lastGyro = value
            self?.onSample?(self?.lastAccel ?? SIMD3(0, 0, 0), value)
        }
        accel.start(); gyro.start()
        accelStream = accel; gyroStream = gyro
        isAvailable = accel.isAvailable || gyro.isAvailable
    }

    func stop() {
        accelStream?.stop(); accelStream = nil
        gyroStream?.stop(); gyroStream = nil
        isAvailable = false
        lastAccel = nil
        lastGyro = nil
        SPUWake.restore(wake)
        wake = []
    }
}

/// Ambient light sensor (needs the SPU wake properties).
final class AlsSensor {
    var onLux: ((Double) -> Void)?
    private(set) var currentLux: Double?
    private(set) var currentKelvin: Double?
    private(set) var isAvailable = false
    private var stream: SPUHIDStream?
    private var wake: [SPUWake.Snapshot] = []

    func start() {
        guard stream == nil else { return }
        wake = SPUWake.enable()
        let sensor = SPUHIDStream(name: "als", match: [
            kIOHIDPrimaryUsagePageKey as String: 0xFF00,
            kIOHIDPrimaryUsageKey as String: 4,
        ]) { [weak self] page, usage, bytes in
            guard page == 0xFF00, usage == 4 else { return }
            guard let reading = SPUSensors.decodeALS(bytes) else { return }
            self?.currentLux = reading.lux
            self?.currentKelvin = reading.kelvin
            self?.onLux?(reading.lux)
        }
        sensor.start()
        stream = sensor
        isAvailable = sensor.isAvailable
    }

    func stop() {
        stream?.stop()
        stream = nil
        isAvailable = false
        currentLux = nil
        currentKelvin = nil
        SPUWake.restore(wake)
        wake = []
    }
}
