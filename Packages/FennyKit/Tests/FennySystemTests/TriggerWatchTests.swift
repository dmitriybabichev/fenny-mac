import Testing
@testable import FennySystem

// The trigger is physically down (per the system) but no press was recognised: why, and what to do. The
// system saw fn and the tap was alive, but the decider never got a press. These cases pin down how the
// watch explains and handles such a press.

private func fnDown(_ extra: KeyModifiers = [], keyCode: UInt16 = KeyCode.fn) -> KeyInput {
    KeyInput(.flagsChanged, keyCode: keyCode, modifiers: KeyModifiers.fn.union(extra))
}
private func fnUp() -> KeyInput { KeyInput(.flagsChanged, keyCode: KeyCode.fn, modifiers: []) }
private let letterA: UInt16 = 0

private func obs(_ now: Double, down: Bool = true, system: KeyModifiers = .fn, idle: Bool = true,
                 dictating: Bool = false, secure: Bool = false, ordinaryKey: Bool = false) -> TriggerWatch.Observation {
    TriggerWatch.Observation(now: now, triggerDown: down, systemModifiers: system, deciderIdle: idle,
                             dictationActive: dictating, secureInput: secure, ordinaryKeyDown: ordinaryKey)
}

@Suite struct TriggerWatchFindingTests {
    struct Row: Sendable, CustomTestStringConvertible {
        let name: String
        let events: [KeyInput]
        let recognised: Bool
        let system: KeyModifiers
        let expected: TriggerWatch.Finding
        var testDescription: String { name }
    }

    static let rows: [Row] = [
        Row(name: "nothing from the tap", events: [], recognised: false, system: .fn,
            expected: .notDelivered(tapDeliveredOther: false)),
        Row(name: "only other keys from the tap", events: [KeyInput(.keyDown, keyCode: letterA)], recognised: false,
            system: .fn, expected: .notDelivered(tapDeliveredOther: true)),
        Row(name: "fn flag with another key code", events: [fnDown(keyCode: 179)], recognised: false, system: .fn,
            expected: .otherKeyCode),
        Row(name: "fn event with shift set, system agrees", events: [fnDown(.shift)], recognised: false,
            system: [.fn, .shift], expected: .otherModifiers(event: .shift, system: .shift)),
        Row(name: "fn event with command set, system clean", events: [fnDown(.command)], recognised: false,
            system: .fn, expected: .otherModifiers(event: .command, system: [])),
        Row(name: "clean fn event, not taken", events: [fnDown()], recognised: false, system: .fn,
            expected: .notAccepted),
        Row(name: "recognised press", events: [fnDown()], recognised: true, system: .fn, expected: .accepted),
    ]

    @Test(arguments: rows) func findings(_ row: Row) {
        var w = TriggerWatch(trigger: .fn)
        w.restart(triggerDown: false, at: 0)
        for e in row.events { w.note(e, at: 1) }
        if row.recognised { w.notePressRecognized() }
        #expect(w.finding(systemModifiers: row.system) == row.expected)
    }

    @Test func releaseFromTheTapStartsANewWindow() {
        var w = TriggerWatch(trigger: .fn)
        w.restart(triggerDown: false, at: 0)
        w.note(fnDown(), at: 1)
        w.notePressRecognized()
        w.note(fnUp(), at: 2)
        // Next press: the tap delivered nothing this time.
        #expect(w.finding(systemModifiers: .fn) == .notDelivered(tapDeliveredOther: false))
    }

    @Test func physicalReleaseStartsANewWindow() {
        var w = TriggerWatch(trigger: .fn)
        w.restart(triggerDown: false, at: 0)
        w.note(fnDown(), at: 1)
        w.notePressRecognized()
        w.observe(triggerDown: false, at: 2)
        #expect(w.finding(systemModifiers: .fn) == .notDelivered(tapDeliveredOther: false))
    }

    /// Right Option: the left twin sets the same flag but has another key code; the physical check is per
    /// key (the monitor reads the key state), and the event's key code decides.
    @Test func rightOptionLeftTwinIsAnotherKeyCode() {
        var w = TriggerWatch(trigger: .rightOption)
        w.restart(triggerDown: false, at: 0)
        w.note(KeyInput(.flagsChanged, keyCode: KeyCode.leftOption, modifiers: .option), at: 1)
        #expect(w.finding(systemModifiers: .option) == .otherKeyCode)
    }
}

