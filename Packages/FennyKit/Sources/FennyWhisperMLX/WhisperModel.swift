import Foundation
import MLX
import MLXFast
import MLXNN

// Whisper encoder/decoder, a port of mlx-whisper `whisper.py` (Apple, MIT). Parameter names follow the
// mlx-community/whisper-* checkpoints (`encoder.blocks.N.attn.query.weight`, ...) so `weights.safetensors`
// loads without renaming. Attention uses MLXFast.scaledDotProductAttention (same math as q·kᵀ/√d).

/// `config.json` of an mlx-community Whisper checkpoint.
public struct WhisperDimensions: Codable, Sendable, Equatable {
    public var nMels: Int
    public var nAudioCtx: Int
    public var nAudioState: Int
    public var nAudioHead: Int
    public var nAudioLayer: Int
    public var nVocab: Int
    public var nTextCtx: Int
    public var nTextState: Int
    public var nTextHead: Int
    public var nTextLayer: Int

    enum CodingKeys: String, CodingKey {
        case nMels = "n_mels"
        case nAudioCtx = "n_audio_ctx"
        case nAudioState = "n_audio_state"
        case nAudioHead = "n_audio_head"
        case nAudioLayer = "n_audio_layer"
        case nVocab = "n_vocab"
        case nTextCtx = "n_text_ctx"
        case nTextState = "n_text_state"
        case nTextHead = "n_text_head"
        case nTextLayer = "n_text_layer"
    }

    public var isMultilingual: Bool { nVocab >= 51865 }
    public var numLanguages: Int { nVocab - 51765 - (isMultilingual ? 1 : 0) }
}

/// Per-layer decoder cache. Self-attention K/V grow one token per step; cross-attention K/V are
/// projected from the audio features once per window. Stored in head layout `[B, heads, T, headDim]`.
final class LayerCache {
    var selfKeys: MLXArray?
    var selfValues: MLXArray?
    var crossKeys: MLXArray?
    var crossValues: MLXArray?
    var length: Int { selfKeys?.dim(2) ?? 0 }
}

/// How attention is computed. `.fused` uses MLXFast.scaledDotProductAttention; `.reference` replays
/// mlx-whisper's explicit q·kᵀ (fp16) + precise softmax so outputs match the Python port bit-for-bit
/// where possible. Set before loading a model.
public enum WhisperAttentionImplementation: Sendable {
    case fused
    case reference
}

final class MultiHeadAttention: Module {
    let nHead: Int
    let scale: Float
    let implementation: WhisperAttentionImplementation

    @ModuleInfo var query: Linear
    @ModuleInfo var key: Linear
    @ModuleInfo var value: Linear
    @ModuleInfo var out: Linear

    init(nState: Int, nHead: Int, implementation: WhisperAttentionImplementation) {
        self.nHead = nHead
        self.scale = pow(Float(nState / nHead), -0.5)
        self.implementation = implementation
        self._query.wrappedValue = Linear(nState, nState)
        self._key.wrappedValue = Linear(nState, nState, bias: false)
        self._value.wrappedValue = Linear(nState, nState)
        self._out.wrappedValue = Linear(nState, nState)
    }

    private func heads(_ x: MLXArray) -> MLXArray {
        x.reshaped(x.dim(0), x.dim(1), nHead, -1).transposed(0, 2, 1, 3)
    }

    /// Self-attention over `x`, appending to `cache` (self K/V) when given.
    func callAsFunction(_ x: MLXArray, mask: MLXFast.ScaledDotProductAttentionMaskMode, cache: LayerCache?) -> MLXArray {
        let q = heads(query(x))
        var k = heads(key(x))
        var v = heads(value(x))
        if let cache {
            if let pk = cache.selfKeys, let pv = cache.selfValues {
                k = concatenated([pk, k], axis: 2)
                v = concatenated([pv, v], axis: 2)
            }
            cache.selfKeys = k
            cache.selfValues = v
        }
        return attend(q, k, v, mask: mask)
    }

    /// Cross-attention from `x` to the audio features `xa`; projects K/V once and keeps them in `cache`.
    func callAsFunction(_ x: MLXArray, crossAttending xa: MLXArray, cache: LayerCache?) -> MLXArray {
        let q = heads(query(x))
        let k: MLXArray
        let v: MLXArray
        if let cache, let ck = cache.crossKeys, let cv = cache.crossValues {
            k = ck
            v = cv
        } else {
            k = heads(key(xa))
            v = heads(value(xa))
            cache?.crossKeys = k
            cache?.crossValues = v
        }
        return attend(q, k, v, mask: .none)
    }

