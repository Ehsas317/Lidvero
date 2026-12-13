import Foundation
import AVFoundation
import CoreAudio

/// Siren + warning chime (spec §6). Forces built-in speakers at max volume,
/// re-applies every 0.5 s, restores the previous output/volume/mute afterwards.
final class AlarmPlayer {
    private var player: AVAudioPlayer?
    private var player2: AVAudioPlayer?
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
    private var savedDeviceUID: String?
    private var cachedDeviceUID: String?
    private var forcedDeviceID: AudioDeviceID?
    private var forcedDeviceUID: String?
    private(set) var lastForceOK = false
    private var loggedReadSelectors: Set<AudioObjectPropertySelector> = []
    private var reapplyTick = 0
    private var loggedFailureSelectors: Set<AudioObjectPropertySelector> = []
    private var savedForcedVolume: Float?
    private var savedForcedMuted: Bool?
    private var timerGeneration = 0
    private var restartFailureLogged = false
    private var routeReforcedLogged = false
    private var customSirenURL: URL?

    // MARK: - Sounds

    /// Two-tone siren generated once (750/1150 Hz, 1 s loop). No bundled asset needed.
    private func sirenURL() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lidvero-siren-v2.wav")
        // 44-byte header + 44100*1s*2bytes = 88244 (same size as the old
        // 22050 Hz/2 s file), so reuse also checks the sample-rate field at
        // offset 24 to invalidate stale files with the old contents.
        let expectedSize = 44 + 44100 * 1 * 2
        if let existing = try? Data(contentsOf: url), existing.count == expectedSize, existing.count >= 28,
           (UInt32(existing[24]) | UInt32(existing[25]) << 8 | UInt32(existing[26]) << 16 | UInt32(existing[27]) << 24) == 44100,
           existing.dropFirst(44).contains(where: { $0 != 0 }) { return url }
        let rate = 44100, frames = rate * 1 // exactly 1.0 s
        var clipped: [Double] = []
        clipped.reserveCapacity(frames)
        for i in 0..<frames {
            let freq = i < rate / 2 ? 750.0 : 1150.0
            let t = Double(i % (rate / 2)) / Double(rate)
            let raw = sin(2 * .pi * freq * t) + 0.5 * sin(2 * .pi * 3 * freq * t)
            clipped.append(tanh(1.6 * raw))
        }
        let peak = clipped.map { abs($0) }.max() ?? 1
        let scale = peak > 0 ? 0.98 / peak : 1
        var data = Data()
        func u32(_ v: UInt32) { data.append(contentsOf: withUnsafeBytes(of: v.littleEndian) { Array($0) }) }
        func u16(_ v: UInt16) { data.append(contentsOf: withUnsafeBytes(of: v.littleEndian) { Array($0) }) }
        data.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + frames * 2)); data.append(contentsOf: Array("WAVEfmt ".utf8))
        u32(16); u16(1); u16(1); u32(UInt32(rate)); u32(UInt32(rate * 2)); u16(2); u16(16); data.append(contentsOf: Array("data".utf8)); u32(UInt32(frames * 2))
        for v in clipped {
            let sample = Int16(v * scale * Double(Int16.max))
            u16(UInt16(bitPattern: sample))
        }
        let tmp = url.appendingPathExtension("tmp")
        if (try? data.write(to: tmp, options: .atomic)) != nil {
            let fm = FileManager.default
            let placed: Bool
            if fm.fileExists(atPath: url.path) {
                placed = (try? fm.replaceItemAt(url, withItemAt: tmp, backupItemName: nil, options: [])) != nil
            } else {
                placed = (try? fm.moveItem(at: tmp, to: url)) != nil
            }
            if !placed { EventLog.log(event: "siren_cache_write_failed") }
        } else {
            EventLog.log(event: "siren_cache_write_failed", fields: ["reason": "tmp_write_failed"])
        }
        return url
    }

    // MARK: - Custom siren

    /// Static rejection reason for a custom siren file, or nil if valid.
    private func customSirenRejectionReason(for url: URL) -> String? {
        guard FileManager.default.fileExists(atPath: url.path) else { return "missing" }
        guard let file = try? AVAudioFile(forReading: url) else { return "undecodable" }
        let rate = file.fileFormat.sampleRate
        guard rate > 0 else { return "undecodable" }
        guard Double(file.length) / rate >= 1.0 else { return "too_short" }
        // Reject near-silent files (owner requirement: siren must carry).
        // Scan up to 60 s, all channels, branching on commonFormat —
        // floatChannelData is nil for Int16 WAV/AIFF (audit #5-1).
        var peak: Float = 0
        let scanCap = min(file.length, AVAudioFramePosition(rate * 60))
        let chunkFrames = AVAudioFrameCount(rate)
        while file.framePosition < scanCap {
            let want = min(chunkFrames, AVAudioFrameCount(scanCap - file.framePosition))
            guard want > 0, let buf = AVAudioPCMBuffer(pcmFormat: file.fileFormat, frameCapacity: want) else { return "undecodable" }
            do { try file.read(into: buf) } catch { return "undecodable" }
            if buf.frameLength == 0 { break }
            let frames = Int(buf.frameLength)
            switch file.fileFormat.commonFormat {
            case .pcmFormatFloat32:
                if let ch = buf.floatChannelData {
                    for c in 0..<Int(buf.format.channelCount) {
                        for i in 0..<frames { peak = max(peak, abs(ch[c][i])) }
                    }
                }
            case .pcmFormatInt16:
                if let ch = buf.int16ChannelData {
                    for c in 0..<Int(buf.format.channelCount) {
                        for i in 0..<frames { peak = max(peak, abs(Float(ch[c][i])) / 32768.0) }
                    }
                }
            case .pcmFormatInt32:
                if let ch = buf.int32ChannelData {
                    for c in 0..<Int(buf.format.channelCount) {
                        for i in 0..<frames { peak = max(peak, abs(Float(ch[c][i])) / 2147483648.0) }
                    }
                }
            default:
                return "undecodable"
            }
        }
        guard peak >= 0.05 else { return "too_quiet" }
        return nil
    }

    /// Empty path clears the custom siren (built-in generated siren);
    /// invalid paths also clear it and log `custom_siren_rejected` {reason}.
    func setCustomSiren(path: String) {
        if path.isEmpty { customSirenURL = nil; return }
        let url = URL(fileURLWithPath: path)
        if let reason = customSirenRejectionReason(for: url) {
            customSirenURL = nil
            EventLog.log(event: "custom_siren_rejected", fields: ["reason": reason])
        } else {
            customSirenURL = url
        }
    }

    /// Custom URL if still valid at play time, else the built-in WAV.
    private func sirenPlaybackURL() -> URL {
        if let custom = customSirenURL {
            if let reason = customSirenRejectionReason(for: custom) {
                customSirenURL = nil
                EventLog.log(event: "custom_siren_rejected", fields: ["reason": reason, "stage": "play_time"])
            } else {
                return custom
            }
        }
        return sirenURL()
    }

    func playChime() {
        if chimePlayer?.isPlaying == true { return } // never truncate a sounding chime (audit #5-8)
        chimePlayer?.stop()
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
        player2?.stop(); player2 = nil
        chimePlayer?.stop(); chimePlayer = nil // chime never overlaps the siren (audit #5-8)
        if !audioForced { saveAudioState() }
        let (forceOK, forcedDev) = forceAndVerify()
        audioForced = true // restore on stop even if verification/play degraded
        cachedDevice = strictBuiltInSpeakerID() ?? forcedDev ?? cachedDevice
        cachedDeviceUID = cachedDevice.flatMap { deviceUID($0) } ?? cachedDeviceUID
        func makeLayer(_ u: URL) throws -> AVAudioPlayer {
            let p = try AVAudioPlayer(contentsOf: u)
            p.numberOfLoops = -1
            p.volume = 1.0
            p.prepareToPlay()
            return p
        }
        var played = false
        let url = sirenPlaybackURL()
        do {
            let p = try makeLayer(url)
            player = p
            played = p.play()
            // Layered second player only when layer 1 plays (audit #5-6:
            // unsynced doubles click/clipping); failure is non-fatal.
            if played {
            do {
                let p2 = try makeLayer(url)
                player2 = p2
                if !p2.play() { EventLog.log(event: "siren_degraded_layer", fields: ["reason": "play_returned_false"]) }
            } catch {
                EventLog.log(event: "siren_degraded_layer", fields: ["error": "\(error)"])
            }
            }
        } catch {
            EventLog.log(event: "siren_failed", fields: ["error": "\(error)"])
            // Fallback: retry once with the built-in generated siren so a
            // custom/corrupt source can never silence the alarm outright.
            do {
                let p = try makeLayer(sirenURL())
                player = p
                played = p.play()
            } catch {
                EventLog.log(event: "siren_failed", fields: ["error": "\(error)", "reason": "builtin_fallback_failed"])
                EventLog.log(event: "siren_degraded", fields: ["forceOK": forceOK, "error": "\(error)"])
                return false
            }
        }
        if !played, customSirenURL != nil {
            // play() refused the custom source: treat like a throw and
            // retry with the built-in (audit #5-2).
            player?.stop(); player = nil
            do {
                let p = try makeLayer(sirenURL())
                player = p
                played = p.play()
            } catch {
                EventLog.log(event: "siren_failed", fields: ["error": "\(error)", "reason": "play_false_builtin_fallback_failed"])
            }
        }
        let anyPlaying = player?.isPlaying == true || player2?.isPlaying == true
        let playedAny = played || anyPlaying
        if !forceOK || !playedAny {
            EventLog.log(event: "siren_degraded", fields: ["forceOK": forceOK, "played": playedAny])
        }
        guard anyPlaying else { return false }
        // Degraded-but-audible still gets the watchdog: ticks retry
        // force/route/volume and restart stopped players.
        isSirenOn = true
        reapplyTick = 0
        routeReforcedLogged = false
        restartFailureLogged = false
        timerGeneration += 1
        let gen = timerGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self, self.timerGeneration == gen, self.player != nil else { return }
            self.reapplyTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self, self.timerGeneration == gen else { return }
            reapplyTick += 1
            if reapplyTick % 5 == 0 {
                // Strict re-resolve; UID fallback keeps vigilance alive
                // across ID churn without poisoning to the current default.
                let resolved = strictBuiltInSpeakerID() ?? cachedDeviceUID.flatMap(deviceIDForUID)
                if let resolved, resolved != cachedDevice {
                    cachedDevice = resolved
                    cachedDeviceUID = deviceUID(resolved)
                    routeReforcedLogged = false
                    resetFailureLog()
                }
                if let resolved = cachedDevice {
                    var dev = resolved
                    checkStatus(setProperty(Data(bytes: &dev, count: MemoryLayout<AudioDeviceID>.size),
                                            selector: kAudioHardwarePropertyDefaultOutputDevice),
                                selector: kAudioHardwarePropertyDefaultOutputDevice)
                }
            }
            // Route vigilance: every tick, re-force if default drifted from cached built-in.
            if let cached = cachedDevice, deviceID(property(kAudioHardwarePropertyDefaultOutputDevice)) != cached {
                var dev = cached
                checkStatus(setProperty(Data(bytes: &dev, count: MemoryLayout<AudioDeviceID>.size),
                                        selector: kAudioHardwarePropertyDefaultOutputDevice),
                            selector: kAudioHardwarePropertyDefaultOutputDevice)
                reapplyVolumeMute(to: cached)
                if !routeReforcedLogged {
                    routeReforcedLogged = true
                    EventLog.log(event: "audio_route_reforced", fields: ["device": cached])
                }
            } else {
                routeReforcedLogged = false
            }
            if let dev = cachedDevice { reapplyVolumeMute(to: dev) }
            player?.volume = 1.0
            player2?.volume = 1.0
            if player?.isPlaying == false {
                player?.prepareToPlay()
                if player?.play() == false, !restartFailureLogged {
                    restartFailureLogged = true
                    EventLog.log(event: "siren_restart_failed")
                } else if player?.isPlaying == true {
                    restartFailureLogged = false
                }
            }
            if player2?.isPlaying == false {
                player2?.prepareToPlay()
                if player2?.play() == false, !restartFailureLogged {
                    restartFailureLogged = true
                    EventLog.log(event: "siren_restart_failed")
                } else if player2?.isPlaying == true {
                    restartFailureLogged = false
                }
            }
            }
        }
        return forceOK && playedAny
    }

    deinit { reapplyTimer?.invalidate() }

    func stopSiren(restore: Bool = true) {
        timerGeneration += 1 // cancels any pending main-queue timer creation
        reapplyTimer?.invalidate(); reapplyTimer = nil
        player?.stop(); player = nil
        player2?.stop(); player2 = nil
        chimePlayer?.stop(); chimePlayer = nil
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
        // Retry once on size change between GetSize/GetData (device churn);
        // truncate on shrink so no stale trailing bytes survive (audit #4-3).
        for _ in 0..<2 {
            var size: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(device, &addr, 0, nil, &size) == noErr, size > 0 else { return nil }
            var data = Data(count: Int(size))
            let status = data.withUnsafeMutableBytes { ptr in
                AudioObjectGetPropertyData(device, &addr, 0, nil, &size, ptr.baseAddress!)
            }
            if status == noErr {
                if Int(size) < data.count { data.count = Int(size) }
                return data
            }
            logAudioReadFailure(selector, status)
        }
        return nil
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
        guard status != noErr, !loggedFailureSelectors.contains(selector) else { return }
        loggedFailureSelectors.insert(selector)
        EventLog.log(event: "audio_set_failed", fields: ["selector": String(selector), "status": status])
    }

    private func logAudioReadFailure(_ selector: AudioObjectPropertySelector, _ status: OSStatus) {
        guard !loggedReadSelectors.contains(selector) else { return }
        loggedReadSelectors.insert(selector)
        EventLog.log(event: "audio_property_read_failed", fields: ["selector": String(selector), "status": status])
    }

    private func resetFailureLog() { loggedFailureSelectors.removeAll(); loggedReadSelectors.removeAll() }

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

    /// Stable device identity across disconnect/reconnect (IDs churn).
    private func deviceUID(_ id: AudioDeviceID) -> String? {
        guard let data = property(kAudioDevicePropertyDeviceUID, device: id),
              let cf = data.withUnsafeBytes({ Unmanaged<CFString>.fromOpaque($0.load(as: UnsafeRawPointer.self)).takeRetainedValue() }) as String? else { return nil }
        return cf
    }

    private func deviceIDForUID(_ uid: String) -> AudioDeviceID? {
        for id in allOutputDevices() where deviceUID(id) == uid { return id }
        return nil
    }

    /// Strict built-in output: BuiltIn transport AND output streams, else
    /// nil. Used for cache updates so a transient HAL miss can never poison
    /// `cachedDevice` with the current default (e.g. AirPods) — the lenient
    /// `builtInSpeakerID()` fallback is only for the initial force.
    private func strictBuiltInSpeakerID() -> AudioDeviceID? {
        for id in allOutputDevices() {
            guard property(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput, device: id).map({ $0.count > 0 }) == true,
                  let data = property(kAudioDevicePropertyTransportType, device: id) else { continue }
            if data.withUnsafeBytes({ $0.load(as: UInt32.self) }) == kAudioDeviceTransportTypeBuiltIn { return id }
        }
        return nil
    }

    private func builtInSpeakerID() -> AudioDeviceID? {
        if let strict = strictBuiltInSpeakerID() { return strict }
        let devices = allOutputDevices()
        // Fallbacks (initial force only): a "speaker" name among
        // output-capable devices; else current default.
        for id in devices where property(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput, device: id).map({ $0.count > 0 }) == true && deviceName(id).localizedCaseInsensitiveContains("speaker") { return id }
        return deviceID(property(kAudioHardwarePropertyDefaultOutputDevice))
    }

    private func saveAudioState() {
        savedDevice = deviceID(property(kAudioHardwarePropertyDefaultOutputDevice))
        if let dev = savedDevice {
            savedVolume = floatValue(property(kAudioDevicePropertyVolumeScalar, scope: kAudioObjectPropertyScopeOutput, device: dev))
            savedMuted = boolValue(property(kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput, device: dev))
            if savedVolume == nil { savedVolume = floatValue(property(kAudioDevicePropertyVolumeScalar, scope: kAudioObjectPropertyScopeOutput, device: dev)) }
            if savedMuted == nil { savedMuted = boolValue(property(kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput, device: dev)) }
        }
        savedDeviceUID = savedDevice.flatMap { deviceUID($0) }
        // The device we are about to force may differ from the saved
        // default; capture ITS pre-alarm state too so stop can restore it,
        // using the same lenient lookup the force path uses (audit #5-4).
        savedForcedVolume = nil; savedForcedMuted = nil
        forcedDeviceID = builtInSpeakerID()
        forcedDeviceUID = forcedDeviceID.flatMap { deviceUID($0) }
        if let bi = forcedDeviceID, bi != savedDevice {
            savedForcedVolume = floatValue(property(kAudioDevicePropertyVolumeScalar, scope: kAudioObjectPropertyScopeOutput, device: bi))
            savedForcedMuted = boolValue(property(kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput, device: bi))
        }
    }

    private func restoreAudioState() {
        resetFailureLog() // new stop operation: log first failure per selector only
        let liveDevices = allOutputDevices()
        let resolvedSaved = savedDeviceUID.flatMap(deviceIDForUID)
            ?? savedDevice.flatMap { liveDevices.contains($0) ? $0 : nil }
        if savedDevice != nil, resolvedSaved == nil {
            EventLog.log(event: "audio_restore_device_gone")
        }
        if var dev = resolvedSaved {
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
        let resolvedForced = forcedDeviceUID.flatMap(deviceIDForUID)
            ?? forcedDeviceID.flatMap { liveDevices.contains($0) ? $0 : nil }
        if let bi = resolvedForced, bi != resolvedSaved {
            if var v = savedForcedVolume {
                checkStatus(setProperty(Data(bytes: &v, count: MemoryLayout<Float>.size),
                                        selector: kAudioDevicePropertyVolumeScalar, scope: kAudioObjectPropertyScopeOutput, device: bi),
                            selector: kAudioDevicePropertyVolumeScalar)
            }
            if let m = savedForcedMuted {
                var v: UInt32 = m ? 1 : 0
                checkStatus(setProperty(Data(bytes: &v, count: MemoryLayout<UInt32>.size),
                                        selector: kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput, device: bi),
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
        // Per-channel volumes: some devices ignore the master scalar per
        // channel. Best-effort WITHOUT logging — built-in speakers have no
        // per-channel scalar ('who?' every tick was log noise masking real
        // master failures); master above drives verify.
        for channel in [UInt32(1), UInt32(2)] {
            var chVol: Float = 1.0
            _ = setProperty(Data(bytes: &chVol, count: MemoryLayout<Float>.size),
                            selector: kAudioDevicePropertyVolumeScalar, scope: kAudioObjectPropertyScopeOutput,
                            element: AudioObjectPropertyElement(channel), device: dev)
        }
        var unmute: UInt32 = 0
        checkStatus(setProperty(Data(bytes: &unmute, count: MemoryLayout<UInt32>.size),
                                selector: kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput, device: dev),
                    selector: kAudioDevicePropertyMute)
    }

    private func forceAndVerify() -> (ok: Bool, device: AudioDeviceID?) {
        resetFailureLog() // new start operation: log first failure per selector only
        guard let dev = forceBuiltInSpeakersMaxVolume() else { lastForceOK = false; return (false, nil) }
        let currentDefault = deviceID(property(kAudioHardwarePropertyDefaultOutputDevice))
        let volume = floatValue(property(kAudioDevicePropertyVolumeScalar, scope: kAudioObjectPropertyScopeOutput, device: dev))
        let muted = boolValue(property(kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput, device: dev))
        let ok = currentDefault == dev && (volume ?? 0) >= 0.99 && muted == false
        lastForceOK = ok
        if ok, let volume { EventLog.log(event: "siren_output_verified", fields: ["volume": volume]) }
        return (ok, dev)
    }
}
