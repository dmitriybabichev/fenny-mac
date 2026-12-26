import Foundation

/// Admits MLX work (a model load, a window decode) until the app quits, and lets the quit wait — bounded — for
/// the work already running. Closing is synchronous and thread-safe, so `applicationWillTerminate` can do it while
/// it blocks the main thread: decodes queued for windows prefetched during a recording (dropped through a task that
/// cannot run then) bail out on entry instead of starting GPU work that `exit()` would meet (`MLXShutdown`).
final class GPUWorkGate: @unchecked Sendable {
    static let shared = GPUWorkGate()

    private let condition = NSCondition()
    private var closing = false
    private var active = 0

    /// Before MLX work starts. False once the gate is closed: the work must not start.
    func enter() -> Bool {
        condition.lock()
        defer { condition.unlock() }
        guard !closing else { return false }
        active += 1
        return true
    }

    /// After work admitted by `enter()` ended.
    func leave() {
        condition.lock()
        active -= 1
        condition.broadcast()
        condition.unlock()
    }

    /// Checked between decoding steps: a decode running at quit stops early (its result is never used).
    var isClosing: Bool {
        condition.lock()
        defer { condition.unlock() }
        return closing
    }

    /// Closes the gate and waits until no admitted work runs, or until `deadline`. True when idle.
    @discardableResult
    func close(waitingUntil deadline: Date) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        closing = true
        while active > 0 {
            if !condition.wait(until: deadline) { return active == 0 }
        }
        return true
    }

    /// Runs `body` if the gate admits it; throws `CancellationError` once it is closed.
    func run<R>(_ body: () throws -> R) throws -> R {
        guard enter() else { throw CancellationError() }
        defer { leave() }
        return try body()
    }
}
