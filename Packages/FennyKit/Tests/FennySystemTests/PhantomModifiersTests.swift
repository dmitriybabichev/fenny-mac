import Testing
@testable import FennySystem

// A modifier the system reports as held for a long time with no key going down or up for it (another
// input device, a stuck key) is not a chord: fn must still start a dictation. A real Cmd+fn is.


@Suite struct PhantomModifiersTests {
    struct Row: Sendable, CustomTestStringConvertible {
        let name: String
        /// (time, system flags) samples from the health tick.
        let samples: [(Double, KeyModifiers)]
        /// (time, key code, flags) of a flagsChanged event the tap delivered.
        let events: [(Double, UInt16, KeyModifiers)]
        let at: Double
        let expected: KeyModifiers
        var testDescription: String { name }
    }

    static let hold = PhantomModifiers.minimumHold

    static let rows: [Row] = [
        Row(name: "shift held all along, no key events → phantom",
            samples: [(0, .shift), (10, .shift), (20, .shift), (hold, .shift)], events: [], at: hold, expected: .shift),
        Row(name: "not long enough", samples: [(0, .shift), (hold - 1, .shift)], events: [], at: hold - 1, expected: []),
        Row(name: "released in between", samples: [(0, .shift), (10, []), (11, .shift), (hold, .shift)], events: [],
            at: hold, expected: []),
        Row(name: "a real press resets the clock",
            samples: [(0, .command), (hold, .command)], events: [(hold - 5, 55, []), (hold - 4, 55, .command)],
            at: hold, expected: []),
        Row(name: "fn itself is never a phantom", samples: [(0, .fn), (hold, .fn)], events: [], at: hold, expected: []),
        Row(name: "two at once", samples: [(0, [.shift, .control]), (hold, [.shift, .control])], events: [],
            at: hold, expected: [.shift, .control]),
        Row(name: "phantom that came in through the tap",
            samples: [(1, .option), (hold + 1, .option)], events: [(0.5, 58, .option)], at: hold + 1, expected: .option),
        /// A stuck flag rides on every event (here fn going down and up): those say nothing about Shift.
        Row(name: "stuck flag on other keys' events stays a phantom",
            samples: [(0, .shift), (hold, [.shift, .fn])], events: [(hold - 2, 63, [.shift, .fn]), (hold - 1, 63, .shift)],
            at: hold, expected: .shift),
    ]

    @Test(arguments: rows) func phantoms(_ row: Row) {
        var p = PhantomModifiers()
        var merged: [(Double, UInt16?, KeyModifiers)] =
            row.samples.map { ($0.0, nil, $0.1) } + row.events.map { ($0.0, $0.1, $0.2) }
        merged.sort { $0.0 < $1.0 }
        for (t, keyCode, m) in merged {
            if let keyCode { p.note(eventModifiers: m, keyCode: keyCode, at: t) } else { p.observe(system: m, at: t) }
        }
        #expect(p.phantom(at: row.at) == row.expected)
    }
}

@Suite struct LogThrottleTests {
    @Test func allowsABurstThenHoldsBack() {
        var t = LogThrottle(maxLines: 3, window: 600)
        #expect(t.allow(at: 0) == .log(suppressed: 0))
        #expect(t.allow(at: 1) == .log(suppressed: 0))
        #expect(t.allow(at: 2) == .log(suppressed: 0))
        #expect(t.allow(at: 3) == .skip)
        #expect(t.allow(at: 4) == .skip)
        // The window moves on: the next line says how many were held back.
        #expect(t.allow(at: 601) == .log(suppressed: 2))
    }
}

@Suite struct SecureInputLogTests {
    @Test func onAndOffAreLoggedWithTheDuration() {
        var s = SecureInputLog()
        #expect(s.observe(false, at: 0) == nil)
        #expect(s.observe(true, at: 10) == "Hotkey: secure input on")
        #expect(s.observe(true, at: 20) == nil)
        #expect(s.observe(false, at: 52) == "Hotkey: secure input off after 42 s")
        #expect(s.onCount == 1)
        #expect(s.totalOnSeconds(at: 60) == 42)
    }

    /// Flapping (a password manager polling a field) cannot flood the log; the state still ends up logged.
    @Test func flappingIsRateLimited() {
        var s = SecureInputLog()
        var lines: [String] = []
        var t = 0.0
        for i in 0..<200 {
            if let line = s.observe(i % 2 == 0, at: t) { lines.append(line) }
            t += 1.5
        }
        #expect(lines.count <= SecureInputLog.maxLinesPerWindow + 1)
        #expect(s.onCount == 100)
        // Steady again (on) after the window: logged, with the count of changes not logged.
        var last: String?
        for _ in 0..<500 {
            if let line = s.observe(true, at: t) { last = line }
            t += 1.5
        }
        #expect(last?.hasPrefix("Hotkey: secure input on") == true)
        #expect(last?.contains("not logged") == true)
    }

    @Test func startsOnAtLaunchIsLogged() {
        var s = SecureInputLog()
        #expect(s.observe(true, at: 0) == "Hotkey: secure input on")
        #expect(s.isOn)
        #expect(s.onSince == 0)
    }
}
