import AVFoundation
import Darwin
import Foundation

/// Continuously buffers the microphone into a fixed ring (last `minutes`
/// minutes) and exports snapshots as 16 kHz mono AAC (.m4a, 32 kbps).
/// Thread-safe: the tap thread appends while any thread may snapshot.
/// Int16 ring — 10 min = 10*60*16000 samples * 2 B ≈ 19 MB (3 min ≈ 5.8 MB);
/// tap Float mono is quantized to Int16 on store, `stop()` releases the ring.
final class AudioRecorder {
    private let lock = NSLock()
    /// Serial background queue for snapshot encode/write (F1) so the
    /// caller's thread (the @MainActor Engine) never blocks on AAC work.
    private let encodeQueue = DispatchQueue(label: "Lidvero.AudioRecorder.encode", qos: .utility)
    private let engine = AVAudioEngine()
    private let sampleRate = 16000.0

    private enum State { case idle, starting, recording }

    // Ring state (all guarded by `lock`).
    private var ring: [Int16] = []
    private var capacity = 0          // minutes * 60 * 16000
    private var writeIndex = 0        // next slot to overwrite
    private var sampleCount = 0       // valid samples, <= capacity
    private var currentMinutes = 0
    private var state: State = .idle
    private var installedTap = false
    private var didLogUnsupportedFormat = false
    private var sessionGeneration = 0
    private var configObserver: NSObjectProtocol?

    private var currentMinutesSnapshot: Int {
        lock.lock(); defer { lock.unlock() }
        return currentMinutes
    }

    var isRecording: Bool {
        lock.lock(); defer { lock.unlock() }
        return state == .recording
    }

    var bufferedSeconds: Double {
        lock.lock(); defer { lock.unlock() }
        return Double(sampleCount) / sampleRate
    }

    deinit { stop() }

    // MARK: - Permission

