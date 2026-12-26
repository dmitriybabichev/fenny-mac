import Foundation
import Testing
@testable import FennyCore

/// Every dictation must end in exactly one logged outcome, and the log must never carry text.
@MainActor
@Suite struct DictationOutcomeTests {
    nonisolated private static let secret = "секретный текст"

    private final class Sink {
        var lines: [String] = []
        var outcomes: [DictationOutcome] = []
    }

    private func make(_ h: Harness, cleaner: any TextCleaner = EchoCleaner()) -> (DictationController, Sink) {
        let c = h.makeController(cleaner: cleaner)
        let sink = Sink()
        c.log = { sink.lines.append($0) }
        c.onOutcome = { sink.outcomes.append($0) }
        return (c, sink)
    }

    private func expectNoText(_ sink: Sink, sourceLocation: SourceLocation = #_sourceLocation) {
        for line in sink.lines {
            #expect(!line.lowercased().contains("секрет"), "dictated text leaked into the log: \(line)",
                    sourceLocation: sourceLocation)
        }
    }

    @Test func insertedIsLoggedWithTimings() async {
        var h = Harness()
        h.transcriber.handler = { _ in Self.secret }
        h.recorder.nextBuffer = speech(seconds: 2)
        let (c, sink) = make(h)
        c.pressBegan()
        c.pressEnded()
        await waitUntil { c.state == .idle }
        #expect(sink.outcomes == [.inserted])
        #expect(sink.lines.contains { $0.hasPrefix("Dictation #1 start: hold") })
        #expect(sink.lines.contains { $0.hasPrefix("Dictation #1 stop: release, audio 2.0s") })
        #expect(sink.lines.contains { $0.hasPrefix("Dictation #1 end: inserted · audio 2.0s · asr ") })
        expectNoText(sink)
    }

    @Test func tooShortAndSilentAreLogged() {
        let h = Harness()
        let (c, sink) = make(h)
        h.recorder.nextBuffer = speech(seconds: 0.1)
        c.pressBegan()
        c.pressEnded()
        h.recorder.nextBuffer = silence(seconds: 3)
        c.pressBegan()
        c.pressEnded()
        #expect(sink.outcomes == [.tooShort, .silent])
        #expect(sink.lines.contains { $0.hasPrefix("Dictation #2 end: dropped.silent · audio 3.0s · peak -60 dBFS") })
    }

    @Test func emptyTranscriptionLogsTheRecognizerNotes() async {
        struct NotedTranscriber: Transcriber {
            var isReady: Bool { true }
            func prepare(progress: @escaping @Sendable (Double) -> Void) async throws {}
            func transcribe(_ audio: AudioBuffer, context: DictationContext) async throws -> Transcription {
                Transcription(text: "", notes: ["filter.exact"])
            }
        }
        let h = Harness()
        h.recorder.nextBuffer = speech(seconds: 1)
        let (c, sink) = make(h)
        c.transcriber = NotedTranscriber()
        c.pressBegan()
        c.pressEnded()
        await waitUntil { c.state == .idle }
        #expect(sink.outcomes == [.emptyTranscription])
        #expect(sink.lines.last?.hasSuffix("filter.exact") == true)
    }

    @Test func emptyAfterCleaningIsLogged() async {
        var h = Harness()
        h.transcriber.handler = { _ in "ну" }
        h.recorder.nextBuffer = speech(seconds: 1)
        let (c, sink) = make(h, cleaner: ClosureCleaner { _ in "" })
        c.pressBegan()
        c.pressEnded()
        await waitUntil { c.state == .idle }
        #expect(sink.outcomes == [.emptyAfterCleaning])
    }

    @Test func cancelReasonsAreLogged() {
        let h = Harness()
        h.recorder.nextBuffer = speech(seconds: 1)
        let (c, sink) = make(h)
        c.pressBegan()
        c.handle(.cancel, mode: .both, cancelReason: .otherKey)
        c.cancel() // drop the kept audio
        c.toggleLock()
        c.cancel(reason: .escape)
        #expect(sink.outcomes == [.cancelledRecording(.otherKey, keptForUndo: true),
                                  .cancelledRecording(.escape, keptForUndo: true)])
        #expect(sink.lines.contains("Dictation #1 end: cancelled(otherKey), kept for undo · audio 1.0s"))
        #expect(sink.lines.contains("Dictation #2 start: hands-free"))
        c.cancel()
    }

    @Test func cancelWhileProcessingIsLoggedOnce() async {
        var h = Harness()
        h.transcriber.handler = { _ in
            try await Task.sleep(for: .seconds(5))
            return Self.secret
        }
        h.recorder.nextBuffer = speech(seconds: 1)
        let (c, sink) = make(h)
        c.pressBegan()
        c.pressEnded()
        await waitUntil { await h.transcriber.calls.count > 0 }
        c.cancelEverything(reason: .quit)
        await waitUntil { !sink.outcomes.isEmpty }
        #expect(sink.outcomes == [.cancelledProcessing(.quit, pasteSent: false)])
        #expect(c.state == .idle)
    }

    @Test func failuresAndClipboardFallbacksAreLoggedWithCodes() async {
        var config = DictationController.Config()
        config.errorDisplayDuration = 0.02
        var h = Harness(config: config)
        h.transcriber.handler = { _ in Self.secret }
        h.recorder.nextBuffer = speech(seconds: 1)
        h.inserter.error = FakeError()
        let (c, sink) = make(h)
        c.pressBegan()
        c.pressEnded()
        await waitUntil { c.state == .idle }
        c.isTargetStillFocused = { false }
        c.pressBegan()
        c.pressEnded()
        await waitUntil { sink.outcomes.count == 2 }
        await waitUntil { c.state == .idle }

        h.recorder.startError = FakeError()
        c.pressBegan()
        h.recorder.startError = nil
        #expect(sink.outcomes == [.clipboard(reason: "insertFailed.FakeError"), .clipboard(reason: "targetChanged"),
                                  .failed(code: "FakeError")])
        #expect(sink.lines.contains("Dictation start failed: FakeError"))
        expectNoText(sink)
    }

    @Test func transcriberErrorIsLoggedAsFailed() async {
        var config = DictationController.Config()
        config.errorDisplayDuration = 0.02
        var h = Harness(config: config)
        h.transcriber.handler = { _ in throw FakeError() }
        h.recorder.nextBuffer = speech(seconds: 1)
        let (c, sink) = make(h)
        c.pressBegan()
        c.pressEnded()
        await waitUntil { !sink.outcomes.isEmpty }
        #expect(sink.outcomes == [.failed(code: "FakeError")])
    }

    @Test func lengthCapStopIsLogged() async {
        var config = DictationController.Config()
        config.maximumDuration = 0.02
        let h = Harness(config: config)
        h.recorder.nextBuffer = speech(seconds: 1)
        let (c, sink) = make(h)
        c.toggleLock()
        await waitUntil { c.state == .idle }
        #expect(sink.lines.contains { $0.hasPrefix("Dictation #1 stop: lengthCap") })
        #expect(sink.outcomes == [.inserted])
    }
}
