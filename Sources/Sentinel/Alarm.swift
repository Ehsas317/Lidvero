import Foundation
import AVFoundation
import CoreAudio

/// Siren + warning chime (spec §6). Forces built-in speakers at max volume,
/// re-applies every 0.5 s, restores the previous output/volume/mute afterwards.
final class AlarmPlayer {
    private var player: AVAudioPlayer?
    private var chimePlayer: AVAudioPlayer?
    private var reapplyTimer: Timer?
    private(set) var isSirenOn = false

    // Saved audio state, restored on stop. `audioForced` stays true even when
    // the siren degraded (isSirenOn == false) so stopSiren still restores.
    private var savedDevice: AudioDeviceID?
    private var savedVolume: Float?
    private var savedMuted: Bool?
    private var audioForced = false
    private var cachedDevice: AudioDeviceID?
    private var reapplyTick = 0
    private var audioFailureLogged = false

    // MARK: - Sounds

    /// Two-tone siren generated once (880/660 Hz, 2 s loop). No bundled asset needed.
    private func sirenURL() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sentinel-siren.wav")
        // 44-byte header + 22050*2s*2bytes = 88244; regenerate on size mismatch.
        let expectedSize = 44 + 44100 * 2
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           (attrs[.size] as? NSNumber)?.intValue == expectedSize { return url }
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
        let tmp = url.appendingPathExtension("tmp")
        if (try? data.write(to: tmp, options: .atomic)) != nil {
            let fm = FileManager.default
            if fm.fileExists(atPath: url.path) {
                _ = try? fm.replaceItemAt(url, withItemAt: tmp, backupItemName: nil, options: [])
            } else {
                _ = try? fm.moveItem(at: tmp, to: url)
            }
        }
        return url
    }

    func playChime() {
        let url = URL(fileURLWithPath: "/System/Library/Sounds/Sosumi.aiff")
        do {
            let p = try AVAudioPlayer(contentsOf: url)
            chimePlayer = p // retained so dealloc does not truncate playback
            p.volume = 0.4
            if !p.play() { EventLog.log(event: "chime_failed", fields: ["reason": "play_returned_false"]) }
        } catch {
            EventLog.log(event: "chime_failed", fields: ["error": "\(error)"])
        }
    }

    @discardableResult
    func startSiren() -> Bool {
        if isSirenOn { return true } // do not overwrite saved state on double-start
        // Clean up a previous degraded attempt without restoring: saved state
        // from before the first force is still valid while audioForced.
        reapplyTimer?.invalidate(); reapplyTimer = nil
        player?.stop(); player = nil
        if !audioForced { saveAudioState() }
        let forceOK = forceAndVerify()
        audioForced = true // restore on stop even if verification/play degraded
        cachedDevice = builtInSpeakerID() ?? cachedDevice
        let played: Bool
        do {
            let p = try AVAudioPlayer(contentsOf: sirenURL())
            player = p
            p.numberOfLoops = -1
            p.volume = 1.0
            p.prepareToPlay()
            played = p.play()
        } catch {
            EventLog.log(event: "siren_failed", fields: ["error": "\(error)"])
            EventLog.log(event: "siren_degraded", fields: ["forceOK": forceOK, "error": "\(error)"])
            return false
        }
        if !forceOK || !played {
            EventLog.log(event: "siren_degraded", fields: ["forceOK": forceOK, "played": played])
            return false // no reapply timer on failure; best-effort play already attempted
        }
        isSirenOn = true
        reapplyTick = 0
        reapplyTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self else { return }
            reapplyTick += 1
            if reapplyTick % 5 == 0, let resolved = builtInSpeakerID() {
                cachedDevice = resolved
                var dev = resolved
                checkStatus(setProperty(Data(bytes: &dev, count: MemoryLayout<AudioDeviceID>.size),
                                        selector: kAudioHardwarePropertyDefaultOutputDevice),
                            selector: kAudioHardwarePropertyDefaultOutputDevice)
            }
            if let dev = cachedDevice { reapplyVolumeMute(to: dev) }
            player?.volume = 1.0
            if player?.isPlaying == false { _ = player?.play() }
        }
        return true
    }

    func stopSiren(restore: Bool = true) {
        reapplyTimer?.invalidate(); reapplyTimer = nil
        player?.stop(); player = nil
        if (isSirenOn || audioForced) && restore {
            restoreAudioState()
            audioForced = false
            cachedDevice = nil
        }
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
                             device: AudioDeviceID = AudioDeviceID(kAudioObjectSystemObject)) -> OSStatus {
        var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
        return data.withUnsafeBytes { ptr in
            AudioObjectSetPropertyData(device, &addr, 0, nil, UInt32(data.count), ptr.baseAddress!)
        }
    }

    // Log only the first set failure per start/stop operation (reset in
    // forceAndVerify / restoreAudioState), so 0.5 s ticks cannot spam.
    private func checkStatus(_ status: OSStatus, selector: AudioObjectPropertySelector) {
        guard status != noErr, !audioFailureLogged else { return }
        audioFailureLogged = true
        EventLog.log(event: "audio_set_failed", fields: ["selector": String(selector), "status": status])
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
        let devices = allOutputDevices()
        // Prefer built-in transport among output-capable devices (the built-in
        // mic is also BuiltIn transport); else a "speaker" name; else default.
        for id in devices {
            guard property(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput, device: id).map({ $0.count > 0 }) == true,
                  let data = property(kAudioDevicePropertyTransportType, device: id) else { continue }
            let transport = data.withUnsafeBytes { $0.load(as: UInt32.self) }
            if transport == kAudioDeviceTransportTypeBuiltIn { return id }
        }
        for id in devices where deviceName(id).localizedCaseInsensitiveContains("speaker") { return id }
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
        audioFailureLogged = false // new stop operation: log its first failure only
        if var dev = savedDevice {
            checkStatus(setProperty(Data(bytes: &dev, count: MemoryLayout<AudioDeviceID>.size), selector: kAudioHardwarePropertyDefaultOutputDevice),
                        selector: kAudioHardwarePropertyDefaultOutputDevice)
            if var v = savedVolume {
                checkStatus(setProperty(Data(bytes: &v, count: MemoryLayout<Float>.size),
                                        selector: kAudioDevicePropertyVolumeScalar, scope: kAudioObjectPropertyScopeOutput, device: dev),
                            selector: kAudioDevicePropertyVolumeScalar)
            }
            if let m = savedMuted {
                var v: UInt32 = m ? 1 : 0
                checkStatus(setProperty(Data(bytes: &v, count: MemoryLayout<UInt32>.size),
                                        selector: kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput, device: dev),
                            selector: kAudioDevicePropertyMute)
            }
        }
    }

    private func forceBuiltInSpeakersMaxVolume() -> AudioDeviceID? {
        guard var dev = builtInSpeakerID() else { return nil }
        checkStatus(setProperty(Data(bytes: &dev, count: MemoryLayout<AudioDeviceID>.size), selector: kAudioHardwarePropertyDefaultOutputDevice),
                    selector: kAudioHardwarePropertyDefaultOutputDevice)
        reapplyVolumeMute(to: dev)
        return dev
    }

    private func reapplyVolumeMute(to dev: AudioDeviceID) {
        var vol: Float = 1.0
        checkStatus(setProperty(Data(bytes: &vol, count: MemoryLayout<Float>.size),
                                selector: kAudioDevicePropertyVolumeScalar, scope: kAudioObjectPropertyScopeOutput, device: dev),
                    selector: kAudioDevicePropertyVolumeScalar)
        var unmute: UInt32 = 0
        checkStatus(setProperty(Data(bytes: &unmute, count: MemoryLayout<UInt32>.size),
                                selector: kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput, device: dev),
                    selector: kAudioDevicePropertyMute)
    }

    private func forceAndVerify() -> Bool {
        audioFailureLogged = false // new start operation: log its first failure only
        guard let dev = forceBuiltInSpeakersMaxVolume() else { return false }
        let currentDefault = deviceID(property(kAudioHardwarePropertyDefaultOutputDevice))
        let volume = floatValue(property(kAudioDevicePropertyVolumeScalar, scope: kAudioObjectPropertyScopeOutput, device: dev))
        let muted = boolValue(property(kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput, device: dev))
        return currentDefault == dev && (volume ?? 0) >= 0.99 && muted == false
    }
}