@Suite struct TriggerWatchDecisionTests {
    struct Row: Sendable, CustomTestStringConvertible {
        let name: String
        let events: [KeyInput]
        let first: TriggerWatch.Observation
        let second: TriggerWatch.Observation
        let expected: TriggerWatch.Decision
        var testDescription: String { name }
    }

    static let rows: [Row] = [
        Row(name: "deaf tap, clean hold → rebuild", events: [],
            first: obs(10), second: obs(10.6), expected: .rebuildTap(.notDelivered(tapDeliveredOther: false))),
        Row(name: "secure input → notice, no rebuild", events: [],
            first: obs(10, secure: true), second: obs(10.6, secure: true),
            expected: .secureInputNotice(.notDelivered(tapDeliveredOther: false))),
        Row(name: "tap alive but no fn event → log only", events: [KeyInput(.keyDown, keyCode: letterA)],
            first: obs(10), second: obs(10.6), expected: .logOnly(.notDelivered(tapDeliveredOther: true))),
        Row(name: "phantom shift in the event → log only", events: [fnDown(.shift)],
            first: obs(10, system: [.fn, .shift]), second: obs(10.6, system: [.fn, .shift]),
            expected: .logOnly(.otherModifiers(event: .shift, system: .shift))),
        Row(name: "other key code → log only", events: [fnDown(keyCode: 179)],
            first: obs(10), second: obs(10.6), expected: .logOnly(.otherKeyCode)),
        Row(name: "deaf tap while Command is held → log only", events: [],
            first: obs(10, system: [.fn, .command]), second: obs(10.6, system: [.fn, .command]),
            expected: .logOnly(.notDelivered(tapDeliveredOther: false))),
        Row(name: "recognised press → nothing", events: [fnDown()],
            first: obs(10, idle: false), second: obs(10.6, idle: false), expected: .none),
        Row(name: "decider busy → nothing", events: [],
            first: obs(10, idle: false), second: obs(10.6, idle: false), expected: .none),
        Row(name: "dictation running → nothing", events: [],
            first: obs(10, dictating: true), second: obs(10.6, dictating: true), expected: .none),
        Row(name: "key not down → nothing", events: [],
            first: obs(10, down: false, system: []), second: obs(10.6, down: false, system: []), expected: .none),
        Row(name: "still inside the grace → wait", events: [],
            first: obs(10), second: obs(10.2), expected: .recheck(at: 10 + TriggerWatch.grace)),
    ]

    @Test(arguments: rows) func decisions(_ row: Row) {
        var w = TriggerWatch(trigger: .fn)
        w.restart(triggerDown: false, at: 0)
        for e in row.events {
            w.note(e, at: 9)
            if row.name.hasPrefix("recognised") { w.notePressRecognized() }
        }
        let first = w.evaluate(row.first)
        if row.first.triggerDown, row.first.deciderIdle, !row.first.dictationActive {
            #expect(first == .recheck(at: row.first.now + TriggerWatch.grace))
        } else {
            #expect(first == .none)
        }
        #expect(w.evaluate(row.second) == row.expected)
    }

    /// Arrow keys, Home/End, Page Up/Down, forward delete and the F-keys carry the fn flag on Apple
    /// keyboards while held. With an ordinary key down the trigger is not «held alone»: nothing is judged,
    /// nothing counted, in any mode (secure input included), for the rest of that flag window.
    struct OrdinaryKeyRow: Sendable, CustomTestStringConvertible {
        let name: String
        let events: [KeyInput]
        let secure: Bool
        var testDescription: String { name }
    }

    static let ordinaryKeyRows: [OrdinaryKeyRow] = [
        OrdinaryKeyRow(name: "fn flag + arrow held, tap deaf", events: [], secure: false),
        OrdinaryKeyRow(name: "fn flag + arrow held, secure input", events: [], secure: true),
        OrdinaryKeyRow(name: "fn flag + arrow held, tap delivered the arrow",
                       events: [KeyInput(.keyDown, keyCode: 123, modifiers: .fn)], secure: false),
        OrdinaryKeyRow(name: "fn flag + arrow held, secure input, tap delivered the arrow",
                       events: [KeyInput(.keyDown, keyCode: 123, modifiers: .fn)], secure: true),
    ]

    @Test(arguments: ordinaryKeyRows) func ordinaryKeyDownMeansNotAlone(_ row: OrdinaryKeyRow) {
        var w = TriggerWatch(trigger: .fn)
        w.restart(triggerDown: false, at: 0)
        for e in row.events { w.note(e, at: 9) }
        for t in stride(from: 10.0, through: 20.0, by: 0.5) {
            #expect(w.evaluate(obs(t, secure: row.secure, ordinaryKey: true)) == .none)
        }
        #expect(w.missedPresses == 0)
        #expect(w.lastMiss == nil)
    }

