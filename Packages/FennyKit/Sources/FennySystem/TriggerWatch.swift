import Foundation

/// Watches one physical press of a modifier trigger (fn, right ⌥, right ⌘): the system says the key is
/// down, did the tap deliver it, and did the decider take it as a press? If not, says why (for the log,
/// the problem report and the Settings indicator) and what to do. Pure (no CoreGraphics): fed by
/// `HotkeyMonitor` with what the tap delivered and, on the health tick, with the physical key state.
///
/// A tap can go deaf while the app runs: no press reaches the decider and nothing is logged. This type
/// makes such a press visible and, for a deaf tap, rebuilds the tap.
///
/// A «press window» runs from the last moment the trigger was known to be up (a tap event without its
/// flag, or a health tick that saw it up) to now. Everything the tap delivered inside it belongs to this
/// press. The watch fires at most once per window.
public struct TriggerWatch: Sendable {
    /// Why a physically held trigger was not a dictation press. No key codes, no characters: only
    /// whether the key code matched and which modifiers were set.
    public enum Finding: Sendable, Equatable {
        case accepted
        /// The tap delivered no modifier event carrying the trigger's flag. `tapDeliveredOther`: it did
        /// deliver other key events in the same window (the tap is alive).
        case notDelivered(tapDeliveredOther: Bool)
        /// The trigger's flag came with a key code other than the trigger's (a remap, another keyboard).
        case otherKeyCode
        /// The trigger event had other modifiers set (`event`), so it was a shortcut, not a press;
        /// `system` = the other modifiers the system reports as held right now.
        case otherModifiers(event: KeyModifiers, system: KeyModifiers)
        /// A clean trigger event arrived but the decider did not take it.
        case notAccepted
    }

    public enum Decision: Sendable, Equatable {
        case none
        /// Suspicious, but give the run loop a moment to deliver a queued tap event: evaluate again then.
        case recheck(at: TimeInterval)
        /// Secure input is on and nothing arrived: tell the user once (a rebuild cannot help).
        case secureInputNotice(Finding)
        /// The tap delivered nothing at all while the trigger was held alone: rebuild it.
        case rebuildTap(Finding)
        /// Not something a rebuild fixes (or a rebuild just happened): log and count only.
        case logOnly(Finding)
    }

    /// What the Settings indicator shows (no grace: it is a live view).
    public enum LiveStatus: Sendable, Equatable {
        /// The system does not report the key as down (not pressed, or the system never sees it).
        case notPressed
        case notDelivered
        case notDeliveredSecureInput
        case otherKeyCode
        /// Fenny got the key, but with these other modifiers set.
        case otherModifiers(KeyModifiers)
        case notAccepted
        case accepted
    }

    public struct Observation: Sendable, Equatable {
        public var now: TimeInterval
        /// Physical state of the trigger key (system, not the tap).
        public var triggerDown: Bool
        /// Modifier flags the system reports as held (`CGEventSource.flagsState`).
        public var systemModifiers: KeyModifiers
        public var deciderIdle: Bool
        public var dictationActive: Bool
        public var secureInput: Bool
        /// Some ordinary (non-modifier) key is physically down. On Apple keyboards arrow keys, Home/End,
        /// Page Up/Down, forward delete and the F-keys carry the fn flag while held, so «fn flag set» alone
        /// does not mean fn is held: with any such key down the trigger is not held alone.
        public var ordinaryKeyDown: Bool

        public init(now: TimeInterval, triggerDown: Bool, systemModifiers: KeyModifiers, deciderIdle: Bool,
                    dictationActive: Bool, secureInput: Bool, ordinaryKeyDown: Bool = false) {
            self.now = now
            self.triggerDown = triggerDown
            self.systemModifiers = systemModifiers
            self.deciderIdle = deciderIdle
            self.dictationActive = dictationActive
            self.secureInput = secureInput
            self.ordinaryKeyDown = ordinaryKeyDown
        }
    }

    public struct Miss: Sendable, Equatable {
        public var finding: Finding
        public var at: TimeInterval
    }

    /// How long a suspicious press must stay suspicious before acting: lets a tap event already queued
    /// on the main run loop arrive first. The health tick (1.5 s) plus this is the worst-case latency.
    static let grace: TimeInterval = 0.5
    /// A watchdog rebuild at most this often (a false alarm must not rebuild on every press).
    static let minRebuildInterval: TimeInterval = 10

    let trigger: HotkeyTrigger
    private var own: KeyModifiers { trigger.ownModifier }

    // Press window.
    private var sawAnyEvent = false
    private var ownFlagEvent: (keyCodeMatches: Bool, others: KeyModifiers)?
    private var recognised = false
    private var fired = false
    private var suspectSince: TimeInterval?

