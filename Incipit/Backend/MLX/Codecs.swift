import Foundation
import Tokenizers

/// Turns text into token numbers and back. Bytes are returned per token, because
/// one character can be spread over several tokens.
protocol TextCodec: Sendable {
    func encode(_ text: String) async throws -> [Int]
    /// What a token adds to the text, given the token before it.
    func bytes(of id: Int, after previous: Int?) -> [UInt8]
}

private func readVocabulary(_ folder: URL) throws -> [String: Int] {
    let data = try Data(contentsOf: folder.appendingPathComponent("vocab.json"))
    return try JSONDecoder().decode([String: Int].self, from: data)
}

/// Byte-pair merging: repeatedly joins the neighbouring pair that ranks first.
private struct PairMerger: Sendable {
    private struct Pair: Hashable, Sendable {
        let left: String, right: String
    }
    private let ranks: [Pair: Int]

    init(mergesIn folder: URL) throws {
        let text = try String(contentsOf: folder.appendingPathComponent("merges.txt"), encoding: .utf8)
        var ranks: [Pair: Int] = [:]
        for (index, line) in text.split(separator: "\n").enumerated() where !line.hasPrefix("#version") {
            let parts = line.split(separator: " ")
            guard parts.count == 2 else { continue }
            ranks[Pair(left: String(parts[0]), right: String(parts[1]))] = index
        }
        self.ranks = ranks
    }

    func merge(_ symbols: [String]) -> [String] {
        var symbols = symbols
        while symbols.count > 1 {
            var best: (rank: Int, pair: Pair)?
            for index in 0..<symbols.count - 1 {
                let pair = Pair(left: symbols[index], right: symbols[index + 1])
                if let rank = ranks[pair], rank < best?.rank ?? .max { best = (rank, pair) }
            }
            guard let best else { break }
            var merged: [String] = []
            var index = 0
            while index < symbols.count {
                if index + 1 < symbols.count, symbols[index] == best.pair.left, symbols[index + 1] == best.pair.right {
                    merged.append(best.pair.left + best.pair.right)
                    index += 2
                } else {
                    merged.append(symbols[index])
                    index += 1
                }
            }
            symbols = merged
        }
        return symbols
    }
}

/// GPT-2's scheme: every byte gets a printable stand-in character.
private enum ByteAlphabet {
    static let characters: [Character] = {
        var next: UInt32 = 256
        return (0...255).map { byte -> Character in
            if (33...126).contains(byte) || (161...172).contains(byte) || (174...255).contains(byte) {
                return Character(UnicodeScalar(UInt32(byte))!)
            }
            defer { next += 1 }
            return Character(UnicodeScalar(next)!)
        }
    }()

    static let bytes: [Character: UInt8] = Dictionary(
        uniqueKeysWithValues: characters.enumerated().map { ($1, UInt8($0)) })

    static func decode(_ token: String) -> [UInt8] {
        token.compactMap { bytes[$0] }
    }
}

struct GPT2Codec: TextCodec {
    private static let endOfText = "<|endoftext|>"

    private let vocabulary: [String: Int]
    private let tokens: [Int: String]
    private let merger: PairMerger

    init(folder: URL) throws {
        vocabulary = try readVocabulary(folder)
        tokens = Dictionary(uniqueKeysWithValues: vocabulary.map { ($1, $0) })
        merger = try PairMerger(mergesIn: folder)
    }

    // Contractions, then runs of letters, digits or other marks, each with the
    // space before them; then whitespace.
    private static let words = try! NSRegularExpression(
        pattern: #"'s|'t|'re|'ve|'m|'ll|'d| ?\p{L}+| ?\p{N}+| ?[^\s\p{L}\p{N}]+|\s+(?!\S)|\s+"#)

    func encode(_ text: String) async throws -> [Int] {
        var result: [Int] = []
        let sections = text.components(separatedBy: Self.endOfText)
        for (index, section) in sections.enumerated() {
            if index > 0, let id = vocabulary[Self.endOfText] { result.append(id) }
            let string = section as NSString
            for match in Self.words.matches(in: section, range: NSRange(location: 0, length: string.length)) {
                let word = string.substring(with: match.range)
                let symbols = word.utf8.map { String(ByteAlphabet.characters[Int($0)]) }
                result += merger.merge(symbols).compactMap { vocabulary[$0] }
            }
        }
        return result
    }

    func bytes(of id: Int, after previous: Int?) -> [UInt8] {
        guard let token = tokens[id] else { return [] }
        return token == Self.endOfText ? [] : ByteAlphabet.decode(token)
    }
}

/// GPT-1's scheme: lower-case words, punctuation split off, and `</w>` marking
/// the end of each word.
struct GPT1Codec: TextCodec {
    private static let wordEnd = "</w>"

    private let vocabulary: [String: Int]
    private let tokens: [Int: String]
    private let merger: PairMerger
    private let unknown: Int

    init(folder: URL) throws {
        vocabulary = try readVocabulary(folder)
        tokens = Dictionary(uniqueKeysWithValues: vocabulary.map { ($1, $0) })
        merger = try PairMerger(mergesIn: folder)
        unknown = vocabulary["<unk>"] ?? 0
    }

    func encode(_ text: String) async throws -> [Int] {
        words(in: text).flatMap { word -> [Int] in
            var symbols = word.unicodeScalars.map { String($0) }
            symbols[symbols.count - 1] += Self.wordEnd
            return merger.merge(symbols).map { vocabulary[$0] ?? unknown }
        }
    }

