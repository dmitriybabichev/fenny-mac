import Foundation
import Testing
@testable import FennyCore

@Suite struct HotkeyRouterTests {
    typealias R = HotkeyRouter

    // MARK: Hold / both

    @Test func holdModeMapsPressAndRelease() {
        #expect(R.command(for: .pressBegan, mode: .holdToTalk, state: .idle) == .pressBegan)
        #expect(R.command(for: .pressEnded, mode: .holdToTalk, state: .recording(locked: false)) == .pressEnded)
        #expect(R.command(for: .cancel, mode: .holdToTalk, state: .recording(locked: false)) == .cancel)
    }

    @Test func doubleTapLocksAndStopTapUnlocks() {
        #expect(R.command(for: .doubleTap, mode: .both, state: .recording(locked: false)) == .toggleLock)
        // The hotkey layer reports the stop-tap as .pressEnded; the controller must end a *locked* recording.
        #expect(R.command(for: .pressEnded, mode: .both, state: .recording(locked: true)) == .stopRecording)
        #expect(R.command(for: .pressEnded, mode: .both, state: .recording(locked: false)) == .pressEnded)
    }

    // MARK: Toggle

    @Test func toggleModeUsesOnlyPresses() {
        #expect(R.command(for: .pressBegan, mode: .toggle, state: .idle) == .toggleLock)
        #expect(R.command(for: .pressBegan, mode: .toggle, state: .recording(locked: true)) == .toggleLock)
        #expect(R.command(for: .pressEnded, mode: .toggle, state: .recording(locked: true)) == .ignore)
        #expect(R.command(for: .doubleTap, mode: .toggle, state: .idle) == .ignore)
        #expect(R.command(for: .cancel, mode: .toggle, state: .recording(locked: true)) == .cancel)
    }

    // MARK: Start detection

    @Test func startsRecordingFromAnyStateButRecording() {
        #expect(R.startsRecording(.pressBegan, mode: .both, state: .idle))
        #expect(R.startsRecording(.pressBegan, mode: .both, state: .error("x")))
        #expect(R.startsRecording(.pressBegan, mode: .toggle, state: .idle))
        #expect(R.startsRecording(.doubleTap, mode: .both, state: .idle))
        #expect(!R.startsRecording(.pressEnded, mode: .both, state: .idle))
        #expect(!R.startsRecording(.cancel, mode: .both, state: .idle))
        #expect(!R.startsRecording(.pressBegan, mode: .both, state: .recording(locked: true)))
        // The previous utterance still processing does not block the next one.
        #expect(R.startsRecording(.pressBegan, mode: .both, state: .transcribing))
        #expect(R.startsRecording(.pressBegan, mode: .both, state: .inserting))
        #expect(R.startsRecording(.pressBegan, mode: .toggle, state: .cleaning))
        #expect(!R.startsRecording(.pressEnded, mode: .both, state: .transcribing))
        #expect(!R.startsRecording(.doubleTap, mode: .both, state: .recording(locked: false)))
        // The undo offer after Esc is a resting state: the key starts a new recording right away.
        #expect(R.startsRecording(.pressBegan, mode: .both, state: .cancelled))
        #expect(R.startsRecording(.doubleTap, mode: .both, state: .cancelled))
        #expect(R.startsRecording(.pressBegan, mode: .toggle, state: .cancelled))
        #expect(R.command(for: .pressEnded, mode: .both, state: .cancelled) == .pressEnded)
        #expect(R.command(for: .cancel, mode: .both, state: .cancelled) == .cancel)
    }
}

// MARK: - Through the controller

@MainActor
@Suite struct ControllerHotkeyIntegrationTests {
    /// The hands-free flow as the hotkey layer actually reports it:
    /// press, (short) release, second press → doubleTap, …, stop-tap → pressEnded.
    @Test func handsFreeSessionEndsOnStopTap() async {
        let h = Harness()
        h.recorder.nextBuffer = speech(seconds: 2)
        let controller = h.makeController()

        controller.handle(.pressBegan, mode: .both)
        #expect(controller.state == .recording(locked: false))
        controller.handle(.doubleTap, mode: .both)
        #expect(controller.state == .recording(locked: true))
        controller.handle(.pressEnded, mode: .both) // stop-tap
        #expect(controller.state == .transcribing)
        await waitUntil { controller.state == .idle }
        #expect(h.inserter.inserted.count == 1)
    }

    @Test func toggleModeStartsAndStopsOnPress() async {
        let h = Harness()
        h.recorder.nextBuffer = speech(seconds: 2)
        let controller = h.makeController()

        controller.handle(.pressBegan, mode: .toggle)
        controller.handle(.pressEnded, mode: .toggle) // release is ignored
        #expect(controller.state == .recording(locked: true))
        controller.handle(.pressBegan, mode: .toggle)
        #expect(controller.state == .transcribing)
        controller.handle(.pressEnded, mode: .toggle)
        await waitUntil { controller.state == .idle }
        #expect(h.inserter.inserted.count == 1)
    }

    @Test func stopRecordingEndsLockedAndUnlockedRecordings() {
        let h = Harness()
        h.recorder.nextBuffer = speech(seconds: 2)
        let controller = h.makeController()
        controller.toggleLock()
        controller.stopRecording()
        #expect(controller.state == .transcribing)
        controller.stopRecording() // no-op while processing
        #expect(controller.state == .transcribing)
        controller.cancel()
        controller.pressBegan()
        controller.stopRecording()
        #expect(controller.state == .transcribing)
        controller.cancel()
    }

    @Test func reportsEveryTransitionInOrder() async {
        let h = Harness()
        h.recorder.nextBuffer = speech(seconds: 1)
        let controller = h.makeController()
        var transitions: [(DictationState, DictationState)] = []
        controller.onStateChange = { transitions.append(($0, $1)) }

        controller.pressBegan()
        controller.pressEnded()
        await waitUntil { controller.state == .idle }

        let path = transitions.map(\.1)
        #expect(path == [.recording(locked: false), .transcribing, .cleaning, .inserting, .idle])
        #expect(transitions.first?.0 == .idle)
    }

    @Test func doesNotReportUnchangedState() {
        let h = Harness()
        let controller = h.makeController()
        var count = 0
        controller.onStateChange = { _, _ in count += 1 }
        controller.pressEnded()
        controller.cancel()
        #expect(count == 0)
    }
}
