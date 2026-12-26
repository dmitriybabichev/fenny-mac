import CoreAudio
import Foundation
import FennySystem
import Testing
@testable import FennyAudio

/// Records from the real built-in microphone. Runs only when asked for:
/// `FENNY_HARDWARE_TESTS=1 swift test --filter AudioCaptureHardwareTests` (and where a built-in
/// microphone and the permission exist, with the lid open). Never changes the system's devices.
@Suite(.serialized) @MainActor struct AudioCaptureHardwareTests {
    nonisolated static var builtInMicrophone: AudioInputDevice? {
        guard ProcessInfo.processInfo.environment["FENNY_HARDWARE_TESTS"] == "1" else { return nil }
        guard Permissions.microphoneStatus() == .granted, !MicrophoneChoice.isLidClosed() else { return nil }
        return AudioInputDevices.list().first { $0.transport == .builtIn }
    }

    private static func ms(_ d: Duration) -> Double {
        Double(d.components.seconds) * 1_000 + Double(d.components.attoseconds) / 1e15
    }

    /// Main-thread time spent in `start()` and time until the first samples arrive, as the app uses it:
    /// prepared at launch, pinned to the built-in microphone, then dictations one after another.
    @Test(.enabled(if: builtInMicrophone != nil))
    func startLatencyOfTheBuiltInMicrophone() async throws {
        let recorder = AudioRecorder(configuration: .init(maxDuration: 5), hardware: HALCaptureHardware(), log: testCaptureLog)
        try recorder.prepare()
        try recorder.selectInputDevice(Self.builtInMicrophone?.id)
        let clock = ContinuousClock()
        var blocked: [Double] = []
        var firstSample: [Double] = []
        for _ in 0..<8 {
            let t0 = clock.now
            try recorder.start()
            let t1 = clock.now
            while recorder.capturedSampleCount == 0, clock.now - t0 < .seconds(3) {
                try await Task.sleep(for: .milliseconds(1))
            }
            let t2 = clock.now
            blocked.append(Self.ms(t1 - t0))
            firstSample.append(Self.ms(t2 - t0))
            try await Task.sleep(for: .milliseconds(300))
            #expect(recorder.stop().samples.count > 1_600)
            try await Task.sleep(for: .milliseconds(200))
        }
        recorder.teardownEngine()
        let fmt = { (xs: [Double]) in xs.map { String(format: "%.1f", $0) }.joined(separator: " ") }
        print("LATENCY start() blocked main ms: \(fmt(blocked))")
        print("LATENCY start() to first sample ms: \(fmt(firstSample))")
    }

    /// The real hardware with the direct unit refusing to configure, so the AVAudioEngine fallback runs.
    final class DirectRefused: CaptureHardware, @unchecked Sendable {
        let real = HALCaptureHardware()
        func defaultInputDevice() -> AudioDeviceID? { real.defaultInputDevice() }
        func isAlive(_ device: AudioDeviceID) -> Bool { real.isAlive(device) }
        func format(of device: AudioDeviceID) -> CaptureFormat? { real.format(of: device) }
        func kind(of device: AudioDeviceID) -> String { real.kind(of: device) }
        func makeUnit(device: AudioDeviceID, format: CaptureFormat) throws -> CaptureUnit {
            throw HALInputUnit.UnitError.status(step: "test", -1)
        }
        func makeFallbackUnit(device: AudioDeviceID, format: CaptureFormat) throws -> CaptureUnit {
            try real.makeFallbackUnit(device: device, format: format)
        }
        func observeSystem(queue: DispatchQueue, _ handler: @escaping @Sendable (CaptureChange) -> Void) -> CaptureObservation {
            real.observeSystem(queue: queue, handler)
        }
        func observe(device: AudioDeviceID, queue: DispatchQueue,
                     _ handler: @escaping @Sendable (CaptureChange) -> Void) -> CaptureObservation {
            real.observe(device: device, queue: queue, handler)
        }
    }

