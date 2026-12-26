import Foundation
import FennyCore

/// What the problem report says about the dictation key: counts, ages and states only. Never key codes
/// of ordinary keys, characters, app or window names (modifier names are fine). Taken when the report
/// is sent, saved or copied.
public struct HotkeySnapshot: Sendable, Equatable {
    public enum Verdict: Sendable, Equatable {
        /// No event tap (no permission yet, or it could not be created).
        case noTap
        /// The tap exists but is switched off.
        case tapOff
        /// Secure input is on now: no tap sees keys.
        case secureInput
        /// The system counted key events the tap never saw.
        case deaf
        /// A held trigger was not taken as a press, and no press was taken since.
        case missedPresses
        /// Nothing to judge: the trigger never came through since launch.
        case untested
        case ok
    }

    public struct Miss: Sendable, Equatable {
        public var finding: TriggerWatch.Finding
        public var secondsAgo: TimeInterval
        public init(finding: TriggerWatch.Finding, secondsAgo: TimeInterval) {
            self.finding = finding
            self.secondsAgo = secondsAgo
        }
    }

    public var tapExists = false
    public var tapEnabled = false
    public var secureInputNow = false
    public var secureInputOnFor: TimeInterval?
    public var secureInputOnCount = 0
    public var secureInputTotalSeconds: TimeInterval = 0
    public var decider = "idle"
    public var secondsRunning: TimeInterval?
    public var secondsSinceAnyEvent: TimeInterval?
    public var secondsSinceTriggerEvent: TimeInterval?
    /// The trigger key went down per the tap (its event, any modifiers).
    public var triggerDownCount = 0
    public var pressBeganCount = 0
    public var reenabledCount = 0
    public var rebuiltCount = 0
    public var lastRebuildReason: String?
    public var healthTicks = 0
    /// Key events the system counted since the tap last delivered one (0 when it is keeping up).
    public var unseenSystemKeyEvents: UInt32 = 0
    public var missedPressCount = 0
    public var missedSinceLastPress = false
    public var lastMiss: Miss?
    /// Trigger presses taken although a long-held (phantom) modifier was set.
    public var phantomAcceptedCount = 0
    public var systemModifiersNow: KeyModifiers = []
    public var phantomNow: KeyModifiers = []

    public init() {}

    public var verdict: Verdict {
        if !tapExists { return .noTap }
        if !tapEnabled { return .tapOff }
        if secureInputNow { return .secureInput }
        if unseenSystemKeyEvents >= TapLiveness.threshold { return .deaf }
        if missedSinceLastPress { return .missedPresses }
        if triggerDownCount == 0, pressBeganCount == 0 { return .untested }
        return .ok
    }

    /// Report lines (technical, English: read by support).
    public func reportItems() -> [DiagnosticsReport.Item] {
        func age(_ s: TimeInterval?) -> String { s.map { "\(Int($0.rounded())) s ago" } ?? "never" }
        let tap = !tapExists ? "none" : (tapEnabled ? "running, enabled" : "running, disabled")
        var secure = secureInputNow ? "on for \(Int((secureInputOnFor ?? 0).rounded())) s" : "off"
        secure += " (on \(secureInputOnCount) times since launch, \(Int(secureInputTotalSeconds.rounded())) s in total)"
        var missed = "\(missedPressCount)"
        if let m = lastMiss { missed += ", last \(Int(m.secondsAgo.rounded())) s ago: \(Self.describe(m.finding))" }
        var rebuilt = "\(reenabledCount) / \(rebuiltCount)"
        if let r = lastRebuildReason { rebuilt += " (last rebuild: \(r))" }
        return [
            .init("tap", tap),
            .init("running for", secondsRunning.map { "\(Int($0.rounded())) s" } ?? "—"),
            .init("decider", decider),
            .init("secure input now", secure),
            .init("last event from the tap", age(secondsSinceAnyEvent)),
            .init("last trigger key event from the tap", age(secondsSinceTriggerEvent)),
            .init("system key events the tap missed", "\(unseenSystemKeyEvents)"),
            .init("trigger downs / presses recognised", "\(triggerDownCount) / \(pressBeganCount)"),
            .init("held but not recognised", missed),
            .init("presses taken despite a long-held modifier", "\(phantomAcceptedCount)"),
            .init("modifiers held now (system)", systemModifiersNow.subtracting(.fn).names),
            .init("held for a long time with no key events", phantomNow.names),
            .init("re-enabled / rebuilt", rebuilt),
            .init("health checks", "\(healthTicks)"),
        ]
    }

    public static func describe(_ finding: TriggerWatch.Finding) -> String {
        switch finding {
        case .accepted: "accepted"
        case .notDelivered(let other):
            other ? "no trigger event from the tap, other key events arrived"
                  : "no trigger event from the tap, no other events either"
        case .otherKeyCode: "the trigger flag came with another key code"
        case .otherModifiers(let event, let system): "trigger event had \(event.names) set (system: \(system.names))"
        case .notAccepted: "a clean trigger event was not taken"
        }
    }
}
