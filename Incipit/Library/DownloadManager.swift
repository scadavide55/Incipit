import Foundation
import CryptoKit
import Observation

struct DownloadJob: Identifiable, Equatable {
    enum State: Equatable {
        case downloading, paused, verifying
        case failed(String)
    }

    /// The model's key: catalog entry and quantization.
    let id: String
    let modelID: String
    let quant: String
    let name: String
    let total: Int64
    var state: State
    var received: Int64 = 0
    /// Bytes per second over the last few seconds.
    var speed: Double = 0

    var fraction: Double { total > 0 ? min(1, Double(received) / Double(total)) : 0 }
    var secondsLeft: Double? { speed > 1000 ? Double(max(0, total - received)) / speed : nil }
    var isActive: Bool { state == .downloading || state == .verifying }
}

/// Downloads catalog models. Unfinished files end in `.part`; a model is listed as
/// installed only after every file has been checked against Hugging Face.
@MainActor
@Observable
final class DownloadManager {
    nonisolated static var hub: URL {
        #if DEBUG
        // Points downloads at a local test server.
        if let override = ProcessInfo.processInfo.environment["INCIPIT_HF_BASE"], let url = URL(string: override) {
            return url
        }
        #endif
        return URL(string: "https://huggingface.co")!
    }

    private(set) var jobs: [DownloadJob] = []
    @ObservationIgnored var onInstalled: ((InstalledModel) -> Void)?

    @ObservationIgnored private let store: ModelStore
    @ObservationIgnored private let catalog: Catalog
    @ObservationIgnored private let base: URL
    @ObservationIgnored private let stateFile: URL
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var samples: [String: [(time: Date, bytes: Int64)]] = [:]
    /// Free space to leave on the disk.
    static let diskMargin: Int64 = 500_000_000

    private struct Saved: Codable {
        let modelID: String
        let quant: String
        let paused: Bool
    }

    init(store: ModelStore, catalog: Catalog, base: URL = DownloadManager.hub, support: URL = AppPaths.support) {
        self.store = store
        self.catalog = catalog
        self.base = base
        stateFile = support.appendingPathComponent("downloads.json")
    }

    func job(_ id: String) -> DownloadJob? { jobs.first { $0.id == id } }

    /// Continues the downloads that were running when the app last closed.
    func restore() {
        guard let data = try? Data(contentsOf: stateFile),
              let saved = try? JSONDecoder().decode([Saved].self, from: data) else { return }
        for entry in saved where job("\(entry.modelID)-\(entry.quant.lowercased())") == nil {
            guard let model = catalog.model(entry.modelID) else { continue }
            add(model, model.variant(for: entry.quant), paused: entry.paused)
        }
    }

    func start(_ model: CatalogModel, _ variant: ModelVariant) {
        let key = model.key(for: variant)
        if job(key) != nil { return resume(key) }
        guard store.model(key) == nil else { return }
        add(model, variant, paused: false)
    }

    func pause(_ id: String) {
        guard job(id)?.isActive == true else { return }
        tasks.removeValue(forKey: id)?.cancel()
        update(id) { $0.state = .paused; $0.speed = 0 }
        save()
    }

    /// Also used to retry a failed download.
    func resume(_ id: String) {
        guard let job = job(id), !job.isActive, let model = catalog.model(job.modelID) else { return }
        run(model, model.variant(for: job.quant), id: id)
    }

    func cancel(_ id: String) {
        // With no download to cancel, the folder holds an installed model.
        guard job(id) != nil else { return }
        let task = tasks.removeValue(forKey: id)
        task?.cancel()
        jobs.removeAll { $0.id == id }
        save()
        let folder = store.folder.appendingPathComponent(id, isDirectory: true)
        Task {
            // Wait for the writer to let go of the file before removing it.
            await task?.value
            if job(id) == nil { try? FileManager.default.removeItem(at: folder) }
        }
    }

    private func add(_ model: CatalogModel, _ variant: ModelVariant, paused: Bool) {
        let key = model.key(for: variant)
        var job = DownloadJob(id: key, modelID: model.id, quant: variant.quant, name: model.name,
                              total: variant.size, state: .paused)
        job.received = bytesOnDisk(key, variant)
        jobs.append(job)
        save()
        if !paused { run(model, variant, id: key) }
    }

    private func bytesOnDisk(_ key: String, _ variant: ModelVariant) -> Int64 {
        let folder = store.folder.appendingPathComponent(key, isDirectory: true)
        return variant.files.reduce(0) { total, file in
            let final = folder.appendingPathComponent(file.name)
            let size = FileFetcher.size(of: final)
            return total + (size > 0 ? size : FileFetcher.size(of: final.appendingPathExtension("part")))
        }
    }

    private func run(_ model: CatalogModel, _ variant: ModelVariant, id: String) {
        update(id) { $0.state = .downloading; $0.speed = 0 }
        samples[id] = []
        save()
        let previous = tasks[id]
        tasks[id] = Task {
            await previous?.value
            do {
                try await download(model, variant, id: id)
                tasks[id] = nil
            } catch {
                // Pausing and cancelling already set the state.
                if Task.isCancelled { return }
                tasks[id] = nil
                update(id) { $0.state = .failed(DownloadError.explain(error).message); $0.speed = 0 }
                save()
            }
        }
    }

