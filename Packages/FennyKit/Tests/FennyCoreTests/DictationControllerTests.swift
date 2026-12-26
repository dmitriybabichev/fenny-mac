import Foundation
import Testing
@testable import FennyCore

// MARK: - Fakes

@MainActor final class FakeRecorder: AudioRecording {
    var onLevel: ((Float) -> Void)?
    var nextBuffer = AudioBuffer(samples: [])
    var startError: Error?
    var startCount = 0
    var stopCount = 0
    var cancelCount = 0

    func start() throws {
        if let startError { throw startError }
        startCount += 1
    }
    func stop() -> AudioBuffer { stopCount += 1; return nextBuffer }
    func cancel() { cancelCount += 1 }
}

actor CallCounter {
    var count = 0
    func increment() { count += 1 }
}

struct FakeTranscriber: Transcriber {
    let calls = CallCounter()
    var handler: @Sendable (AudioBuffer) async throws -> String = { _ in "ну, привет мир" }

    var isReady: Bool { true }
    func prepare(progress: @escaping @Sendable (Double) -> Void) async throws {}
    func transcribe(_ audio: AudioBuffer, context: DictationContext) async throws -> Transcription {
        await calls.increment()
        return Transcription(text: try await handler(audio))
    }
}

@MainActor final class FakeInserter: TextInserting {
    var inserted: [String] = []
    var error: Error?
    /// Simulates the paste-then-wait-for-restore window: the text is "out" immediately, then the
    /// inserter waits without honoring cancellation (like TextInserter's restore task).
    var settleDelay: Duration?
    var insertStarted = false
    func insert(_ text: String) async throws {
        insertStarted = true
        if let error { throw error }
        inserted.append(text)
        if let settleDelay {
            await Task.detached { try? await Task.sleep(for: settleDelay) }.value
        }
    }
}

struct EchoCleaner: TextCleaner {
    func clean(_ text: String, context: DictationContext) async throws -> String { text }
}

struct FakeError: LocalizedError {
    var errorDescription: String? { "boom" }
}

// MARK: - Helpers

func speech(seconds: Double, amplitude: Float = 0.3) -> AudioBuffer {
    let n = Int(seconds * AudioBuffer.sampleRate)
    return AudioBuffer(samples: (0..<n).map { amplitude * sin(Float($0) * 0.05) })
}

func silence(seconds: Double) -> AudioBuffer {
    AudioBuffer(samples: Array(repeating: 0.001, count: Int(seconds * AudioBuffer.sampleRate)))
}

@MainActor
func waitUntil(timeout: Duration = .seconds(3), _ condition: @MainActor () async -> Bool) async {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while await !condition() && clock.now < deadline {
        try? await Task.sleep(for: .milliseconds(5))
    }
}

@MainActor
struct Harness {
    let recorder = FakeRecorder()
    let inserter = FakeInserter()
    var transcriber = FakeTranscriber()
    var config = DictationController.Config()
    var results: [DictationRecord] = []

    init(config: DictationController.Config = DictationController.Config()) {
        self.config = config
    }

    func makeController(cleaner: any TextCleaner = RuleCleaner()) -> DictationController {
        let c = DictationController(recorder: recorder, transcriber: transcriber, cleaner: cleaner,
                                    inserter: inserter, config: config)
        c.contextProvider = { DictationContext(language: .ru, targetAppBundleID: "com.example.target") }
        return c
    }
}

// MARK: - Tests

@MainActor
@Suite struct DictationControllerTests {
    @Test func holdToTalkHappyPath() async {
        let h = Harness()
        h.recorder.nextBuffer = speech(seconds: 2)
        let controller = h.makeController()
        var records: [DictationRecord] = []
        controller.onResult = { records.append($0) }

        controller.pressBegan()
        #expect(controller.state == .recording(locked: false))
        #expect(h.recorder.startCount == 1)

        controller.pressEnded()
        #expect(controller.state == .transcribing)
        await waitUntil { controller.state == .idle }

        #expect(h.inserter.inserted == ["Привет мир."])
        #expect(records.count == 1)
        #expect(records.first?.rawText == "ну, привет мир")
        #expect(records.first?.cleanedText == "Привет мир.")
        #expect(records.first?.targetAppBundleID == "com.example.target")
        #expect(records.first?.audioDuration == 2)
    }

