import Foundation

/// Tells a keyboard tap macOS silently stopped feeding from a quiet keyboard. The system counts every
/// key press and modifier change (`CGEventSource.counterForEventType`); a live session tap sees them too. When the system
/// counted `threshold` presses since the tap last saw one, the tap is dead: macOS invalidates a tap
/// when its permission is toggled off and on, and never revives it — fn "did nothing" until a restart.
/// Pure (no CoreGraphics), so it is unit-tested; `HotkeyMonitor.checkHealth()` feeds it.
struct TapLiveness: Sendable {
    /// Unseen events before the tap is declared dead. A handful: one stray event (a key posted below
    /// the session level) must not cause a rebuild; three fn presses (down + up each) or a word must.
    static let threshold: UInt32 = 6

    private var systemBaseline: UInt32?
    private var tapBaseline: UInt64 = 0
    private var unseen: UInt32 = 0

    /// Key events the system counted since the tap last delivered one (for the problem report).
    var unseenCount: UInt32 { unseen }

    /// True when the tap should be rebuilt. Call periodically with the current counters.
    mutating func evaluate(systemKeyDowns: UInt32, tapKeyDowns: UInt64, secureInput: Bool) -> Bool {
        defer {
            systemBaseline = systemKeyDowns
            tapBaseline = tapKeyDowns
        }
        // Secure input (password fields) hides key presses from every tap: not a dead tap.
        guard !secureInput, let base = systemBaseline else {
            unseen = 0
            return false
        }
        if tapKeyDowns != tapBaseline {
            unseen = 0
            return false
        }
        unseen &+= systemKeyDowns &- base
        return unseen >= Self.threshold
    }

    mutating func reset() {
        systemBaseline = nil
        tapBaseline = 0
        unseen = 0
    }
}
