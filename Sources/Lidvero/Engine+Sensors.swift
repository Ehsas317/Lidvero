import Foundation
import CryptoKit
import AppKit
import IOKit.ps
import CoreAudio
import Network
import SystemConfiguration
import IOBluetooth
import DiskArbitration

    // MARK: - Wave C sensors (CMA motion / IMU / ALS)

extension Engine {
    /// CMA activity state (1 still, 2 recently moved, 4 moving now).
    /// The first sample only establishes a baseline; a fresh "moving" while
    /// the Mac is locked and idle (no owner present) runs a phone check.
    func handleMotionState(_ motionState: Int) { // internal: selftest drives it
        guard settings.isSignalEnabled(.motion) else { return }
        let previous = lastMotionState
        lastMotionState = motionState
        // First sample: "still"/"recently moved" baseline silently, but a
        // first sample of 4 means ALREADY moving (sensor (re)started
        // mid-carry) — that is the signal, not a baseline (red-team RT2).
        guard previous != nil || motionState == 4 else { return }
        guard motionState == 4, previous != 4 else {
            if motionState == 2 { EventLog.log(event: "motion_recent", fields: [:]) }
            return
        }
        EventLog.log(event: "motion_moving", fields: ["previous": previous ?? -1])
        if lidClosedNow, episodeID != nil { episodeLidCloseAttempted = true } // shut-lid movement counts (siren rule)
        runSensorCheck(trigger: "motion")
    }

    /// IMU sample: a jolt (|a| far from 1 g) or a spin is movement evidence.
    /// A big deviation counts at once; a mild one needs two consecutive hits.
    func handleIMUSample(accel: SIMD3<Double>, gyro: SIMD3<Double>) { // internal: selftest drives it
        guard settings.isSignalEnabled(.imu) else { return }
        let deviation = abs(SPUSensors.magnitude(accel) - 1.0)
        let spin = SPUSensors.magnitude(gyro)
        if deviation > 0.30 || spin > 40 {
            imuJoltStreak = 0
            EventLog.log(event: "imu_jolt", fields: ["deviation": deviation, "spin": spin])
            if lidClosedNow, episodeID != nil { episodeLidCloseAttempted = true } // shut-lid movement counts (siren rule)
            runSensorCheck(trigger: "imu_jolt")
            return
        }
        if deviation > 0.15 {
            imuJoltStreak += 1
            if imuJoltStreak >= 2 {
                imuJoltStreak = 0
                EventLog.log(event: "imu_jolt", fields: ["deviation": deviation, "streak": 2])
                if lidClosedNow, episodeID != nil { episodeLidCloseAttempted = true } // shut-lid movement counts (siren rule)
                runSensorCheck(trigger: "imu_jolt")
            }
        } else {
            imuJoltStreak = 0
        }
    }

    /// Ambient light: a collapse from lit to dark while locked means the Mac
    /// was covered or bagged. Uses a retained lit PEAK (red-team RT1):
    /// gradual dimming through intermediate values must still count —
    /// the old previous-sample test required lit->dark in one step.
    func handleAmbientLux(_ lux: Double) { // internal: selftest drives it
        guard settings.isSignalEnabled(.light) else { return }
        let peak = max(ambientPeakLux ?? lux, lux)
        ambientPeakLux = peak
        lastAmbientLux = lux
        guard peak >= 20, lux <= 2 else { return }
        ambientPeakLux = lux // one-shot per collapse: re-arm needs light again
        EventLog.log(event: "ambient_dark", fields: ["from": peak, "to": lux])
        runSensorCheck(trigger: "light_covered")
    }

    /// Shared escalation for the optional sensor signals: locked + idle
    /// (no owner present) + not snoozed -> run a phone check. Mid-episode
    /// events are evidence only (logged, never escalated). Wake grace keeps
    /// sleep/wake motion from looking like a theft.
    private func runSensorCheck(trigger: String) {
        guard !snoozed, state == .idle, currentLockState() == true else { return }
        guard Date().timeIntervalSince(lastWakeAt) > 6 else { return }
        guard Date().timeIntervalSince(lastSensorCheckAt) > 30 else { return }
        lastSensorCheckAt = Date()
        // Movement while the lid is shut is the close-attempt equivalent
        // for the siren rule (owner, 2026-12-13): adopt via pending.
        // Motion/IMU only — light/mic/camera never manufacture the marker
        // from mere lid-shut state (security audit F5).
        if lidClosedNow, trigger == "motion" || trigger == "imu_jolt" { pendingLidCloseAt = Date() }
        runCheck(trigger: trigger)
    }

