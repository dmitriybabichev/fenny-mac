import Foundation
import Testing
@testable import FennyWhisperMLX

/// config.json handling of `WhisperModel.load` up to the point where weights would be read — no MLX
/// op runs here, so this suite works under `swift test`.
@Suite struct WhisperModelConfigTests {
    private func checkpointDirectory(config: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fenny-whisper-config-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(config.utf8).write(to: dir.appending(component: "config.json"))
        return dir
    }

    private let turboDims = """
    "n_mels": 128, "n_audio_ctx": 1500, "n_audio_state": 1280, "n_audio_head": 20, "n_audio_layer": 32,
    "n_vocab": 51866, "n_text_ctx": 448, "n_text_state": 1280, "n_text_head": 20, "n_text_layer": 4
    """

    @Test func quantizationBlockDecodes() throws {
        let json = Data(#"{"group_size": 64, "bits": 8}"#.utf8)
        #expect(try JSONDecoder().decode(WhisperQuantization.self, from: json) == WhisperQuantization(groupSize: 64, bits: 8))
    }

    /// An 8-bit mlx-community config is accepted; the loader then only misses the weights file.
    @Test func quantizedConfigGetsAsFarAsTheWeights() throws {
        let dir = try checkpointDirectory(config: "{\(turboDims), \"quantization\": {\"group_size\": 64, \"bits\": 8}, \"model_type\": \"whisper\"}")
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect {
            _ = try WhisperModel.load(directory: dir)
        } throws: { error in
            if case .missingFile("weights.safetensors") = error as? WhisperModelError { return true }
            return false
        }
    }

    @Test func unknownQuantizationModeIsRejected() throws {
        let dir = try checkpointDirectory(config: "{\(turboDims), \"quantization\": {\"group_size\": 64, \"bits\": 4, \"mode\": \"mxfp4\"}}")
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect {
            _ = try WhisperModel.load(directory: dir)
        } throws: { error in
            if case .unsupportedQuantization = error as? WhisperModelError { return true }
            return false
        }
    }

    @Test func malformedConfigIsReported() throws {
        let dir = try checkpointDirectory(config: "{\"n_mels\": 128}")
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect {
            _ = try WhisperModel.load(directory: dir)
        } throws: { error in
            if case .badConfig = error as? WhisperModelError { return true }
            return false
        }
    }
}
