import Foundation

/// GGUF models, served by `llama-server`. Only `/tokenize` and `/completion` are used.
final class LlamaBackend: TextBackend, @unchecked Sendable {
    let contextSize: Int
    private let server: LlamaServer
    private let session: URLSession

    private init(server: LlamaServer, contextSize: Int) {
        self.server = server
        self.contextSize = contextSize
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 600
        session = URLSession(configuration: configuration)
    }

    /// - Parameter contextLimit: larger windows cost a lot of memory, so the model's
    ///   own maximum is used only when it is smaller than this.
    static func load(modelURL: URL, contextLimit: Int = Estimate.defaultContext) async throws -> LlamaBackend {
        let metadata = try GGUFMetadata.read(from: modelURL)
        let contextSize = Estimate.context(limit: contextLimit, modelMaximum: metadata.contextLength ?? 2048)
        let server = try LlamaServer(modelURL: modelURL, contextSize: contextSize)
        do {
            try await server.start()
        } catch {
            server.stop()
            throw error
        }
        return LlamaBackend(server: server, contextSize: contextSize)
    }

    func shutdown() {
        server.stop()
    }

    func tokenize(_ text: String) async throws -> [Int] {
        struct Response: Decodable { let tokens: [Int] }
        let request = try request("tokenize", body: ["content": text, "add_special": true, "parse_special": true])
        let (data, response) = try await session.data(for: request)
        try Self.check(response, body: data)
        return try JSONDecoder().decode(Response.self, from: data).tokens
    }

    func generate(prompt: [Int], parameters: SamplingParameters) -> AsyncThrowingStream<GenerationEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await self.stream(prompt: prompt, parameters: parameters, into: continuation)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: self.explain(error))
                }
            }
            // Cancelling closes the connection, which makes the server stop generating.
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func stream(
        prompt: [Int],
        parameters: SamplingParameters,
        into continuation: AsyncThrowingStream<GenerationEvent, Error>.Continuation
    ) async throws {
        var body: [String: Any] = [
            "prompt": prompt,
            "stream": true,
            "cache_prompt": true,
            "return_tokens": true,
            "n_predict": parameters.maxTokens,
            "n_probs": SamplingParameters.alternativeCount,
            "temperature": parameters.temperature,
            "top_p": parameters.topP,
            "top_k": parameters.topK,
            "min_p": parameters.minP,
            "repeat_penalty": parameters.repetitionPenalty,
            "repeat_last_n": SamplingParameters.repetitionWindow,
            "stop": parameters.stopSequences,
        ]
        if let seed = parameters.seed { body["seed"] = seed }

        let (bytes, response) = try await session.bytes(for: request("completion", body: body))
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            var data = Data()
            for try await byte in bytes { data.append(byte) }
            try Self.check(response, body: data)
        }
        let decoder = JSONDecoder()
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard line.hasPrefix("data: ") else {
                if line.hasPrefix("error: ") { throw BackendError("The model engine reported an error.") }
                continue
            }
            let chunk = try decoder.decode(Chunk.self, from: Data(line.dropFirst(6).utf8))
            let tokens = (chunk.completion_probabilities ?? []).map(\.token)
            if !chunk.content.isEmpty || !tokens.isEmpty {
                continuation.yield(.chunk(text: chunk.content, tokens: tokens))
            }
            if chunk.stop {
                continuation.yield(.finished(GenerationStats(
                    promptTokens: prompt.count,
                    generatedTokens: chunk.tokens_predicted ?? 0,
                    tokensPerSecond: chunk.timings?.predicted_per_second ?? 0
                )))
                return
            }
        }
        throw BackendError("The model engine stopped before finishing.")
    }

    private func request(_ path: String, body: [String: Any]) throws -> URLRequest {
        var request = URLRequest(url: server.baseURL.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(server.apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    private func explain(_ error: Error) -> Error {
        if error is CancellationError || (error as? URLError)?.code == .cancelled { return CancellationError() }
        if !server.isRunning {
            return BackendError("The model engine stopped unexpectedly. Load the model again to continue.")
        }
        return error
    }

    private static func check(_ response: URLResponse, body: Data) throws {
        guard let http = response as? HTTPURLResponse, http.statusCode != 200 else { return }
        struct Failure: Decodable {
            struct Detail: Decodable { let message: String }
            let error: Detail
        }
        let detail = (try? JSONDecoder().decode(Failure.self, from: body))?.error.message
        throw BackendError("The model engine could not continue the text. \(detail ?? "")")
    }

    private struct Chunk: Decodable {
        struct Timings: Decodable { let predicted_per_second: Double? }
        struct Probability: Decodable {
            struct Candidate: Decodable {
                let id: Int
                let bytes: [UInt8]
                let logprob: Double
            }
            let id: Int
            let bytes: [UInt8]
            let logprob: Double
            let top_logprobs: [Candidate]

            var token: GeneratedToken {
                GeneratedToken(
                    id: id, bytes: bytes, probability: exp(logprob),
                    alternatives: top_logprobs.map { TokenCandidate(id: $0.id, bytes: $0.bytes, probability: exp($0.logprob)) }
                )
            }
        }
        let content: String
        let stop: Bool
        let tokens_predicted: Int?
        let timings: Timings?
        let completion_probabilities: [Probability]?
    }
}
