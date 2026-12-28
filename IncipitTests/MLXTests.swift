import XCTest
import MLXLLM
import MLXLMCommon
@testable import Incipit

/// Runs real MLX models. They are large, so they are not in the repository: point
/// `TEST_RUNNER_INCIPIT_TEST_MODELS` at a folder holding `gpt2`, `openai-gpt` and
/// `SmolLM2-135M`. Each test is skipped when its model is not there.
final class MLXTests: XCTestCase {
    private struct Case: Decodable {
        let text: String
        let ids: [Int]
        let top: [Int]
        /// Pairs of token number and score.
        let logits: [[Double]]
    }

    private func folder(_ name: String) throws -> URL {
        guard let root = ProcessInfo.processInfo.environment["INCIPIT_TEST_MODELS"] else {
            throw XCTSkip("No test models. Set TEST_RUNNER_INCIPIT_TEST_MODELS.")
        }
        let folder = URL(fileURLWithPath: root).appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: folder.appendingPathComponent("config.json").path) else {
            throw XCTSkip("\(name) is not in the test models folder.")
        }
        return folder
    }

    private func reference(_ name: String) throws -> [Case] {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/parity.json")
        let all = try JSONDecoder().decode([String: [Case]].self, from: Data(contentsOf: file))
        return try XCTUnwrap(all[name])
    }

    /// Token numbers must be the same as transformers gives, and scores within rounding.
    ///
    /// - Parameters:
    ///   - tolerance: the largest allowed difference in any score.
    ///   - best: how many of the highest-scoring tokens must come in the same order.
    private func checkAgainstTransformers(_ name: String, tolerance: Double = 0.002, best: Int = 5) async throws {
        let backend = try await MLXBackend.load(folder: folder(name))
        defer { backend.shutdown() }
        var worst = 0.0
        for item in try reference(name) {
            let ids = try await backend.tokenize(item.text)
            XCTAssertEqual(ids, item.ids, "\(name): \(item.text.prefix(40))")
            let logits = try await backend.logits(after: item.ids)
            for pair in item.logits {
                worst = max(worst, abs(Double(logits[Int(pair[0])]) - pair[1]))
            }
            XCTAssertEqual(Sampler.largest(logits, count: best), Array(item.top.prefix(best)),
                           "\(name): \(item.text.prefix(40))")
        }
        print("PARITY \(name): largest score difference \(worst)")
        XCTAssertLessThan(worst, tolerance, name)
    }

    func testGPT2MatchesTransformers() async throws {
        try await checkAgainstTransformers("gpt2")
    }

    func testGPT1MatchesTransformers() async throws {
        try await checkAgainstTransformers("openai-gpt")
    }

    /// SmolLM2's weights are 16-bit: MLX computes with them as they are, while the
    /// reference widens them to 32 bits, so only rounding-sized agreement is expected.
    func testSmolLMMatchesTransformers() async throws {
        try await checkAgainstTransformers("SmolLM2-135M", tolerance: 0.5, best: 1)
    }

    private func checkGeneration(_ name: String) async throws {
        let backend = try await MLXBackend.load(folder: folder(name))
        defer { backend.shutdown() }
        var parameters = SamplingParameters()
        parameters.maxTokens = 24
        parameters.seed = 7

        func run() async throws -> (text: String, tokens: [GeneratedToken], stats: GenerationStats?) {
            var text = ""
            var tokens: [GeneratedToken] = []
            var stats: GenerationStats?
            let prompt = try await backend.tokenize("The old lighthouse keeper opened the door and")
            for try await event in backend.generate(prompt: prompt, parameters: parameters) {
                switch event {
                case .chunk(let chunk, let new):
                    text += chunk
                    tokens += new
                case .finished(let done):
                    stats = done
                }
            }
            return (text, tokens, stats)
        }

        let first = try await run()
        print("GENERATED \(name): \(first.text.debugDescription) at \(first.stats?.tokensPerSecond ?? 0) tokens/s")
        XCTAssertFalse(first.text.isEmpty)
        XCTAssertFalse(first.text.contains("\u{FFFD}"))
        XCTAssertEqual(first.tokens.first?.alternatives.count, SamplingParameters.alternativeCount)
        XCTAssertTrue(first.tokens.allSatisfy { $0.probability > 0 && $0.probability <= 1 })
        XCTAssertGreaterThan(first.stats?.tokensPerSecond ?? 0, 1)
        // The same seed gives the same text.
        let second = try await run()
        XCTAssertEqual(first.text, second.text)

        // A stop sequence ends the text just before it.
        parameters.stopSequences = [String(first.text.dropFirst(10).prefix(3))]
        let stopped = try await run()
        XCTAssertTrue(first.text.hasPrefix(stopped.text))
        XCTAssertFalse(stopped.text.contains(parameters.stopSequences[0]))
    }

    func testGPT2Generates() async throws { try await checkGeneration("gpt2") }
    func testGPT1Generates() async throws { try await checkGeneration("openai-gpt") }
    func testSmolLMGenerates() async throws { try await checkGeneration("SmolLM2-135M") }

    func testFolderImportReadsTheModel() throws {
        let model = try ModelImport.inspect(folder("SmolLM2-135M"))
        XCTAssertEqual(model.format, .mlx)
        XCTAssertEqual(model.parameters, 134_515_008)
        XCTAssertEqual(model.traits.architecture, "llama")
        XCTAssertEqual(model.traits.contextLength, 8192)
    }
}