    @Test func passesThroughCleaningAndInsertingStates() async {
        let h = Harness()
        h.recorder.nextBuffer = speech(seconds: 1)
        let gate = CallCounter()
        let slowCleaner = ClosureCleaner { text in
            await gate.increment()
            try await Task.sleep(for: .milliseconds(100))
            return text
        }
        let controller = h.makeController(cleaner: slowCleaner)
        controller.pressBegan()
        controller.pressEnded()
        await waitUntil { await gate.count > 0 }
        #expect(controller.state == .cleaning)
        await waitUntil { controller.state == .idle }
        #expect(h.inserter.inserted == ["ну, привет мир"])
    }

    @Test func ignoresAccidentalShortTap() async {
        let h = Harness()
        h.recorder.nextBuffer = speech(seconds: 0.1)
        let controller = h.makeController()
        controller.pressBegan()
        controller.pressEnded()
        #expect(controller.state == .idle)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(await h.transcriber.calls.count == 0)
        #expect(h.inserter.inserted.isEmpty)
    }

    @Test func skipsSilentRecordings() async {
        let h = Harness()
        h.recorder.nextBuffer = silence(seconds: 2)
        let controller = h.makeController()
        controller.pressBegan()
        controller.pressEnded()
        #expect(controller.state == .idle)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(await h.transcriber.calls.count == 0)
    }

    @Test func quietSpeechIsStillTranscribed() async {
        // Amplitude 0.01 sine ≈ -43 dBFS RMS: a low-gain headset. Must not be dropped as silence.
        let h = Harness()
        h.recorder.nextBuffer = speech(seconds: 1, amplitude: 0.01)
        let controller = h.makeController()
        controller.pressBegan()
        controller.pressEnded()
        #expect(controller.state == .transcribing)
        await waitUntil { controller.state == .idle }
        #expect(h.inserter.inserted.count == 1)
    }

    @Test func lockKeepsRecordingAfterRelease() async {
        let h = Harness()
        h.recorder.nextBuffer = speech(seconds: 1)
        let controller = h.makeController()
        controller.pressBegan()
        controller.toggleLock()
        #expect(controller.state == .recording(locked: true))
        controller.pressEnded()
        #expect(controller.state == .recording(locked: true))
        controller.toggleLock()
        #expect(controller.state == .transcribing)
        await waitUntil { controller.state == .idle }
        #expect(h.inserter.inserted.count == 1)
    }

    @Test func toggleLockFromIdleStartsHandsFreeAndTapStops() async {
        let h = Harness()
        h.recorder.nextBuffer = speech(seconds: 1)
        let controller = h.makeController()
        controller.toggleLock()
        #expect(controller.state == .recording(locked: true))
        controller.pressBegan()
        #expect(controller.state == .transcribing)
        controller.pressEnded() // release of the stopping tap is ignored
        #expect(controller.state == .transcribing)
        await waitUntil { controller.state == .idle }
        #expect(h.inserter.inserted.count == 1)
        #expect(h.recorder.startCount == 1)
    }

    @Test func cancelWhileRecordingOffersUndoThenGoesIdle() async {
        var config = DictationController.Config()
        config.undoOfferDuration = 0.05
        let h = Harness(config: config)
        h.recorder.nextBuffer = speech(seconds: 1)
        let controller = h.makeController()
        controller.pressBegan()
        controller.cancel()
        #expect(controller.state == .cancelled)
        #expect(controller.hasRecoverableAudio)
        #expect(h.recorder.stopCount == 1)
        await waitUntil { controller.state == .idle }
        #expect(controller.state == .idle)
        // The offer is gone but the audio is still recoverable (menu / shortcut).
        #expect(controller.hasRecoverableAudio)
        #expect(h.inserter.inserted.isEmpty)
        #expect(await h.transcriber.calls.count == 0)
    }

