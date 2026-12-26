import AVFoundation
import CoreAudio
import FennyCore

/// Fallback capture through AVAudioEngine — the path every release up to 0.2.12 used. Only for a
/// recording whose device the direct HAL unit could not configure or start (unusual hardware:
/// multichannel interfaces, virtual or aggregate devices…), so such a Mac can still dictate.
///
/// Known weaknesses, which is why it is not the normal path: the engine builds a default-device
/// aggregate and stalls while Bluetooth devices negotiate, and it drops the pinned device when it
/// reconfigures. Driven on the capture queue like the direct unit (never the main thread). When the
/// engine stops itself on a route change it simply stops delivering; the capture engine's stall
/// watchdog and device listeners then rebind it.
final class EngineInputUnit: CaptureUnit, @unchecked Sendable {
    enum EngineError: Error {
        case deviceSelection
        case formatNotUsable
    }

    let device: AudioDeviceID
    let deviceFormat: CaptureFormat
    let format: CaptureFormat
    let ring: CaptureRing
    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private var disposed = false

    init(device: AudioDeviceID, deviceFormat: CaptureFormat) throws {
        self.device = device
        self.deviceFormat = deviceFormat
        do {
            try engine.inputNode.auAudioUnit.setDeviceID(device)
        } catch {
            throw EngineError.deviceSelection
        }
        // Tap in the device's own format: with a pinned device the node's output format can still be
        // the system input's, and a tap in that format records nothing.
        let tapFormat = engine.inputNode.inputFormat(forBus: 0)
        let format = CaptureFormat(sampleRate: tapFormat.sampleRate, channels: Int(tapFormat.channelCount))
        guard format.isUsable else { throw EngineError.formatNotUsable }
        self.format = format
        let ring = CaptureRing(capacity: max(Int(format.sampleRate * 4), 65_536))
        self.ring = ring
        engine.inputNode.installTap(onBus: 0, bufferSize: 1_024, format: tapFormat, block: Self.tapBlock(for: ring))
        engine.prepare()
    }

    deinit { dispose() }

    /// Built outside any actor on purpose: the engine calls it on its own tap thread.
    /// Mixes the buffer down to mono (averaging) and hands it to the ring.
    static func tapBlock(for ring: CaptureRing) -> AVAudioNodeTapBlock {
        { @Sendable buffer, _ in
            let frames = Int(buffer.frameLength)
            guard frames > 0, let data = buffer.floatChannelData else { return }
            let channels = Int(buffer.format.channelCount)
            if channels == 1 {
                ring.write(data[0], count: frames)
                return
            }
            guard !buffer.format.isInterleaved else { return }
            var mono = [Float](repeating: 0, count: frames)
            let scale = 1 / Float(channels)
            for c in 0..<channels {
                let channel = data[c]
                for i in 0..<frames { mono[i] += channel[i] * scale }
            }
            mono.withUnsafeBufferPointer { ring.write($0.baseAddress!, count: frames) }
        }
    }

    func start() throws {
        try lock.withLock {
            guard !disposed else { throw EngineError.deviceSelection }
            try engine.start()
        }
    }

    func stop() {
        lock.withLock {
            guard !disposed else { return }
            engine.pause()
        }
    }

    func dispose() {
        lock.withLock {
            guard !disposed else { return }
            disposed = true
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
    }
}

/// A loggable code for a capture error: the failing step and OSStatus for the direct unit.
enum CaptureErrorCode {
    static func code(for error: any Error) -> String {
        switch error {
        case HALInputUnit.UnitError.status(let step, let status): "hal.\(step.replacingOccurrences(of: " ", with: "-")).\(status)"
        case HALInputUnit.UnitError.formatMismatch: "hal.formatMismatch"
        case HALInputUnit.UnitError.componentMissing: "hal.componentMissing"
        case EngineInputUnit.EngineError.deviceSelection: "engine.deviceSelection"
        case EngineInputUnit.EngineError.formatNotUsable: "engine.formatNotUsable"
        default: ErrorCode.code(for: error)
        }
    }
}