    private func attend(_ q: MLXArray, _ k: MLXArray, _ v: MLXArray, mask: MLXFast.ScaledDotProductAttentionMaskMode) -> MLXArray {
        let o: MLXArray
        switch implementation {
        case .fused:
            o = MLXFast.scaledDotProductAttention(queries: q, keys: k, values: v, scale: scale, mask: mask)
        case .reference:
            // mlx-whisper: q and k each scaled by d^-0.25, fp16 matmul, additive causal mask, precise softmax.
            let quarter = scale.squareRoot()
            var qk = matmul(q * quarter, k.transposed(0, 1, 3, 2) * quarter)
            if case .causal = mask {
                let n = q.dim(2)
                let causal = MLXArray(0..<n).expandedDimensions(axis: 1) .< MLXArray(0..<n).expandedDimensions(axis: 0)
                qk = qk + causal.asType(qk.dtype) * MLXArray(Float(-65504)).asType(qk.dtype)
            }
            let w = softmax(qk, axis: -1, precise: true)
            o = matmul(w, v)
        }
        return out(o.transposed(0, 2, 1, 3).reshaped(q.dim(0), q.dim(2), -1))
    }
}

final class ResidualAttentionBlock: Module {
    @ModuleInfo var attn: MultiHeadAttention
    @ModuleInfo(key: "attn_ln") var attnLN: LayerNorm
    @ModuleInfo(key: "cross_attn") var crossAttn: MultiHeadAttention?
    @ModuleInfo(key: "cross_attn_ln") var crossAttnLN: LayerNorm?
    @ModuleInfo var mlp1: Linear
    @ModuleInfo var mlp2: Linear
    @ModuleInfo(key: "mlp_ln") var mlpLN: LayerNorm

    init(nState: Int, nHead: Int, crossAttention: Bool, attention: WhisperAttentionImplementation) {
        self._attn.wrappedValue = MultiHeadAttention(nState: nState, nHead: nHead, implementation: attention)
        self._attnLN.wrappedValue = LayerNorm(dimensions: nState)
        if crossAttention {
            self._crossAttn.wrappedValue = MultiHeadAttention(nState: nState, nHead: nHead, implementation: attention)
            self._crossAttnLN.wrappedValue = LayerNorm(dimensions: nState)
        } else {
            self._crossAttn.wrappedValue = nil
            self._crossAttnLN.wrappedValue = nil
        }
        self._mlp1.wrappedValue = Linear(nState, nState * 4)
        self._mlp2.wrappedValue = Linear(nState * 4, nState)
        self._mlpLN.wrappedValue = LayerNorm(dimensions: nState)
    }

    func callAsFunction(_ x: MLXArray, xa: MLXArray?, mask: MLXFast.ScaledDotProductAttentionMaskMode, cache: LayerCache?) -> MLXArray {
        var x = x + attn(attnLN(x), mask: mask, cache: cache)
        if let crossAttn, let crossAttnLN, let xa {
            x = x + crossAttn(crossAttnLN(x), crossAttending: xa, cache: cache)
        }
        return x + mlp2(gelu(mlp1(mlpLN(x))))
    }
}

final class AudioEncoder: Module {
    @ModuleInfo var conv1: Conv1d
    @ModuleInfo var conv2: Conv1d
    let blocks: [ResidualAttentionBlock]
    @ModuleInfo(key: "ln_post") var lnPost: LayerNorm
    /// Fixed sinusoidal positions; the underscore keeps it out of the parameter tree.
    let _positionalEmbedding: MLXArray

    init(dims: WhisperDimensions, dtype: DType, attention: WhisperAttentionImplementation) {
        self._conv1.wrappedValue = Conv1d(inputChannels: dims.nMels, outputChannels: dims.nAudioState, kernelSize: 3, padding: 1)
        self._conv2.wrappedValue = Conv1d(inputChannels: dims.nAudioState, outputChannels: dims.nAudioState, kernelSize: 3, stride: 2, padding: 1)
        self.blocks = (0..<dims.nAudioLayer).map { _ in
            ResidualAttentionBlock(nState: dims.nAudioState, nHead: dims.nAudioHead, crossAttention: false, attention: attention)
        }
        self._lnPost.wrappedValue = LayerNorm(dimensions: dims.nAudioState)
        self._positionalEmbedding = Self.sinusoids(length: dims.nAudioCtx, channels: dims.nAudioState).asType(dtype)
    }

