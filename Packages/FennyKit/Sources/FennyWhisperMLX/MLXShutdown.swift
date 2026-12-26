import Foundation
import MLX

/// Quitting right after a transcription crashed Fenny (SIGABRT inside `-[NSApplication terminate:]`): MLX keeps a
/// Metal compute encoder open on its GPU stream, its C++ globals are destroyed by `exit()`, and Metal aborts on an
/// encoder released without `endEncoding` — the next launch then shows «Fenny quit unexpectedly».
/// Synchronizing the GPU stream before exit commits and closes that encoder, so the globals go quietly.
public enum MLXShutdown {
    /// Waits (at most `timeout` in all, so quitting never hangs) until MLX's GPU work is done and its encoder closed.
    /// Call once, at the very end of `applicationWillTerminate`, after dictation work was cancelled.
    ///
    /// First closes `GPUWorkGate`: no new load or window decode starts (decodes queued for windows prefetched
    /// during a recording would otherwise keep starting: the controller drops them through a main-actor task
    /// that cannot run while this blocks the main thread), and a decode already running stops at its next token.
    /// Then waits for that one body to end, then for the GPU stream. Returns false when the time ran out.
    @discardableResult
    public static func finishGPUWork(timeout: TimeInterval = 2) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        let idle = GPUWorkGate.shared.close(waitingUntil: deadline)
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            Stream.gpu.synchronize()
            done.signal()
        }
        let synced = done.wait(timeout: .now() + max(0.05, deadline.timeIntervalSinceNow)) == .success
        return idle && synced
    }
}