    /// The flag may outlive the arrow key by a tick: the window that had an ordinary key in it is not judged
    /// once the key is up; a real press after the flag drops is judged as usual.
    @Test func flagWindowWithAnOrdinaryKeyStaysUnjudged() {
        var w = TriggerWatch(trigger: .fn)
        w.restart(triggerDown: false, at: 0)
        #expect(w.evaluate(obs(10, ordinaryKey: true)) == .none)
        #expect(w.evaluate(obs(10.6)) == .none)
        #expect(w.evaluate(obs(12)) == .none)
        #expect(w.missedPresses == 0)
        _ = w.evaluate(obs(13, down: false, system: []))
        _ = w.evaluate(obs(14))
        #expect(w.evaluate(obs(14.6)) == .rebuildTap(.notDelivered(tapDeliveredOther: false)))
        #expect(w.missedPresses == 1)
    }

    @Test func firesOncePerPhysicalPress() {
        var w = TriggerWatch(trigger: .fn)
        w.restart(triggerDown: false, at: 0)
        _ = w.evaluate(obs(10))
        #expect(w.evaluate(obs(10.6)) == .rebuildTap(.notDelivered(tapDeliveredOther: false)))
        #expect(w.evaluate(obs(12)) == .none)
        #expect(w.evaluate(obs(14)) == .none)
        #expect(w.missedPresses == 1)
        // Released and pressed again, long after: a new press, may fire again.
        _ = w.evaluate(obs(30, down: false, system: []))
        _ = w.evaluate(obs(31))
        #expect(w.evaluate(obs(31.6)) == .rebuildTap(.notDelivered(tapDeliveredOther: false)))
        #expect(w.missedPresses == 2)
    }

    @Test func rebuildsAreSpacedOut() {
        var w = TriggerWatch(trigger: .fn)
        w.restart(triggerDown: false, at: 0)
        _ = w.evaluate(obs(10))
        #expect(w.evaluate(obs(10.6)) == .rebuildTap(.notDelivered(tapDeliveredOther: false)))
        _ = w.evaluate(obs(11, down: false, system: []))
        _ = w.evaluate(obs(12))
        #expect(w.evaluate(obs(12.6)) == .logOnly(.notDelivered(tapDeliveredOther: false)))
    }

    /// A press already held when the tap is (re)built is not judged: its start was never seen.
    @Test func pressHeldAcrossARebuildIsNotJudgedAgain() {
        var w = TriggerWatch(trigger: .fn)
        w.restart(triggerDown: true, at: 0)
        #expect(w.evaluate(obs(1)) == .none)
        #expect(w.evaluate(obs(2)) == .none)
    }

    @Test func lastMissIsKept() {
        var w = TriggerWatch(trigger: .fn)
        w.restart(triggerDown: false, at: 0)
        w.note(fnDown(.shift), at: 9)
        _ = w.evaluate(obs(10, system: [.fn, .shift]))
        _ = w.evaluate(obs(10.6, system: [.fn, .shift]))
        #expect(w.lastMiss?.finding == .otherModifiers(event: .shift, system: .shift))
        #expect(w.lastMiss?.at == 10.6)
    }
}

@Suite struct TriggerWatchLiveStatusTests {
    @Test func statuses() {
        var w = TriggerWatch(trigger: .fn)
        w.restart(triggerDown: false, at: 0)
        #expect(w.liveStatus(triggerDown: false, systemModifiers: [], secureInput: false) == .notPressed)
        #expect(w.liveStatus(triggerDown: true, systemModifiers: .fn, secureInput: false) == .notDelivered)
        #expect(w.liveStatus(triggerDown: true, systemModifiers: .fn, secureInput: true) == .notDeliveredSecureInput)
        w.note(fnDown(.shift), at: 1)
        #expect(w.liveStatus(triggerDown: true, systemModifiers: [.fn, .shift], secureInput: false)
                == .otherModifiers(.shift))
        w.notePressRecognized()
        #expect(w.liveStatus(triggerDown: true, systemModifiers: [.fn, .shift], secureInput: false) == .accepted)
    }

    @Test func otherKeyCodeStatus() {
        var w = TriggerWatch(trigger: .fn)
        w.restart(triggerDown: false, at: 0)
        w.note(fnDown(keyCode: 179), at: 1)
        #expect(w.liveStatus(triggerDown: true, systemModifiers: .fn, secureInput: false) == .otherKeyCode)
    }
}
