import AVFoundation
import Foundation

/// One recording: moves frames from the bound unit's ring into the `CaptureSink` every few
/// milliseconds on a utility queue (never the realtime thread, never the main thread), across any
/// number of device changes. Memory only.
///
/// `consumerLock` makes "read the ring, convert, append" one step, so the engine's queue switching to a
/// new device (`attach`) and the main thread taking the samples (`finish`) never interleave with a
/// half-done pump: every frame of the old ring is converted in the old format before the new format
/// starts. Nobody holds it across a hardware call.
final class CaptureRecording: @unchecked Sendable {
    let sink: CaptureSink
    private let consumerLock = NSLock()
    // Guarded by consumerLock.
    private var ring: CaptureRing?
    private var scratch: AVAudioPCMBuffer?
    private var closed = false
    private var timer: DispatchSourceTimer?

    private static let pumpQueue = DispatchQueue(label: "app.fenny.capture.pump", qos: .userInitiated)
    private static let chunk: AVAudioFrameCount = 4_096

    init(maxDuration: TimeInterval, pumpInterval: TimeInterval = 0.01) {
        sink = CaptureSink(maxDuration: maxDuration)
        let timer = DispatchSource.makeTimerSource(queue: Self.pumpQueue)
        let ms = max(1, Int(pumpInterval * 1_000))
        timer.schedule(deadline: .now() + .milliseconds(ms), repeating: .milliseconds(ms), leeway: .milliseconds(max(1, ms / 4)))
        timer.setEventHandler { [weak self] in self?.pump() }
        self.timer = timer
        timer.resume()
    }

    deinit { timer?.cancel() }

    var isClosed: Bool { consumerLock.withLock { closed } }

    /// Switches to a newly bound unit: the old ring is pumped dry in its format first. False when the
    /// recording already ended (the caller then must not start the unit for it).
    @discardableResult
    func attach(ring newRing: CaptureRing, format: CaptureFormat) throws -> Bool {
        guard let mono = format.monoFormat else { throw AudioResampler.ResampleError.unsupportedFormat }
        return try consumerLock.withLock {
            guard !closed else { return false }
            pumpLocked()
            try sink.setInputFormat(mono)
            ring = newRing
            scratch = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: Self.chunk)
            return true
        }
    }

    /// Converts whatever the ring holds now.
    func pump() {
        consumerLock.withLock { if !closed { pumpLocked() } }
    }

    /// Ends the recording: the last frames are converted and everything collected is handed over.
    /// Nothing reaches the sink afterwards. Never touches the hardware.
    func finish() -> [Float] {
        consumerLock.withLock {
            if !closed { pumpLocked() }
            closed = true
            ring = nil
            scratch = nil
            timer?.cancel()
            timer = nil
        }
        return sink.drain()
    }

    private func pumpLocked() {
        guard let ring, let scratch, let dst = scratch.floatChannelData?[0] else { return }
        while true {
            let n = ring.read(into: dst, maxCount: Int(scratch.frameCapacity))
            guard n > 0 else { return }
            scratch.frameLength = AVAudioFrameCount(n)
            sink.append(scratch)
        }
    }
}