    @Test func cancelOfShortTapOrSilenceKeepsNothing() async {
        let h = Harness()
        h.recorder.nextBuffer = speech(seconds: 0.1)
        let controller = h.makeController()
        controller.pressBegan()
        controller.cancel()
        #expect(controller.state == .idle)
        #expect(!controller.hasRecoverableAudio)

        h.recorder.nextBuffer = silence(seconds: 2)
        controller.pressBegan()
        controller.cancel()
        #expect(controller.state == .idle)
        #expect(!controller.hasRecoverableAudio)
    }

    @Test func undoTranscribesAndInsertsTheCancelledRecording() async {
        let h = Harness()
        h.recorder.nextBuffer = speech(seconds: 2)
        let controller = h.makeController()
        var transitions: [DictationState] = []
        controller.onStateChange = { transitions.append($1) }
        var records: [DictationRecord] = []
        controller.onResult = { records.append($0) }

        controller.pressBegan()
        controller.cancel()
        #expect(controller.recoverCancelled())
        #expect(controller.state == .transcribing)
        #expect(!controller.hasRecoverableAudio)
        await waitUntil { controller.state == .idle }
        #expect(h.inserter.inserted == ["Привет мир."])
        #expect(records.count == 1)
        #expect(records.first?.audioDuration == 2)
        #expect(transitions == [.recording(locked: false), .cancelled, .transcribing, .cleaning, .inserting, .idle])
        // Nothing left to recover.
        #expect(!controller.recoverCancelled())
    }

    @Test func undoAfterTheOfferExpiredStillWorks() async {
        var config = DictationController.Config()
        config.undoOfferDuration = 0.02
        let h = Harness(config: config)
        h.recorder.nextBuffer = speech(seconds: 1)
        let controller = h.makeController()
        controller.toggleLock()
        controller.cancel()
        await waitUntil { controller.state == .idle }
        #expect(controller.pasteLast(lastText: "old text") == .recovering)
        await waitUntil { controller.state == .idle }
        #expect(h.inserter.inserted == ["Привет мир."])
    }

    @Test func recoverableAudioExpires() async {
        var config = DictationController.Config()
        config.undoOfferDuration = 10
        config.recoverableAudioLifetime = 0.05
        let h = Harness(config: config)
        h.recorder.nextBuffer = speech(seconds: 1)
        let controller = h.makeController()
        controller.pressBegan()
        controller.cancel()
        #expect(controller.state == .cancelled)
        await waitUntil { !controller.hasRecoverableAudio }
        #expect(!controller.hasRecoverableAudio)
        // The offer can't outlive the audio.
        #expect(controller.state == .idle)
        #expect(!controller.recoverCancelled())
    }

    @Test func newRecordingDropsKeptAudio() async {
        let h = Harness()
        h.recorder.nextBuffer = speech(seconds: 1)
        let controller = h.makeController()
        controller.pressBegan()
        controller.cancel()
        #expect(controller.state == .cancelled)
        // The hotkey still works from the undo offer, and starts fresh.
        controller.pressBegan()
        #expect(controller.state == .recording(locked: false))
        #expect(!controller.hasRecoverableAudio)
        controller.pressEnded()
        await waitUntil { controller.state == .idle }
        #expect(h.inserter.inserted.count == 1)
        #expect(!controller.recoverCancelled())
    }

    @Test func doubleTapFromUndoOfferStartsHandsFree() {
        let h = Harness()
        h.recorder.nextBuffer = speech(seconds: 1)
        let controller = h.makeController()
        controller.pressBegan()
        controller.cancel()
        controller.toggleLock()
        #expect(controller.state == .recording(locked: true))
        #expect(!controller.hasRecoverableAudio)
        controller.cancel()
    }

    @Test func secondCancelDiscardsKeptAudio() {
        let h = Harness()
        h.recorder.nextBuffer = speech(seconds: 1)
        let controller = h.makeController()
        controller.pressBegan()
        controller.cancel()
        controller.cancel()
        #expect(controller.state == .idle)
        #expect(!controller.hasRecoverableAudio)
        #expect(controller.pasteLast(lastText: nil) == .nothing)
    }

