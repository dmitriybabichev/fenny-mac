import Testing
@testable import FennySystem

// A keyboard tap macOS silently stopped feeding (permission toggled off and on, …): the system keeps
// counting key presses, the tap sees none. 0.2.3: fn "did nothing" until the app was restarted.

private func check(_ l: inout TapLiveness, systemKeyDowns: UInt32, tapKeyDowns: UInt64, secureInput: Bool) -> Bool {
    l.evaluate(systemKeyDowns: systemKeyDowns, tapKeyDowns: tapKeyDowns, secureInput: secureInput)
}

@Suite struct TapLivenessTests {
    @Test func firstCheckOnlySetsTheBaseline() {
        var l = TapLiveness()
        #expect(check(&l, systemKeyDowns: 1_000, tapKeyDowns: 0, secureInput: false) == false)
    }

    @Test func tapSeeingThePressesIsAlive() {
        var l = TapLiveness()
        _ = l.evaluate(systemKeyDowns: 100, tapKeyDowns: 0, secureInput: false)
        #expect(check(&l, systemKeyDowns: 120, tapKeyDowns: 20, secureInput: false) == false)
    }

    @Test func pressesTheTapNeverSawMeanItIsDead() {
        var l = TapLiveness()
        _ = l.evaluate(systemKeyDowns: 100, tapKeyDowns: 7, secureInput: false)
        #expect(check(&l, systemKeyDowns: 100 + TapLiveness.threshold, tapKeyDowns: 7, secureInput: false))
    }

    @Test func aFewStrayPressesAreNotEnough() {
        var l = TapLiveness()
        _ = l.evaluate(systemKeyDowns: 100, tapKeyDowns: 7, secureInput: false)
        #expect(check(&l, systemKeyDowns: 100 + TapLiveness.threshold - 1, tapKeyDowns: 7, secureInput: false) == false)
    }

    /// Password fields hide key presses from every tap; that is not a dead tap.
    @Test func secureInputIsNeverADeadTap() {
        var l = TapLiveness()
        _ = l.evaluate(systemKeyDowns: 100, tapKeyDowns: 7, secureInput: false)
        #expect(check(&l, systemKeyDowns: 200, tapKeyDowns: 7, secureInput: true) == false)
        // …and what was typed into the password field does not count once secure input ends.
        #expect(check(&l, systemKeyDowns: 201, tapKeyDowns: 8, secureInput: false) == false)
    }

    /// Unseen presses add up across checks (slow typing over several 1.5 s ticks).
    @Test func unseenPressesAccumulate() {
        var l = TapLiveness()
        _ = l.evaluate(systemKeyDowns: 0, tapKeyDowns: 0, secureInput: false)
        #expect(check(&l, systemKeyDowns: 2, tapKeyDowns: 0, secureInput: false) == false)
        #expect(check(&l, systemKeyDowns: 4, tapKeyDowns: 0, secureInput: false) == false)
        #expect(check(&l, systemKeyDowns: 2 + TapLiveness.threshold, tapKeyDowns: 0, secureInput: false))
    }

    @Test func anyPressSeenClearsTheSuspicion() {
        var l = TapLiveness()
        _ = l.evaluate(systemKeyDowns: 0, tapKeyDowns: 0, secureInput: false)
        _ = l.evaluate(systemKeyDowns: 4, tapKeyDowns: 0, secureInput: false)
        #expect(check(&l, systemKeyDowns: 8, tapKeyDowns: 1, secureInput: false) == false)
        #expect(check(&l, systemKeyDowns: 10, tapKeyDowns: 1, secureInput: false) == false)
    }

    @Test func systemCounterWrapAroundIsHandled() {
        var l = TapLiveness()
        _ = l.evaluate(systemKeyDowns: UInt32.max - 1, tapKeyDowns: 0, secureInput: false)
        #expect(check(&l, systemKeyDowns: TapLiveness.threshold, tapKeyDowns: 0, secureInput: false))
    }

    @Test func resetForgetsTheBaseline() {
        var l = TapLiveness()
        _ = l.evaluate(systemKeyDowns: 0, tapKeyDowns: 0, secureInput: false)
        l.reset()
        #expect(check(&l, systemKeyDowns: 500, tapKeyDowns: 0, secureInput: false) == false)
    }
}