    func requestPermission(completion: @escaping (Bool) -> Void) {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            DispatchQueue.main.async { completion(true) }
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                DispatchQueue.main.async { completion(granted) }
            }
        case .denied, .restricted:
            DispatchQueue.main.async { completion(false) }
        @unknown default:
            DispatchQueue.main.async { completion(false) }
        }
    }

    // MARK: - Transport

    func start(minutes: Int) {
        guard (1...10).contains(minutes) else {
            EventLog.log(event: "recording_failed", fields: ["reason": "invalid_minutes"])
            return
        }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            EventLog.log(event: "recording_failed", fields: ["reason": "not_authorized"])
            return
        }
        lock.lock()
        guard state == .idle else { lock.unlock(); return }
        state = .starting
        sessionGeneration += 1 // new session: stale tap buffers are dropped (audit #12-3)
        currentMinutes = minutes
        capacity = minutes * 60 * Int(sampleRate)
        ring = [Int16](repeating: 0, count: capacity)
        writeIndex = 0
        sampleCount = 0
        didLogUnsupportedFormat = false
        lock.unlock()

        let inputNode = engine.inputNode
        let hwFormat = inputNode.inputFormat(forBus: 0)
        guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else {
            failStart(reason: "invalid_input_format")
            return
        }
        // Tap in Float32 non-interleaved so the engine converts other
        // hardware formats instead of dropping every buffer (audit #12-1).
        let format = hwFormat.commonFormat == .pcmFormatFloat32
            ? hwFormat
            : AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: hwFormat.sampleRate, channels: hwFormat.channelCount, interleaved: false) ?? hwFormat
        lock.lock(); let sessionGen = sessionGeneration; lock.unlock()
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            self?.handleTap(buffer: buffer, format: format, generation: sessionGen)
        }
        lock.lock(); installedTap = true; lock.unlock()
        lock.lock(); let stillStarting = state == .starting; lock.unlock()
        guard stillStarting else {
            inputNode.removeTap(onBus: 0)
            lock.lock(); installedTap = false; lock.unlock()
            failStart(reason: "stopped_during_start")
            return
        }
        // Route/format renegotiation mid-record: restart with fresh format (audit #12-2).
        configObserver = NotificationCenter.default.addObserver(forName: NSNotification.Name("AVAudioEngineConfigurationChangeNotification"), object: engine, queue: .main) { [weak self] _ in
            guard let self, self.isRecording else { return }
            let minutes = self.currentMinutesSnapshot
            self.stop()
            self.start(minutes: minutes)
        }

        do {
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            lock.lock(); installedTap = false; lock.unlock()
            failStart(reason: "engine_start_failed")
            return
        }
        lock.lock()
        if state == .starting {
            state = .recording
            lock.unlock()
        } else {
            // stop() raced us while the engine was starting.
            lock.unlock()
            engine.stop()
            inputNode.removeTap(onBus: 0)
            lock.lock(); installedTap = false; lock.unlock()
        }
    }

    func stop() {
        lock.lock()
        guard state != .idle else { lock.unlock(); return }
        state = .idle
        sessionGeneration += 1 // in-flight tap buffers from this session are dropped
        sampleCount = 0 // invalidate ring: previous session is not snapshot-able (audit #12-4)
        writeIndex = 0
        // Release storage (#RAM): an in-flight snapshot() already captured
        // its CoW copy under the lock, so clearing the live array cannot
        // corrupt it; capacity=0 keeps tap's `capacity > 0` guard closed.
        ring = []
        capacity = 0
        let hadTap = installedTap
        installedTap = false
        lock.unlock()
        if let configObserver { NotificationCenter.default.removeObserver(configObserver); self.configObserver = nil }
        engine.stop()
        if hadTap { engine.inputNode.removeTap(onBus: 0) }
    }

    func setMinutes(_ minutes: Int) {
        guard (1...10).contains(minutes) else {
            EventLog.log(event: "recording_failed", fields: ["reason": "invalid_minutes"])
            return
        }
        let newCapacity = minutes * 60 * Int(sampleRate)
        lock.lock()
        guard state != .idle, newCapacity != capacity else { lock.unlock(); return }
        let gen = sessionGeneration
        let keep = min(sampleCount, newCapacity)
        let kept = chronologicalLocked(count: keep)
        lock.unlock()
        // Build outside the lock (audit #12-8): the RT tap thread must not
        // stall on a multi-MB zero-fill.
        var newRing = [Int16](repeating: 0, count: newCapacity)
        if keep > 0 { newRing.replaceSubrange(0..<keep, with: kept) }
        lock.lock(); defer { lock.unlock() }
        guard sessionGeneration == gen, state != .idle else { return }
        currentMinutes = minutes
        ring = newRing
        capacity = newCapacity
        sampleCount = keep
        writeIndex = newCapacity > 0 ? keep % newCapacity : 0
    }

    // MARK: - Snapshot

    /// Copies the buffered samples NOW (so a concurrent stop() cannot empty the
    /// buffer first) and encodes/writes them off the caller's thread.
    /// `completion` is called on a background queue with true on success.
    func snapshot(to url: URL, completion: @escaping (Bool) -> Void) {
        // Capture-at-incident-time: capture ring value + indices under the
        // lock (CoW shares storage until the tap writes again), then build
        // the chronological copy AFTER unlocking so the RT tap never stalls
        // on a multi-MB copy (audit #12-8). State-gated: a stopped recorder
        // has no encodable session (audit #12-4).
        lock.lock()
        guard state == .recording else {
            lock.unlock()
            encodeQueue.async { completion(false) }
            return
        }
        let gen = sessionGeneration
        let ringCopy = ring
        let wi = writeIndex
        let sc = sampleCount
        let cap = capacity
        lock.unlock()
        let samples = Self.chronological(ring: ringCopy, writeIndex: wi, sampleCount: sc, capacity: cap)
        guard samples.count >= Int(sampleRate) else {  // < 1 s buffered
            encodeQueue.async { completion(false) }
            return
        }
        let rate = sampleRate
        encodeQueue.async { [weak self] in
            // Cancellation (audit #12-7): a stop/start since capture voids
            // this snapshot before any file is created.
            guard let self else { completion(false); return }
            self.lock.lock(); let stillCurrent = self.sessionGeneration == gen; self.lock.unlock()
            guard stillCurrent else { completion(false); return }
            completion(Self.encodeSnapshot(samples: samples, sampleRate: rate, to: url))
        }
    }

    /// Encode + file write. Runs on `encodeQueue`, never on the caller's thread.
    private static func encodeSnapshot(samples: [Int16], sampleRate: Double, to url: URL) -> Bool {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatInt16,
                                         sampleRate: sampleRate, channels: 1, interleaved: false) else {
            EventLog.log(event: "recording_failed", fields: ["reason": "snapshot_format_failed"])
            return false
        }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: Int(sampleRate),
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 32000,
        ]
        // F3: create the file owner-only (0o600) BEFORE any audio data is
        // written. AVAudioFile(forWriting:) truncates the pre-existing file
        // in place and preserves its mode (verified empirically: 0600 after
        // open and after write), so the mode set here sticks — whereas a
        // not-yet-existing path would be created by AVAudioFile with the
        // umask-default mode (typically 0644). open()'s mode can only be
        // narrowed further by umask, never widened past 0600.
        let fm = FileManager.default
        try? fm.removeItem(at: url)
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else {
            EventLog.log(event: "recording_failed", fields: ["reason": "snapshot_create_failed"])
            return false
        }
        close(fd)
        guard let file = try? AVAudioFile(forWriting: url, settings: settings) else {
            EventLog.log(event: "recording_failed", fields: ["reason": "snapshot_create_failed"])
            try? fm.removeItem(at: url)
            return false
        }

        let chunkSize = 8192
        var offset = 0
        while offset < samples.count {
            let count = min(chunkSize, samples.count - offset)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else {
                EventLog.log(event: "recording_failed", fields: ["reason": "snapshot_write_failed"])
                try? fm.removeItem(at: url)
                return false
            }
            buffer.frameLength = AVAudioFrameCount(count)
            // F2: guarded channel-data access — never force-unwrap. On
            // failure, log a static reason and fail instead of crashing.
            var copied = false
            samples.withUnsafeBufferPointer { ptr in
                guard let dst = buffer.int16ChannelData, let base = ptr.baseAddress else { return }
                dst[0].update(from: base.advanced(by: offset), count: count)
                copied = true
            }
            guard copied else {
                EventLog.log(event: "recording_failed", fields: ["reason": "snapshot_buffer_failed"])
                try? fm.removeItem(at: url)
                return false
            }
            do {
                try file.write(from: buffer)
            } catch {
                EventLog.log(event: "recording_failed", fields: ["reason": "snapshot_write_failed"])
                try? fm.removeItem(at: url)
                return false
            }
            offset += count
        }
        return true
    }

    // MARK: - Tap processing (runs on the engine's real-time thread)

    private func handleTap(buffer: AVAudioPCMBuffer, format: AVAudioFormat, generation: Int) {
        guard let channelData = buffer.floatChannelData else {
            lock.lock()
            let alreadyLogged = didLogUnsupportedFormat
            didLogUnsupportedFormat = true
            lock.unlock()
            if !alreadyLogged {
                EventLog.log(event: "recording_failed", fields: ["reason": "unsupported_input_format"])
            }
            return
        }
        let channels = Int(format.channelCount)
        let frames = Int(buffer.frameLength)
        guard channels > 0, frames > 0 else { return }

        // Downmix to mono by averaging channels.
        var mono = [Float](repeating: 0, count: frames)
        for i in 0..<frames {
            var sum: Float = 0
            for c in 0..<channels {
                sum += format.isInterleaved ? channelData[0][i * channels + c] : channelData[c][i]
            }
            mono[i] = sum / Float(channels)
        }

        // Linear-interpolation resample from the input rate to 16 kHz.
        // shortcut: interpolation phase restarts each buffer (~21 ms at 48 kHz),
        // which can click faintly at buffer seams; upgrade to a phase-carrying
        // resampler if audible.
        let srcRate = format.sampleRate
        let resampled: [Float]
        if srcRate == sampleRate {
            resampled = mono
        } else {
            let dstCount = Int(Double(frames) * sampleRate / srcRate)
            guard dstCount > 0 else { return }
            let step = srcRate / sampleRate
            var out = [Float](repeating: 0, count: dstCount)
            for i in 0..<dstCount {
                let pos = Double(i) * step
                let idx = Int(pos)
                let frac = Float(pos - Double(idx))
                let a = mono[min(idx, frames - 1)]
                let b = mono[min(idx + 1, frames - 1)]
                out[i] = a + (b - a) * frac
            }
            resampled = out
        }

        // Quantize to Int16 before taking the lock (clamp [-1,1] × 32767,
        // round; non-finite → 0 so Int16() can never trap on the RT thread).
        let quantized: [Int16] = resampled.map { s in
            guard s.isFinite else { return 0 }
            let c = max(-1, min(1, s))
            return Int16((c * 32767).rounded())
        }

        lock.lock(); defer { lock.unlock() }
        guard generation == sessionGeneration, state == .recording, capacity > 0, !ring.isEmpty else { return }
        for sample in quantized {
            ring[writeIndex] = sample
            writeIndex += 1
            if writeIndex == capacity { writeIndex = 0 }
            if sampleCount < capacity { sampleCount += 1 }
        }
    }

    // MARK: - Ring helpers (lock held by caller)

    private func chronologicalLocked(count: Int) -> [Int16] {
        Self.chronological(ring: ring, writeIndex: writeIndex, sampleCount: sampleCount, capacity: capacity, count: count)
    }

    static func chronological(ring: [Int16], writeIndex: Int, sampleCount: Int, capacity: Int, count: Int? = nil) -> [Int16] {
        let n = count ?? sampleCount
        let keep = min(n, sampleCount, capacity)
        guard keep > 0, capacity > 0 else { return [] }
        var out = [Int16](repeating: 0, count: keep)
        let oldest = (writeIndex - keep + capacity) % capacity
        let first = min(keep, capacity - oldest)
        out.replaceSubrange(0..<first, with: ring[oldest..<(oldest + first)])
        if keep > first {
            out.replaceSubrange(first..<keep, with: ring[0..<(keep - first)])
        }
        return out
    }

    private func failStart(reason: String) {
        lock.lock()
        if state == .starting { state = .idle }
        // Same RAM release as stop(): a failed start must not retain the ring.
        if state == .idle { ring = []; capacity = 0; sampleCount = 0; writeIndex = 0 }
        lock.unlock()
        if let configObserver { NotificationCenter.default.removeObserver(configObserver); self.configObserver = nil }
        EventLog.log(event: "recording_failed", fields: ["reason": reason])
    }
}
