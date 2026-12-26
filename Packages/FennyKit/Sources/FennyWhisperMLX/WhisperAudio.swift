import Foundation
import MLX

// Log-mel spectrogram, a port of mlx-whisper `audio.py` (Apple, MIT). Same constants, same STFT
// framing (reflect padding, periodic Hann window, last frame dropped), same librosa Slaney filterbank
// (shipped as `mel_filters_128.bin`, the `mel_128` array of mlx-whisper's `mel_filters.npz`).

public enum WhisperAudio {
    public static let sampleRate = 16_000
    public static let nFFT = 400
    public static let hopLength = 160
    public static let chunkLength = 30
    /// Samples in one 30 s window.
    public static let nSamples = chunkLength * sampleRate
    /// Mel frames in one 30 s window.
    public static let nFrames = nSamples / hopLength

    public enum AudioError: LocalizedError {
        case missingResource(String)
        case unsupportedMels(Int)

        public var errorDescription: String? {
            switch self {
            case .missingResource(let name): "Ресурс не найден: \(name)"
            case .unsupportedMels(let n): "Фильтры для \(n) mel-полос не поставляются (только 80 и 128)."
            }
        }
    }

    /// `[nMels, nFFT/2 + 1]` Slaney mel filterbank, float32. 128 bands for large-v3 / turbo, 80 for
    /// the older checkpoints (medium, small, ...); both are the arrays of mlx-whisper's `mel_filters.npz`.
    public static func melFilters(nMels: Int) throws -> MLXArray {
        guard nMels == 128 || nMels == 80 else { throw AudioError.unsupportedMels(nMels) }
        guard let url = Bundle.module.url(forResource: "mel_filters_\(nMels)", withExtension: "bin") else {
            throw AudioError.missingResource("mel_filters_\(nMels).bin")
        }
        let data = try Data(contentsOf: url)
        let count = nMels * (nFFT / 2 + 1)
        precondition(data.count == count * 4, "mel filter file has unexpected size")
        let floats: [Float] = data.withUnsafeBytes { raw in
            Array(raw.bindMemory(to: Float.self).prefix(count))
        }
        return MLXArray(floats, [nMels, nFFT / 2 + 1])
    }

    /// Periodic Hann window: `np.hanning(n + 1)[:-1]`.
    static func hanning(_ n: Int) -> MLXArray {
        let w = (0..<n).map { k in Float(0.5 - 0.5 * cos(2.0 * Double.pi * Double(k) / Double(n))) }
        return MLXArray(w)
    }

    /// Reflect padding by `nFFT / 2` on both sides, done on the CPU (exact copy of `stft`'s `_pad`).
    static func reflectPadded(_ samples: [Float], padding: Int) -> [Float] {
        precondition(samples.count > padding, "audio shorter than the FFT window")
        var out: [Float] = []
        out.reserveCapacity(samples.count + 2 * padding)
        for i in stride(from: padding, through: 1, by: -1) { out.append(samples[i]) }
        out.append(contentsOf: samples)
        let n = samples.count
        for i in stride(from: n - 2, through: n - 1 - padding, by: -1) { out.append(samples[i]) }
        return out
    }

    /// Log-mel spectrogram of 16 kHz mono audio, shape `[nFrames, nMels]` (one frame per 10 ms), float32.
    /// `padding` zero samples are appended first (mlx-whisper's `transcribe` passes a full 30 s window so
    /// the last frames see zeros instead of a reflection).
    public static func logMelSpectrogram(_ samples: [Float], filters: MLXArray, padding: Int = 0) -> MLXArray {
        var audio = samples
        if padding > 0 { audio.append(contentsOf: [Float](repeating: 0, count: padding)) }
        return logMel(ofPadded: reflectPadded(audio, padding: nFFT / 2), filters: filters)
    }

    /// Log-mel of one window of a long recording from its `WindowPlan.melInput` (the window's samples with 200
    /// samples of context on each side, already padded): `[frames, nMels]`, one frame per 160 content samples,
    /// with the dynamic-range floor (max − 8) taken over this window, as a 30 s training clip had it.
    public static func logMelWindow(_ input: [Float], filters: MLXArray) -> MLXArray {
        logMel(ofPadded: input, filters: filters)
    }

    private static func logMel(ofPadded padded: [Float], filters: MLXArray) -> MLXArray {
        let x = MLXArray(padded)
        let frames = (padded.count - nFFT + hopLength) / hopLength
        var strided = asStrided(x, [frames, nFFT], strides: [hopLength, 1])
        strided = strided * hanning(nFFT)
        let spectrum = MLXFFT.rfft(strided, axis: -1)
        let magnitudes = abs(spectrum[0..<(frames - 1)]).square()  // [frames-1, 201]
        let mel = matmul(magnitudes, filters.transposed())  // [frames-1, nMels]
        var logSpec = log10(maximum(mel, MLXArray(Float(1e-10))))
        logSpec = maximum(logSpec, logSpec.max() - 8.0)
        return (logSpec + 4.0) / 4.0
    }

    /// Pads (with zeros) or trims a `[frames, nMels]` spectrogram along the frame axis to `length`.
    public static func padOrTrim(_ mel: MLXArray, length: Int = nFrames) -> MLXArray {
        let n = mel.dim(0)
        if n == length { return mel }
        if n > length { return mel[0..<length] }
        return padded(mel, widths: [IntOrPair((0, length - n)), IntOrPair((0, 0))])
    }
}
