import Foundation

/// Checks a file the user wants to add and explains in plain words when it cannot be used.
enum ModelImport {
    /// Architectures the bundled llama.cpp (b13368) can continue text with.
    static let ggufArchitectures: Set<String> = [
        "llama", "llama4", "deci", "falcon", "grok", "gpt2", "gptj", "gptneox", "mpt", "baichuan", "starcoder",
        "refact", "bloom", "stablelm", "qwen", "qwen2", "qwen2moe", "qwen2vl", "qwen3", "qwen3moe", "qwen3next",
        "qwen3vl", "qwen3vlmoe", "qwen35", "qwen35moe", "phi2", "phi3", "phimoe", "plamo", "plamo2", "plamo3",
        "codeshell", "orion", "internlm2", "minicpm", "minicpm3", "gemma", "gemma2", "gemma3", "gemma3n", "gemma4",
        "starcoder2", "mamba", "mamba2", "jamba", "falcon-h1", "xverse", "command-r", "cohere2", "cohere2moe",
        "dbrx", "olmo", "olmo2", "olmoe", "openelm", "arctic", "deepseek", "deepseek2", "deepseek32", "chatglm",
        "glm4", "glm4moe", "bitnet", "jais", "jais2", "nemotron", "nemotron_h", "nemotron_h_moe", "exaone",
        "exaone4", "exaone-moe", "rwkv6", "rwkv6qwen2", "rwkv7", "arwkv7", "granite", "granitemoe",
        "granitehybrid", "chameleon", "plm", "bailingmoe", "bailingmoe2", "arcee", "afmoe", "ernie4_5",
        "ernie4_5-moe", "hunyuan-moe", "hunyuan-dense", "smollm3", "gpt-oss", "lfm2", "lfm2moe", "smallthinker",
        "seed_oss", "apertus", "minimax-m2", "mistral3", "mistral4",
    ]

    static func inspect(_ url: URL) throws -> InstalledModel {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            throw BackendError("“\(url.lastPathComponent)” could not be found.")
        }
        if isDirectory.boolValue {
            throw BackendError("“\(url.lastPathComponent)” is a folder. Choose a model file ending in .gguf.")
        }
        return try inspectGGUF(url)
    }

    private static func inspectGGUF(_ url: URL) throws -> InstalledModel {
        guard url.pathExtension.lowercased() == "gguf" else {
            throw BackendError("Incipit reads model files ending in .gguf. “\(url.lastPathComponent)” is a different kind of file.")
        }
        let metadata = try GGUFMetadata.read(from: url)
        if metadata.architecture == "clip" {
            throw BackendError("This file is only the image-reading part of a model. Choose the main model file instead.")
        }
        guard ggufArchitectures.contains(metadata.architecture) else {
            throw BackendError("This model is a “\(metadata.architecture)” model, a kind that cannot write text in Incipit. It may be made for another job, such as searching or speech, or be newer than the engine inside the app.")
        }
        var size = fileSize(url)
        if metadata.splitCount > 1 { size = try splitSize(of: url, count: metadata.splitCount) }
        let name = ModelName.tidy(metadata.name ?? url.deletingPathExtension().lastPathComponent)
        return InstalledModel(
            id: "file-\(UUID().uuidString.lowercased())", name: name, format: .gguf,
            externalPath: url.standardizedFileURL.path, size: size,
            parameters: metadata.parameterCount, traits: metadata.traits)
    }

    private static func fileSize(_ url: URL) -> Int64 {
        Int64((try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
    }

    /// Large models come in pieces named `…-00001-of-00003.gguf`.
    private static func splitSize(of url: URL, count: Int) throws -> Int64 {
        let name = url.lastPathComponent
        guard let range = name.range(of: "-00001-of-") else {
            throw BackendError("This model is split into \(count) files. Choose the one numbered 00001.")
        }
        return try (1...count).reduce(Int64(0)) { total, number in
            let piece = name.replacingCharacters(in: range, with: String(format: "-%05d-of-", number))
            let pieceURL = url.deletingLastPathComponent().appendingPathComponent(piece)
            guard FileManager.default.fileExists(atPath: pieceURL.path) else {
                throw BackendError("This model is split into \(count) files and “\(piece)” is missing from the folder.")
            }
            return total + fileSize(pieceURL)
        }
    }
}
