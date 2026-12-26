import Foundation
import Testing
@testable import FennyCore

// The controller's side of transcribing while recording: it hands the audio captured so far to an
// `IncrementalTranscribing` transcriber, only while that recording is in progress, and makes sure the
// prefetched results are dropped once the recording is transcribed or cancelled.

@MainActor final class GrowingRecorder: AudioRecording, AudioSnapshotting {
    var onLevel: ((Float) -> Void)?
    /// What the "microphone" has delivered so far in the current recording; tests append to it.
    var captured: [Float] = []
    private(set) var isRecording = false
    private(set) var snapshots = 0

    func start() throws { isRecording = true; captured = [] }
    func stop() -> AudioBuffer { isRecording = false; return AudioBuffer(samples: captured) }
    func cancel() { isRecording = false }
    var capturedSampleCount: Int { isRecording ? captured.count : 0 }
    func snapshot() -> AudioBuffer { snapshots += 1; return AudioBuffer(samples: captured) }
}

actor PrefetchLog {
    enum Event: Equatable { case prefetch(session: Int, samples: Int), transcribe(samples: Int), discard(session: Int) }
    private(set) var events: [Event] = []
    func add(_ e: Event) { events.append(e) }
    var prefetches: [Event] { events.filter { if case .prefetch = $0 { true } else { false } } }
}

struct IncrementalFakeTranscriber: Transcriber, IncrementalTranscribing {
    let log = PrefetchLog()
    /// prefetch returns `samples + step` (ask again once that much more audio is there); nil = stop asking.
    var step: Int? = 1_000

    var isReady: Bool { true }
    func prepare(progress: @escaping @Sendable (Double) -> Void) async throws {}
    func transcribe(_ audio: AudioBuffer, context: DictationContext) async throws -> Transcription {
        await log.add(.transcribe(samples: audio.samples.count))
        return Transcription(text: "привет мир")
    }
    func prefetch(_ audio: AudioBuffer, context: DictationContext, session: Int) async -> Int? {
        await log.add(.prefetch(session: session, samples: audio.samples.count))
        return step.map { audio.samples.count + $0 }
    }
    func discardPrefetch(session: Int) async {
        await log.add(.discard(session: session))
    }
}

@MainActor
@Suite struct TranscribeWhileRecordingTests {
    func make(_ transcriber: IncrementalFakeTranscriber, _ recorder: GrowingRecorder) -> DictationController {
        var config = DictationController.Config()
        config.prefetchPollInterval = 0.01
        let c = DictationController(recorder: recorder, transcriber: transcriber, cleaner: EchoCleaner(),
                                    inserter: FakeInserter(), config: config)
        c.contextProvider = { DictationContext(language: .ru) }
        return c
    }

    @Test func handsTheRecordingSoFarToTheTranscriberThenDropsWhatItPrefetched() async {
        let t = IncrementalFakeTranscriber()
        let r = GrowingRecorder()
        let c = make(t, r)
        c.pressBegan()
        r.captured = speech(seconds: 1).samples
        await waitUntil { await t.log.prefetches.count >= 1 }
        #expect(await t.log.prefetches.first == .prefetch(session: 1, samples: 16_000))
        r.captured += speech(seconds: 1).samples
        await waitUntil { await t.log.prefetches.count >= 2 }
        #expect(await t.log.prefetches.last == .prefetch(session: 1, samples: 32_000))

        c.pressEnded()
        await waitUntil { c.state == .idle }
        await waitUntil { await t.log.events.last == .discard(session: 1) }
        let events = await t.log.events
        // Transcribed once, with the whole recording, and only then the prefetched work is dropped.
        #expect(events.suffix(2) == [.transcribe(samples: 32_000), .discard(session: 1)])
    }

