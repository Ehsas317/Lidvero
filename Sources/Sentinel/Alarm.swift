import Foundation
import AVFoundation
import CoreAudio

/// Siren + warning chime (spec §6). Forces built-in speakers at max volume,
/// re-applies every 0.5 s, restores the previous output/volume/mute afterwards.
final class AlarmPlayer {
    private var player: AVAudioPlayer?
    private var reapplyTimer: Timer?
    private(set) var isSirenOn = false

    // Saved audio state, restored on stop.
    private var savedDevice: AudioDeviceID?
    private var savedVolume: Float?
    private var savedMuted: Bool?

    // MARK: - Sounds

    /// Two-tone siren generated once (880/660 Hz, 2 s loop). No bundled asset needed.
    private func sirenURL() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sentinel-siren.wav")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let rate = 22050, seconds = 2, frames = rate * seconds
        var data = Data()
        func u32(_ v: UInt32) { data.append(contentsOf: withUnsafeBytes(of: v.littleEndian) { Array($0) }) }
        func u16(_ v: UInt16) { data.append(contentsOf: withUnsafeBytes(of: v.littleEndian) { Array($0) }) }
        data.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + frames * 2)); data.append(contentsOf: Array("WAVEfmt ".utf8))
        u32(16); u16(1); u16(1); u32(UInt32(rate)); u32(UInt32(rate * 2)); u16(2); u16(16); data.append(contentsOf: Array("data".utf8)); u32(UInt32(frames * 2))
        for i in 0..<frames {
            let freq = (i / (rate / 2)) % 2 == 0 ? 880.0 : 660.0
            let t = Double(i) / Double(rate)
            let sample = Int16(sin(2 * .pi * freq * t) * 0.9 * Double(Int16.max))
            u16(UInt16(bitPattern: sample))
        }
        try? data.write(to: url)
        return url
    }

    func playChime() {
        let url = URL(fileURLWithPath: "/System/Library/Sounds/Sosumi.aiff")
        if let p = try? AVAudioPlayer(contentsOf: url) { p.volume = 0.4; p.play() }
    }

    func startSiren() {
        stopSiren(restore: false) // reset any previous state without restoring twice
        saveAudioState()
        forceBuiltInSpeakersMaxVolume()
        do {
            player = try AVAudioPlayer(contentsOf: sirenURL())
            player?.numberOfLoops = -1
            player?.volume = 1.0
            player?.prepareToPlay()
            player?.play()
            isSirenOn = true
        } catch {
            EventLog.log(event: "siren_failed", fields: ["error": "\(error)"])
        }
        reapplyTimer?.invalidate()
        reapplyTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.forceBuiltInSpeakersMaxVolume()
            self?.player?.volume = 1.0
            if self?.player?.isPlaying == false { self?.player?.play() }
        }
    }

    func stopSiren(restore: Bool = true) {
        reapplyTimer?.invalidate(); reapplyTimer = nil
        player?.stop(); player = nil
        if isSirenOn && restore { restoreAudioState() }
        isSirenOn = false
    }

    // MARK: - CoreAudio HAL helpers

    private func property(_ selector: AudioObjectPropertySelector,
                          scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                          element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain,
                          device: AudioDeviceID = AudioDeviceID(kAudioObjectSystemObject)) -> Data? {
        var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &addr, 0, nil, &size) == noErr, size > 0 else { return nil }
        var data = Data(count: Int(size))
        let status = data.withUnsafeMutableBytes { ptr in
            AudioObjectGetPropertyData(device, &addr, 0, nil, &size, ptr.baseAddress!)
        }
        return status == noErr ? data : nil
    }

    private func setProperty(_ data: Data, selector: AudioObjectPropertySelector,
                             scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                             element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain,
                             device: AudioDeviceID = AudioDeviceID(kAudioObjectSystemObject)) {
        var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
        _ = data.withUnsafeBytes { ptr in
            AudioObjectSetPropertyData(device, &addr, 0, nil, UInt32(data.count), ptr.baseAddress!)
        }
    }

    private func deviceID(_ data: Data?) -> AudioDeviceID? {
        data.flatMap { $0.withUnsafeBytes { $0.load(as: AudioDeviceID.self) } }
    }
    private func floatValue(_ data: Data?) -> Float? {
        data.flatMap { $0.withUnsafeBytes { $0.load(as: Float.self) } }
    }
    private func boolValue(_ data: Data?) -> Bool? {
        data.flatMap { $0.withUnsafeBytes { $0.load(as: UInt32.self) != 0 } }
    }

    private func allOutputDevices() -> [AudioDeviceID] {
        guard let data = property(kAudioHardwarePropertyDevices) else { return [] }
        let count = data.count / MemoryLayout<AudioDeviceID>.size
        return data.withUnsafeBytes { ptr in
            (0..<count).map { ptr.load(fromByteOffset: $0 * MemoryLayout<AudioDeviceID>.size, as: AudioDeviceID.self) }
        }
    }

    private func deviceName(_ id: AudioDeviceID) -> String {
        guard let data = property(kAudioObjectPropertyName, device: id),
              let cf = data.withUnsafeBytes({ Unmanaged<CFString>.fromOpaque($0.load(as: UnsafeRawPointer.self)).takeRetainedValue() }) as String? else { return "" }
        return cf
    }

    private func builtInSpeakerID() -> AudioDeviceID? {
        // Prefer an obvious built-in speaker; fall back to the current default.
        for id in allOutputDevices() where deviceName(id).localizedCaseInsensitiveContains("speaker") { return id }
        return deviceID(property(kAudioHardwarePropertyDefaultOutputDevice))
    }

    private func saveAudioState() {
        savedDevice = deviceID(property(kAudioHardwarePropertyDefaultOutputDevice))
        if let dev = savedDevice {
            savedVolume = floatValue(property(kAudioDevicePropertyVolumeScalar, scope: kAudioObjectPropertyScopeOutput, device: dev))
            savedMuted = boolValue(property(kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput, device: dev))
        }
    }

    private func restoreAudioState() {
        if var dev = savedDevice {
            setProperty(Data(bytes: &dev, count: MemoryLayout<AudioDeviceID>.size), selector: kAudioHardwarePropertyDefaultOutputDevice)
            if var v = savedVolume {
                setProperty(Data(bytes: &v, count: MemoryLayout<Float>.size),
                            selector: kAudioDevicePropertyVolumeScalar, scope: kAudioObjectPropertyScopeOutput, device: dev)
            }
            if let m = savedMuted {
                var v: UInt32 = m ? 1 : 0
                setProperty(Data(bytes: &v, count: MemoryLayout<UInt32>.size),
                            selector: kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput, device: dev)
            }
        }
    }

    private func forceBuiltInSpeakersMaxVolume() {
        guard var dev = builtInSpeakerID() else { return }
        setProperty(Data(bytes: &dev, count: MemoryLayout<AudioDeviceID>.size), selector: kAudioHardwarePropertyDefaultOutputDevice)
        var vol: Float = 1.0
        setProperty(Data(bytes: &vol, count: MemoryLayout<Float>.size),
                    selector: kAudioDevicePropertyVolumeScalar, scope: kAudioObjectPropertyScopeOutput, device: dev)
        var unmute: UInt32 = 0
        setProperty(Data(bytes: &unmute, count: MemoryLayout<UInt32>.size),
                    selector: kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput, device: dev)
    }
}