    private func download(_ model: CatalogModel, _ variant: ModelVariant, id: String) async throws {
        let folder = store.folder.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try checkSpace(needed: variant.size - bytesOnDisk(id, variant))

        var done: Int64 = 0
        for file in variant.files {
            let final = folder.appendingPathComponent(file.name)
            let part = final.appendingPathExtension("part")
            if FileFetcher.size(of: final) != file.size {
                let url = base.appendingPathComponent(model.repo).appendingPathComponent("resolve")
                    .appendingPathComponent(model.revision).appendingPathComponent(file.name)
                let before = done
                try await FileFetcher.fetch(url, to: part, expectedSize: file.size) { [weak self] bytes in
                    Task { @MainActor in self?.received(before + bytes, for: id) }
                }
            }
            done += file.size
            received(done, for: id)
        }

        try Task.checkCancellation()
        update(id) { $0.state = .verifying; $0.speed = 0 }
        let published = await publishedFiles(model)
        for file in variant.files {
            let final = folder.appendingPathComponent(file.name)
            let part = final.appendingPathExtension("part")
            guard FileManager.default.fileExists(atPath: part.path) else { continue }
            let expected = published[file.name] ?? file
            guard try await Self.verify(part, expected: expected) else {
                try? FileManager.default.removeItem(at: part)
                throw DownloadError.damaged
            }
            try? FileManager.default.removeItem(at: final)
            try FileManager.default.moveItem(at: part, to: final)
        }

        try Task.checkCancellation()
        let installed = InstalledModel(
            id: id, catalogID: model.id, quant: variant.quant, name: model.name, format: model.format,
            fileName: model.format == .gguf ? variant.files[0].name : nil,
            size: variant.size, parameters: model.parameters, traits: model.traits)
        try store.register(installed)
        jobs.removeAll { $0.id == id }
        save()
        onInstalled?(installed)
    }

    private func checkSpace(needed: Int64) throws {
        let values = try store.folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let free = values.volumeAvailableCapacityForImportantUsage else { return }
        if needed + Self.diskMargin > free {
            throw DownloadError(message: "Not enough free space: this needs \(Format.bytes(needed + Self.diskMargin)) and the disk has \(Format.bytes(free)). Free some space, then press Retry.")
        }
    }

    /// Sizes and hashes as Hugging Face lists them now. The catalog's own copy is
    /// used when the listing cannot be fetched.
    private func publishedFiles(_ model: CatalogModel) async -> [String: ModelFile] {
        struct Entry: Decodable {
            struct LFS: Decodable { let oid: String; let size: Int64 }
            let path: String
            let oid: String
            let size: Int64
            let lfs: LFS?
        }
        let url = base.appendingPathComponent("api/models").appendingPathComponent(model.repo)
            .appendingPathComponent("tree").appendingPathComponent(model.revision)
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return [:] }
        return Dictionary(entries.map { entry in
            (entry.path, ModelFile(name: entry.path, size: entry.size, sha256: entry.lfs?.oid,
                                   gitSha1: entry.lfs == nil ? entry.oid : nil))
        }, uniquingKeysWith: { first, _ in first })
    }

    nonisolated static func verify(_ url: URL, expected: ModelFile) async throws -> Bool {
        let work = Task.detached(priority: .userInitiated) { () throws -> Bool in
            let size = FileFetcher.size(of: url)
            guard size == expected.size else { return false }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var sha256 = SHA256()
            var sha1 = Insecure.SHA1()
            // Git hashes small files together with a short header.
            sha1.update(data: Data("blob \(size)\u{0}".utf8))
            var finished = false
            while !finished {
                try Task.checkCancellation()
                try autoreleasepool {
                    let chunk = try handle.read(upToCount: 4 << 20) ?? Data()
                    finished = chunk.isEmpty
                    if expected.sha256 != nil { sha256.update(data: chunk) } else { sha1.update(data: chunk) }
                }
            }
            if let hash = expected.sha256 { return hex(sha256.finalize()) == hash }
            if let hash = expected.gitSha1 { return hex(sha1.finalize()) == hash }
            return false
        }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    nonisolated private static func hex(_ digest: some Sequence<UInt8>) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    private func received(_ bytes: Int64, for id: String) {
        guard job(id)?.state == .downloading else { return }
        let now = Date()
        var window = samples[id] ?? []
        window.append((now, bytes))
        window.removeAll { now.timeIntervalSince($0.time) > 5 }
        samples[id] = window
        update(id) { job in
            job.received = bytes
            if let first = window.first, now.timeIntervalSince(first.time) > 0.5 {
                job.speed = Double(bytes - first.bytes) / now.timeIntervalSince(first.time)
            }
        }
    }

    private func update(_ id: String, _ change: (inout DownloadJob) -> Void) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        change(&jobs[index])
    }

    private func save() {
        let saved = jobs.map { Saved(modelID: $0.modelID, quant: $0.quant, paused: $0.state == .paused) }
        try? FileManager.default.createDirectory(at: stateFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(saved).write(to: stateFile, options: .atomic)
    }
}
