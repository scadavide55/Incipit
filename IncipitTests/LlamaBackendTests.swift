import XCTest
@testable import Incipit

/// Runs the bundled llama-server against a real model.
final class LlamaBackendTests: XCTestCase {
    static var modelURL: URL {
        let path = ProcessInfo.processInfo.environment["INCIPIT_TEST_GGUF"] ?? "~/gpt2/gpt2-xl.gguf"
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    }

    private static var backend: LlamaBackend?

    private func loaded() async throws -> LlamaBackend {
        if let backend = Self.backend { return backend }
        try XCTSkipUnless(FileManager.default.fileExists(atPath: Self.modelURL.path), "Test model missing")
        let backend = try await LlamaBackend.load(modelURL: Self.modelURL)
        Self.backend = backend
        return backend
    }

    override class func tearDown() {
        backend?.shutdown()
        backend = nil
    }

    func testMetadata() throws {
        try XCTSkipUnless(FileManager.default.fileExists(atPath: Self.modelURL.path), "Test model missing")
        let metadata = try GGUFMetadata.read(from: Self.modelURL)
        XCTAssertEqual(metadata.architecture, "gpt2")
        XCTAssertEqual(metadata.contextLength, 1024)
        XCTAssertGreaterThan(metadata.parameterCount, 1_500_000_000)
    }

    func testStreamsTextWithAlternatives() async throws {
        let backend = try await loaded()
        let prompt = try await backend.tokenize("The old lighthouse keeper")
        var parameters = SamplingParameters()
        parameters.maxTokens = 20
        parameters.seed = 7
        var text = ""
        var tokens: [GeneratedToken] = []
        var stats: GenerationStats?
        for try await event in backend.generate(prompt: prompt, parameters: parameters) {
            switch event {
            case .chunk(let piece, let new): text += piece; tokens += new
            case .finished(let result): stats = result
            }
        }
        print("GENERATED:", text)
        XCTAssertFalse(text.isEmpty)
        XCTAssertEqual(tokens.count, stats?.generatedTokens)
        XCTAssertEqual(tokens.first?.alternatives.count, SamplingParameters.alternativeCount)
        XCTAssertEqual(Array(tokens.flatMap(\.bytes).prefix(text.utf8.count)), Array(text.utf8))
        XCTAssertGreaterThan(stats?.tokensPerSecond ?? 0, 1)
    }

    func testStopSequence() async throws {
        let backend = try await loaded()
        let prompt = try await backend.tokenize("One, two, three,")
        var parameters = SamplingParameters()
        parameters.temperature = 0
        parameters.repetitionPenalty = 1
        parameters.stopSequences = [" six"]
        var text = ""
        for try await event in backend.generate(prompt: prompt, parameters: parameters) {
            if case .chunk(let piece, _) = event { text += piece }
        }
        XCTAssertEqual(text, " four, five,")
    }

    func testLongPromptIsTrimmedToContext() async throws {
        let backend = try await loaded()
        let prompt = try await backend.tokenize(String(repeating: "hello ", count: 3000))
        XCTAssertGreaterThan(prompt.count, backend.contextSize)
        let window = ContextWindow.fit(prompt: prompt, contextSize: backend.contextSize, maxTokens: 8)
        XCTAssertEqual(window.prompt.count, backend.contextSize - 8)
        var parameters = SamplingParameters()
        parameters.maxTokens = window.maxTokens
        var generated = 0
        for try await event in backend.generate(prompt: window.prompt, parameters: parameters) {
            if case .finished(let stats) = event { generated = stats.generatedTokens }
        }
        XCTAssertEqual(generated, 8)
    }

    func testCancelStopsStream() async throws {
        let backend = try await loaded()
        let prompt = try await backend.tokenize("Once upon a time")
        var parameters = SamplingParameters()
        parameters.maxTokens = 400
        let task = Task {
            var count = 0
            for try await event in backend.generate(prompt: prompt, parameters: parameters) {
                if case .chunk = event { count += 1 }
            }
            return count
        }
        try await Task.sleep(nanoseconds: 700_000_000)
        let start = Date()
        task.cancel()
        let count = (try? await task.value) ?? 0
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.3)
        XCTAssertLessThan(count, 400)
    }
}
