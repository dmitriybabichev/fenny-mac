import Testing
@testable import FennySystem

// Shorthands for building event sequences.
private func fnDown(_ extra: KeyModifiers = []) -> KeyInput { KeyInput(.flagsChanged, keyCode: KeyCode.fn, modifiers: KeyModifiers.fn.union(extra)) }
private func fnUp(_ remaining: KeyModifiers = []) -> KeyInput { KeyInput(.flagsChanged, keyCode: KeyCode.fn, modifiers: remaining) }
private func keyDown(_ code: UInt16, _ mods: KeyModifiers = [], repeat isRepeat: Bool = false) -> KeyInput {
    KeyInput(.keyDown, keyCode: code, modifiers: mods, isRepeat: isRepeat)
}
private func keyUp(_ code: UInt16, _ mods: KeyModifiers = []) -> KeyInput { KeyInput(.keyUp, keyCode: code, modifiers: mods) }
private let leftArrow: UInt16 = 123
private let space: UInt16 = 49
private let leftShift: UInt16 = 56

@Suite struct HotkeyDeciderFnTests {
    @Test func longHoldEmitsBeganAndEnded() {
        var d = HotkeyDecider(trigger: .fn)
        #expect(d.handle(fnDown(), at: 0) == [.pressBegan])
        #expect(d.isRecording)
        #expect(d.handle(fnUp(), at: 1.2) == [.pressEnded])
        #expect(d.state == .idle)
        #expect(!d.isRecording)
    }

    @Test func shortTapDefersEndUntilWindowCloses() {
        var d = HotkeyDecider(trigger: .fn)
        #expect(d.handle(fnDown(), at: 0) == [.pressBegan])
        #expect(d.handle(fnUp(), at: 0.1) == [])
        #expect(d.isRecording, "recording keeps running while waiting for a second tap")
        #expect(abs((d.nextDeadline ?? 0) - 0.45) < 1e-9)
        #expect(d.tick(at: 0.3) == [])
        #expect(d.tick(at: 0.45) == [.pressEnded])
        #expect(d.state == .idle)
        #expect(d.nextDeadline == nil)
    }

    @Test func doubleTapLocksAndNextTapStops() {
        var d = HotkeyDecider(trigger: .fn)
        #expect(d.handle(fnDown(), at: 0) == [.pressBegan])
        #expect(d.handle(fnUp(), at: 0.1) == [])
        #expect(d.handle(fnDown(), at: 0.3) == [.doubleTap])
        #expect(d.handle(fnUp(), at: 0.4) == [])
        #expect(d.state == .locked)
        #expect(d.isRecording)
        #expect(d.nextDeadline == nil)
        // Hands-free for a while, then a tap stops.
        #expect(d.handle(fnDown(), at: 5.0) == [.pressEnded])
        #expect(d.state == .waitingRelease)
        #expect(d.handle(fnUp(), at: 5.1) == [])
        #expect(d.state == .idle)
    }

    @Test func secondTapAfterWindowStartsNewSession() {
        var d = HotkeyDecider(trigger: .fn)
        _ = d.handle(fnDown(), at: 0)
        _ = d.handle(fnUp(), at: 0.1)
        // Late press: the pending end fires first, then a fresh press begins.
        #expect(d.handle(fnDown(), at: 0.6) == [.pressEnded, .pressBegan])
        #expect(d.state == .pressed(since: 0.6))
    }

    @Test func doubleTapDisabledEndsImmediately() {
        var d = HotkeyDecider(configuration: .init(trigger: .fn, doubleTapEnabled: false))
        _ = d.handle(fnDown(), at: 0)
        #expect(d.handle(fnUp(), at: 0.05) == [.pressEnded])
        #expect(d.nextDeadline == nil)
    }

    @Test func fnPlusArrowIsAChord() {
        var d = HotkeyDecider(trigger: .fn)
        #expect(d.handle(fnDown(), at: 0) == [.pressBegan])
        #expect(d.handle(keyDown(leftArrow, [.fn]), at: 0.2) == [.chordCancelled])
        #expect(d.state == .waitingRelease)
        #expect(!d.isRecording)
        #expect(d.handle(keyUp(leftArrow, [.fn]), at: 0.3) == [])
        #expect(d.handle(fnUp(), at: 0.4) == [])
        #expect(d.state == .idle)
        // The next press works normally.
        #expect(d.handle(fnDown(), at: 1) == [.pressBegan])
    }