    private var lastRebuild: TimeInterval?
    public private(set) var missedPresses = 0
    public private(set) var lastMiss: Miss?
    /// Time of the last press the decider took (to tell whether misses are still happening).
    public private(set) var lastRecognisedAt: TimeInterval?

    init(trigger: HotkeyTrigger) {
        self.trigger = trigger
    }

    /// The tap was (re)built. A press already held now is not judged: its start was never seen.
    mutating func restart(triggerDown: Bool, at now: TimeInterval) {
        resetWindow()
        fired = triggerDown
    }

    /// An event the tap delivered (the user's, not one Fenny posted). Combos are not watched.
    mutating func note(_ input: KeyInput, at now: TimeInterval) {
        guard trigger.modifierKeyCode != nil else { return }
        if input.kind == .flagsChanged, !input.modifiers.contains(own) {
            // The trigger is up as far as the tap knows: a new window starts.
            resetWindow()
            return
        }
        sawAnyEvent = true
        if input.kind == .flagsChanged {
            ownFlagEvent = (input.keyCode == trigger.modifierKeyCode, input.modifiers.subtracting(own))
        }
    }

    /// The decider took a trigger event as a press (started, locked or stopped a session).
    mutating func notePressRecognized(at now: TimeInterval? = nil) {
        recognised = true
        if let now { lastRecognisedAt = now }
    }

    /// A physical sample (health tick or the Settings indicator).
    mutating func observe(triggerDown: Bool, at now: TimeInterval) {
        if !triggerDown {
            resetWindow()
            fired = false
        }
    }

    /// Why the current press (if the trigger is down) was or was not taken.
    func finding(systemModifiers: KeyModifiers) -> Finding {
        if recognised { return .accepted }
        guard let event = ownFlagEvent else { return .notDelivered(tapDeliveredOther: sawAnyEvent) }
        if !event.keyCodeMatches { return .otherKeyCode }
        if !event.others.isEmpty {
            return .otherModifiers(event: event.others, system: systemModifiers.subtracting(own))
        }
        return .notAccepted
    }

    func liveStatus(triggerDown: Bool, systemModifiers: KeyModifiers, secureInput: Bool) -> LiveStatus {
        guard trigger.modifierKeyCode != nil, triggerDown else { return .notPressed }
        switch finding(systemModifiers: systemModifiers) {
        case .accepted: return .accepted
        case .notDelivered: return secureInput ? .notDeliveredSecureInput : .notDelivered
        case .otherKeyCode: return .otherKeyCode
        case .otherModifiers(let event, _): return .otherModifiers(event)
        case .notAccepted: return .notAccepted
        }
    }

    mutating func evaluate(_ o: Observation) -> Decision {
        guard trigger.modifierKeyCode != nil else { return .none }
        observe(triggerDown: o.triggerDown, at: o.now)
        guard o.triggerDown, !fired else { return .none }
        if o.ordinaryKeyDown {
            // Not the trigger alone (a key carrying the fn flag, or a shortcut): this flag window is never
            // judged, even once the key is up (the flag can lag the key by a moment).
            fired = true
            suspectSince = nil
            return .none
        }
        let found = finding(systemModifiers: o.systemModifiers)
        guard found != .accepted, o.deciderIdle, !o.dictationActive else {
            suspectSince = nil
            return .none
        }
        guard let since = suspectSince else {
            suspectSince = o.now
            return .recheck(at: o.now + Self.grace)
        }
        guard o.now - since >= Self.grace else { return .recheck(at: since + Self.grace) }

        fired = true
        suspectSince = nil
        missedPresses += 1
        lastMiss = Miss(finding: found, at: o.now)
        let alone = o.systemModifiers.subtracting(own).isEmpty
        guard alone, case .notDelivered(let other) = found else { return .logOnly(found) }
        if o.secureInput { return .secureInputNotice(found) }
        guard !other else { return .logOnly(found) }
        if let last = lastRebuild, o.now - last < Self.minRebuildInterval { return .logOnly(found) }
        lastRebuild = o.now
        return .rebuildTap(found)
    }

    private mutating func resetWindow() {
        sawAnyEvent = false
        ownFlagEvent = nil
        recognised = false
        suspectSince = nil
    }
}

/// A modifier the system has reported as held for a long time, with no key going down or up for it
/// in what the tap delivered, is a phantom (a stuck key, another input device), not part of a chord.
/// The clean-press rule (Cmd+fn is a shortcut, not dictation) stays for every modifier that does not
/// meet this. Fed by the health tick (system flags) and by the tap (each flagsChanged).
struct PhantomModifiers: Sendable {
    /// Nobody holds Cmd for half a minute without touching another key and then means Cmd+fn.
    static let minimumHold: TimeInterval = 30
    static let candidates: KeyModifiers = [.shift, .control, .option, .command]
    private static let each: [KeyModifiers] = [.shift, .control, .option, .command]