    /// Microphone opened by another process while the Mac is locked.
    func handleMicInUse(_ active: Bool) { // internal: selftest drives it
        guard settings.isSignalEnabled(.microphone) else { return }
        guard active else { EventLog.log(event: "mic_idle", fields: [:]); return }
        EventLog.log(event: "mic_in_use", fields: [:])
        runSensorCheck(trigger: "mic_in_use")
    }

    /// Camera opened by another process while the Mac is locked.
    func handleCameraInUse(_ active: Bool) { // internal: selftest drives it
        guard settings.isSignalEnabled(.camera) else { return }
        guard active else { EventLog.log(event: "camera_idle", fields: [:]); return }
        EventLog.log(event: "camera_in_use", fields: [:])
        runSensorCheck(trigger: "camera_in_use")
    }

    /// Pure relevance gate (signalEnabled is the caller's job): a stream
    /// earns its wakeups only while armed, not snoozed, and locked /
    /// lid-shut / mid-episode. ALS is never relevant with the lid shut
    /// (the sensor is covered then).
    static func sensorStreamRelevant(armed: Bool, snoozed: Bool, locked: Bool?, lidClosed: Bool, episodeLive: Bool, isALS: Bool) -> Bool {
        armed && !snoozed && (locked == true || lidClosed || episodeLive) && !(isALS && lidClosed)
    }

    /// Starts/stops the optional sensor readers to match the current
    /// settings. Sensors that fail to open are simply unavailable — every
    /// other signal keeps working exactly as before.
    /// Energy gate: an enabled stream starts only when relevant (above);
    /// a running stream stops only after >30 s continuously irrelevant
    /// (immediate start, delayed stop — avoids lock-flap churn and the
    /// SPU re-enable cost). Disabled streams still stop at once.
    /// Must never call refreshArmed (it calls this; no recursion).
    func reconcileSensors() {
        reconcileAngleTimer() // watcher tick follows arm/snooze/settings
        guard !dryRun else { return } // predicate unused in dryRun: streams never start there (preserve)
        let locked = currentLockState()
        let episodeLive = episodeID != nil
        func relevant(isALS: Bool) -> Bool {
            Self.sensorStreamRelevant(armed: armed, snoozed: snoozed, locked: locked, lidClosed: lidClosedNow, episodeLive: episodeLive, isALS: isALS)
        }
        // Delayed-stop check for an enabled-but-irrelevant stream: stamp
        // the first irrelevant sighting, stop only after >30 s of it.
        func stopExpired(_ key: String) -> Bool {
            if sensorIrrelevantSince[key] == nil { sensorIrrelevantSince[key] = Date(); return false }
            return Date().timeIntervalSince(sensorIrrelevantSince[key] ?? Date()) > 30
        }
        let wantsMotion = settings.isSignalEnabled(.motion)
        if wantsMotion, relevant(isALS: false) {
            sensorIrrelevantSince["motion"] = nil
            if cmaSensor == nil {
                let sensor = CmaSensor()
                sensor.onState = { [weak self] motionState in
                    Task { @MainActor in self?.handleMotionState(motionState) }
                }
                sensor.start()
                cmaSensor = sensor
            }
        } else if wantsMotion {
            if cmaSensor != nil, stopExpired("motion") {
                cmaSensor?.stop(); cmaSensor = nil; lastMotionState = nil; sensorIrrelevantSince["motion"] = nil
            }
        } else {
            sensorIrrelevantSince["motion"] = nil
            cmaSensor?.stop(); cmaSensor = nil; lastMotionState = nil
        }
        let wantsImu = settings.isSignalEnabled(.imu)
        if wantsImu, relevant(isALS: false) {
            sensorIrrelevantSince["imu"] = nil
            if imuSensor == nil {
                let sensor = ImuSensor()
                sensor.onSample = { [weak self] accel, gyro in
                    Task { @MainActor in self?.handleIMUSample(accel: accel, gyro: gyro) }
                }
                sensor.start()
                imuSensor = sensor
            }
        } else if wantsImu {
            if imuSensor != nil, stopExpired("imu") {
                imuSensor?.stop(); imuSensor = nil; imuJoltStreak = 0; sensorIrrelevantSince["imu"] = nil
            }
        } else {
            sensorIrrelevantSince["imu"] = nil
            imuSensor?.stop(); imuSensor = nil; imuJoltStreak = 0
        }
        let wantsLight = settings.isSignalEnabled(.light)
        if wantsLight, relevant(isALS: true) {
            sensorIrrelevantSince["light"] = nil
            if alsSensor == nil {
                let sensor = AlsSensor()
                sensor.onLux = { [weak self] lux in
                    Task { @MainActor in self?.handleAmbientLux(lux) }
                }
                sensor.start()
                alsSensor = sensor
            }
        } else if wantsLight {
            if alsSensor != nil, stopExpired("light") {
                alsSensor?.stop(); alsSensor = nil; lastAmbientLux = nil; sensorIrrelevantSince["light"] = nil
            }
        } else {
            sensorIrrelevantSince["light"] = nil
            alsSensor?.stop(); alsSensor = nil; lastAmbientLux = nil
        }
        let wantsCMIO = settings.isSignalEnabled(.microphone) || settings.isSignalEnabled(.camera)
        if wantsCMIO, relevant(isALS: false) {
            sensorIrrelevantSince["cmio"] = nil
            if cmioObserver == nil {
                let observer = CmioObserver()
                observer.onMicRunning = { [weak self] active in
                    Task { @MainActor in self?.handleMicInUse(active) }
                }
                observer.onCameraRunning = { [weak self] active in
                    Task { @MainActor in self?.handleCameraInUse(active) }
                }
                observer.start()
                cmioObserver = observer
            }
        } else if wantsCMIO {
            if cmioObserver != nil, stopExpired("cmio") {
                cmioObserver?.stop(); cmioObserver = nil; sensorIrrelevantSince["cmio"] = nil
            }
        } else {
            sensorIrrelevantSince["cmio"] = nil
            cmioObserver?.stop(); cmioObserver = nil
        }
    }

