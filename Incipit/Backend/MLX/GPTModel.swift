import Foundation
import MLX
import MLXLLM
import MLXLMCommon
import MLXNN

// GPT-2 and GPT-1 for mlx-swift-lm, which ships neither. The structure follows
// mlx_lm/models/gpt2 in Python mlx-lm. GPT-1 differs in three ways: each block
// normalizes after adding (not before), there is no final normalization, and the
// activation is the exact GELU.

struct GPTConfiguration: Decodable {
    let modelType: String
    let embeddingSize: Int
    let headCount: Int
    let layerCount: Int
    let positionCount: Int
    let vocabularySize: Int
    let layerNormEpsilon: Float

    enum CodingKeys: String, CodingKey {
        case modelType = "model_type"
        case embeddingSize = "n_embd"
        case headCount = "n_head"
        case layerCount = "n_layer"
        case positionCount = "n_positions"
        case vocabularySize = "vocab_size"
        case layerNormEpsilon = "layer_norm_epsilon"
    }

    /// The original OpenAI GPT.
    var isFirstGeneration: Bool { modelType == "openai-gpt" }
}

private final class GPTAttention: Module {
    let headCount: Int
    let scale: Float

    @ModuleInfo(key: "c_attn") var queryKeyValue: Linear
    @ModuleInfo(key: "c_proj") var output: Linear

    init(_ configuration: GPTConfiguration) {
        let size = configuration.embeddingSize
        headCount = configuration.headCount
        scale = pow(Float(size / headCount), -0.5)
        _queryKeyValue.wrappedValue = Linear(size, 3 * size)
        _output.wrappedValue = Linear(size, size)
    }

    func callAsFunction(_ x: MLXArray, mask: MLXFast.ScaledDotProductAttentionMaskMode,
                        cache: KVCache?) -> MLXArray {
        let (batch, length) = (x.dim(0), x.dim(1))
        let parts = queryKeyValue(x).split(parts: 3, axis: -1).map {
            $0.reshaped(batch, length, headCount, -1).transposed(0, 2, 1, 3)
        }
        var (queries, keys, values) = (parts[0], parts[1], parts[2])
        if let cache {
            (keys, values) = cache.update(keys: keys, values: values)
        }
        let attended = MLXFast.scaledDotProductAttention(
            queries: queries, keys: keys, values: values, scale: scale, mask: mask)
        return output(attended.transposed(0, 2, 1, 3).reshaped(batch, length, -1))
    }
}

private final class GPTFeedForward: Module {
    let exactGELU: Bool

    @ModuleInfo(key: "c_fc") var expand: Linear
    @ModuleInfo(key: "c_proj") var contract: Linear

    init(_ configuration: GPTConfiguration) {
        let size = configuration.embeddingSize
        exactGELU = configuration.isFirstGeneration
        _expand.wrappedValue = Linear(size, 4 * size)
        _contract.wrappedValue = Linear(4 * size, size)
    }

    func callAsFunction(_ x: MLXArray) -> MLXArray {
        let widened = expand(x)
        return contract(exactGELU ? gelu(widened) : geluApproximate(widened))
    }
}

private final class GPTBlock: Module {
    let normalizesAfter: Bool

    @ModuleInfo(key: "ln_1") var firstNorm: LayerNorm
    @ModuleInfo(key: "attn") var attention: GPTAttention
    @ModuleInfo(key: "ln_2") var secondNorm: LayerNorm
    @ModuleInfo(key: "mlp") var feedForward: GPTFeedForward

    init(_ configuration: GPTConfiguration) {
        normalizesAfter = configuration.isFirstGeneration
        _firstNorm.wrappedValue = LayerNorm(dimensions: configuration.embeddingSize,
                                            eps: configuration.layerNormEpsilon)
        _attention.wrappedValue = GPTAttention(configuration)
        _secondNorm.wrappedValue = LayerNorm(dimensions: configuration.embeddingSize,
                                             eps: configuration.layerNormEpsilon)
        _feedForward.wrappedValue = GPTFeedForward(configuration)
    }

