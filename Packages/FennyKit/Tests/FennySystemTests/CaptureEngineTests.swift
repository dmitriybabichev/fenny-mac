import FennyCore
import AVFoundation
import CoreAudio
import Foundation
import Testing
@testable import FennyAudio

private let mac: AudioDeviceID = 10
private let headset: AudioDeviceID = 20
private let usb: AudioDeviceID = 30

private let fast = CaptureEngine.Timing(retryInterval: 0.02, slowRetryInterval: 0.05, fastRetryWindow: 1,
                                        failAfter: 0.2, stallCheckInterval: 0.05, stallAfter: 0.25, maxStallRestarts: 2)

@MainActor
private func waitUntil(_ timeout: TimeInterval = 2, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        if Date() > deadline { return false }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return true
}

@MainActor
private func makeRecorder(_ hardware: FakeCaptureHardware, pinned: AudioDeviceID?) -> AudioRecorder {
    AudioRecorder(configuration: .init(maxDuration: 30, inputDeviceID: pinned), hardware: hardware, timing: fast, log: testCaptureLog)
}

private func macOnly() -> FakeCaptureHardware {
    FakeCaptureHardware([mac: .init(format: .mono16k)], defaultInput: mac)
}

// MARK: - Pure decisions

@Suite struct CaptureDecisionTests {
    @Test func aDeviceReportingZeroIsNotUsableYet() {
        #expect(!CaptureFormat.notReady.isUsable)
        #expect(CaptureFormat.notReady.monoFormat == nil)
        #expect(!CaptureFormat(sampleRate: 48_000, channels: 0).isUsable)
        #expect(!CaptureFormat(sampleRate: 0, channels: 1).isUsable)
    }

    @Test func theUnitRendersAtTheDevicesOwnRate() throws {
        let format = CaptureFormat(sampleRate: 44_100, channels: 3)
        #expect(format.isUsable)
        let mono = try #require(format.monoFormat)
        #expect(mono.sampleRate == 44_100 && mono.channelCount == 1 && mono.commonFormat == .pcmFormatFloat32)
    }

    @Test func thePinnedDeviceWinsWhileAlive() {
        #expect(CaptureTarget.resolve(pinned: mac, pinnedLost: false, pinnedAlive: true, defaultInput: headset) == mac)
    }

    @Test func aDeadOrLostPinFollowsTheSystemInput() {
        #expect(CaptureTarget.resolve(pinned: mac, pinnedLost: false, pinnedAlive: false, defaultInput: headset) == headset)
        #expect(CaptureTarget.resolve(pinned: mac, pinnedLost: true, pinnedAlive: true, defaultInput: headset) == headset)
        #expect(CaptureTarget.resolve(pinned: nil, pinnedLost: false, pinnedAlive: false, defaultInput: usb) == usb)
        #expect(CaptureTarget.resolve(pinned: nil, pinnedLost: false, pinnedAlive: false, defaultInput: nil) == nil)
    }

    @Test func theRingWrapsAroundAndDropsWhatDoesNotFit() {
        let ring = CaptureRing(capacity: 8)
        let input: [Float] = (0..<6).map(Float.init)
        var out = [Float](repeating: -1, count: 8)
        input.withUnsafeBufferPointer { ring.write($0.baseAddress!, count: 6) }
        #expect(out.withUnsafeMutableBufferPointer { ring.read(into: $0.baseAddress!, maxCount: 4) } == 4)
        #expect(Array(out.prefix(4)) == [0, 1, 2, 3])
        // 2 unread + 6 new = 8: fits exactly, across the end of the storage.
        input.withUnsafeBufferPointer { ring.write($0.baseAddress!, count: 6) }
        input.withUnsafeBufferPointer { ring.write($0.baseAddress!, count: 3) } // no room: dropped
        #expect(out.withUnsafeMutableBufferPointer { ring.read(into: $0.baseAddress!, maxCount: 8) } == 8)
        #expect(out == [4, 5, 0, 1, 2, 3, 4, 5])
        #expect(ring.counters.dropped == 3)
        #expect(ring.counters.totalWritten == 12)
    }