    @Test func pasteLastReinsertsLastTextWithoutNewResult() async {
        let h = Harness()
        let controller = h.makeController()
        var records = 0
        controller.onResult = { _ in records += 1 }
        var transitions: [DictationState] = []
        controller.onStateChange = { transitions.append($1) }
        #expect(controller.pasteLast(lastText: "Привет.") == .reinserting)
        await waitUntil { controller.state == .idle }
        #expect(h.inserter.inserted == ["Привет."])
        #expect(records == 0)
        #expect(transitions == [.inserting, .idle])
        #expect(controller.pasteLast(lastText: "") == .nothing)
    }

    @Test func pasteLastIsIgnoredWhileBusy() {
        let h = Harness()
        h.recorder.nextBuffer = speech(seconds: 1)
        let controller = h.makeController()
        controller.pressBegan()
        #expect(controller.pasteLast(lastText: "x") == .busy)
        #expect(!controller.recoverCancelled())
        #expect(controller.state == .recording(locked: false))
        controller.cancel()
        controller.cancel()
    }

    @Test func pasteLastFallsBackToClipboardWhenTargetChanged() async {
        let h = Harness()
        let controller = h.makeController()
        controller.isTargetStillFocused = { false }
        var clipboard: [String] = []
        controller.copyToClipboard = { clipboard.append($0) }
        controller.insertAgain("Текст.")
        await waitUntil { if case .error = controller.state { true } else { false } }
        #expect(clipboard == ["Текст."])
        #expect(h.inserter.inserted.isEmpty)
    }

    @Test func cancelWhileTranscribingInsertsNothing() async {
        var h = Harness()
        h.transcriber.handler = { _ in
            try await Task.sleep(for: .seconds(10))
            return "late"
        }
        h.recorder.nextBuffer = speech(seconds: 1)
        let controller = h.makeController()
        controller.pressBegan()
        controller.pressEnded()
        await waitUntil { await h.transcriber.calls.count > 0 }
        controller.cancel()
        #expect(controller.state == .idle)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(controller.state == .idle)
        #expect(h.inserter.inserted.isEmpty)
    }

    /// Lost-dictation bug: a press while the previous utterance was transcribing used to be ignored,
    /// so the whole next dictation went nowhere. Now it starts recording; both are inserted in order.
    @Test func pressWhileTranscribingStartsTheNextRecording() async {
        var h = Harness()
        h.transcriber.handler = { audio in
            try await Task.sleep(for: .milliseconds(150))
            return audio.duration > 1.5 ? "первая" : "вторая"
        }
        h.recorder.nextBuffer = speech(seconds: 2)
        let controller = h.makeController(cleaner: EchoCleaner())
        controller.pressBegan()
        controller.pressEnded()
        #expect(controller.state == .transcribing)

        h.recorder.nextBuffer = speech(seconds: 1)
        controller.pressBegan()
        #expect(controller.state == .recording(locked: false))
        #expect(h.recorder.startCount == 2)

        await waitUntil { h.inserter.inserted.count == 1 }
        #expect(h.inserter.inserted == ["первая"])
        #expect(controller.state == .recording(locked: false), "the first result must not end the second recording")

        controller.pressEnded()
        await waitUntil { controller.state == .idle }
        #expect(h.inserter.inserted == ["первая", "вторая"])
    }

    /// The second utterance is shorter and recognized faster, but its text must not jump ahead.
    @Test func resultsArriveInTheOrderTheyWereSpoken() async {
        var h = Harness()
        h.transcriber.handler = { audio in
            try await Task.sleep(for: .milliseconds(audio.duration > 1.5 ? 250 : 10))
            return audio.duration > 1.5 ? "первая" : "вторая"
        }
        h.recorder.nextBuffer = speech(seconds: 2)
        let controller = h.makeController(cleaner: EchoCleaner())
        controller.pressBegan()
        controller.pressEnded()
        h.recorder.nextBuffer = speech(seconds: 1)
        controller.pressBegan()
        controller.pressEnded()
        await waitUntil { controller.state == .idle }
        #expect(h.inserter.inserted == ["первая", "вторая"])
    }

