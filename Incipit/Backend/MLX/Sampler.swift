import Foundation

/// Picks the next token from the model's scores, in the same order llama.cpp uses:
/// repetition penalty, top-k, top-p, min-p, then temperature.
struct Sampler {
    let parameters: SamplingParameters
    private var random: SplitMix64

    init(parameters: SamplingParameters) {
        self.parameters = parameters
        let seed = parameters.seed.map { UInt64(truncatingIfNeeded: $0) } ?? UInt64.random(in: .min ... .max)
        random = SplitMix64(state: seed)
    }

    /// - Parameter recent: the tokens the repetition penalty looks at.
    mutating func pick(logits: [Float], recent: ArraySlice<Int>) -> (id: Int, probability: Double,
                                                                     alternatives: [(id: Int, probability: Double)]) {
        // Probabilities shown to the user are the model's own, before any setting.
        let raw = Self.softmax(logits)
        let alternatives = Self.largest(raw, count: SamplingParameters.alternativeCount)
            .map { (id: $0, probability: Double(raw[$0])) }

        var scores = logits
        let penalty = Float(parameters.repetitionPenalty)
        if penalty != 1 {
            for id in Set(recent) where scores.indices.contains(id) {
                scores[id] = scores[id] > 0 ? scores[id] / penalty : scores[id] * penalty
            }
        }

        if parameters.temperature <= 0 {
            let id = scores.indices.max { scores[$0] < scores[$1] } ?? 0
            return (id, Double(raw[id]), alternatives)
        }

        let limit = parameters.topK > 0 ? min(parameters.topK, scores.count) : scores.count
        var candidates = Self.largest(scores, count: limit)
        let top = scores[candidates[0]]
        var weights = candidates.map { exp(scores[$0] - top) }

        // Candidates are sorted, so top-p and min-p both keep a prefix.
        if parameters.topP < 1 {
            let target = Float(parameters.topP) * weights.reduce(0, +)
            var sum: Float = 0
            var kept = 0
            while kept < weights.count && sum < target {
                sum += weights[kept]
                kept += 1
            }
            candidates = Array(candidates.prefix(max(1, kept)))
            weights = Array(weights.prefix(max(1, kept)))
        }
        if parameters.minP > 0 {
            let floor = Float(parameters.minP) * weights[0]
            let kept = max(1, weights.firstIndex { $0 < floor } ?? weights.count)
            candidates = Array(candidates.prefix(kept))
        }

        let temperature = Float(parameters.temperature)
        let warmed = candidates.map { exp((scores[$0] - top) / temperature) }
        var draw = Float(random.unit()) * warmed.reduce(0, +)
        var chosen = candidates[candidates.count - 1]
        for (id, weight) in zip(candidates, warmed) {
            draw -= weight
            if draw <= 0 {
                chosen = id
                break
            }
        }
        return (chosen, Double(raw[chosen]), alternatives)
    }

    static func softmax(_ logits: [Float]) -> [Float] {
        let top = logits.max() ?? 0
        var result = logits.map { exp($0 - top) }
        let total = result.reduce(0, +)
        for index in result.indices { result[index] /= total }
        return result
    }

    /// Indices of the `count` largest values, largest first.
    static func largest(_ values: [Float], count: Int) -> [Int] {
        guard count < values.count / 8 else {
            return Array(values.indices.sorted { values[$0] > values[$1] }.prefix(count))
        }
        var best: [Int] = []
        best.reserveCapacity(count + 1)
        for index in values.indices {
            let value = values[index]
            if best.count == count && value <= values[best[count - 1]] { continue }
            var position = best.count
            while position > 0 && values[best[position - 1]] < value { position -= 1 }
            best.insert(index, at: position)
            if best.count > count { best.removeLast() }
        }
        return best
    }
}

/// A small seeded generator, so that a fixed seed repeats the same text.
struct SplitMix64 {
    var state: UInt64

    mutating func unit() -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        value ^= value >> 31
        return Double(value >> 11) / Double(1 << 53)
    }
}

/// Turns the bytes of successive tokens into text: characters only once they are
/// whole, and nothing from a stop sequence onwards.
struct TextAssembler {
    private let stops: [[UInt8]]
    private var held: [UInt8] = []
    private(set) var stopped = false

    init(stopSequences: [String]) {
        stops = stopSequences.filter { !$0.isEmpty }.map { Array($0.utf8) }
    }

    mutating func add(_ bytes: [UInt8]) -> String {
        guard !stopped else { return "" }
        held += bytes
        for stop in stops {
            if let at = Self.firstIndex(of: stop, in: held) {
                stopped = true
                defer { held = [] }
                return String(decoding: held[..<at], as: UTF8.self)
            }
        }
        // Keep back an ending that could still grow into a stop sequence.
        var safe = held.count
        for stop in stops {
            var length = min(stop.count - 1, held.count)
            while length > 0 && !held.suffix(length).elementsEqual(stop.prefix(length)) { length -= 1 }
            safe = min(safe, held.count - length)
        }
        safe = Self.wholeCharacters(held, upTo: safe)
        let text = String(decoding: held[..<safe], as: UTF8.self)
        held.removeFirst(safe)
        return text
    }

    /// Whatever is still waiting when generation ends.
    mutating func finish() -> String {
        defer { held = [] }
        return stopped ? "" : String(decoding: held, as: UTF8.self)
    }

    private static func firstIndex(of needle: [UInt8], in haystack: [UInt8]) -> Int? {
        guard haystack.count >= needle.count else { return nil }
        return (0...(haystack.count - needle.count)).first {
            haystack[$0..<$0 + needle.count].elementsEqual(needle)
        }
    }

    /// Shortens `count` so it does not end inside a multi-byte character.
    private static func wholeCharacters(_ bytes: [UInt8], upTo count: Int) -> Int {
        var start = count - 1
        while start >= 0 && count - start <= 4 {
            let byte = bytes[start]
            if byte & 0xC0 == 0x80 {
                start -= 1
                continue
            }
            let width = byte < 0x80 ? 1 : byte & 0xE0 == 0xC0 ? 2 : byte & 0xF0 == 0xE0 ? 3 : 4
            return count - start < width ? start : count
        }
        return count
    }
}
