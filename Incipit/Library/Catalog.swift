import Foundation

struct ModelFile: Codable, Hashable {
    let name: String
    let size: Int64
    /// Large files have a SHA-256 on Hugging Face; small ones only their Git blob hash.
    let sha256: String?
    let gitSha1: String?
}

struct ModelVariant: Codable, Hashable, Identifiable {
    let quant: String
    let files: [ModelFile]

    var id: String { quant }
    var size: Int64 { files.reduce(0) { $0 + $1.size } }
}

enum ModelGroup: String, Codable, CaseIterable, Identifiable {
    case classics, small, medium, large

    var id: String { rawValue }
    var title: String { rawValue.capitalized }

    var explanation: String {
        switch self {
        case .classics: "Early models, strange and charming."
        case .small: "Quick on any Mac."
        case .medium: "Better writing, more memory."
        case .large: "The most capable. Some need more than 16 GB of memory."
        }
    }
}

enum ModelFormat: String, Codable {
    case gguf, mlx
    var title: String { rawValue.uppercased() }
}

/// What the memory and speed estimates need to know about a model's inside.
struct ModelTraits: Codable, Hashable {
    let architecture: String
    let contextLength: Int
    /// Layers that keep a cache of the text read so far.
    let cacheLayers: Int
    let cacheHeads: Int
    let keyLength: Int
    let valueLength: Int
    /// Share of the weights read for each word. Below 1 for mixture-of-experts models.
    let activeFraction: Double
}

struct CatalogModel: Codable, Identifiable, Hashable {
    let id: String
    let group: ModelGroup
    let name: String
    let summary: String
    let format: ModelFormat
    let repo: String
    let revision: String
    let license: String
    let licenseNote: String?
    let recommended: Bool?
    let enabled: Bool?
    let parameters: Int
    let architecture: String
    let contextLength: Int
    let cacheLayers: Int
    let cacheHeads: Int
    let keyLength: Int
    let valueLength: Int
    let activeFraction: Double
    /// The first one is the default.
    let variants: [ModelVariant]

    var traits: ModelTraits {
        ModelTraits(architecture: architecture, contextLength: contextLength, cacheLayers: cacheLayers,
                    cacheHeads: cacheHeads, keyLength: keyLength, valueLength: valueLength,
                    activeFraction: activeFraction)
    }

    var sourceURL: URL { URL(string: "https://huggingface.co/\(repo)")! }

    var licenseTitle: String {
        switch license {
        case "mit": "MIT"
        case "apache-2.0": "Apache 2.0"
        case "gemma": "Gemma Terms of Use"
        default: license
        }
    }

    /// Identifies one downloadable size of this model.
    func key(for variant: ModelVariant) -> String { "\(id)-\(variant.quant.lowercased())" }

    func variant(for quant: String?) -> ModelVariant {
        variants.first { $0.quant == quant } ?? variants[0]
    }
}

struct Catalog: Codable {
    let models: [CatalogModel]

    /// Entries whose engine is ready.
    var visible: [CatalogModel] { models.filter { $0.enabled != false } }

    func model(_ id: String) -> CatalogModel? { models.first { $0.id == id } }

    static let bundled: Catalog = {
        guard let url = Bundle.main.url(forResource: "catalog", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let catalog = try? JSONDecoder().decode(Catalog.self, from: data) else {
            assertionFailure("The bundled catalog.json could not be read.")
            return Catalog(models: [])
        }
        return catalog
    }()
}

enum Format {
    static func bytes(_ count: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        // "0 KB" rather than "Zero KB" at the start of a download.
        formatter.allowsNonnumericFormatting = false
        return formatter.string(fromByteCount: count)
    }

    /// Memory is counted in powers of two, the way Macs are sold.
    static func memory(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .memory)
    }

    static func parameters(_ count: Int) -> String {
        count >= 1_000_000_000
            ? String(format: "%.1fB", Double(count) / 1e9).replacingOccurrences(of: ".0B", with: "B")
            : "\(Int((Double(count) / 1e6).rounded()))M"
    }

    static func context(_ tokens: Int) -> String {
        if tokens >= 1_024_000 { return "\(Int((Double(tokens) / 1_024_000).rounded()))M" }
        return tokens >= 1024 ? "\((tokens / 1024).formatted())K" : "\(tokens)"
    }

    static func duration(_ seconds: Double) -> String {
        if seconds < 60 { return "\(max(1, Int(seconds.rounded()))) s" }
        if seconds < 3600 { return "\(Int((seconds / 60).rounded())) min" }
        return "\(Int(seconds / 3600)) h \(Int(seconds.truncatingRemainder(dividingBy: 3600) / 60)) min"
    }
}
