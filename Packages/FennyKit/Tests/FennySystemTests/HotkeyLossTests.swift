import Testing
@testable import FennySystem

// Key sequences that used to end (or could end) a dictation the user did not mean to end.

private func fnDown() -> KeyInput { KeyInput(.flagsChanged, keyCode: KeyCode.fn, modifiers: .fn) }
private func fnUp() -> KeyInput { KeyInput(.flagsChanged, keyCode: KeyCode.fn, modifiers: []) }
private let leftArrow: UInt16 = 123
private let letterA: UInt16 = 0

@Suite struct HotkeyChordGraceTests {
    /// Holding fn for a long dictation and brushing another key must not throw the recording away.
    @Test func otherKeyLongAfterThePressKeepsRecording() {
        var d = HotkeyDecider(trigger: .fn)
        #expect(d.handle(fnDown(), at: 0) == [.pressBegan])
        #expect(d.handle(KeyInput(.keyDown, keyCode: letterA, modifiers: [.fn]), at: 12) == [.chordIgnored])
        #expect(d.state == .pressed(since: 0))
        // Reported once per session, not for every key.
        #expect(d.handle(KeyInput(.keyDown, keyCode: leftArrow, modifiers: [.fn]), at: 13) == [])
        #expect(d.handle(fnUp(), at: 30) == [.pressEnded])
    }

    @Test func modifierAddedLongAfterThePressKeepsRecording() {
        var d = HotkeyDecider(trigger: .fn)
        _ = d.handle(fnDown(), at: 0)
        let shift = KeyInput(.flagsChanged, keyCode: 56, modifiers: [.fn, .shift])
        #expect(d.handle(shift, at: 3) == [.chordIgnored])
        #expect(d.isRecording)
    }

    @Test func otherKeyRightAfterThePressIsStillAShortcut() {
        var d = HotkeyDecider(trigger: .fn)
        _ = d.handle(fnDown(), at: 0)
        #expect(d.handle(KeyInput(.keyDown, keyCode: leftArrow, modifiers: [.fn]), at: 0.4) == [.chordCancelled])
    }

    @Test func escapeCancelsAtAnyTime() {
        var d = HotkeyDecider(trigger: .fn)
        _ = d.handle(fnDown(), at: 0)
        #expect(d.handle(KeyInput(.keyDown, keyCode: KeyCode.escape, modifiers: [.fn]), at: 20) == [.cancel])
    }

    @Test func graceWindowIsConfigurable() {
        var d = HotkeyDecider(configuration: .init(trigger: .fn, chordCancelWindow: 2))
        _ = d.handle(fnDown(), at: 0)
        #expect(d.handle(KeyInput(.keyDown, keyCode: letterA, modifiers: [.fn]), at: 1.5) == [.chordCancelled])
    }
}

@Suite struct HotkeyStopGestureTests {
    /// Some people double-tap to stop as they double-tapped to start. The second tap must not start a
    /// new (empty) recording right after the stop.
    @Test func doubleTapToStopDoesNotStartANewRecording() {
        var d = HotkeyDecider(trigger: .fn)
        _ = d.handle(fnDown(), at: 0); _ = d.handle(fnUp(), at: 0.1)
        _ = d.handle(fnDown(), at: 0.2); _ = d.handle(fnUp(), at: 0.25)
        #expect(d.state == .locked)
        #expect(d.handle(fnDown(), at: 30) == [.pressEnded])
        #expect(d.handle(fnUp(), at: 30.08) == [])
        #expect(d.handle(fnDown(), at: 30.2) == [])
        #expect(!d.isRecording)
        #expect(d.handle(fnUp(), at: 30.25) == [])
        #expect(d.state == .idle)
        // A deliberate new dictation a moment later works.
        #expect(d.handle(fnDown(), at: 31) == [.pressBegan])
    }
}

@Suite struct HotkeyReconcileTests {
    /// The event tap was disabled (timeout) while fn was held and missed the release: once re-enabled,
    /// the physical key state ends the hold like a normal release (the audio is transcribed).
    @Test func missedReleaseIsRecoveredOnReenable() {
        var d = HotkeyDecider(trigger: .fn)
        _ = d.handle(fnDown(), at: 0)
        #expect(d.reconcile(triggerHeld: true, at: 5) == [])
        #expect(d.state == .pressed(since: 0))
        #expect(d.reconcile(triggerHeld: false, at: 20) == [.pressEnded])
        #expect(d.state == .idle)
    }

    @Test func reenableDoesNotEndAHandsFreeSession() {
        var d = HotkeyDecider(trigger: .fn)
        _ = d.handle(fnDown(), at: 0); _ = d.handle(fnUp(), at: 0.1)
        _ = d.handle(fnDown(), at: 0.2); _ = d.handle(fnUp(), at: 0.25)
        #expect(d.reconcile(triggerHeld: false, at: 10) == [])
        #expect(d.state == .locked)
    }

    @Test func missedReleaseAfterStopIsCleared() {
        var d = HotkeyDecider(trigger: .fn)
        _ = d.handle(fnDown(), at: 0)
        _ = d.handle(KeyInput(.keyDown, keyCode: KeyCode.escape, modifiers: [.fn]), at: 1)
        #expect(d.state == .waitingRelease)
        #expect(d.reconcile(triggerHeld: false, at: 3) == [])
        #expect(d.state == .idle)
    }

    @Test func comboTriggerReconciles() {
        var d = HotkeyDecider(trigger: .combo(keyCode: 49, modifiers: [.control]))
        _ = d.handle(KeyInput(.keyDown, keyCode: 49, modifiers: [.control]), at: 0)
        #expect(d.reconcile(triggerHeld: false, at: 4) == [.pressEnded])
    }
}