    func callAsFunction(_ x: MLXArray, mask: MLXFast.ScaledDotProductAttentionMaskMode,
                        cache: KVCache?) -> MLXArray {
        if normalizesAfter {
            let attended = firstNorm(x + attention(x, mask: mask, cache: cache))
            return secondNorm(attended + feedForward(attended))
        }
        let attended = x + attention(firstNorm(x), mask: mask, cache: cache)
        return attended + feedForward(secondNorm(attended))
    }
}

final class GPTModel: Module, LLMModel, KVCacheDimensionProvider {
    let configuration: GPTConfiguration
    let vocabularySize: Int
    let kvHeads: [Int]

    @ModuleInfo(key: "wte") private var tokenEmbedding: Embedding
    @ModuleInfo(key: "wpe") private var positionEmbedding: Embedding
    @ModuleInfo(key: "h") private var blocks: [GPTBlock]
    @ModuleInfo(key: "ln_f") private var finalNorm: LayerNorm?

    var loraLayers: [Module] { blocks }

    init(_ configuration: GPTConfiguration) {
        self.configuration = configuration
        vocabularySize = configuration.vocabularySize
        kvHeads = Array(repeating: configuration.headCount, count: configuration.layerCount)
        _tokenEmbedding.wrappedValue = Embedding(embeddingCount: configuration.vocabularySize,
                                                 dimensions: configuration.embeddingSize)
        _positionEmbedding.wrappedValue = Embedding(embeddingCount: configuration.positionCount,
                                                    dimensions: configuration.embeddingSize)
        _blocks.wrappedValue = (0..<configuration.layerCount).map { _ in GPTBlock(configuration) }
        _finalNorm.wrappedValue = configuration.isFirstGeneration ? nil
            : LayerNorm(dimensions: configuration.embeddingSize, eps: configuration.layerNormEpsilon)
    }

    func callAsFunction(_ inputs: MLXArray, cache: [KVCache]?) -> MLXArray {
        let offset = cache?.first?.offset ?? 0
        let length = inputs.dim(inputs.ndim - 1)
        var hidden = tokenEmbedding(inputs) + positionEmbedding(MLXArray(Int32(offset)..<Int32(offset + length)))
        let mask = createAttentionMask(h: hidden, cache: cache?.first)
        for (index, block) in blocks.enumerated() {
            hidden = block(hidden, mask: mask, cache: cache?[index])
        }
        if let finalNorm { hidden = finalNorm(hidden) }
        // The output layer shares its weights with the input embedding.
        return tokenEmbedding.asLinear(hidden)
    }

    /// Renames the checkpoint's tensors and turns the 1-D convolutions' weights
    /// (inputs × outputs) into the shape a linear layer expects.
    func sanitize(weights: [String: MLXArray]) -> [String: MLXArray] {
        var result: [String: MLXArray] = [:]
        for (name, value) in weights {
            var name = name
            if name.hasPrefix("transformer.") { name.removeFirst("transformer.".count) }
            name = name.replacingOccurrences(of: "tokens_embed.", with: "wte.")
                .replacingOccurrences(of: "positions_embed.", with: "wpe.")
            if name.hasSuffix(".attn.bias") && value.ndim > 1 { continue }  // The causal mask.
            if name.hasSuffix(".attn.masked_bias") || name.hasPrefix("lm_head.") { continue }
            let isConvolution = ["c_attn.weight", "c_proj.weight", "c_fc.weight"].contains { name.hasSuffix($0) }
            result[name] = isConvolution ? value.T : value
        }
        return result
    }

    /// Makes `gpt2` and `openai-gpt` known to mlx-swift-lm. Safe to call again.
    static func register() {
        for type in ["gpt2", "openai-gpt"] {
            LLMTypeRegistry.shared.registerModelType(type) { data in
                GPTModel(try JSONDecoder().decode(GPTConfiguration.self, from: data))
            }
        }
    }
}
