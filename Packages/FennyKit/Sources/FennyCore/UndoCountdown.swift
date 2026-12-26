import Foundation

/// How long the HUD's «Вернуть» stays offered after Esc, as a pausable countdown (paused while the
/// mouse is over the HUD). A plain value: the controller owns the expiry, the HUD draws `fraction`.
public struct UndoCountdown: Sendable, Equatable {
    /// The full offer length.
    public let duration: TimeInterval
    /// While running: when the offer expires. Nil while paused.
    public private(set) var deadline: Date?
    /// While paused: what was left when it paused. Nil while running.
    public private(set) var pausedRemaining: TimeInterval?

    public init(duration: TimeInterval, now: Date = Date()) {
        self.duration = max(0, duration)
        deadline = now.addingTimeInterval(self.duration)
    }

    public var isPaused: Bool { pausedRemaining != nil }

    /// Seconds left at `now` (0 once expired; frozen while paused).
    public func remaining(at now: Date = Date()) -> TimeInterval {
        if let pausedRemaining { return pausedRemaining }
        guard let deadline else { return 0 }
        return max(0, deadline.timeIntervalSince(now))
    }

    /// Share of the offer left at `now`, 1 → 0.
    public func fraction(at now: Date = Date()) -> Double {
        guard duration > 0 else { return 0 }
        return min(1, max(0, remaining(at: now) / duration))
    }

    public func isExpired(at now: Date = Date()) -> Bool { remaining(at: now) <= 0 }

    /// Freezes the countdown. No-op if already paused.
    public mutating func pause(at now: Date = Date()) {
        guard !isPaused else { return }
        pausedRemaining = remaining(at: now)
        deadline = nil
    }

    /// Continues from where it was paused. No-op while running.
    public mutating func resume(at now: Date = Date()) {
        guard let left = pausedRemaining else { return }
        pausedRemaining = nil
        deadline = now.addingTimeInterval(left)
    }
}
