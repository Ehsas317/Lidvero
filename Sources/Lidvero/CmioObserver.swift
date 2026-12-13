import Foundation
import CoreMediaIO

/// Watches CoreMediaIO for "someone else opened the camera or microphone".
///
/// This observer NEVER starts a capture session and never asks for
/// permission: it only reads properties (`gone` = running somewhere,
/// `goin` = running in this process) and registers change listeners. Reading
/// these properties does not trigger the camera/microphone TCC prompt.
///
/// Verified on this Mac (macOS 27.2.1, live probe): the CMIO device list
/// property `dev#` is an array of 4-byte device IDs — its size must be read
/// first and exactly that many bytes must be read (over-reading crashes the
/// process). This machine exposes ONE device, ID 34, transport `bltn`
/// (built-in microphone), with `gone = 0`, `goin = 0`, UID
/// 47B4B64B-7067-4B9C-AD2B-AE273A71F4B5. No camera device is exposed by
/// CMIO on this macOS, so the camera signal reports "unavailable" rather
/// than pretending to watch a camera it cannot see.
final class CmioObserver {
    /// True when a device is open somewhere OTHER than this process.
    /// `gone` is true while Lidvero's own recorder holds the mic, so the
    /// in-process flag has to be excluded.
    static func isActiveElsewhere(runningSomewhere: Bool, runningHere: Bool) -> Bool {
        runningSomewhere && !runningHere
    }

    var onMicRunning: ((Bool) -> Void)?
    var onCameraRunning: ((Bool) -> Void)?
    private(set) var micRunningSomewhere = false
    private(set) var cameraRunningSomewhere = false
    /// True when CMIO exposes at least one camera device (false on macOS
    /// versions that expose the built-in camera outside CMIO).
    private(set) var cameraAvailable = false
    private(set) var isAvailable = false
    private var deviceIDs: [CMIOObjectID] = []
    private var listeners: [(id: CMIOObjectID, block: CMIOObjectPropertyListenerBlock)] = []
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        listenForDeviceListChanges()
        refresh()
    }

    func stop() {
        guard started else { return }
        started = false
        for entry in listeners {
            var addr = CMIOObjectPropertyAddress(
                mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
                mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
            CMIOObjectRemovePropertyListenerBlock(entry.id, &addr, DispatchQueue.main, entry.block)
        }
        listeners.removeAll()
        deviceIDs = []
        micRunningSomewhere = false
        cameraRunningSomewhere = false
        cameraAvailable = false
        isAvailable = false
    }

    deinit { stop() }

    // MARK: - Property reads

    private static let systemObject = CMIOObjectID(kCMIOObjectSystemObject)

    private func readUInt32(_ id: CMIOObjectID, _ selector: FourCharCode) -> UInt32? {
        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(selector),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        var value: UInt32 = 0
        let size = UInt32(MemoryLayout<UInt32>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(id, &address, 0, nil, size, &used, &value) == noErr else { return nil }
        return value
    }

    /// The CMIO device list is an array of 4-byte device IDs. The size must
    /// be queried first and read EXACTLY — reading more crashes the process.
    private func enumerateDevices() -> [CMIOObjectID] {
        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(Self.systemObject, &address, 0, nil, &size) == noErr,
              size >= 4 else { return [] }
        var raw = [UInt8](repeating: 0, count: Int(size))
        var used: UInt32 = 0
        let rc = raw.withUnsafeMutableBytes { buffer -> OSStatus in
            CMIOObjectGetPropertyData(Self.systemObject, &address, 0, nil, size, &used, buffer.baseAddress!)
        }
        guard rc == noErr, used >= 4 else { return [] }
        var ids: [CMIOObjectID] = []
        var offset = 0
        while offset + 4 <= Int(used) {
            ids.append(UInt32(raw[offset]) | UInt32(raw[offset + 1]) << 8
                       | UInt32(raw[offset + 2]) << 16 | UInt32(raw[offset + 3]) << 24)
            offset += 4
        }
        return ids
    }

    /// A device is a camera when it exposes an AVC device type; everything
    /// else is treated as an audio input (microphone).
    private func isCamera(_ id: CMIOObjectID) -> Bool {
        readUInt32(id, FourCharCode(kCMIODevicePropertyAVCDeviceType)) != nil
    }

    // MARK: - Listeners

    private func listenForDeviceListChanges() {
        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        let block: CMIOObjectPropertyListenerBlock = { [weak self] _, _ in self?.refresh() }
        let rc = CMIOObjectAddPropertyListenerBlock(Self.systemObject, &address, DispatchQueue.main, block)
        if rc == noErr { listeners.append((Self.systemObject, block)) }
    }

    private func watchDevice(_ id: CMIOObjectID) {
        guard !listeners.contains(where: { $0.id == id }) else { return }
        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        let block: CMIOObjectPropertyListenerBlock = { [weak self] _, _ in self?.refresh() }
        let rc = CMIOObjectAddPropertyListenerBlock(id, &address, DispatchQueue.main, block)
        if rc == noErr { listeners.append((id, block)) }
    }

    /// Re-reads every device and reports the new state.
    func refresh() {
        let ids = enumerateDevices()
        deviceIDs = ids
        var micActive = false
        var cameraActive = false
        var sawCamera = false
        for id in ids {
            let somewhere = (readUInt32(id, FourCharCode(kCMIODevicePropertyDeviceIsRunningSomewhere)) ?? 0) != 0
            let here = (readUInt32(id, FourCharCode(kCMIODevicePropertyDeviceIsRunning)) ?? 0) != 0
            let active = Self.isActiveElsewhere(runningSomewhere: somewhere, runningHere: here)
            if isCamera(id) {
                sawCamera = true
                if active { cameraActive = true }
            } else if active {
                micActive = true
            }
            watchDevice(id)
        }
        isAvailable = !ids.isEmpty
        cameraAvailable = sawCamera
        if micActive != micRunningSomewhere {
            micRunningSomewhere = micActive
            onMicRunning?(micActive)
        }
        if cameraActive != cameraRunningSomewhere {
            cameraRunningSomewhere = cameraActive
            onCameraRunning?(cameraActive)
        }
    }
}