    /// Cleans and lower-cases the way BERT does, which this tokenizer follows.
    private func words(in text: String) -> [String] {
        var cleaned = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\t", "\n", "\r":
                cleaned += " "
            case _ where scalar.value == 0 || scalar.value == 0xFFFD:
                continue
            case _ where [.control, .format, .privateUse, .surrogate, .unassigned].contains(scalar.properties.generalCategory):
                continue
            case _ where scalar.properties.generalCategory == .spaceSeparator:
                cleaned += " "
            case _ where Self.isIdeograph(scalar):
                cleaned += " \(scalar) "
            default:
                cleaned.unicodeScalars.append(scalar)
            }
        }
        // Lower case, then drop accents.
        let plain = cleaned.lowercased().decomposedStringWithCanonicalMapping.unicodeScalars
            .filter { $0.properties.generalCategory != .nonspacingMark }

        var words: [String] = []
        var current = String.UnicodeScalarView()
        func finish() {
            if !current.isEmpty { words.append(String(current)) }
            current = String.UnicodeScalarView()
        }
        for scalar in plain {
            if scalar == " " {
                finish()
            } else if Self.isPunctuation(scalar) {
                finish()
                words.append(String(scalar))
            } else {
                current.append(scalar)
            }
        }
        finish()
        return words
    }

    private static func isPunctuation(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 33...47, 58...64, 91...96, 123...126: return true
        default:
            switch scalar.properties.generalCategory {
            case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation,
                 .initialPunctuation, .finalPunctuation, .otherPunctuation: return true
            default: return false
            }
        }
    }

    private static func isIdeograph(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0x20000...0x2A6DF, 0x2A700...0x2CEAF,
             0xF900...0xFAFF, 0x2F800...0x2FA1F: return true
        default: return false
        }
    }

    /// The model only knows words, so the spaces between them are put back here:
    /// before each new word, but not before closing punctuation.
    func bytes(of id: Int, after previous: Int?) -> [UInt8] {
        guard let token = tokens[id], id != unknown, token != "<pad>" else { return [] }
        var word = token.replacingOccurrences(of: Self.wordEnd, with: "")
        if word.hasPrefix("\n") { return Array(word.utf8) }
        let before = previous.flatMap { tokens[$0] }
        let startsWord = before?.hasSuffix(Self.wordEnd) ?? true
        let closing: Set<String> = [".", ",", "!", "?", ";", ":", "%", ")", "]", "}", "'", "n't",
                                    "'s", "'m", "'d", "'re", "'ve", "'ll"]
        let opening: Set<String> = ["(</w>", "[</w>", "{</w>", "\n</w>"]
        // Typed text splits "it's" into three tokens; the last one stays attached.
        let endsContraction = before == "'</w>" && ["s", "t", "m", "d", "re", "ve", "ll"].contains(word)
        if startsWord && !closing.contains(word) && !endsContraction && !(before.map(opening.contains) ?? false) {
            word = " " + word
        }
        return Array(word.utf8)
    }
}

/// Every other model: the swift-transformers tokenizer, with each token's bytes
/// read from the same `tokenizer.json`.
struct HubCodec: TextCodec, @unchecked Sendable {
    private let tokenizer: any Tokenizer
    private let pieces: [Int: [UInt8]]

    static func load(folder: URL) async throws -> HubCodec {
        let tokenizer = try await AutoTokenizer.from(modelFolder: folder)
        let data = try Data(contentsOf: folder.appendingPathComponent("tokenizer.json"))
        guard let file = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let model = file["model"] as? [String: Any] else {
            throw BackendError("This model's tokenizer.json cannot be read.")
        }
        var vocabulary: [String: Int] = [:]
        if let entries = model["vocab"] as? [String: Int] {
            vocabulary = entries
        } else if let entries = model["vocab"] as? [[Any]] {
            for (id, entry) in entries.enumerated() {
                if let token = entry.first as? String { vocabulary[token] = id }
            }
        }
        let byteLevel = Self.usesByteLevel(file["decoder"])
        var pieces: [Int: [UInt8]] = [:]
        for (token, id) in vocabulary {
            pieces[id] = byteLevel ? ByteAlphabet.decode(token) : Self.sentencePiece(token)
        }
        // Added tokens are written as they are; the special ones add nothing to the text.
        for added in file["added_tokens"] as? [[String: Any]] ?? [] {
            guard let id = added["id"] as? Int, let content = added["content"] as? String else { continue }
            pieces[id] = added["special"] as? Bool == true ? [] : Array(content.utf8)
        }
        return HubCodec(tokenizer: tokenizer, pieces: pieces)
    }

    private static func usesByteLevel(_ decoder: Any?) -> Bool {
        guard let decoder = decoder as? [String: Any] else { return false }
        if decoder["type"] as? String == "ByteLevel" { return true }
        return (decoder["decoders"] as? [Any] ?? []).contains(where: usesByteLevel)
    }

    /// `▁` stands for a space, and `<0x0A>` for a single byte.
    private static func sentencePiece(_ token: String) -> [UInt8] {
        if token.hasPrefix("<0x"), token.hasSuffix(">"), let byte = UInt8(token.dropFirst(3).dropLast(), radix: 16) {
            return [byte]
        }
        return Array(token.replacingOccurrences(of: "▁", with: " ").utf8)
    }

    func encode(_ text: String) async throws -> [Int] {
        tokenizer.encode(text: text, addSpecialTokens: true)
    }

    func bytes(of id: Int, after previous: Int?) -> [UInt8] {
        pieces[id] ?? []
    }
}