    /// Evaluate the graph every this many blocks (0 = one lazy graph for the whole encoder). MLX keeps
    /// the temporaries of every in-flight command buffer alive, so a 32-block graph dispatched at once
    /// holds hundreds of MB of activations (and dequantized weights, for quantized checkpoints) at
    /// its peak; forcing a sync every few blocks bounds that at the price of a few GPU idle gaps.
    var evalEvery = 0

    /// `x`: `[B, nFrames, nMels]` → `[B, nAudioCtx, nAudioState]`.
    func callAsFunction(_ x: MLXArray) -> MLXArray {
        var x = gelu(conv1(x))
        x = gelu(conv2(x))
        precondition(x.dim(1) == _positionalEmbedding.dim(0), "incorrect audio shape")
        x = x + _positionalEmbedding
        for (i, block) in blocks.enumerated() {
            x = block(x, xa: nil, mask: .none, cache: nil)
            if evalEvery > 0, (i + 1) % evalEvery == 0, i + 1 < blocks.count { eval(x) }
        }
        return lnPost(x)
    }

    static func sinusoids(length: Int, channels: Int, maxTimescale: Double = 10_000) -> MLXArray {
        precondition(channels % 2 == 0)
        let half = channels / 2
        let increment = log(maxTimescale) / Double(half - 1)
        let invTimescales = exp(-increment * MLXArray(0..<half).asType(.float32))
        let scaledTime = MLXArray(0..<length).asType(.float32).expandedDimensions(axis: 1) * invTimescales.expandedDimensions(axis: 0)
        return concatenated([sin(scaledTime), cos(scaledTime)], axis: 1)
    }
}

final class TextDecoder: Module {
    @ModuleInfo(key: "token_embedding") var tokenEmbedding: Embedding
    @ParameterInfo(key: "positional_embedding") var positionalEmbedding: MLXArray
    let blocks: [ResidualAttentionBlock]
    @ModuleInfo var ln: LayerNorm

    init(dims: WhisperDimensions, attention: WhisperAttentionImplementation) {
        self._tokenEmbedding.wrappedValue = Embedding(embeddingCount: dims.nVocab, dimensions: dims.nTextState)
        self._positionalEmbedding.wrappedValue = MLXArray.zeros([dims.nTextCtx, dims.nTextState])
        self.blocks = (0..<dims.nTextLayer).map { _ in
            ResidualAttentionBlock(nState: dims.nTextState, nHead: dims.nTextHead, crossAttention: true, attention: attention)
        }
        self._ln.wrappedValue = LayerNorm(dimensions: dims.nTextState)
    }

    func newCache() -> [LayerCache] { blocks.map { _ in LayerCache() } }

    /// Hidden states (after the final LayerNorm) for `tokens` `[B, T]` at positions `offset..<offset+T`.
    /// Use `logits(_:)` to project them; projecting only the positions you need saves a 51k-wide matmul.
    func callAsFunction(_ tokens: MLXArray, xa: MLXArray, cache: [LayerCache]) -> MLXArray {
        let offset = cache[0].length
        let n = tokens.dim(1)
        var x = tokenEmbedding(tokens) + positionalEmbedding[offset..<(offset + n)]
        let mask: MLXFast.ScaledDotProductAttentionMaskMode = n > 1 ? .causal : .none
        for (block, layerCache) in zip(blocks, cache) {
            x = block(x, xa: xa, mask: mask, cache: layerCache)
        }
        return ln(x)
    }

    func logits(_ hidden: MLXArray) -> MLXArray {
        tokenEmbedding.asLinear(hidden)
    }
}

public enum WhisperModelError: LocalizedError {
    case missingFile(String)
    /// config.json is unreadable; the payload is a technical detail for logs, not for the UI.
    case badConfig(String)
    /// The checkpoint's `quantization` block asks for a scheme this loader does not support.
    case unsupportedQuantization(String)

    public var errorDescription: String? {
        switch self {
        case .missingFile(let name): "Файл модели не найден: \(name)"
        case .badConfig(let why): "Некорректный config.json: \(why)"
        case .unsupportedQuantization: "Эта версия модели не поддерживается. Выберите рекомендуемую модель."
        }
    }
}

/// The `quantization` block of an mlx-community config.json (`{"group_size": 64, "bits": 8}`).
/// Only affine quantization (the mlx_lm / mlx-examples default) is written by the converters.
public struct WhisperQuantization: Codable, Sendable, Equatable {
    public var groupSize: Int
    public var bits: Int

    enum CodingKeys: String, CodingKey {
        case groupSize = "group_size"
        case bits
    }

    public init(groupSize: Int, bits: Int) {
        self.groupSize = groupSize
        self.bits = bits
    }
}