    @Test func asksAgainOnlyOnceTheTranscriberCanDoMore() async {
        var t = IncrementalFakeTranscriber()
        t.step = 8_000
        let r = GrowingRecorder()
        let c = make(t, r)
        c.pressBegan()
        r.captured = speech(seconds: 0.5).samples
        await waitUntil { await t.log.prefetches.count >= 1 }
        try? await Task.sleep(for: .milliseconds(80))
        #expect(await t.log.prefetches.count == 1)
        #expect(r.snapshots == 1, "no copy of the audio is taken while there is nothing to do")
        r.captured += speech(seconds: 0.5).samples  // now at the 16 000 the transcriber asked for
        await waitUntil { await t.log.prefetches.count >= 2 }
        #expect(await t.log.prefetches.count == 2)
        c.pressEnded()
        await waitUntil { c.state == .idle }
    }

    @Test func stopsAskingWhenTheTranscriberSaysNo() async {
        var t = IncrementalFakeTranscriber()
        t.step = nil  // e.g. the feature is switched off
        let r = GrowingRecorder()
        let c = make(t, r)
        c.pressBegan()
        r.captured = speech(seconds: 1).samples
        await waitUntil { await t.log.prefetches.count >= 1 }
        r.captured += speech(seconds: 3).samples
        try? await Task.sleep(for: .milliseconds(80))
        #expect(await t.log.prefetches.count == 1)
        c.pressEnded()
        await waitUntil { c.state == .idle }
    }

    @Test func nothingIsPrefetchedAfterTheRecordingEnds() async {
        let t = IncrementalFakeTranscriber()
        let r = GrowingRecorder()
        let c = make(t, r)
        c.pressBegan()
        r.captured = speech(seconds: 1).samples
        await waitUntil { await t.log.prefetches.count >= 1 }
        c.pressEnded()
        await waitUntil { c.state == .idle }
        let after = await t.log.prefetches.count
        try? await Task.sleep(for: .milliseconds(80))
        #expect(await t.log.prefetches.count == after)
    }

    @Test func escapeDropsThePrefetchedWorkRightAway() async {
        let t = IncrementalFakeTranscriber()
        let r = GrowingRecorder()
        let c = make(t, r)
        c.pressBegan()
        r.captured = speech(seconds: 1).samples
        await waitUntil { await t.log.prefetches.count >= 1 }
        c.cancel()
        #expect(c.state == .cancelled)
        await waitUntil { await t.log.events.contains(.discard(session: 1)) }
        #expect(await t.log.events.contains(.discard(session: 1)))
        // Undo («Вернуть») still transcribes the kept audio, from scratch.
        #expect(c.recoverCancelled())
        await waitUntil { c.state == .idle }
        #expect(await t.log.events.contains(.transcribe(samples: 16_000)))
    }

    @Test func handsFreeRecordingIsPrefetchedToo() async {
        let t = IncrementalFakeTranscriber()
        let r = GrowingRecorder()
        let c = make(t, r)
        c.toggleLock()
        #expect(c.state == .recording(locked: true))
        r.captured = speech(seconds: 1).samples
        await waitUntil { await t.log.prefetches.count >= 1 }
        #expect(await t.log.prefetches.count >= 1)
        c.toggleLock()
        await waitUntil { c.state == .idle }
    }

    @Test func eachRecordingIsItsOwnSession() async {
        let t = IncrementalFakeTranscriber()
        let r = GrowingRecorder()
        let c = make(t, r)
        c.pressBegan()
        r.captured = speech(seconds: 1).samples
        await waitUntil { await t.log.prefetches.count >= 1 }
        c.pressEnded()
        await waitUntil { c.state == .idle }
        c.pressBegan()
        r.captured = speech(seconds: 1).samples
        await waitUntil { await t.log.events.contains(.prefetch(session: 2, samples: 16_000)) }
        #expect(await t.log.events.contains(.prefetch(session: 2, samples: 16_000)))
        c.pressEnded()
        await waitUntil { await t.log.events.contains(.discard(session: 2)) }
    }
}
