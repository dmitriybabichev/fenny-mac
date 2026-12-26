import Foundation
import Testing
@testable import FennyCore

@Suite struct UndoCountdownTests {
    let t0 = Date(timeIntervalSinceReferenceDate: 1_000)

    @Test func drainsLinearlyAndExpires() {
        let c = UndoCountdown(duration: 4, now: t0)
        #expect(c.fraction(at: t0) == 1)
        #expect(c.remaining(at: t0.addingTimeInterval(1)) == 3)
        #expect(c.fraction(at: t0.addingTimeInterval(2)) == 0.5)
        #expect(!c.isExpired(at: t0.addingTimeInterval(3.9)))
        #expect(c.isExpired(at: t0.addingTimeInterval(4)))
        #expect(c.fraction(at: t0.addingTimeInterval(10)) == 0)
    }

    @Test func pauseFreezesAndResumeContinues() {
        var c = UndoCountdown(duration: 4, now: t0)
        c.pause(at: t0.addingTimeInterval(1))
        #expect(c.isPaused)
        // Time passes while hovered: nothing drains, nothing expires.
        #expect(c.remaining(at: t0.addingTimeInterval(100)) == 3)
        #expect(!c.isExpired(at: t0.addingTimeInterval(100)))
        c.resume(at: t0.addingTimeInterval(100))
        #expect(!c.isPaused)
        #expect(c.remaining(at: t0.addingTimeInterval(101)) == 2)
        #expect(c.isExpired(at: t0.addingTimeInterval(103)))
    }

    @Test func repeatedPauseAndResumeAreIdempotent() {
        var c = UndoCountdown(duration: 4, now: t0)
        c.resume(at: t0.addingTimeInterval(1)) // not paused: no-op
        #expect(c.remaining(at: t0.addingTimeInterval(1)) == 3)
        c.pause(at: t0.addingTimeInterval(2))
        c.pause(at: t0.addingTimeInterval(3)) // second pause keeps the first value
        #expect(c.remaining(at: t0.addingTimeInterval(50)) == 2)
        c.resume(at: t0.addingTimeInterval(10))
        c.resume(at: t0.addingTimeInterval(20)) // second resume: no-op
        #expect(c.remaining(at: t0.addingTimeInterval(11)) == 1)
    }
}

@MainActor
@Suite struct UndoOfferPauseTests {
    private func cancelledController(offer: TimeInterval, lifetime: TimeInterval = 120) -> (DictationController, Harness) {
        var config = DictationController.Config()
        config.undoOfferDuration = offer
        config.recoverableAudioLifetime = lifetime
        let h = Harness(config: config)
        h.recorder.nextBuffer = speech(seconds: 1)
        let controller = h.makeController()
        controller.pressBegan()
        controller.cancel()
        return (controller, h)
    }

    @MainActor @Test func cancelStartsACountdownThatGoesAwayWithTheOffer() async {
        let (controller, _) = cancelledController(offer: 0.05)
        #expect(controller.state == .cancelled)
        #expect(controller.undoCountdown?.duration == 0.05)
        #expect(controller.undoCountdown?.isPaused == false)
        await waitUntil { controller.state == .idle }
        #expect(controller.undoCountdown == nil)
    }

    @MainActor @Test func hoverPausesTheOfferAndExitResumesIt() async throws {
        let (controller, _) = cancelledController(offer: 0.1)
        controller.pauseUndoOffer()
        #expect(controller.undoCountdown?.isPaused == true)
        // Far longer than the offer: still offered while paused.
        try await Task.sleep(for: .milliseconds(300))
        #expect(controller.state == .cancelled)
        controller.resumeUndoOffer()
        #expect(controller.undoCountdown?.isPaused == false)
        #expect(controller.state == .cancelled)
        await waitUntil { controller.state == .idle }
        #expect(controller.state == .idle)
        #expect(controller.hasRecoverableAudio)
    }

    @MainActor @Test func resumeKeepsTheTimeThatWasLeft() async throws {
        let (controller, _) = cancelledController(offer: 5)
        try await Task.sleep(for: .milliseconds(100))
        controller.pauseUndoOffer()
        let left = try #require(controller.undoCountdown?.remaining())
        #expect(left < 5 && left > 1)
        try await Task.sleep(for: .milliseconds(200))
        // Paused: nothing drained meanwhile.
        #expect(controller.undoCountdown?.remaining() == left)
        controller.resumeUndoOffer()
        #expect(abs((controller.undoCountdown?.remaining() ?? 0) - left) < 0.1)
        #expect(controller.state == .cancelled)
        controller.cancel()
    }

    @MainActor @Test func undoWhilePausedStillWorks() async {
        let (controller, h) = cancelledController(offer: 0.05)
        controller.pauseUndoOffer()
        #expect(controller.recoverCancelled())
        #expect(controller.undoCountdown == nil)
        await waitUntil { controller.state == .idle }
        #expect(h.inserter.inserted == ["Привет мир."])
    }

    @MainActor @Test func pauseOutsideTheOfferDoesNothing() {
        let h = Harness()
        let controller = h.makeController()
        controller.pauseUndoOffer()
        controller.resumeUndoOffer()
        #expect(controller.undoCountdown == nil)
        #expect(controller.state == .idle)
    }

    @MainActor @Test func privacyCapStillDropsAudioWhilePaused() async {
        let (controller, _) = cancelledController(offer: 10, lifetime: 0.05)
        controller.pauseUndoOffer()
        await waitUntil { !controller.hasRecoverableAudio }
        #expect(controller.state == .idle)
        #expect(controller.undoCountdown == nil)
    }
}