    @Test(.enabled(if: builtInMicrophone != nil))
    func theFallbackRecordsFromTheBuiltInMicrophone() async throws {
        let mic = try #require(Self.builtInMicrophone)
        let recorder = AudioRecorder(configuration: .init(maxDuration: 5, inputDeviceID: mic.id),
                                     hardware: DirectRefused(), log: testCaptureLog)
        try recorder.prepare()
        for _ in 0..<2 {
            try recorder.start()
            try await Task.sleep(for: .milliseconds(500))
            #expect(recorder.stop().samples.count > 1_600)
        }
        #expect(recorder.captureSummary == "direct 0, fallback 2, last fallback (hal.test.-1)")
        recorder.teardownEngine()
        recorder.captureEngine.sync()
    }

    /// Whether any process runs IO on the device right now (the orange microphone indicator).
    nonisolated private static func isRunningSomewhere(_ device: AudioDeviceID) -> Bool {
        var running: UInt32 = 0
        return HAL.get(device, kAudioDevicePropertyDeviceIsRunningSomewhere, &running) && running != 0
    }

    /// Prepared: no capture. Recording: the device runs. Stopped: it is off again.
    @Test(.enabled(if: builtInMicrophone != nil))
    func theMicrophoneIsOffBetweenDictations() async throws {
        let mic = try #require(Self.builtInMicrophone)
        guard !Self.isRunningSomewhere(mic.id) else {
            print("SKIP the built-in microphone is in use by another app")
            return
        }
        let recorder = AudioRecorder(configuration: .init(maxDuration: 5, inputDeviceID: mic.id), hardware: HALCaptureHardware(), log: testCaptureLog)
        try recorder.prepare()
        recorder.captureEngine.sync()
        #expect(!Self.isRunningSomewhere(mic.id), "prepared only")
        try recorder.start()
        recorder.captureEngine.sync()
        #expect(Self.isRunningSomewhere(mic.id))
        try await Task.sleep(for: .milliseconds(300))
        #expect(recorder.stop().samples.count > 1_600)
        recorder.captureEngine.sync()
        try await Task.sleep(for: .milliseconds(100))
        #expect(!Self.isRunningSomewhere(mic.id), "stopped between dictations")
        recorder.teardownEngine()
    }

    /// Key mashing: starts and stops faster than the device can follow; nothing hangs, the microphone
    /// ends up off, and the next recording records.
    @Test(.enabled(if: builtInMicrophone != nil))
    func startsAndStopsManyTimesQuickly() async throws {
        let mic = try #require(Self.builtInMicrophone)
        let wasRunning = Self.isRunningSomewhere(mic.id)
        let recorder = AudioRecorder(configuration: .init(maxDuration: 5, inputDeviceID: mic.id), hardware: HALCaptureHardware(), log: testCaptureLog)
        try recorder.prepare()
        let clock = ContinuousClock()
        var worst = Duration.zero
        for i in 0..<40 {
            let t0 = clock.now
            try recorder.start()
            if i % 4 != 0 { try await Task.sleep(for: .milliseconds(i % 7 * 5)) }
            if i.isMultiple(of: 2) { _ = recorder.stop() } else { recorder.cancel() }
            worst = max(worst, clock.now - t0 - .milliseconds(i % 4 != 0 ? i % 7 * 5 : 0))
        }
        recorder.captureEngine.sync()
        try await Task.sleep(for: .milliseconds(100))
        if !wasRunning { #expect(!Self.isRunningSomewhere(mic.id)) }
        try recorder.start()
        try await Task.sleep(for: .milliseconds(400))
        #expect(recorder.stop().samples.count > 1_600)
        recorder.teardownEngine()
        print("LATENCY rapid start/stop: worst main-thread time per start+stop \(String(format: "%.1f", Self.ms(worst))) ms")
    }
}