final class MLXImportTests: XCTestCase {
    func testListedKindsAreKnownToTheEngine() async {
        await GPTModel.register()
        for type in ModelImport.mlxArchitectures {
            do {
                // Empty settings are refused, but only an unknown kind is refused as unknown.
                _ = try await LLMTypeRegistry.shared.createModel(configuration: Data("{}".utf8), modelType: type)
            } catch ModelFactoryError.unsupportedModelType {
                XCTFail("\(type) is listed but the engine does not know it")
            } catch {}
        }
    }

    private func folder(_ config: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        try Data(config.utf8).write(to: folder.appendingPathComponent("config.json"))
        try Data().write(to: folder.appendingPathComponent("model.safetensors"))
        return folder
    }

    private func refusal(_ url: URL) -> String {
        do {
            _ = try ModelImport.inspect(url)
            return ""
        } catch {
            return error.localizedDescription
        }
    }

    func testUnknownKindIsExplained() throws {
        XCTAssertTrue(refusal(try folder(#"{"model_type": "bert"}"#)).contains("“bert” model"))
    }

    func testFolderWithoutAModelIsExplained() throws {
        let empty = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: empty) }
        XCTAssertTrue(refusal(empty).contains("not a model folder"))
    }

    func testMissingTokenizerIsNamed() throws {
        let config = #"{"model_type": "gpt2", "n_embd": 4, "n_head": 2, "n_layer": 1, "n_positions": 8, "vocab_size": 10, "layer_norm_epsilon": 1e-5}"#
        XCTAssertTrue(refusal(try folder(config)).contains("missing vocab.json"))
    }
}

final class GPT1SpacingTests: XCTestCase {
    /// GPT-1 only knows words, so the spaces are put back when text is shown.
    func testSpacesReadNaturally() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let words = ["<unk>", "i</w>", "'m</w>", "it</w>", "'</w>", "s</w>", "mine</w>", ",</w>", "you</w>"]
        let vocabulary = Dictionary(uniqueKeysWithValues: words.enumerated().map { ($1, $0) })
        try JSONEncoder().encode(vocabulary).write(to: folder.appendingPathComponent("vocab.json"))
        try Data().write(to: folder.appendingPathComponent("merges.txt"))
        let codec = try GPT1Codec(folder: folder)

        func text(_ tokens: [String]) -> String {
            let ids = tokens.map { vocabulary[$0]! }
            let bytes = ids.indices.flatMap { codec.bytes(of: ids[$0], after: $0 > 0 ? ids[$0 - 1] : nil) }
            return String(decoding: bytes, as: UTF8.self)
        }
        // The first token of a continuation starts with a space.
        XCTAssertEqual(text(["i</w>", "'m</w>", "mine</w>", ",</w>", "you</w>"]), " i'm mine, you")
        XCTAssertEqual(text(["it</w>", "'</w>", "s</w>", "mine</w>"]), " it's mine")
    }
}

final class SamplerTests: XCTestCase {
    func testGreedyTakesTheLargest() {
        var parameters = SamplingParameters()
        parameters.temperature = 0
        parameters.repetitionPenalty = 1
        var sampler = Sampler(parameters: parameters)
        XCTAssertEqual(sampler.pick(logits: [1, 5, 2], recent: []).id, 1)
    }

    func testRepetitionPenaltyAndLimits() {
        var parameters = SamplingParameters()
        parameters.temperature = 0
        parameters.repetitionPenalty = 3
        var penalised = Sampler(parameters: parameters)
        XCTAssertEqual(penalised.pick(logits: [1, 5, 2], recent: [1][...]).id, 2)

        parameters.temperature = 2
        parameters.repetitionPenalty = 1
        parameters.topK = 1
        var narrow = Sampler(parameters: parameters)
        for _ in 0..<20 { XCTAssertEqual(narrow.pick(logits: [1, 5, 2], recent: []).id, 1) }
    }

    func testStopSequenceAcrossTokens() {
        var assembler = TextAssembler(stopSequences: ["\n\n"])
        XCTAssertEqual(assembler.add(Array("one".utf8)), "one")
        XCTAssertEqual(assembler.add(Array("\n".utf8)), "")
        XCTAssertEqual(assembler.add(Array("two".utf8)), "\ntwo")
        XCTAssertEqual(assembler.add(Array("\n".utf8)), "")
        XCTAssertEqual(assembler.add(Array("\nthree".utf8)), "")
        XCTAssertTrue(assembler.stopped)
    }

    func testCharacterSplitAcrossTokensIsHeldBack() {
        var assembler = TextAssembler(stopSequences: [])
        let wave = Array("🌊".utf8)
        XCTAssertEqual(assembler.add(Array(wave[0..<2])), "")
        XCTAssertEqual(assembler.add(Array(wave[2...])), "🌊")
    }
}
