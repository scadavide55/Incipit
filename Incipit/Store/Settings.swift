import SwiftUI

enum Creativity: String, CaseIterable, Identifiable, Codable {
    case focused, balanced, adventurous

    var id: String { rawValue }
    var title: String { rawValue.capitalized }

    var explanation: String {
        switch self {
        case .focused: "Stays close to the most likely words. Predictable and tidy."
        case .balanced: "A good mix of sense and surprise."
        case .adventurous: "Takes more risks. More surprising, and more likely to wander."
        }
    }

    var parameters: SamplingParameters {
        var parameters = SamplingParameters()
        switch self {
        case .focused:
            parameters.temperature = 0.5
            parameters.topP = 0.9
            parameters.repetitionPenalty = 1.15
        case .balanced:
            break
        case .adventurous:
            parameters.temperature = 1.1
            parameters.topP = 0.98
            parameters.topK = 100
            parameters.minP = 0.02
            parameters.repetitionPenalty = 1.08
        }
        return parameters
    }
}

enum EditorFont: String, CaseIterable, Identifiable {
    case newYork, charter, georgia, sanFrancisco, monospaced

    var id: String { rawValue }

    var title: String {
        switch self {
        case .newYork: "New York"
        case .charter: "Charter"
        case .georgia: "Georgia"
        case .sanFrancisco: "San Francisco"
        case .monospaced: "Monospaced"
        }
    }

    func font(size: CGFloat) -> NSFont {
        let system = NSFont.systemFont(ofSize: size)
        switch self {
        case .newYork:
            guard let serif = system.fontDescriptor.withDesign(.serif) else { return system }
            return NSFont(descriptor: serif, size: size) ?? system
        case .charter: return NSFont(name: "Charter-Roman", size: size) ?? system
        case .georgia: return NSFont(name: "Georgia", size: size) ?? system
        case .sanFrancisco: return system
        case .monospaced: return NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        }
    }
}

/// Generation and appearance settings, remembered between launches.
@MainActor
@Observable
final class Settings {
    static let defaultTextSize: Double = 18
    static let textSizeRange: ClosedRange<Double> = 13...30

    private let defaults: UserDefaults

    var parameters: SamplingParameters { didSet { save() } }
    /// Stop sequences as typed, one per line. `\n` stands for a new line.
    var stopText: String { didSet { defaults.set(stopText, forKey: "stopText") } }
    var font: EditorFont { didSet { defaults.set(font.rawValue, forKey: "font") } }
    var textSize: Double { didSet { defaults.set(textSize, forKey: "textSize") } }
    /// Tokens of text a model keeps in view, unless the model allows fewer.
    var contextLimit: Int { didSet { defaults.set(contextLimit, forKey: "contextLimit") } }

    init(defaults: UserDefaults = AppPaths.defaults) {
        self.defaults = defaults
        var parameters = SamplingParameters()
        func stored(_ key: String) -> Double? { defaults.object(forKey: key) as? Double }
        if let value = stored("temperature") { parameters.temperature = value }
        if let value = stored("topP") { parameters.topP = value }
        if let value = stored("topK") { parameters.topK = Int(value) }
        if let value = stored("minP") { parameters.minP = value }
        if let value = stored("repetitionPenalty") { parameters.repetitionPenalty = value }
        if let value = stored("maxTokens") { parameters.maxTokens = Int(value) }
        parameters.seed = stored("seed").map { Int($0) }
        self.parameters = parameters
        stopText = defaults.string(forKey: "stopText") ?? ""
        font = defaults.string(forKey: "font").flatMap(EditorFont.init) ?? .newYork
        textSize = defaults.object(forKey: "textSize") as? Double ?? Self.defaultTextSize
        contextLimit = defaults.object(forKey: "contextLimit") as? Int ?? Estimate.defaultContext
    }

    private func save() {
        defaults.set(parameters.temperature, forKey: "temperature")
        defaults.set(parameters.topP, forKey: "topP")
        defaults.set(Double(parameters.topK), forKey: "topK")
        defaults.set(parameters.minP, forKey: "minP")
        defaults.set(parameters.repetitionPenalty, forKey: "repetitionPenalty")
        defaults.set(Double(parameters.maxTokens), forKey: "maxTokens")
        if let seed = parameters.seed {
            defaults.set(Double(seed), forKey: "seed")
        } else {
            defaults.removeObject(forKey: "seed")
        }
    }

    /// The preset matching the sampling values, or `nil` when they were tuned by hand.
    var creativity: Creativity? {
        get {
            Creativity.allCases.first { preset in
                let other = preset.parameters
                return parameters.temperature == other.temperature && parameters.topP == other.topP
                    && parameters.topK == other.topK && parameters.minP == other.minP
                    && parameters.repetitionPenalty == other.repetitionPenalty
            }
        }
        set {
            guard let newValue else { return }
            var updated = newValue.parameters
            updated.maxTokens = parameters.maxTokens
            updated.seed = parameters.seed
            parameters = updated
        }
    }

    var effectiveParameters: SamplingParameters {
        var result = parameters
        result.stopSequences = stopText.split(separator: "\n")
            .map { $0.replacingOccurrences(of: "\\n", with: "\n") }
            .filter { !$0.isEmpty }
        return result
    }

    func reset() {
        parameters = SamplingParameters()
        stopText = ""
        font = .newYork
        textSize = Self.defaultTextSize
        contextLimit = Estimate.defaultContext
    }
}