    /// Live sensor snapshot for the dashboard panel. A nil value means "no
    /// data from that sensor" — the UI shows "unavailable" instead of
    /// guessing. Nothing here is fabricated or cached from an old episode.
    struct SensorState {
        var lidAngle: Int?
        var motionState: Int?
        var motionAvailable = false
        var imuAvailable = false
        var accel: SIMD3<Double>?
        var gyro: SIMD3<Double>?
        var lightAvailable = false
        var lux: Double?
        var kelvin: Double?
        var micInUse: Bool?
        var cameraAvailable = false
        var cameraInUse: Bool?
    }

    func sensorState() -> SensorState {
        var state = SensorState()
        // Lid angle via the TTL cache, never a blocking HID read on this
        // (main-actor) path: fresh (≤1 s) cache wins; on a miss return the
        // last known cached value (nil when the cache is empty → the UI
        // honestly shows Unavailable) and dispatch one utility-queue
        // force-fresh read that refreshes panels only if the value moved.
        // Deliberately NOT `lastLidAngle`: that poller is relevance-gated
        // and may be stale/nil at idle-open. The provider/dryRun seams keep
        // their synchronous semantics (selftest hermeticity).
        if let lidAngleProvider {
            state.lidAngle = lidAngleProvider()
        } else if dryRun {
            state.lidAngle = nil
        } else if let cached = lid.cachedLidAngle(maxAge: 1.0) {
            state.lidAngle = cached
        } else {
            let shown = lid.cachedLidAngle(maxAge: .infinity)
            state.lidAngle = shown
            nonisolated(unsafe) let lid = self.lid
            DispatchQueue.global(qos: .utility).async { [weak self] in
                // A concurrent read may already have refreshed the cache.
                let fresh = lid.cachedLidAngle(maxAge: 1.0) ?? lid.lidAngleDegrees()
                Task { @MainActor in
                    guard let self, let fresh, fresh != shown else { return }
                    self.onChange?() // changed() is private to Engine.swift; onChange is its body
                }
            }
        }
        state.motionState = cmaSensor?.currentState
        state.motionAvailable = cmaSensor?.isAvailable ?? false
        state.imuAvailable = imuSensor?.isAvailable ?? false
        state.accel = imuSensor?.lastAccel
        state.gyro = imuSensor?.lastGyro
        state.lightAvailable = alsSensor?.isAvailable ?? false
        state.lux = alsSensor?.currentLux
        state.kelvin = alsSensor?.currentKelvin
        state.micInUse = cmioObserver?.micRunningSomewhere
        state.cameraAvailable = cmioObserver?.cameraAvailable ?? false
        state.cameraInUse = cmioObserver?.cameraRunningSomewhere
        return state
    }
}