    @Test func escOnTheNextRecordingStillDeliversThePreviousOne() async {
        var h = Harness()
        h.transcriber.handler = { _ in
            try await Task.sleep(for: .milliseconds(100))
            return "первая"
        }
        h.recorder.nextBuffer = speech(seconds: 2)
        let controller = h.makeController(cleaner: EchoCleaner())
        controller.pressBegan()
        controller.pressEnded()
        controller.pressBegan()
        controller.cancel()
        #expect(controller.state == .cancelled)
        await waitUntil { !h.inserter.inserted.isEmpty }
        #expect(h.inserter.inserted == ["первая"])
        #expect(controller.state == .cancelled, "the undo offer stays")
        #expect(controller.hasRecoverableAudio)
        controller.cancel()
        await waitUntil { controller.state == .idle }
    }

    /// A background dictation that falls back to the clipboard while the next one is recording: the
    /// text is copied and kept, and the message is shown once the HUD is free.
    @Test func backgroundClipboardFallbackMessageIsShownAfterwards() async {
        var config = DictationController.Config()
        config.errorDisplayDuration = 5
        var h = Harness(config: config)
        h.transcriber.handler = { _ in
            try await Task.sleep(for: .milliseconds(50))
            return "первая"
        }
        h.recorder.nextBuffer = speech(seconds: 1)
        let controller = h.makeController(cleaner: EchoCleaner())
        var focusChecks = [false, true]
        controller.captureTarget = {
            let focused = focusChecks.removeFirst()
            return { focused }
        }
        var clipboard: [String] = []
        var records: [DictationRecord] = []
        controller.copyToClipboard = { clipboard.append($0) }
        controller.onResult = { records.append($0) }
        controller.fallbackMessage = { _ in "copied" }

        controller.pressBegan()        // target A (will have lost focus)
        controller.pressEnded()
        controller.pressBegan()        // target B (still in front)
        await waitUntil { !clipboard.isEmpty }
        #expect(clipboard == ["первая"])
        #expect(records.map(\.inserted) == [false])
        #expect(controller.state == .recording(locked: false))

        controller.pressEnded()
        await waitUntil { controller.state == .error("copied") }
        #expect(controller.state == .error("copied"))
        #expect(h.inserter.inserted == ["первая"], "the second dictation was pasted into its own target")
        controller.cancel()
    }

    @Test func handsFreeFlagFollowsTheDictationNotTheCurrentRecording() async {
        var h = Harness()
        h.transcriber.handler = { _ in
            try await Task.sleep(for: .milliseconds(80))
            return "текст"
        }
        h.recorder.nextBuffer = speech(seconds: 1)
        let controller = h.makeController(cleaner: EchoCleaner())
        var flags: [Bool] = []
        controller.onResult = { _ in flags.append(controller.resultWasHandsFree) }
        controller.toggleLock()        // hands-free
        controller.toggleLock()        // stop
        controller.pressBegan()        // next one: hold
        await waitUntil { flags.count == 1 }
        controller.pressEnded()
        await waitUntil { flags.count == 2 }
        #expect(flags == [true, false])
    }

    @Test func errorsShowThenReturnToIdle() async {
        var config = DictationController.Config()
        config.errorDisplayDuration = 0.05
        var h = Harness(config: config)
        h.transcriber.handler = { _ in throw FakeError() }
        h.recorder.nextBuffer = speech(seconds: 1)
        let controller = h.makeController()
        controller.pressBegan()
        controller.pressEnded()
        await waitUntil { controller.state == .error("boom") }
        #expect(controller.state == .error("boom"))
        await waitUntil { controller.state == .idle }
        #expect(controller.state == .idle)
    }

    @Test func recorderStartFailureBecomesError() {
        let h = Harness()
        h.recorder.startError = FakeError()
        let controller = h.makeController()
        controller.pressBegan()
        #expect(controller.state == .error("boom"))
        // A new press while in error state starts recording again.
        h.recorder.startError = nil
        controller.pressBegan()
        #expect(controller.state == .recording(locked: false))
    }

    @Test func autoStopsAtMaximumDuration() async {
        var config = DictationController.Config()
        config.maximumDuration = 0.05
        let h = Harness(config: config)
        h.recorder.nextBuffer = speech(seconds: 1)
        let controller = h.makeController()
        controller.pressBegan()
        await waitUntil { h.recorder.stopCount == 1 }
        #expect(h.recorder.stopCount == 1)
        await waitUntil { controller.state == .idle }
        #expect(h.inserter.inserted.count == 1)
    }

