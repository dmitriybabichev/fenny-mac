import CoreAudio
import Foundation
import Testing
@testable import FennyAudio

/// The direct HAL unit is the normal path; the AVAudioEngine unit is used for a recording only when
/// the direct unit fails with an error at start — never mid-recording, never for a merely slow device.
@Suite(.serialized) @MainActor struct CapturePathTests {
    private static let mac: AudioDeviceID = 10
    private static let usb: AudioDeviceID = 30
    private static let fast = CaptureEngine.Timing(retryInterval: 0.02, slowRetryInterval: 0.05, fastRetryWindow: 1,
                                                   failAfter: 0.2, stallCheckInterval: 0.05, stallAfter: 0.25)

    private func recorder(_ hw: FakeCaptureHardware) -> AudioRecorder {
        AudioRecorder(configuration: .init(maxDuration: 30, inputDeviceID: Self.mac), hardware: hw,
                      timing: Self.fast, log: testCaptureLog)
    }

    private func macOnly() -> FakeCaptureHardware {
        FakeCaptureHardware([Self.mac: .init(format: .mono16k)], defaultInput: Self.mac)
    }

    private func waitUntil(_ timeout: TimeInterval = 2, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { return false }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return true
    }

    private func record(_ hw: FakeCaptureHardware) async throws -> (AudioRecorder, Int) {
        let recorder = recorder(hw)
        try recorder.start()
        _ = await waitUntil(1) { hw.liveUnits.count == 1 }
        hw.liveUnits.first?.deliver(1_600)
        return (recorder, recorder.stop().samples.count)
    }

    @Test func theDirectUnitIsTheNormalPath() async throws {
        let hw = macOnly()
        let (recorder, count) = try await record(hw)
        #expect(count == 1_600)
        #expect(hw.allUnits.map { $0.isFallback } == [false])
        #expect(recorder.captureSummary == "direct 1, fallback 0, last direct")
    }

    @Test func aDirectUnitThatCannotBeConfiguredFallsBack() async throws {
        let hw = macOnly()
        hw.directFails = .configure
        let (recorder, count) = try await record(hw)
        #expect(count == 1_600)
        #expect(hw.allUnits.map { $0.isFallback } == [true])
        #expect(recorder.captureSummary == "direct 0, fallback 1, last fallback (hal.device.-10851)")
    }

    @Test func aDirectUnitThatCannotStartFallsBack() async throws {
        let hw = macOnly()
        hw.directFails = .start
        let (recorder, count) = try await record(hw)
        #expect(count == 1_600)
        #expect(hw.allUnits.map { $0.isFallback } == [false, true])
        #expect(hw.allUnits.first?.isDisposed == true)
        #expect(recorder.captureSummary == "direct 0, fallback 1, last fallback (hal.start.-10875)")
        // A one-off failure: the next dictation tries the direct unit again.
        hw.directFails = .none
        try recorder.start()
        #expect(await waitUntil { hw.liveUnits.count == 1 })
        #expect(hw.liveUnits.first?.isFallback == false)
        _ = recorder.stop()
        #expect(recorder.captureSummary == "direct 1, fallback 1, last direct")
    }

    @Test func whenBothFailTheRecordingFailsAtOnce() async throws {
        for fallback in [FakeCaptureHardware.Failure.configure, .start] {
            let hw = macOnly()
            hw.directFails = .start
            hw.fallbackFails = fallback
            let recorder = recorder(hw)
            var failure: AudioRecorder.RecorderError?
            recorder.onCaptureFailed = { failure = $0 }
            try recorder.start()
            #expect(await waitUntil(0.15) { failure != nil }, "reported before the not-ready grace period")
            if case .engineStartFailed(let code)? = failure {
                #expect(code == "hal.start.-10875")
            } else {
                Issue.record("expected engineStartFailed, got \(String(describing: failure))")
            }
            recorder.cancel()
            recorder.captureEngine.sync()
            #expect(hw.liveUnits.isEmpty)
            #expect(recorder.captureSummary == "direct 0, fallback 0, last none")
        }
    }

    @Test func aDeviceThatIsOnlySlowOrNotReadyNeverFallsBack() async throws {
        let hw = FakeCaptureHardware([Self.mac: .init(format: .notReady)], defaultInput: Self.mac)
        hw.startDelay = 0.05
        let recorder = recorder(hw)
        try recorder.start()
        try await Task.sleep(for: .milliseconds(60))
        hw.setFormat(Self.mac, .mono16k)
        #expect(await waitUntil { hw.liveUnits.count == 1 })
        #expect(hw.allUnits.allSatisfy { !$0.isFallback })
        recorder.cancel()
    }

    @Test func thereIsNoFallbackMidRecording() async throws {
        let hw = FakeCaptureHardware([Self.mac: .init(format: .mono16k), Self.usb: .init(format: .mono16k, kind: "other")],
                                     defaultInput: Self.usb)
        let recorder = recorder(hw)
        try recorder.start()
        #expect(await waitUntil { hw.liveUnits.count == 1 })
        hw.liveUnits[0].deliver(1_600)
        hw.directFails = .start
        hw.remove(Self.mac, newDefault: Self.usb)
        try await Task.sleep(for: .milliseconds(150))
        #expect(hw.allUnits.allSatisfy { !$0.isFallback }, "the direct path keeps retrying")
        #expect(hw.liveUnits.isEmpty)
        hw.directFails = .none
        #expect(await waitUntil { hw.liveUnits.first?.device == Self.usb })
        hw.liveUnits.first?.deliver(1_600)
        #expect(recorder.stop().samples.count == 3_200)
    }

    @Test func aRecordingStartedOnTheFallbackRebindsOnTheFallback() async throws {
        let hw = FakeCaptureHardware([Self.mac: .init(format: .mono16k), Self.usb: .init(format: .mono16k, kind: "other")],
                                     defaultInput: Self.usb)
        hw.directFails = .configure
        let recorder = recorder(hw)
        try recorder.start()
        #expect(await waitUntil { hw.liveUnits.count == 1 })
        hw.directFails = .none
        hw.remove(Self.mac, newDefault: Self.usb)
        #expect(await waitUntil { hw.liveUnits.first?.device == Self.usb })
        #expect(hw.liveUnits.first?.isFallback == true)
        recorder.cancel()
        #expect(recorder.captureSummary == "direct 0, fallback 1, last fallback (hal.device.-10851)")
    }
}
