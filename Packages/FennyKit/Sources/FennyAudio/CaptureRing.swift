import Foundation
import os

/// Mono Float32 frames handed from the realtime input callback to the consumer that resamples them.
///
/// Preallocated once; `write` never allocates. The lock is held only for one bounded memcpy on either
/// side (one callback's frames, or at most `read`'s `maxCount` frames), and nobody holds it for anything
/// else — the main thread only reads through the same bounded `read` when a recording stops. When the
/// consumer falls behind by more than the capacity, the newest frames are dropped and counted.
final class CaptureRing: @unchecked Sendable {
    struct Counters {
        var readIndex = 0
        var writeIndex = 0
        /// Every frame ever written (for the stall watchdog); not reset by `reset()`.
        var totalWritten = 0
        var dropped = 0
        var renderErrors = 0
    }

    let capacity: Int
    private let storage: UnsafeMutablePointer<Float>
    private let lock = OSAllocatedUnfairLock(initialState: Counters())

    init(capacity: Int) {
        precondition(capacity > 0)
        self.capacity = capacity
        storage = .allocate(capacity: capacity)
        storage.initialize(repeating: 0, count: capacity)
    }

    deinit { storage.deallocate() }

    /// Realtime side: appends `count` frames, dropping what doesn't fit.
    func write(_ source: UnsafePointer<Float>, count: Int) {
        guard count > 0 else { return }
        lock.withLockUnchecked { c in
            let free = capacity - (c.writeIndex - c.readIndex)
            let n = min(count, free)
            if n < count { c.dropped += count - n }
            guard n > 0 else { return }
            let start = c.writeIndex % capacity
            let first = min(n, capacity - start)
            (storage + start).update(from: source, count: first)
            if first < n { storage.update(from: source + first, count: n - first) }
            c.writeIndex += n
            c.totalWritten += n
        }
    }

    /// Consumer side: moves up to `maxCount` frames into `destination`; returns how many.
    func read(into destination: UnsafeMutablePointer<Float>, maxCount: Int) -> Int {
        lock.withLockUnchecked { c in
            let n = min(maxCount, c.writeIndex - c.readIndex)
            guard n > 0 else { return 0 }
            let start = c.readIndex % capacity
            let first = min(n, capacity - start)
            destination.update(from: storage + start, count: first)
            if first < n { (destination + first).update(from: storage, count: n - first) }
            c.readIndex += n
            return n
        }
    }

    /// Realtime side: the unit could not render a callback's frames.
    func noteRenderError() { lock.withLock { $0.renderErrors += 1 } }
    /// Realtime side: a callback asked for more frames than the preallocated buffers hold.
    func noteDropped(_ count: Int) { lock.withLock { $0.dropped += count } }

    /// Forgets unread frames (a warm unit reused for the next recording). Call while the unit is stopped.
    func reset() { lock.withLock { $0.readIndex = $0.writeIndex } }

    var counters: Counters { lock.withLock { $0 } }
}
