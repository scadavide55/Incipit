import Foundation

/// A token the model could have produced at one position.
struct TokenCandidate: Codable, Hashable, Sendable {
    let id: Int
    let bytes: [UInt8]
    let probability: Double
}

/// A token the model did produce, with the most likely alternatives at that position.
struct GeneratedToken: Codable, Hashable, Sendable {
    let id: Int
    let bytes: [UInt8]
    let probability: Double
    let alternatives: [TokenCandidate]
}

struct SamplingParameters: Sendable, Equatable {
    var temperature: Double = 0.8
    var topP: Double = 0.95
    var topK: Int = 40
    var minP: Double = 0.05
    var repetitionPenalty: Double = 1.1
    var maxTokens: Int = 120
    /// `nil` picks a new random seed for every generation.
    var seed: Int? = nil
    var stopSequences: [String] = []
    /// How many of the most recent tokens the repetition penalty looks at.
    static let repetitionWindow = 128
    /// How many alternatives are recorded for every generated token.
    static let alternativeCount = 10
}

struct GenerationStats: Sendable, Equatable {
    var promptTokens: Int
    var generatedTokens: Int
    var tokensPerSecond: Double
}

enum GenerationEvent: Sendable {
    /// New text, and the tokens reported since the previous event. A token's bytes may
    /// arrive before the text does when a character spans several tokens.
    case chunk(text: String, tokens: [GeneratedToken])
    case finished(GenerationStats)
}

/// An error whose message can be shown to the user as it is.
struct BackendError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// A loaded base model that continues token sequences. There are no roles or templates.
protocol TextBackend: AnyObject, Sendable {
    /// Number of tokens the model can attend to.
    var contextSize: Int { get }
    func tokenize(_ text: String) async throws -> [Int]
    func generate(prompt: [Int], parameters: SamplingParameters) -> AsyncThrowingStream<GenerationEvent, Error>
    /// Frees the model. Safe to call more than once, and from any thread.
    func shutdown()
}

/// A base model writes worse when its text ends in a space, so the model reads the text
/// without it. It then usually writes that space itself, and the editor, which already
/// has it, leaves it out.
struct TrailingSpaces {
    /// What the model reads: no spaces at the end, line breaks kept.
    let prompt: String
    /// Spaces still to leave out, counted apart because text and tokens arrive apart.
    private var inText: Int
    private var inTokens: Int

    init(_ text: String) {
        let tail = text.reversed().prefix { $0 == " " || $0.isNewline }
        let trimmed = String(text.dropLast(tail.count)) + String(tail.reversed().filter(\.isNewline))
        // Text made of spaces alone goes as it is: there is nothing else to read.
        prompt = trimmed.isEmpty ? text : trimmed
        inText = trimmed.isEmpty ? 0 : text.reversed().prefix { $0 == " " }.count
        inTokens = inText
    }

    /// Removes from the start of the new text and tokens the spaces already there.
    mutating func absorb(_ text: String, _ tokens: [GeneratedToken]) -> (String, [GeneratedToken]) {
        let space = UInt8(ascii: " ")
        let dropped = text.utf8.prefix(inText).prefix { $0 == space }.count
        let rest = String(decoding: text.utf8.dropFirst(dropped), as: UTF8.self)
        inText = rest.isEmpty ? inText - dropped : 0
        let kept = tokens.map { token in
            let dropped = token.bytes.prefix(inTokens).prefix { $0 == space }.count
            let bytes = Array(token.bytes.dropFirst(dropped))
            if !token.bytes.isEmpty { inTokens = bytes.isEmpty ? inTokens - dropped : 0 }
            return GeneratedToken(id: token.id, bytes: bytes, probability: token.probability,
                                  alternatives: token.alternatives)
        }
        return (rest, kept)
    }
}

enum ContextWindow {
    /// Keeps the most recent tokens of `prompt` and leaves room for the output.
    static func fit(prompt: [Int], contextSize: Int, maxTokens: Int) -> (prompt: [Int], maxTokens: Int) {
        let reserved = max(1, min(maxTokens, contextSize / 2))
        let kept = Array(prompt.suffix(max(1, contextSize - reserved)))
        return (kept, max(1, min(maxTokens, contextSize - kept.count)))
    }
}