    @Test func fnThenShiftIsAChord() {
        var d = HotkeyDecider(trigger: .fn)
        _ = d.handle(fnDown(), at: 0)
        let shiftDown = KeyInput(.flagsChanged, keyCode: leftShift, modifiers: [.fn, .shift])
        #expect(d.handle(shiftDown, at: 0.1) == [.chordCancelled])
    }

    @Test func fnWithCommandAlreadyHeldIsIgnored() {
        var d = HotkeyDecider(trigger: .fn)
        #expect(d.handle(fnDown([.command]), at: 0) == [])
        #expect(d.state == .idle)
        #expect(d.handle(fnUp([.command]), at: 0.5) == [])
    }

    @Test func escapeWhilePressedCancels() {
        var d = HotkeyDecider(trigger: .fn)
        _ = d.handle(fnDown(), at: 0)
        #expect(d.handle(keyDown(KeyCode.escape, [.fn]), at: 1) == [.cancel])
        #expect(d.state == .waitingRelease)
        #expect(d.handle(fnUp(), at: 1.2) == [])
        #expect(d.state == .idle)
    }

    @Test func escapeWhileLockedCancels() {
        var d = HotkeyDecider(trigger: .fn)
        _ = d.handle(fnDown(), at: 0)
        _ = d.handle(fnUp(), at: 0.1)
        _ = d.handle(fnDown(), at: 0.2)
        _ = d.handle(fnUp(), at: 0.3)
        #expect(d.state == .locked)
        #expect(d.handle(keyDown(KeyCode.escape), at: 3) == [.cancel])
        #expect(d.state == .idle)
    }

    @Test func escapeWhileAwaitingSecondTapCancels() {
        var d = HotkeyDecider(trigger: .fn)
        _ = d.handle(fnDown(), at: 0)
        _ = d.handle(fnUp(), at: 0.1)
        #expect(d.handle(keyDown(KeyCode.escape), at: 0.2) == [.cancel])
        #expect(d.state == .idle)
    }

    @Test func typingRightAfterATapDropsIt() {
        var d = HotkeyDecider(trigger: .fn)
        _ = d.handle(fnDown(), at: 0)
        _ = d.handle(fnUp(), at: 0.1)
        #expect(d.handle(keyDown(0), at: 0.2) == [.chordCancelled])
        #expect(d.state == .idle)
    }

    @Test func globeSyntheticKeyIsIgnored() {
        var d = HotkeyDecider(trigger: .fn)
        _ = d.handle(fnDown(), at: 0)
        #expect(d.handle(keyDown(KeyCode.globe, [.fn]), at: 0.01) == [])
        #expect(d.handle(keyUp(KeyCode.globe), at: 0.02) == [])
        #expect(d.state == .pressed(since: 0))
    }

    @Test func keyUpOfUnrelatedKeyIsNotAChord() {
        var d = HotkeyDecider(trigger: .fn)
        _ = d.handle(fnDown(), at: 0)
        #expect(d.handle(keyUp(0, [.fn]), at: 0.1) == [])
        #expect(d.isRecording)
    }

    @Test func typingWhileLockedIsAllowed() {
        var d = HotkeyDecider(trigger: .fn)
        _ = d.handle(fnDown(), at: 0)
        _ = d.handle(fnUp(), at: 0.1)
        _ = d.handle(fnDown(), at: 0.2)
        _ = d.handle(fnUp(), at: 0.3)
        #expect(d.handle(keyDown(0), at: 1) == [])
        #expect(d.state == .locked)
    }

    @Test func duplicatePressWhileHeldIsIgnored() {
        // Fn has no twin key, so a repeated "down" flagsChanged cannot be a release.
        var d = HotkeyDecider(trigger: .fn)
        _ = d.handle(fnDown(), at: 0)
        #expect(d.handle(fnDown(), at: 0.1) == [])
        #expect(d.state == .pressed(since: 0))
        #expect(d.handle(fnUp(), at: 1) == [.pressEnded])
    }

    @Test func updatingConfigurationResetsState() {
        var d = HotkeyDecider(trigger: .fn)
        _ = d.handle(fnDown(), at: 0)
        d.update(configuration: .init(trigger: .rightOption))
        #expect(d.state == .idle)
        #expect(d.handle(fnUp(), at: 1) == [])
    }
}

@Suite struct HotkeyDeciderModifierTests {
    private func optDown(_ code: UInt16) -> KeyInput { KeyInput(.flagsChanged, keyCode: code, modifiers: [.option]) }
    private func optUp(_ code: UInt16, remaining: KeyModifiers = []) -> KeyInput { KeyInput(.flagsChanged, keyCode: code, modifiers: remaining) }

