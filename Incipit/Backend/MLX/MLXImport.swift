import Foundation

/// Checks a folder the user wants to add as an MLX model.
extension ModelImport {
    /// Model kinds that mlx-swift-lm 3.33.0 runs, and the two this app adds.
    static let mlxArchitectures: Set<String> = [
        "mistral", "mixtral", "llama", "phi", "phi3", "phimoe", "gemma", "gemma2", "gemma3", "gemma3_text",
        "gemma3n", "gemma4", "gemma4_unified", "gemma4_text", "qwen2", "qwen3", "qwen3_moe", "qwen3_next",
        "qwen3_5", "qwen3_5_moe", "qwen3_5_text", "qwen3_8", "qwen3_8_moe", "qwen3_8_text",
        "prism_hadamard_qwen35", "nanbeige", "minicpm", "starcoder2", "cohere", "openelm", "internlm2",
        "deepseek_v2", "deepseek_v3", "granite", "helium", "granitemoehybrid", "mimo", "mimo_v2_flash",
        "minimax", "glm4", "glm4_moe", "glm4_moe_lite", "acereason", "falcon_h1", "bitnet", "smollm3",
        "ernie4_5", "lfm2", "lfm3", "baichuan_m1", "exaone4", "gpt_oss", "lille-130m", "olmoe", "olmo2",
        "olmo3", "mellum", "bailing_moe", "lfm2_moe", "nanochat", "nemotron_h", "nemotron_h_puzzle", "afmoe",
        "jamba", "mamba2", "mistral3", "apertus", "hunyuan_v1_dense", "nemotron_labs_diffusion", "gpt2",
        "openai-gpt",
    ]

    static func inspectMLXFolder(_ folder: URL) throws -> InstalledModel {
        let name = folderName(folder)
        let chosen = folder
        let folder = folder.resolvingSymlinksInPath()
        let manager = FileManager.default
        func has(_ file: String) -> Bool {
            manager.fileExists(atPath: folder.appendingPathComponent(file).path)
        }
        let files = (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let weights = files.filter { $0.pathExtension == "safetensors" }
        guard has("config.json"), !weights.isEmpty else {
            throw BackendError("“\(folder.lastPathComponent)” is not a model folder. An MLX model folder holds a config.json file and files ending in .safetensors. For other models, choose a file ending in .gguf.")
        }
        let info = try MLXModelInfo(folder: folder)

        guard mlxArchitectures.contains(info.modelType) else {
            throw BackendError("This model is a “\(info.modelType)” model, a kind that cannot write text in Incipit.")
        }
        let configuration = try Data(contentsOf: folder.appendingPathComponent("config.json"))

        let needed = ["gpt2", "openai-gpt"].contains(info.modelType) ? ["vocab.json", "merges.txt"] : ["tokenizer.json"]
        if let missing = needed.first(where: { !has($0) }) {
            throw BackendError("“\(name)” is missing \(missing), which is needed to read text.")
        }

        let config = (try JSONSerialization.jsonObject(with: configuration)) as? [String: Any] ?? [:]
        let bits = (config["quantization"] as? [String: Any])?["bits"] as? Int
        var size: Int64 = 0
        var parameters = 0
        for file in weights {
            let real = file.resolvingSymlinksInPath()
            size += Int64((try? real.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
            parameters += try parameterCount(of: real, quantizedBits: bits)
        }
        return InstalledModel(
            id: "file-\(UUID().uuidString.lowercased())", name: name, format: .mlx,
            externalPath: chosen.standardizedFileURL.path, size: size,
            parameters: parameters, traits: traits(config: config, info: info))
    }

    /// Folders in the Hugging Face cache are named after a revision; the model's
    /// name is two levels up, as `models--owner--name`.
    private static func folderName(_ folder: URL) -> String {
        guard folder.deletingLastPathComponent().lastPathComponent == "snapshots" else {
            return folder.lastPathComponent
        }
        let repository = folder.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
        return repository.components(separatedBy: "--").last ?? repository
    }

    private static func traits(config: [String: Any], info: MLXModelInfo) -> ModelTraits {
        let text = config["text_config"] as? [String: Any] ?? config
        func number(_ keys: String...) -> Int? {
            keys.lazy.compactMap { text[$0] as? Int }.first
        }
        let layers = number("num_hidden_layers", "n_layer") ?? 32
        let heads = max(1, number("num_attention_heads", "n_head") ?? 32)
        let width = number("hidden_size", "n_embd") ?? 4096
        let keyLength = number("head_dim") ?? width / heads
        return ModelTraits(
            architecture: info.modelType, contextLength: info.contextLength ?? 2048, cacheLayers: layers,
            cacheHeads: number("num_key_value_heads") ?? heads, keyLength: keyLength, valueLength: keyLength,
            activeFraction: 1)
    }

    /// A safetensors file starts with the length of a JSON list of its tensors.
    private static func parameterCount(of file: URL, quantizedBits: Int?) throws -> Int {
        let damaged = BackendError("“\(file.lastPathComponent)” is not a complete model file.")
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        guard let prefix = try handle.read(upToCount: 8), prefix.count == 8 else { throw damaged }
        let length = prefix.reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        guard length > 0, length < 100_000_000, let data = try handle.read(upToCount: Int(length)),
              let header = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw damaged }
        return header.values.reduce(0) { total, entry in
            guard let tensor = entry as? [String: Any], let shape = tensor["shape"] as? [Int] else { return total }
            var count = shape.reduce(1, *)
            // Quantized weights pack several values into each 32-bit number.
            if let quantizedBits, tensor["dtype"] as? String == "U32" { count *= 32 / quantizedBits }
            return total + count
        }
    }
}
