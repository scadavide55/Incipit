import Foundation
import Observation

/// A model that is ready to load: downloaded by the app, or added from disk.
struct InstalledModel: Codable, Identifiable, Hashable {
    let id: String
    var catalogID: String?
    var quant: String?
    var name: String
    let format: ModelFormat
    /// Set for models added from disk, which stay where they are.
    var externalPath: String?
    /// The GGUF file inside the model's folder, for downloaded models.
    var fileName: String?
    let size: Int64
    let parameters: Int
    let traits: ModelTraits

    var isExternal: Bool { externalPath != nil }

    func url(modelsFolder: URL) -> URL {
        if let externalPath { return URL(fileURLWithPath: externalPath) }
        let folder = modelsFolder.appendingPathComponent(id, isDirectory: true)
        guard let fileName else { return folder }
        return folder.appendingPathComponent(fileName)
    }
}

/// What is on disk: downloaded models, models added by the user and measured speeds.
@MainActor
@Observable
final class ModelStore {
    static let manifestName = "incipit.json"

    let folder: URL
    private let support: URL
    private let catalog: Catalog
    private(set) var installed: [InstalledModel] = []
    /// Tokens per second seen on this Mac, by model.
    private(set) var measuredSpeeds: [String: Double] = [:]

    private var externalFile: URL { support.appendingPathComponent("library.json") }
    private var speedFile: URL { support.appendingPathComponent("speeds.json") }

    init(support: URL = AppPaths.support, catalog: Catalog = .bundled) {
        self.support = support
        self.catalog = catalog
        folder = support.appendingPathComponent("Models", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        measuredSpeeds = read([String: Double].self, from: speedFile) ?? [:]
        refresh()
    }

    func model(_ id: String) -> InstalledModel? { installed.first { $0.id == id } }

    /// The catalog model in that size, whether it was downloaded or added from disk.
    func model(_ entry: CatalogModel, _ variant: ModelVariant) -> InstalledModel? {
        model(entry.key(for: variant)) ?? installed.first {
            $0.catalogID == entry.id && $0.quant == variant.quant && exists($0)
        }
    }

    /// A file added from disk that is the very one the catalog offers gets its name
    /// and counts as that model. Same length to the byte and same shape is enough:
    /// hashing gigabytes on every start would not be.
    private func recognized(_ model: InstalledModel) -> InstalledModel {
        for entry in catalog.models {
            for variant in entry.variants where variant.files.count == 1 {
                if variant.size == model.size && entry.traits == model.traits {
                    var match = model
                    match.catalogID = entry.id
                    match.quant = variant.quant
                    match.name = entry.name
                    return match
                }
            }
        }
        return model
    }

    func url(of model: InstalledModel) -> URL { model.url(modelsFolder: folder) }

    func exists(_ model: InstalledModel) -> Bool {
        FileManager.default.fileExists(atPath: url(of: model).path)
    }

    /// Whether the files are there and look like a model. It does not read the
    /// weights, so loading can still fail.
    func isUsable(_ model: InstalledModel) -> Bool {
        let url = url(of: model).resolvingSymlinksInPath()
        switch model.format {
        case .gguf:
            guard let file = try? FileHandle(forReadingFrom: url) else { return false }
            defer { try? file.close() }
            return (try? file.read(upToCount: 4)) == Data("GGUF".utf8)
        case .mlx:
            let names = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
            return names.contains { $0.hasSuffix(".safetensors") } && (try? MLXModelInfo(folder: url)) != nil
        }
    }

    /// Reads the folder again. A download counts only once its manifest is there,
    /// which is written after every file has been verified.
    func refresh() {
        let manager = FileManager.default
        let folders = (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        var found = folders.compactMap { directory -> InstalledModel? in
            let manifest = directory.appendingPathComponent(Self.manifestName)
            guard let model = read(InstalledModel.self, from: manifest), exists(model) else { return nil }
            return model
        }
        found += (read([InstalledModel].self, from: externalFile) ?? []).map(recognized)
        installed = found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Marks a finished, verified download as installed.
    func register(_ model: InstalledModel) throws {
        let directory = folder.appendingPathComponent(model.id, isDirectory: true)
        try JSONEncoder().encode(model)
            .write(to: directory.appendingPathComponent(Self.manifestName), options: .atomic)
        refresh()
    }

    /// Downloaded models are erased. Models added from disk are only forgotten.
    func delete(_ model: InstalledModel) throws {
        if model.isExternal {
            saveExternal(installed.filter { $0.isExternal && $0.id != model.id })
        } else {
            try FileManager.default.removeItem(at: folder.appendingPathComponent(model.id, isDirectory: true))
        }
        refresh()
    }

    /// Adds a model file from anywhere on the Mac without moving it.
    func add(_ url: URL) throws -> InstalledModel {
        let path = url.standardizedFileURL.path
        if let existing = installed.first(where: { self.url(of: $0).standardizedFileURL.path == path }) {
            return existing
        }
        let model = try ModelImport.inspect(url)
        saveExternal(installed.filter(\.isExternal) + [model])
        refresh()
        return self.model(model.id) ?? model
    }

    func recordSpeed(_ tokensPerSecond: Double, for id: String) {
        measuredSpeeds[id] = tokensPerSecond
        write(measuredSpeeds, to: speedFile)
    }

    /// Bytes used by the app's models, unfinished downloads included.
    func diskSpaceUsed() -> Int64 {
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey])
        var total: Int64 = 0
        while let file = files?.nextObject() as? URL {
            total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        return total
    }

    private func saveExternal(_ models: [InstalledModel]) {
        write(models, to: externalFile)
    }

    private func read<Value: Decodable>(_ type: Value.Type, from url: URL) -> Value? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private func write<Value: Encodable>(_ value: Value, to url: URL) {
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try? JSONEncoder().encode(value).write(to: url, options: .atomic)
    }
}
