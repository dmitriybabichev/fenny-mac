import AVFoundation
import FennyCore

/// Converts PCM buffers of any hardware format (48 kHz stereo, Bluetooth 16/24 kHz, Int16...) into the
/// shared 16 kHz mono Float32 representation. Streaming-safe: keeps converter state between calls, so
/// feed consecutive buffers from one source through one instance. Not thread-safe by itself.
public final class AudioResampler {
    public static let targetFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: FennyCore.AudioBuffer.sampleRate,
        channels: 1,
        interleaved: false
    )!

    public enum ResampleError: Error, Sendable {
        case unsupportedFormat
        case conversionFailed(String)
    }

    public let inputFormat: AVAudioFormat
    private let converter: AVAudioConverter?
    private let isPassthrough: Bool

    public init(inputFormat: AVAudioFormat) throws {
        self.inputFormat = inputFormat
        let target = Self.targetFormat
        if inputFormat.sampleRate == target.sampleRate,
           inputFormat.channelCount == 1,
           inputFormat.commonFormat == .pcmFormatFloat32 {
            isPassthrough = true
            converter = nil
        } else {
            guard let c = AVAudioConverter(from: inputFormat, to: target) else {
                throw ResampleError.unsupportedFormat
            }
            c.sampleRateConverterQuality = AVAudioQuality.high.rawValue
            isPassthrough = false
            converter = c
        }
    }

    /// Converts one buffer; returns the 16 kHz mono samples it produced (may be slightly fewer or more
    /// than `frames * ratio` because the rate converter buffers internally).
    public func convert(_ buffer: AVAudioPCMBuffer) throws -> [Float] {
        guard buffer.frameLength > 0 else { return [] }
        if isPassthrough {
            guard let data = buffer.floatChannelData else { throw ResampleError.unsupportedFormat }
            return Array(UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength)))
        }
        guard let converter else { throw ResampleError.unsupportedFormat }

        let ratio = Self.targetFormat.sampleRate / inputFormat.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: Self.targetFormat, frameCapacity: capacity) else {
            throw ResampleError.conversionFailed("output allocation")
        }

        var consumed = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return buffer
        }
        if status == .error {
            throw ResampleError.conversionFailed(error?.localizedDescription ?? "unknown")
        }
        guard out.frameLength > 0, let data = out.floatChannelData else { return [] }
        return Array(UnsafeBufferPointer(start: data[0], count: Int(out.frameLength)))
    }

    /// Flushes whatever the rate converter still holds (call once at the end of a recording).
    public func drain() -> [Float] {
        guard let converter, !isPassthrough else { return [] }
        guard let out = AVAudioPCMBuffer(pcmFormat: Self.targetFormat, frameCapacity: 4_096) else { return [] }
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, outStatus in
            outStatus.pointee = .endOfStream
            return nil
        }
        guard status != .error, out.frameLength > 0, let data = out.floatChannelData else { return [] }
        return Array(UnsafeBufferPointer(start: data[0], count: Int(out.frameLength)))
    }
}