    /// Left and right key of each modifier (a stuck modifier rides on every event's flags; only its own
    /// keys going down or up say anything about it).
    private static let keys: [UInt8: Set<UInt16>] = [
        KeyModifiers.shift.rawValue: [56, 60],
        KeyModifiers.control.rawValue: [59, 62],
        KeyModifiers.option.rawValue: [KeyCode.leftOption, KeyCode.rightOption],
        KeyModifiers.command.rawValue: [KeyCode.leftCommand, KeyCode.rightCommand],
    ]

    private var heldSince: [UInt8: TimeInterval] = [:]

    /// System flags on a tick: held → keep (or start) the clock; not held → forget.
    mutating func observe(system: KeyModifiers, at now: TimeInterval) {
        for m in Self.each {
            if system.contains(m) {
                if heldSince[m.rawValue] == nil { heldSince[m.rawValue] = now }
            } else {
                heldSince[m.rawValue] = nil
            }
        }
    }

    /// A flagsChanged from the tap: one of a modifier's own keys going down restarts its clock; a
    /// modifier absent from the flags is not held.
    mutating func note(eventModifiers: KeyModifiers, keyCode: UInt16, at now: TimeInterval) {
        for m in Self.each {
            if !eventModifiers.contains(m) {
                heldSince[m.rawValue] = nil
            } else if Self.keys[m.rawValue]?.contains(keyCode) == true {
                heldSince[m.rawValue] = now
            }
        }
    }

    func phantom(at now: TimeInterval) -> KeyModifiers {
        var out: KeyModifiers = []
        for m in Self.each {
            if let since = heldSince[m.rawValue], now - since >= Self.minimumHold { out.insert(m) }
        }
        return out
    }
}

/// At most `maxLines` lines per sliding `window`; the next allowed line says how many were held back.
struct LogThrottle: Sendable {
    enum Verdict: Equatable { case log(suppressed: Int), skip }
    let maxLines: Int
    let window: TimeInterval
    private var times: [TimeInterval] = []
    private var suppressed = 0

    init(maxLines: Int, window: TimeInterval) {
        self.maxLines = maxLines
        self.window = window
    }

    mutating func allow(at now: TimeInterval) -> Verdict {
        times.removeAll { now - $0 >= window }
        guard times.count < maxLines else {
            suppressed += 1
            return .skip
        }
        times.append(now)
        defer { suppressed = 0 }
        return .log(suppressed: suppressed)
    }
}

/// Secure input on/off as sampled by the health tick, with the log lines to write. Never which process
/// holds it (Fenny does not even ask). Rate-limited: a password manager flapping it cannot flood the log;
/// the latest state is logged once the budget allows, with the number of changes not logged.
struct SecureInputLog: Sendable {
    static let maxLinesPerWindow = 4
    private var throttle = LogThrottle(maxLines: maxLinesPerWindow, window: 600)
    private(set) var isOn = false
    private(set) var onSince: TimeInterval?
    private(set) var onCount = 0
    private var totalClosed: TimeInterval = 0
    private var lastOnDuration: TimeInterval = 0
    private var loggedOn = false
    private var unloggedChanges = 0

    mutating func observe(_ on: Bool, at now: TimeInterval) -> String? {
        if on != isOn {
            isOn = on
            if on {
                onSince = now
                onCount += 1
            } else if let since = onSince {
                lastOnDuration = now - since
                totalClosed += lastOnDuration
                onSince = nil
            }
            unloggedChanges += 1
        }
        guard isOn != loggedOn else { return nil }
        guard throttle.allow(at: now) != .skip else { return nil }
        loggedOn = isOn
        let hidden = unloggedChanges - 1
        unloggedChanges = 0
        let note = hidden > 0 ? " (\(hidden) changes not logged)" : ""
        return isOn ? "Hotkey: secure input on\(note)"
                    : "Hotkey: secure input off after \(Int(lastOnDuration.rounded())) s\(note)"
    }

    func totalOnSeconds(at now: TimeInterval) -> TimeInterval {
        totalClosed + (onSince.map { now - $0 } ?? 0)
    }
}

extension KeyModifiers {
    /// «shift+command», «none»: for logs and the problem report (modifier names only, never other keys).
    var names: String {
        var parts: [String] = []
        if contains(.shift) { parts.append("shift") }
        if contains(.control) { parts.append("control") }
        if contains(.option) { parts.append("option") }
        if contains(.command) { parts.append("command") }
        if contains(.fn) { parts.append("fn") }
        return parts.isEmpty ? "none" : parts.joined(separator: "+")
    }
}