    @Test func aSinkSwitchingFormatsKeepsWhatItHad() throws {
        let sink = CaptureSink(maxDuration: 5)
        try sink.setInputFormat(try #require(CaptureFormat.mono16k.monoFormat))
        let a = AVAudioPCMBuffer(pcmFormat: CaptureFormat.mono16k.monoFormat!, frameCapacity: 1_600)!
        a.frameLength = 1_600
        sink.append(a)
        try sink.setInputFormat(try #require(CaptureFormat.mono48k.monoFormat))
        let b = AVAudioPCMBuffer(pcmFormat: CaptureFormat.mono48k.monoFormat!, frameCapacity: 4_800)!
        b.frameLength = 4_800
        sink.append(b)
        let all = sink.drain()
        #expect(all.count >= 3_100 && all.count <= 3_300)
    }
}

// MARK: - The recorder over a fake device

@Suite(.serialized) @MainActor struct CaptureEngineTests {
    @Test func prepareBindsWithoutStartingAndTeardownReleases() async {
        let hw = macOnly()
        let recorder = makeRecorder(hw, pinned: mac)
        #expect(recorder.inputFormat == nil)
        try? recorder.prepare()
        recorder.captureEngine.sync()
        #expect(hw.allUnits.count == 1)
        #expect(hw.liveUnits.isEmpty, "prepared, not capturing: the microphone indicator stays off")
        #expect(recorder.inputFormat?.sampleRate == 16_000)
        recorder.teardownEngine()
        recorder.captureEngine.sync()
        #expect(recorder.inputFormat == nil)
        #expect(hw.allUnits.allSatisfy { $0.isDisposed })
    }

    @Test func choosingAMicrophoneBeforePrepareBindsNothing() {
        let hw = macOnly()
        let recorder = makeRecorder(hw, pinned: nil)
        try? recorder.selectInputDevice(mac)
        recorder.captureEngine.sync()
        #expect(hw.allUnits.isEmpty)
        #expect(recorder.inputFormat == nil)
    }

    @Test func recordsAndTurnsTheMicrophoneOffAfterwards() async throws {
        let hw = macOnly()
        let recorder = makeRecorder(hw, pinned: mac)
        try recorder.prepare()
        for round in 0..<3 {
            try recorder.start()
            #expect(recorder.isRecording)
            #expect(await waitUntil { hw.liveUnits.count == 1 })
            hw.liveUnits.first?.deliver(1_600)
            #expect(await waitUntil { recorder.capturedSampleCount == 1_600 }, "round \(round)")
            hw.liveUnits.first?.deliver(800)
            #expect(recorder.stop().samples.count == 2_400)
            #expect(!recorder.isRecording)
            recorder.captureEngine.sync()
            #expect(hw.liveUnits.isEmpty)
        }
        #expect(hw.allUnits.count == 1, "the warm unit is reused")
    }

    @Test func headphonesConnectingDoNotTouchAPinnedRecording() async throws {
        let hw = FakeCaptureHardware([mac: .init(format: .mono16k)], defaultInput: mac)
        let recorder = makeRecorder(hw, pinned: mac)
        var changes = 0
        recorder.onInputChanged = { changes += 1 }
        try recorder.start()
        #expect(await waitUntil { hw.liveUnits.count == 1 })
        let unit = try #require(hw.liveUnits.first)
        unit.deliver(1_600)
        // Bluetooth headphones appear and take over the system input and output.
        hw.add(headset, .init(format: .headset24k, kind: "bluetooth"), makeDefault: true)
        hw.setDefault(headset)
        hw.add(usb, .init(format: .mono48k, kind: "other"))
        recorder.captureEngine.sync()
        #expect(unit.deliver(1_600), "the pinned unit keeps running")
        #expect(hw.allUnits.count == 1 && unit.startCount == 1, "never restarted")
        #expect(recorder.stop().samples.count == 3_200)
        #expect(changes == 0)
    }

    @Test func aBurstOfDeviceChangesIsLoggedOnceNotOncePerNotification() async throws {
        // Headphones connecting made CoreAudio report dozens of changes within milliseconds; one line each
        // filled and rotated the log within minutes, and the lines that mattered were gone.
        let log = FennyLog(directory: FileManager.default.temporaryDirectory.appending(path: "fenny-capture-burst-\(UUID().uuidString)"))
        let hw = FakeCaptureHardware([mac: .init(format: .mono16k)], defaultInput: mac)
        let recorder = AudioRecorder(configuration: .init(maxDuration: 30, inputDeviceID: mac), hardware: hw, timing: fast, log: log)
        try recorder.start()
        #expect(await waitUntil { hw.liveUnits.count == 1 })
        hw.add(headset, .init(format: .headset24k, kind: "bluetooth"), makeDefault: true)
        for _ in 0..<60 { hw.setDefault(headset) }
        recorder.captureEngine.sync()
        _ = recorder.stop()
        recorder.captureEngine.sync()
        let lines = log.tail(500).filter { $0.contains("capture stays") || $0.contains("more device changes") }
        #expect(lines.count <= 2, "one line for the first change, one summary: got \(lines.count)")
        #expect(lines.contains { $0.contains("capture stays on the chosen microphone") })
    }

    @Test func aPinnedMicrophoneThatGoesAwayContinuesOnTheSystemInput() async throws {
        let hw = FakeCaptureHardware([mac: .init(format: .mono16k), headset: .init(format: .headset24k, kind: "bluetooth")],
                                     defaultInput: headset)
        let recorder = makeRecorder(hw, pinned: mac)
        var changes = 0
        recorder.onInputChanged = { changes += 1 }
        try recorder.start()
        #expect(await waitUntil { hw.liveUnits.count == 1 })
        hw.liveUnits[0].deliver(1_600, value: 0.5)
        hw.remove(mac, newDefault: headset)
        #expect(await waitUntil { hw.liveUnits.first?.device == headset })
        hw.liveUnits[0].deliver(2_400)
        #expect(await waitUntil { changes == 1 })
        let samples = recorder.stop().samples
        #expect(samples.prefix(1_600).allSatisfy { $0 == 0.5 }, "what was recorded is kept, in order")
        #expect(samples.count >= 3_100 && samples.count <= 3_300)
        recorder.captureEngine.sync()
        #expect(hw.liveUnits.isEmpty)
    }

    @Test func followingTheSystemInputRebindsWhenItChanges() async throws {
        let hw = FakeCaptureHardware([usb: .init(format: .mono16k, kind: "other"),
                                      headset: .init(format: .mono16k, kind: "bluetooth")], defaultInput: usb)
        let recorder = makeRecorder(hw, pinned: nil)
        try recorder.start()
        #expect(await waitUntil { hw.liveUnits.first?.device == usb })
        hw.liveUnits[0].deliver(1_000)
        hw.setDefault(headset)
        #expect(await waitUntil { hw.liveUnits.first?.device == headset })
        hw.liveUnits[0].deliver(1_000)
        #expect(recorder.stop().samples.count == 2_000)
    }

    @Test func otherDevicesChangingDoNotRebindWhileFollowing() async throws {
        let hw = FakeCaptureHardware([usb: .init(format: .mono16k, kind: "other")], defaultInput: usb)
        let recorder = makeRecorder(hw, pinned: nil)
        try recorder.start()
        #expect(await waitUntil { hw.liveUnits.count == 1 })
        hw.add(headset, .init(format: .headset24k, kind: "bluetooth"))
        recorder.captureEngine.sync()
        #expect(hw.allUnits.count == 1)
        recorder.cancel()
    }

    @Test func aDeviceNotReadyYetIsRetriedUntilItIs() async throws {
        let hw = FakeCaptureHardware([usb: .init(format: .mono16k, kind: "other"),
                                      headset: .init(format: .notReady, kind: "bluetooth")], defaultInput: usb)
        let recorder = makeRecorder(hw, pinned: nil)
        var failed = false
        recorder.onCaptureFailed = { _ in failed = true }
        try recorder.start()
        #expect(await waitUntil { hw.liveUnits.count == 1 })
        hw.liveUnits[0].deliver(1_600)
        hw.setDefault(headset) // switches to a headset still negotiating: 0 Hz
        #expect(await waitUntil { hw.liveUnits.isEmpty })
        try await Task.sleep(for: .milliseconds(100))
        #expect(hw.liveUnits.isEmpty, "never started in a format the device does not deliver")
        hw.setFormat(headset, .headset24k)
        #expect(await waitUntil { hw.liveUnits.first?.device == headset })
        hw.liveUnits[0].deliver(2_400)
        let samples = recorder.stop().samples
        #expect(samples.count >= 3_100 && samples.count <= 3_300)
        #expect(!failed, "audio was captured, so this is not a failure")
    }

    @Test func thePinnedDeviceChangingItsRateRebindsIt() async throws {
        let hw = FakeCaptureHardware([mac: .init(format: .mono48k)], defaultInput: mac)
        let recorder = makeRecorder(hw, pinned: mac)
        try recorder.start()
        #expect(await waitUntil { hw.liveUnits.count == 1 })
        hw.liveUnits[0].deliver(4_800)
        hw.setFormat(mac, .mono16k)
        #expect(await waitUntil { hw.liveUnits.first?.format == .mono16k })
        hw.liveUnits[0].deliver(1_600)
        let samples = recorder.stop().samples
        #expect(samples.count >= 3_100 && samples.count <= 3_300)
        #expect(hw.allUnits.count == 2)
    }

    @Test func noMicrophoneAtAllIsReportedAtOnce() async throws {
        let hw = FakeCaptureHardware([:], defaultInput: nil)
        let recorder = makeRecorder(hw, pinned: nil)
        var failure: AudioRecorder.RecorderError?
        recorder.onCaptureFailed = { failure = $0 }
        try recorder.start()
        #expect(await waitUntil(0.5) { failure != nil })
        if case .noInputDevice? = failure {} else { Issue.record("expected noInputDevice, got \(String(describing: failure))") }
        #expect(recorder.isRecording, "the owner ends the recording")
        recorder.cancel()
    }

    @Test func aMicrophoneThatNeverBecomesUsableIsReported() async throws {
        let hw = FakeCaptureHardware([headset: .init(format: .notReady, kind: "bluetooth")], defaultInput: headset)
        let recorder = makeRecorder(hw, pinned: nil)
        var failed = false
        recorder.onCaptureFailed = { _ in failed = true }
        try recorder.start()
        try await Task.sleep(for: .milliseconds(100))
        #expect(!failed, "a device coming up gets a moment first")
        #expect(await waitUntil(1) { failed })
        recorder.cancel()
    }

    @Test func startAndStopNeverWaitForASlowDevice() async throws {
        let hw = macOnly()
        let gate = DispatchSemaphore(value: 0)
        hw.startGate = gate
        let recorder = makeRecorder(hw, pinned: mac)
        let clock = ContinuousClock()
        let started = clock.now
        try recorder.start()
        #expect(clock.now - started < .milliseconds(50))
        #expect(recorder.isRecording)
        try await Task.sleep(for: .milliseconds(50)) // the queue is now stuck in the device's start()
        let stopped = clock.now
        let audio = recorder.stop()
        #expect(clock.now - stopped < .milliseconds(50))
        #expect(audio.samples.isEmpty)
        // A new recording can begin while the old start is still stuck.
        try recorder.start()
        #expect(recorder.isRecording)
        recorder.cancel()
        gate.signal()
        recorder.captureEngine.sync()
        #expect(hw.liveUnits.isEmpty, "the unit started late is stopped again")
    }

    @Test func aTapTooQuickForTheQueueNeverTurnsTheMicrophoneOn() async throws {
        let hw = macOnly()
        let recorder = makeRecorder(hw, pinned: mac)
        let hold = DispatchSemaphore(value: 0)
        recorder.captureEngine.queue.async { hold.wait() }
        try recorder.start()
        _ = recorder.stop()
        hold.signal()
        recorder.captureEngine.sync()
        #expect(hw.allUnits.allSatisfy { $0.startCount == 0 })
    }

    @Test func rapidStartsAndStopsLeaveNothingRunning() async throws {
        let hw = macOnly()
        hw.startDelay = 0.002
        let recorder = makeRecorder(hw, pinned: mac)
        try recorder.prepare()
        for i in 0..<60 {
            try recorder.start()
            if i % 3 == 0 { try await Task.sleep(for: .milliseconds(3)) }
            hw.liveUnits.first?.deliver(160)
            if i % 2 == 0 { _ = recorder.stop() } else { recorder.cancel() }
        }
        recorder.captureEngine.sync()
        #expect(hw.liveUnits.isEmpty)
        #expect(hw.allUnits.count == 1)
        let unit = try #require(hw.allUnits.first)
        #expect(unit.startCount == unit.stops)
    }

    @Test func aSnapshotIsTheRecordingSoFarAcrossADeviceChange() async throws {
        let hw = FakeCaptureHardware([mac: .init(format: .mono16k), usb: .init(format: .mono16k, kind: "other")],
                                     defaultInput: usb)
        let recorder = makeRecorder(hw, pinned: mac)
        try recorder.start()
        #expect(await waitUntil { hw.liveUnits.count == 1 })
        hw.liveUnits[0].deliver(1_000, value: 0.1)
        hw.remove(mac, newDefault: usb)
        #expect(await waitUntil { hw.liveUnits.first?.device == usb })
        hw.liveUnits[0].deliver(500, value: 0.2)
        #expect(await waitUntil { recorder.capturedSampleCount == 1_500 })
        let snap = recorder.snapshot().samples
        #expect(snap.count == 1_500 && snap[999] == 0.1 && snap[1_000] == 0.2)
        #expect(recorder.isRecording)
        #expect(recorder.stop().samples.count == 1_500)
    }

    @Test func aStalledDeviceIsRestartedButOneStillComingUpIsLeftAlone() async throws {
        let hw = macOnly()
        let recorder = makeRecorder(hw, pinned: mac)
        try recorder.start()
        #expect(await waitUntil { hw.liveUnits.count == 1 })
        try await Task.sleep(for: .milliseconds(500))
        #expect(hw.allUnits.count == 1, "never delivered yet: not a stall")
        hw.liveUnits[0].deliver(1_600)
        #expect(await waitUntil(2) { hw.allUnits.count == 2 && hw.liveUnits.count == 1 })
        hw.liveUnits[0].deliver(1_600)
        #expect(recorder.stop().samples.count == 3_200)
    }

    @Test func theLengthCapIsReportedOnce() async throws {
        let hw = macOnly()
        let recorder = AudioRecorder(configuration: .init(maxDuration: 0.2, levelUpdateInterval: 0.01, inputDeviceID: mac),
                                     hardware: hw, timing: fast, log: testCaptureLog)
        var limits = 0
        recorder.onLimitReached = { limits += 1 }
        try recorder.start()
        #expect(await waitUntil { hw.liveUnits.count == 1 })
        hw.liveUnits[0].deliver(16_000)
        #expect(await waitUntil { limits == 1 })
        hw.liveUnits[0].deliver(1_600)
        try await Task.sleep(for: .milliseconds(50))
        #expect(limits == 1)
        #expect(recorder.stop().samples.count == 3_200)
    }
}