    @Test func forwardsAudioLevelAndResetsOnStop() {
        let h = Harness()
        h.recorder.nextBuffer = speech(seconds: 0.1)
        let controller = h.makeController()
        controller.pressBegan()
        h.recorder.onLevel?(0.42)
        #expect(controller.audioLevel == 0.42)
        controller.pressEnded()
        #expect(controller.audioLevel == 0)
    }

    @Test func emptyTranscriptionGoesBackToIdle() async {
        var h = Harness()
        h.transcriber.handler = { _ in "   " }
        h.recorder.nextBuffer = speech(seconds: 1)
        let controller = h.makeController()
        controller.pressBegan()
        controller.pressEnded()
        await waitUntil { controller.state == .idle }
        #expect(h.inserter.inserted.isEmpty)
    }

    /// A recording that yields no text says so (the HUD used to just vanish).
    @Test func emptyResultShowsTheEmptyMessage() async {
        var config = DictationController.Config()
        config.errorDisplayDuration = 0.05
        var h = Harness(config: config)
        h.transcriber.handler = { _ in "   " }
        h.recorder.nextBuffer = speech(seconds: 1)
        let controller = h.makeController()
        controller.emptyResultMessage = { "nothing" }
        var outcomes: [DictationOutcome] = []
        controller.onOutcome = { outcomes.append($0) }
        controller.pressBegan()
        controller.pressEnded()
        await waitUntil { controller.state == .error("nothing") }
        #expect(controller.state == .error("nothing"))
        #expect(outcomes == [.emptyTranscription])
        await waitUntil { controller.state == .idle }
        #expect(controller.state == .idle)
    }

    @Test func emptyAfterCleaningShowsTheEmptyMessage() async {
        var h = Harness()
        h.recorder.nextBuffer = speech(seconds: 1)
        h.transcriber.handler = { _ in "эээ" }
        let controller = h.makeController(cleaner: RuleCleaner())
        controller.emptyResultMessage = { "nothing" }
        controller.pressBegan()
        controller.pressEnded()
        await waitUntil { controller.state == .error("nothing") }
        #expect(controller.state == .error("nothing"))
    }

    /// Not when the user is already recording the next one: a late «nothing» would cover it and
    /// would be stale afterwards.
    @Test func emptyMessageIsNotShownOverTheNextRecording() async {
        var h = Harness()
        h.transcriber.handler = { _ in
            try await Task.sleep(for: .milliseconds(200))
            return " "
        }
        h.recorder.nextBuffer = speech(seconds: 1)
        let controller = h.makeController()
        controller.emptyResultMessage = { "nothing" }
        var outcomes: [DictationOutcome] = []
        controller.onOutcome = { outcomes.append($0) }
        controller.pressBegan()
        controller.pressEnded()
        controller.pressBegan() // next recording while the first is transcribed
        await waitUntil { outcomes.contains(.emptyTranscription) }
        #expect(controller.state == .recording(locked: false))
        controller.cancel()
        await waitUntil { controller.state == .idle || controller.state == .cancelled }
        #expect(controller.state != .error("nothing"))
    }

    @Test func recordsCleaningPathWhenUsingPipeline() async {
        let h = Harness()
        h.recorder.nextBuffer = speech(seconds: 1)
        let pipeline = CleaningPipeline(rules: RuleCleaner(), llm: nil, guard: FidelityGuard())
        let controller = h.makeController(cleaner: pipeline)
        var records: [DictationRecord] = []
        controller.onResult = { records.append($0) }
        controller.pressBegan()
        controller.pressEnded()
        await waitUntil { controller.state == .idle }
        #expect(records.first?.cleaningPath == "rules")
    }

    @Test func maxWindowRMS() {
        #expect(DictationController.maxWindowRMS(AudioBuffer(samples: [])) == 0)
        #expect(DictationController.maxWindowRMS(silence(seconds: 1)) < 0.01)
        #expect(DictationController.maxWindowRMS(speech(seconds: 1)) > 0.1)
    }

    // MARK: Delivery fallbacks (text must never be lost)