public final class WhisperModel: Module {
    public let dims: WhisperDimensions
    /// nil for fp16 checkpoints.
    public let quantization: WhisperQuantization?
    let encoder: AudioEncoder
    let decoder: TextDecoder

    public let attention: WhisperAttentionImplementation

    init(dims: WhisperDimensions, dtype: DType = .float16, quantization: WhisperQuantization? = nil, attention: WhisperAttentionImplementation) {
        self.dims = dims
        self.quantization = quantization
        self.attention = attention
        self.encoder = AudioEncoder(dims: dims, dtype: dtype, attention: attention)
        self.decoder = TextDecoder(dims: dims, attention: attention)
    }

    private struct QuantizedConfig: Decodable {
        var quantization: WhisperQuantization?
    }

    /// Quantize (part of) an fp16 checkpoint in memory right after loading — for experiments with
    /// mixed precision (e.g. 8-bit encoder, fp16 decoder) without converting a checkpoint first.
    /// Same `quantized()` op the mlx converters use, so the numbers are representative.
    public struct LoadTimeQuantization: Sendable, Equatable {
        public enum Scope: Sendable { case all, encoder, decoder }
        public var scope: Scope
        public var groupSize: Int
        public var bits: Int
        public init(scope: Scope, groupSize: Int = 64, bits: Int) {
            self.scope = scope
            self.groupSize = groupSize
            self.bits = bits
        }
    }

    /// Loads an mlx-community checkpoint directory (`config.json` + `weights.safetensors`), fp16 or
    /// quantized. Quantized checkpoints are handled the way mlx-examples' `load_models.py` does it:
    /// every `Linear`/`Embedding` that has a `<path>.scales` tensor in the file becomes a
    /// `QuantizedLinear`/`QuantizedEmbedding` with the config's group size and bits; the rest (conv
    /// layers, layer norms, positional embeddings) stays fp16.
    public static func load(directory: URL, attention: WhisperAttentionImplementation = .fused,
                            quantizeOnLoad: LoadTimeQuantization? = nil) throws -> WhisperModel {
        let configURL = directory.appending(component: "config.json")
        guard let configData = try? Data(contentsOf: configURL) else {
            throw WhisperModelError.missingFile("config.json")
        }
        let dims: WhisperDimensions
        let quantization: WhisperQuantization?
        do {
            dims = try JSONDecoder().decode(WhisperDimensions.self, from: configData)
            quantization = try JSONDecoder().decode(QuantizedConfig.self, from: configData).quantization
        } catch {
            NSLog("Fenny: unreadable Whisper config.json: %@", "\(error)")
            throw WhisperModelError.badConfig("\(error)")
        }
        if let json = try? JSONSerialization.jsonObject(with: configData) as? [String: Any],
           let q = json["quantization"] as? [String: Any] {
            // Only the affine scheme is known here (the "mode" key does not appear in the whisper converter's output).
            if let mode = q["mode"] as? String, mode != "affine" {
                throw WhisperModelError.unsupportedQuantization("mode \(mode)")
            }
            if let bits = q["bits"] as? Int, ![2, 3, 4, 5, 6, 8].contains(bits) {
                throw WhisperModelError.unsupportedQuantization("\(bits) bits")
            }
        }
        let weightsURL = directory.appending(component: "weights.safetensors")
        guard FileManager.default.fileExists(atPath: weightsURL.path) else {
            throw WhisperModelError.missingFile("weights.safetensors")
        }
        var weights = try loadArrays(url: weightsURL)
        weights.removeValue(forKey: "alignment_heads")
        let dtype = weights["encoder.conv1.weight"]?.dtype ?? .float16
        let model = WhisperModel(dims: dims, dtype: dtype, quantization: quantization, attention: attention)
        if let quantization {
            quantize(model: model, groupSize: quantization.groupSize, bits: quantization.bits) { path, module in
                (module is Linear || module is Embedding) && weights["\(path).scales"] != nil
            }
        }
        try model.update(parameters: ModuleParameters.unflattened(weights), verify: [.all])
        eval(model)
        if let q = quantizeOnLoad, quantization == nil {
            let prefix: String? = switch q.scope {
            case .all: nil
            case .encoder: "encoder."
            case .decoder: "decoder."
            }
            quantize(model: model, groupSize: q.groupSize, bits: q.bits) { path, module in
                (module is Linear || module is Embedding) && (prefix.map { path.hasPrefix($0) } ?? true)
            }
            eval(model)  // materializes the quantized weights and releases the fp16 originals
        }
        return model
    }
}
