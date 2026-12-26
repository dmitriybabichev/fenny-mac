import AVFoundation
import os
import FennyCore

/// Receives device-rate mono buffers from the capture consumer (never the realtime thread), resamples
/// them and accumulates 16 kHz samples behind a lock. The main actor reads `level` / `sampleCount` at
/// ~30 Hz and takes the samples once at stop(). One instance per recording; when the input device
/// changes mid-recording, `setInputFormat` flushes the old resampler into the samples and starts anew.
final class CaptureSink: @unchecked Sendable {
    struct State {
        var samples: [Float] = []
        var level: Float = 0
        var hitLimit = false
        var lastError: String?
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())
    /// The resampler is not thread-safe, and the consumer and the main thread (drain at stop) both
    /// use it. Never nested with `lock`.
    private let resamplerLock = NSLock()
    /// nil until the device's format is known; buffers appended before that are dropped.
    private var resampler: AudioResampler?
    private let maxSamples: Int

    /// A sink whose input format is set later (`setInputFormat`), once a device is bound.
    init(maxDuration: TimeInterval) {
        resampler = nil
        maxSamples = Int(maxDuration * FennyCore.AudioBuffer.sampleRate)
        lock.withLock { state in
            state.samples.reserveCapacity(min(maxSamples, Int(FennyCore.AudioBuffer.sampleRate) * 30))
        }
    }

    /// `carrying` seeds the sink with already-converted samples.
    init(inputFormat: AVAudioFormat, maxDuration: TimeInterval, carrying: [Float] = []) throws {
        resampler = try AudioResampler(inputFormat: inputFormat)
        maxSamples = Int(maxDuration * FennyCore.AudioBuffer.sampleRate)
        lock.withLock { state in
            state.samples.reserveCapacity(min(maxSamples, Int(FennyCore.AudioBuffer.sampleRate) * 30))
            state.samples.append(contentsOf: carrying.prefix(maxSamples))
        }
    }

    /// A sink that only holds already-converted samples (no live input). Cannot fail.
    static func holding(_ samples: [Float], maxDuration: TimeInterval) -> CaptureSink {
        // The target format is passthrough, so this initializer never throws.
        try! CaptureSink(inputFormat: AudioResampler.targetFormat, maxDuration: maxDuration, carrying: samples)
    }

    /// Switches to a new input format (another device, or the same one at a new rate). What the old
    /// resampler still holds is flushed into the samples first, so nothing recorded is lost.
    func setInputFormat(_ format: AVAudioFormat) throws {
        let next = try AudioResampler(inputFormat: format)
        let tail: [Float] = resamplerLock.withLock {
            let tail = resampler?.drain() ?? []
            resampler = next
            return tail
        }
        appendConverted(tail)
    }

    /// Called from the capture consumer (not the realtime thread). The buffer must be in the format
    /// last given to `setInputFormat` / `init(inputFormat:)`.
    func append(_ buffer: AVAudioPCMBuffer) {
        let converted: [Float]
        do {
            converted = try resamplerLock.withLock { try resampler?.convert(buffer) ?? [] }
        } catch {
            lock.withLock { $0.lastError = String(describing: error) }
            return
        }
        appendConverted(converted)
    }

    private func appendConverted(_ converted: [Float]) {
        guard !converted.isEmpty else { return }
        let level = AudioAnalysis.normalizedLevel(rms: AudioAnalysis.rms(converted))
        lock.withLock { state in
            state.level = level
            let room = maxSamples - state.samples.count
            if room <= 0 {
                state.hitLimit = true
                return
            }
            if converted.count > room {
                state.samples.append(contentsOf: converted[0..<room])
                state.hitLimit = true
            } else {
                state.samples.append(contentsOf: converted)
            }
        }
    }

    var level: Float { lock.withLock { $0.level } }
    /// The newest `count` samples (fewer at the start), for the indicator's spectrum bars.
    func recentSamples(_ count: Int) -> [Float] { lock.withLock { Array($0.samples.suffix(count)) } }
    var sampleCount: Int { lock.withLock { $0.samples.count } }
    /// A copy of everything collected so far; the sink keeps collecting. Copied under the lock (a fresh
    /// buffer), so the consumer's next append never has to copy the shared array itself.
    func snapshot() -> [Float] {
        lock.withLock { state in
            [Float](unsafeUninitializedCapacity: state.samples.count) { out, count in
                state.samples.withUnsafeBufferPointer { src in
                    if let base = src.baseAddress, let dst = out.baseAddress { dst.initialize(from: base, count: src.count) }
                }
                count = state.samples.count
            }
        }
    }
    var hitLimit: Bool { lock.withLock { $0.hitLimit } }
    var lastError: String? { lock.withLock { $0.lastError } }

    /// Flushes the resampler and hands over everything collected so far. The sink is empty afterwards.
    func drain() -> [Float] {
        let tail = resamplerLock.withLock { resampler?.drain() ?? [] }
        return lock.withLock { state in
            var out = state.samples
            if !tail.isEmpty {
                let room = maxSamples - out.count
                if room > 0 { out.append(contentsOf: tail.prefix(room)) }
            }
            state.samples = []
            state.level = 0
            return out
        }
    }
}
