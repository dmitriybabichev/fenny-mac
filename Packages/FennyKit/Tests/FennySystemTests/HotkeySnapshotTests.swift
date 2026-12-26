import Testing
import FennyCore
@testable import FennySystem

// The hotkey section of «Сообщить о проблеме»: counts and ages only. «Клавиша диктовки работает» used
// to mean «the tap was created» and said «да» while the key did nothing.

private func healthy() -> HotkeySnapshot {
    var s = HotkeySnapshot()
    s.tapExists = true
    s.tapEnabled = true
    s.decider = "idle"
    s.secondsRunning = 3_600
    s.secondsSinceAnyEvent = 2
    s.secondsSinceTriggerEvent = 30
    s.triggerDownCount = 12
    s.pressBeganCount = 11
    s.healthTicks = 2_400
    return s
}

@Suite struct HotkeySnapshotVerdictTests {
    struct Row: Sendable, CustomTestStringConvertible {
        let name: String
        let change: @Sendable (inout HotkeySnapshot) -> Void
        let expected: HotkeySnapshot.Verdict
        var testDescription: String { name }
    }

    static let rows: [Row] = [
        Row(name: "healthy", change: { _ in }, expected: .ok),
        Row(name: "no tap", change: { $0.tapExists = false; $0.tapEnabled = false }, expected: .noTap),
        Row(name: "tap off", change: { $0.tapEnabled = false }, expected: .tapOff),
        Row(name: "secure input", change: { $0.secureInputNow = true }, expected: .secureInput),
        Row(name: "deaf", change: { $0.unseenSystemKeyEvents = 40 }, expected: .deaf),
        Row(name: "missed since the last good press",
            change: { $0.missedPressCount = 3; $0.missedSinceLastPress = true }, expected: .missedPresses),
        Row(name: "missed long ago, fine since", change: { $0.missedPressCount = 3 }, expected: .ok),
        Row(name: "never pressed", change: { $0.triggerDownCount = 0; $0.pressBeganCount = 0; $0.secondsSinceTriggerEvent = nil },
            expected: .untested),
    ]

    @Test(arguments: rows) func verdicts(_ row: Row) {
        var s = healthy()
        row.change(&s)
        #expect(s.verdict == row.expected)
    }
}

@Suite struct HotkeySnapshotReportTests {
    @Test func reportShowsCountsAgesAndTheLastMiss() {
        var s = healthy()
        s.secondsSinceTriggerEvent = nil
        s.missedPressCount = 4
        s.missedSinceLastPress = true
        s.lastMiss = .init(finding: .otherModifiers(event: .shift, system: .shift), secondsAgo: 12)
        s.systemModifiersNow = .shift
        s.phantomNow = .shift
        s.secureInputOnCount = 3
        s.secureInputTotalSeconds = 340
        let text = s.reportItems().map { "\($0.key): \($0.value)" }.joined(separator: "\n")
        #expect(text.contains("tap: running, enabled"))
        #expect(text.contains("last trigger key event from the tap: never"))
        #expect(text.contains("last event from the tap: 2 s ago"))
        #expect(text.contains("trigger downs / presses recognised: 12 / 11"))
        #expect(text.contains("held but not recognised: 4, last 12 s ago: trigger event had shift set (system: shift)"))
        #expect(text.contains("modifiers held now (system): shift"))
        #expect(text.contains("held for a long time with no key events: shift"))
        #expect(text.contains("secure input now: off (on 3 times since launch, 340 s in total)"))
    }

    @Test func findingTexts() {
        #expect(HotkeySnapshot.describe(.notDelivered(tapDeliveredOther: false)) == "no trigger event from the tap, no other events either")
        #expect(HotkeySnapshot.describe(.notDelivered(tapDeliveredOther: true)) == "no trigger event from the tap, other key events arrived")
        #expect(HotkeySnapshot.describe(.otherKeyCode) == "the trigger flag came with another key code")
        #expect(HotkeySnapshot.describe(.otherModifiers(event: [.command, .option], system: [])) ==
                "trigger event had option+command set (system: none)")
    }
}