    @Test func insertFailureCopiesTextAndKeepsHistory() async {
        var config = DictationController.Config()
        config.errorDisplayDuration = 0.05
        let h = Harness(config: config)
        h.recorder.nextBuffer = speech(seconds: 1)
        h.inserter.error = FakeError()
        let controller = h.makeController()
        var records: [DictationRecord] = []
        var clipboard: [String] = []
        controller.onResult = { records.append($0) }
        controller.copyToClipboard = { clipboard.append($0) }
        controller.fallbackMessage = { reason in
            if case .insertFailed = reason { return "copied after failure" }
            return "other"
        }
        controller.pressBegan()
        controller.pressEnded()
        await waitUntil { controller.state == .error("copied after failure") }
        #expect(controller.state == .error("copied after failure"))
        #expect(clipboard == ["Привет мир."])
        #expect(records.count == 1)
        #expect(records.first?.inserted == false)
        #expect(records.first?.cleanedText == "Привет мир.")
        await waitUntil { controller.state == .idle }
        #expect(controller.state == .idle)
    }

    @Test func focusMovedToAnotherAppCopiesInsteadOfPasting() async {
        let h = Harness()
        h.recorder.nextBuffer = speech(seconds: 1)
        let controller = h.makeController()
        var records: [DictationRecord] = []
        var clipboard: [String] = []
        controller.onResult = { records.append($0) }
        controller.copyToClipboard = { clipboard.append($0) }
        controller.isTargetStillFocused = { false }
        controller.fallbackMessage = { reason in
            if case .targetChanged = reason { return "switched" }
            return "other"
        }
        controller.pressBegan()
        controller.pressEnded()
        await waitUntil { controller.state == .error("switched") }
        #expect(controller.state == .error("switched"))
        #expect(h.inserter.insertStarted == false, "nothing is pasted into the app that replaced the target")
        #expect(clipboard == ["Привет мир."])
        #expect(records.map(\.inserted) == [false])
    }

    @Test func focusUnchangedPastesNormally() async {
        let h = Harness()
        h.recorder.nextBuffer = speech(seconds: 1)
        let controller = h.makeController()
        var clipboard: [String] = []
        var records: [DictationRecord] = []
        controller.onResult = { records.append($0) }
        controller.copyToClipboard = { clipboard.append($0) }
        controller.isTargetStillFocused = { true }
        controller.pressBegan()
        controller.pressEnded()
        await waitUntil { controller.state == .idle }
        #expect(h.inserter.inserted == ["Привет мир."])
        #expect(clipboard.isEmpty)
        #expect(records.map(\.inserted) == [true])
    }

    @Test func cancelAfterPasteWasSentKeepsHistoryRecord() async {
        let h = Harness()
        h.recorder.nextBuffer = speech(seconds: 1)
        h.inserter.settleDelay = .milliseconds(150)
        let controller = h.makeController()
        var records: [DictationRecord] = []
        controller.onResult = { records.append($0) }
        controller.pressBegan()
        controller.pressEnded()
        await waitUntil { controller.state == .inserting && !h.inserter.inserted.isEmpty }
        #expect(controller.state == .inserting)
        controller.cancel()
        #expect(controller.state == .idle)
        await waitUntil { !records.isEmpty }
        #expect(records.map(\.cleanedText) == ["Привет мир."])
        #expect(records.first?.inserted == true)
        #expect(controller.state == .idle)
    }

    @Test func newRecordingAfterCancelIsNotDisturbedByLateInsert() async {
        let h = Harness()
        h.recorder.nextBuffer = speech(seconds: 1)
        h.inserter.settleDelay = .milliseconds(150)
        let controller = h.makeController()
        var records: [DictationRecord] = []
        controller.onResult = { records.append($0) }
        controller.pressBegan()
        controller.pressEnded()
        await waitUntil { controller.state == .inserting && !h.inserter.inserted.isEmpty }
        controller.cancel()
        controller.pressBegan() // user starts the next dictation right away
        #expect(controller.state == .recording(locked: false))
        await waitUntil { !records.isEmpty }
        #expect(controller.state == .recording(locked: false), "the late insert must not reset the new recording")
        controller.cancel()
    }
}
