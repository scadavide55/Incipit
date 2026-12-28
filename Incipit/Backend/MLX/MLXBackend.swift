import Foundation
import MLX
import MLXLLM
import MLXLMCommon

/// Facts read from a model folder's `config.json` and `generation_config.json`.
struct MLXModelInfo {
    var modelType = ""
    var contextLength: Int?
    var endTokens: Set<Int> = []

    init(folder: URL) throws {
        func object(_ name: String) -> [String: Any]? {
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(name)) else { return nil }
            return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }
        guard let config = object("config.json"), let type = config["model_type"] as? String else {
            throw BackendError("“\(folder.lastPathComponent)” has no readable config.json, so it is not a model folder Incipit can use.")
        }
        modelType = type
        let text = config["text_config"] as? [String: Any] ?? config
        contextLength = (text["n_positions"] ?? text["max_position_embeddings"] ?? text["n_ctx"]) as? Int
        for source in [config, object("generation_config.json") ?? [:]] {
            if let one = source["eos_token_id"] as? Int { endTokens.insert(one) }
            if let many = source["eos_token_id"] as? [Int] { endTokens.formUnion(many) }
        }
    }
}

/// MLX models, run inside the app.
final class MLXBackend: TextBackend, @unchecked Sendable {
    let contextSize: Int
    private let engine: MLXEngine

    private init(engine: MLXEngine, contextSize: Int) {
        self.engine = engine
        self.contextSize = contextSize
    }

    static func load(folder: URL, contextLimit: Int = Estimate.defaultContext) async throws -> MLXBackend {
        // The weight files are not found through a link to a folder.
        let folder = folder.resolvingSymlinksInPath()
        let info = try MLXModelInfo(folder: folder)
        let engine = MLXEngine()
        do {
            try await engine.load(folder: folder, info: info)
        } catch let error as BackendError {
            throw error
        } catch {
            throw BackendError("The model could not be loaded. \(error.localizedDescription)")
        }
        let size = Estimate.context(limit: contextLimit, modelMaximum: info.contextLength ?? 2048)
        return MLXBackend(engine: engine, contextSize: size)
    }

    func tokenize(_ text: String) async throws -> [Int] {
        try await engine.tokenize(text)
    }

    /// The model's raw scores for the token that would follow `prompt`.
    func logits(after prompt: [Int]) async throws -> [Float] {
        try await engine.logits(after: prompt)
    }

    func generate(prompt: [Int], parameters: SamplingParameters) -> AsyncThrowingStream<GenerationEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task.detached(priority: .userInitiated) { [engine] in
                do {
                    try await engine.generate(prompt: prompt, parameters: parameters, into: continuation)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func shutdown() {
        Task { [engine] in await engine.release() }
    }
}

/// Keeps everything that touches the model on one thread at a time.
private actor MLXEngine {
    private var model: (any LanguageModel)?
    private var codec: (any TextCodec)?
    private var endTokens: Set<Int> = []

    func load(folder: URL, info: MLXModelInfo) async throws {
        // By default MLX rounds 32-bit matrix products to lower precision on recent
        // chips, which moves GPT-2's scores away from the reference.
        setenv("MLX_ENABLE_TF32", "0", 0)
        await GPTModel.register()
        let configuration = try Data(contentsOf: folder.appendingPathComponent("config.json"))
        let base = try JSONDecoder().decode(BaseConfiguration.self, from: configuration)
        let model: any LanguageModel
        do {
            model = try await LLMTypeRegistry.shared.createModel(configuration: configuration, modelType: info.modelType)
        } catch ModelFactoryError.unsupportedModelType {
            throw BackendError("This model is a “\(info.modelType)” model, a kind Incipit cannot run.")
        }
        switch info.modelType {
        case "gpt2": codec = try GPT2Codec(folder: folder)
        case "openai-gpt": codec = try GPT1Codec(folder: folder)
        default: codec = try await HubCodec.load(folder: folder)
        }
        try await loadWeights(modelDirectory: folder, model: model, perLayerQuantization: base.perLayerQuantization)
        try withError { try model.prepare() }
        self.model = model
        endTokens = info.endTokens
    }

    func release() {
        model = nil
        codec = nil
        Memory.clearCache()
    }

    func tokenize(_ text: String) async throws -> [Int] {
        guard let codec else { return [] }
        return try await codec.encode(text)
    }

    func logits(after prompt: [Int]) throws -> [Float] {
        guard let model, !prompt.isEmpty else { return [] }
        var state: LMOutput.State?
        return try withError { try scores(prompt, model: model, cache: model.newCache(parameters: nil), state: &state) }
    }

    /// The scores for every token after `tokens`.
    private func scores(_ tokens: [Int], model: any LanguageModel, cache: [KVCache],
                        state: inout LMOutput.State?) throws -> [Float] {
        let input = LMInput.Text(tokens: MLXArray(tokens.map(Int32.init))[.newAxis, .ellipsis])
        let output = model(input, cache: cache, state: state)
        state = output.state
        let last = output.logits[0, -1].asType(.float32)
        last.eval()
        return last.asArray(Float.self)
    }

    func generate(prompt: [Int], parameters: SamplingParameters,
                  into continuation: AsyncThrowingStream<GenerationEvent, Error>.Continuation) throws {
        guard let model, let codec, !prompt.isEmpty else {
            throw BackendError("Load a model before continuing the text.")
        }
        try withError { error in
            let cache = try model.newCache(parameters: nil)
            var state: LMOutput.State?
            var sampler = Sampler(parameters: parameters)
            var assembler = TextAssembler(stopSequences: parameters.stopSequences)

            // Read the prompt in pieces, so that Stop works during a long one.
            var start = 0
            while prompt.count - start > 512 {
                try Task.checkCancellation()
                let input = LMInput.Text(tokens: MLXArray(prompt[start..<start + 512].map(Int32.init))[.newAxis, .ellipsis])
                state = model(input, cache: cache, state: state).state
                eval(cache)
                start += 512
            }
            var logits = try scores(Array(prompt[start...]), model: model, cache: cache, state: &state)

            var history = prompt
            var produced = 0
            var firstToken: Date?
            while produced < parameters.maxTokens {
                try Task.checkCancellation()
                try error.check()
                let choice = sampler.pick(logits: logits, recent: history.suffix(SamplingParameters.repetitionWindow))
                if firstToken == nil { firstToken = Date() }
                if endTokens.contains(choice.id) { break }

                let previous = history.last
                let bytes = codec.bytes(of: choice.id, after: previous)
                let token = GeneratedToken(
                    id: choice.id, bytes: bytes, probability: choice.probability,
                    alternatives: choice.alternatives.map {
                        TokenCandidate(id: $0.id, bytes: codec.bytes(of: $0.id, after: previous),
                                       probability: $0.probability)
                    })
                produced += 1
                history.append(choice.id)
                let text = assembler.add(bytes)
                continuation.yield(.chunk(text: text, tokens: [token]))
                if assembler.stopped || produced >= parameters.maxTokens { break }
                logits = try scores([choice.id], model: model, cache: cache, state: &state)
            }
            let rest = assembler.finish()
            if !rest.isEmpty { continuation.yield(.chunk(text: rest, tokens: [])) }
            let writing = firstToken.map { Date().timeIntervalSince($0) } ?? 0
            continuation.yield(.finished(GenerationStats(
                promptTokens: prompt.count, generatedTokens: produced,
                tokensPerSecond: writing > 0 && produced > 1 ? Double(produced - 1) / writing : 0)))
        }
    }
}