    @Test func rightOptionHold() {
        var d = HotkeyDecider(trigger: .rightOption)
        #expect(d.handle(optDown(KeyCode.rightOption), at: 0) == [.pressBegan])
        #expect(d.handle(optUp(KeyCode.rightOption), at: 1) == [.pressEnded])
    }

    @Test func leftOptionDoesNotTriggerRightOption() {
        var d = HotkeyDecider(trigger: .rightOption)
        #expect(d.handle(optDown(KeyCode.leftOption), at: 0) == [])
        #expect(d.handle(optUp(KeyCode.leftOption), at: 1) == [])
    }

    @Test func rightOptionReleaseDetectedEvenWhenLeftOptionStillHeld() {
        var d = HotkeyDecider(trigger: .rightOption)
        _ = d.handle(optDown(KeyCode.rightOption), at: 0)
        // The Option flag stays set because the left twin is held: the key code decides.
        #expect(d.handle(optUp(KeyCode.rightOption, remaining: [.option]), at: 1) == [.pressEnded])
    }

    @Test func optionLetterIsAChord() {
        var d = HotkeyDecider(trigger: .rightOption)
        _ = d.handle(optDown(KeyCode.rightOption), at: 0)
        #expect(d.handle(KeyInput(.keyDown, keyCode: 0, modifiers: [.option]), at: 0.1) == [.chordCancelled])
    }

    @Test func rightCommandHold() {
        var d = HotkeyDecider(trigger: .rightCommand)
        #expect(d.handle(KeyInput(.flagsChanged, keyCode: KeyCode.rightCommand, modifiers: [.command]), at: 0) == [.pressBegan])
        #expect(d.handle(KeyInput(.flagsChanged, keyCode: KeyCode.rightCommand, modifiers: []), at: 1) == [.pressEnded])
    }
}

@Suite struct HotkeyDeciderComboTests {
    let trigger = HotkeyTrigger.combo(keyCode: space, modifiers: [.control])

    @Test func controlSpaceHold() {
        var d = HotkeyDecider(trigger: trigger)
        #expect(d.handle(keyDown(space, [.control]), at: 0) == [.pressBegan])
        #expect(d.handle(keyDown(space, [.control], repeat: true), at: 0.5) == [])
        #expect(d.handle(keyUp(space, [.control]), at: 1) == [.pressEnded])
    }

    @Test func wrongModifiersDoNotTrigger() {
        var d = HotkeyDecider(trigger: trigger)
        #expect(d.handle(keyDown(space, [.control, .shift]), at: 0) == [])
        #expect(d.handle(keyDown(space, []), at: 0) == [])
    }

    @Test func releasingModifierBeforeKeyIsNotAChord() {
        var d = HotkeyDecider(trigger: trigger)
        _ = d.handle(keyDown(space, [.control]), at: 0)
        #expect(d.handle(KeyInput(.flagsChanged, keyCode: 59, modifiers: []), at: 0.8) == [])
        #expect(d.handle(keyUp(space, []), at: 1) == [.pressEnded])
    }

    @Test func otherKeyWhileHeldIsAChord() {
        var d = HotkeyDecider(trigger: trigger)
        _ = d.handle(keyDown(space, [.control]), at: 0)
        #expect(d.handle(keyDown(0, [.control]), at: 0.1) == [.chordCancelled])
        #expect(d.handle(keyUp(space, [.control]), at: 0.2) == [])
        #expect(d.state == .idle)
    }

    @Test func implicitFnFlagOnArrowKeysIsIgnored() {
        var d = HotkeyDecider(trigger: .combo(keyCode: leftArrow, modifiers: [.command]))
        #expect(d.handle(keyDown(leftArrow, [.command, .fn]), at: 0) == [.pressBegan])
    }

    @Test func comboDoubleTapLocks() {
        var d = HotkeyDecider(trigger: trigger)
        _ = d.handle(keyDown(space, [.control]), at: 0)
        _ = d.handle(keyUp(space, [.control]), at: 0.1)
        #expect(d.handle(keyDown(space, [.control]), at: 0.3) == [.doubleTap])
        _ = d.handle(keyUp(space, [.control]), at: 0.35)
        #expect(d.state == .locked)
        #expect(d.handle(keyDown(space, [.control]), at: 4) == [.pressEnded])
    }
}
