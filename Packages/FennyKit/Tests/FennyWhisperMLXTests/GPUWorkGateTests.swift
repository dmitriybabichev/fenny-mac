import Foundation
import Testing
@testable import FennyWhisperMLX

// Quitting during a long recording: windows decoded while recording were dropped through a main-actor Task that
// cannot run while `applicationWillTerminate` blocks the main thread, so queued window decodes kept starting
// GPU work after MLXShutdown's wait — and exit() with GPU work running aborts in MLX's destructors. The gate
// closes synchronously at quit: nothing new starts, and the wait covers the one body already running.

@Suite struct GPUWorkGateTests {
    @Test func openGateAdmitsWork() {
        let gate = GPUWorkGate()
        #expect(gate.enter())
        gate.leave()
        #expect(!gate.isClosing)
    }

    @Test func closedGateRefusesNewWork() {
        let gate = GPUWorkGate()
        #expect(gate.close(waitingUntil: Date()))
        #expect(gate.isClosing)
        #expect(!gate.enter())
    }

    @Test func closeWaitsForTheBodyAlreadyRunning() {
        let gate = GPUWorkGate()
        #expect(gate.enter())
        let left = Date().addingTimeInterval(0.2)
        Thread.detachNewThread {
            Thread.sleep(until: left)
            gate.leave()
        }
        let start = Date()
        #expect(gate.close(waitingUntil: start.addingTimeInterval(5)))
        #expect(Date().timeIntervalSince(start) >= 0.15)
        #expect(Date().timeIntervalSince(start) < 4)
    }

    /// Quitting never hangs: a body that does not finish in time is left behind at the deadline.
    @Test func closeGivesUpAtTheDeadline() {
        let gate = GPUWorkGate()
        #expect(gate.enter())
        let start = Date()
        #expect(!gate.close(waitingUntil: start.addingTimeInterval(0.1)))
        #expect(Date().timeIntervalSince(start) < 1)
        #expect(gate.isClosing)
    }

    /// Work queued before the close but not yet started never starts (the decoder's queue checks on entry).
    @Test func queuedWorkDoesNotStartAfterTheClose() async {
        let gate = GPUWorkGate()
        let queue = DispatchQueue(label: "test.serial")
        let blocker = DispatchSemaphore(value: 0)
        queue.async { blocker.wait() }
        let ran = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            queue.async {
                guard gate.enter() else { continuation.resume(returning: false); return }
                gate.leave()
                continuation.resume(returning: true)
            }
            _ = gate.close(waitingUntil: Date())
            blocker.signal()
        }
        #expect(!ran)
    }
}
