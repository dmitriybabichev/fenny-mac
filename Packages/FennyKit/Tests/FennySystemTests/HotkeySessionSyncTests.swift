import Foundation
import Testing
import FennyCore
@testable import FennySystem

// Decider + real DictationController, wired the way RealBackend.handle wires them.

@MainActor private final class StubRecorder: AudioRecording {
    var onLevel: ((Float) -> Void)?
    var startCount = 0
    var failNextStart = false
    struct StartFailed: Error {}
    func start() throws {
        if failNextStart { failNextStart = false; throw StartFailed() }
        startCount += 1
    }
    func stop() -> AudioBuffer {
        let n = Int(AudioBuffer.sampleRate)
        return AudioBuffer(samples: (0..<n).map { 0.3 * sin(Float($0) * 0.05) })
    }
    func cancel() {}
}

private struct SlowTranscriber: Transcriber {
    var delay: Duration = .milliseconds(120)
    var isReady: Bool { true }
    func prepare(progress: @escaping @Sendable (Double) -> Void) async throws {}
    func transcribe(_ audio: AudioBuffer, context: DictationContext) async throws -> Transcription {
        try await Task.sleep(for: delay)
        return Transcription(text: "привет")
    }
}

private struct EchoCleaner: TextCleaner {
    func clean(_ text: String, context: DictationContext) async throws -> String { text }
}

@MainActor private final class NullInserter: TextInserting {
    var count = 0
    func insert(_ text: String) async throws { count += 1 }
}

private func fnDown() -> KeyInput { KeyInput(.flagsChanged, keyCode: KeyCode.fn, modifiers: .fn) }
private func fnUp() -> KeyInput { KeyInput(.flagsChanged, keyCode: KeyCode.fn, modifiers: []) }

@MainActor
private struct Rig {
    var decider = HotkeyDecider(configuration: .init(trigger: .fn, doubleTapEnabled: true))
    let recorder = StubRecorder()
    let inserter = NullInserter()
    let controller: DictationController
    let sync: Bool

    init(sync: Bool, transcriptionDelay: Duration = .milliseconds(120)) {
        self.sync = sync
        controller = DictationController(recorder: recorder, transcriber: SlowTranscriber(delay: transcriptionDelay),
                                         cleaner: EchoCleaner(), inserter: inserter)
    }

    /// RealBackend.handle: route each action to the controller, then (the fix) drop a stale session.
    mutating func feed(_ input: KeyInput, at time: TimeInterval) {
        for action in decider.handle(input, at: time) {
            let event: HotkeyEvent
            switch action {
            case .pressBegan: event = .pressBegan
            case .pressEnded: event = .pressEnded
            case .doubleTap: event = .doubleTap
            case .cancel, .chordCancelled: event = .cancel
            case .chordIgnored: continue
            }
            controller.handle(event, mode: .both)
            if sync {
                let recording: Bool = if case .recording = controller.state { true } else { false }
                decider.dropSessionIfNotRecording(appIsRecording: recording)
            }
        }
    }
}

@MainActor
@Suite struct HotkeySessionSyncTests {
    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private func waitIdle(_ controller: DictationController) async {
        let deadline = ContinuousClock.now + .seconds(3)
        while controller.state != .idle, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Bug (lost dictations): the user finishes one dictation and starts the next while the first is
    /// still being transcribed (~1–2 s). The press used to be ignored and the decider session dropped,
    /// so everything said during the second hold went nowhere, without a trace.
    @Test func holdWhilePreviousIsTranscribingStartsRecording() async {
        var rig = Rig(sync: true, transcriptionDelay: .milliseconds(300))
        rig.feed(fnDown(), at: 0)
        rig.feed(fnUp(), at: 20)                // long hold → transcribing
        #expect(rig.controller.state == .transcribing)

        rig.feed(fnDown(), at: 20.5)            // next dictation right away, previous still busy
        #expect(rig.controller.state == .recording(locked: false))
        #expect(rig.recorder.startCount == 2)
        #expect(rig.decider.isRecording)

        await waitUntil { rig.inserter.count == 1 }
        #expect(rig.controller.state == .recording(locked: false), "the first result must not end the second recording")

        rig.feed(fnUp(), at: 45)
        await waitIdle(rig.controller)
        #expect(rig.inserter.count == 2, "both dictations are inserted")
    }

    /// Same in hands-free: stop-tap, then a double tap to start the next one while the first is busy.
    @Test func doubleTapWhilePreviousIsTranscribingStartsHandsFree() async {
        var rig = Rig(sync: true, transcriptionDelay: .milliseconds(300))
        rig.feed(fnDown(), at: 0); rig.feed(fnUp(), at: 0.1)
        rig.feed(fnDown(), at: 0.2); rig.feed(fnUp(), at: 0.25)
        #expect(rig.controller.state == .recording(locked: true))
        rig.feed(fnDown(), at: 30); rig.feed(fnUp(), at: 30.1)   // stop-tap
        #expect(rig.controller.state == .transcribing)

        rig.feed(fnDown(), at: 31); rig.feed(fnUp(), at: 31.1)
        rig.feed(fnDown(), at: 31.2); rig.feed(fnUp(), at: 31.25)
        #expect(rig.controller.state == .recording(locked: true))
        #expect(rig.decider.state == .locked)

        await waitUntil { rig.inserter.count == 1 }
        #expect(rig.controller.state == .recording(locked: true))
        rig.feed(fnDown(), at: 60); rig.feed(fnUp(), at: 60.1)   // stop the second one
        await waitIdle(rig.controller)
        #expect(rig.inserter.count == 2)
    }

    @Test func syncLeavesLiveRecordingsAlone() {
        var rig = Rig(sync: true)
        rig.feed(fnDown(), at: 0)
        rig.feed(fnUp(), at: 0.1)               // short tap: still recording, awaiting a second tap
        #expect(rig.decider.isRecording)
        rig.feed(fnDown(), at: 0.2)             // double tap → hands-free
        rig.feed(fnUp(), at: 0.25)
        #expect(rig.decider.state == .locked)
        #expect(rig.controller.state == .recording(locked: true))
        rig.controller.cancel()
    }
}
