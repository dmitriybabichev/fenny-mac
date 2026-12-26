import AVFoundation
import Foundation
import FennyCore

/// Reads any AVFoundation-readable file (wav, m4a, mp3, aiff...) into 16 kHz mono Float32.
enum AudioFileLoader {
    enum LoadError: Error, CustomStringConvertible {
        case cannotAllocate, converterFailed(String)
        var description: String {
            switch self {
            case .cannotAllocate: "Couldn't allocate the audio buffer."
            case .converterFailed(let s): "Audio conversion failed: \(s)"
            }
        }
    }

    static func load(_ url: URL) throws -> FennyCore.AudioBuffer {
        let file = try AVAudioFile(forReading: url)
        let srcFormat = file.processingFormat
        let frames = AVAudioFrameCount(file.length)
        guard let source = AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: max(frames, 1)) else {
            throw LoadError.cannotAllocate
        }
        try file.read(into: source)

        guard let target = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: FennyCore.AudioBuffer.sampleRate, channels: 1, interleaved: false
        ) else { throw LoadError.cannotAllocate }

        if srcFormat.sampleRate == target.sampleRate, srcFormat.channelCount == 1, srcFormat.commonFormat == .pcmFormatFloat32 {
            return FennyCore.AudioBuffer(samples: samples(of: source))
        }

        guard let converter = AVAudioConverter(from: srcFormat, to: target) else {
            throw LoadError.converterFailed("no converter for \(srcFormat) → 16 kHz mono")
        }
        let ratio = target.sampleRate / srcFormat.sampleRate
        let capacity = AVAudioFrameCount(Double(frames) * ratio) + 4096
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else {
            throw LoadError.cannotAllocate
        }

        var delivered = false
        var error: NSError?
        var all: [Float] = []
        loop: while true {
            output.frameLength = 0
            let status = converter.convert(to: output, error: &error) { _, outStatus in
                if delivered {
                    outStatus.pointee = .endOfStream
                    return nil
                }
                delivered = true
                outStatus.pointee = .haveData
                return source
            }
            switch status {
            case .haveData:
                all.append(contentsOf: samples(of: output))
            case .inputRanDry, .endOfStream:
                all.append(contentsOf: samples(of: output))
                break loop
            case .error:
                throw LoadError.converterFailed(error?.localizedDescription ?? "unknown")
            @unknown default:
                break loop
            }
        }
        return FennyCore.AudioBuffer(samples: all)
    }

    private static func samples(of buffer: AVAudioPCMBuffer) -> [Float] {
        guard let data = buffer.floatChannelData, buffer.frameLength > 0 else { return [] }
        return Array(UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength)))
    }
}
