import AVFoundation
import Testing
import FennyCore
@testable import FennyAudio

/// Builds a PCM buffer of any common format filled by `value(channel, frame)` in -1...1.
private func makeBuffer(_ format: AVAudioFormat, frames: Int, value: (Int, Int) -> Float) -> AVAudioPCMBuffer {
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
    buffer.frameLength = AVAudioFrameCount(frames)
    let channels = Int(format.channelCount)
    switch format.commonFormat {
    case .pcmFormatFloat32:
        if format.isInterleaved {
            let data = buffer.floatChannelData![0]
            for f in 0..<frames { for c in 0..<channels { data[f * channels + c] = value(c, f) } }
        } else {
            for c in 0..<channels { for f in 0..<frames { buffer.floatChannelData![c][f] = value(c, f) } }
        }
    case .pcmFormatInt16:
        let data = buffer.int16ChannelData![0]
        if format.isInterleaved {
            for f in 0..<frames { for c in 0..<channels { data[f * channels + c] = Int16(value(c, f) * 32_767) } }
        } else {
            for c in 0..<channels { for f in 0..<frames { buffer.int16ChannelData![c][f] = Int16(value(c, f) * 32_767) } }
        }
    default:
        fatalError("unsupported test format")
    }
    return buffer
}

private func sineValue(frequency: Double, sampleRate: Double, amplitude: Float = 0.5) -> (Int, Int) -> Float {
    { _, frame in amplitude * Float(sin(2 * .pi * frequency * Double(frame) / sampleRate)) }
}

/// Zero-crossing frequency estimate on the central part of the signal (avoids converter edge ramps).
private func estimateFrequency(_ samples: [Float], sampleRate: Double) -> Double {
    let lo = samples.count / 4, hi = samples.count * 3 / 4
    var crossings = 0
    for i in (lo + 1)..<hi where (samples[i - 1] < 0) != (samples[i] < 0) { crossings += 1 }
    let seconds = Double(hi - lo) / sampleRate
    return Double(crossings) / 2 / seconds
}

@Suite struct AudioResamplerTests {
    @Test func passthroughForTargetFormat() throws {
        let resampler = try AudioResampler(inputFormat: AudioResampler.targetFormat)
        let input = makeBuffer(AudioResampler.targetFormat, frames: 1_000, value: sineValue(frequency: 440, sampleRate: 16_000))
        let out = try resampler.convert(input)
        #expect(out.count == 1_000)
        #expect(out == Array(UnsafeBufferPointer(start: input.floatChannelData![0], count: 1_000)))
        #expect(resampler.drain().isEmpty)
    }

    @Test func stereo48kStreamedInChunks() throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let resampler = try AudioResampler(inputFormat: format)
        var out: [Float] = []
        let chunk = 4_800 // 100 ms
        for i in 0..<10 {
            let buffer = makeBuffer(format, frames: chunk) { _, frame in
                0.5 * Float(sin(2 * .pi * 440 * Double(i * chunk + frame) / 48_000))
            }
            out += try resampler.convert(buffer)
        }
        out += resampler.drain()
        #expect(abs(out.count - 16_000) <= 64, "got \(out.count) samples for 1 s")
        let freq = estimateFrequency(out, sampleRate: 16_000)
        #expect(abs(freq - 440) < 5, "frequency \(freq)")
        let rms = AudioAnalysis.rms(out)
        #expect(abs(rms - 0.5 * 0.7071) < 0.03, "stereo downmix should keep level, got \(rms)")
    }

    @Test func int16Interleaved44k() throws {
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 44_100, channels: 1, interleaved: true)!
        let resampler = try AudioResampler(inputFormat: format)
        let input = makeBuffer(format, frames: 22_050, value: sineValue(frequency: 1_000, sampleRate: 44_100))
        var out = try resampler.convert(input)
        out += resampler.drain()
        #expect(abs(out.count - 8_000) <= 64, "got \(out.count)")
        #expect(abs(estimateFrequency(out, sampleRate: 16_000) - 1_000) < 10)
        #expect(out.max()! > 0.45 && out.max()! < 0.55)
    }

    @Test func bluetooth24kMono() throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!
        let resampler = try AudioResampler(inputFormat: format)
        var out: [Float] = []
        for _ in 0..<5 {
            out += try resampler.convert(makeBuffer(format, frames: 2_400, value: sineValue(frequency: 200, sampleRate: 24_000)))
        }
        out += resampler.drain()
        #expect(abs(out.count - 8_000) <= 64)
    }

    @Test func upsamplingFrom8k() throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 8_000, channels: 1)!
        let resampler = try AudioResampler(inputFormat: format)
        var out = try resampler.convert(makeBuffer(format, frames: 4_000, value: sineValue(frequency: 300, sampleRate: 8_000)))
        out += resampler.drain()
        #expect(abs(out.count - 8_000) <= 64)
        #expect(abs(estimateFrequency(out, sampleRate: 16_000) - 300) < 5)
    }

    @Test func emptyBufferYieldsNothing() throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let resampler = try AudioResampler(inputFormat: format)
        let empty = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16)!
        #expect(try resampler.convert(empty).isEmpty)
    }
}

@Suite struct CaptureSinkTests {
    @Test func accumulatesLevelAndRespectsLimit() throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let sink = try CaptureSink(inputFormat: format, maxDuration: 0.5) // 8000 samples max
        let loud = makeBuffer(format, frames: 4_800, value: sineValue(frequency: 440, sampleRate: 48_000, amplitude: 0.9))
        sink.append(loud)
        #expect(sink.level > 0.8)
        #expect(!sink.hitLimit)
        for _ in 0..<6 { sink.append(loud) }
        #expect(sink.hitLimit)
        #expect(sink.sampleCount == 8_000)
        let drained = sink.drain()
        #expect(drained.count == 8_000)
        #expect(sink.sampleCount == 0)
        #expect(sink.lastError == nil)
    }

    @Test func carriesSamplesAcrossFormatChange() throws {
        let a = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let b = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
        let first = try CaptureSink(inputFormat: a, maxDuration: 10)
        first.append(makeBuffer(a, frames: 4_800, value: sineValue(frequency: 440, sampleRate: 48_000)))
        let carried = first.drain()
        let second = try CaptureSink(inputFormat: b, maxDuration: 10, carrying: carried)
        second.append(makeBuffer(b, frames: 1_600, value: sineValue(frequency: 440, sampleRate: 16_000)))
        #expect(second.sampleCount == carried.count + 1_600)
        let holder = CaptureSink.holding([1, 2, 3], maxDuration: 1)
        #expect(holder.drain() == [1, 2, 3])
    }
}
