import XCTest
import CryptoKit
@testable import Incipit

/// A 16 GB M5, the Mac the estimates were checked on.
private let testMac = Hardware(chip: "Apple M5", memory: 17_179_869_184,
                               gpuMemory: 12_713_000_000, bandwidth: 153)

final class EstimateTests: XCTestCase {
    private func fit(_ id: String, context: Int = 8192) throws -> Fit {
        let entry = try XCTUnwrap(Catalog.bundled.model(id))
        let required = Estimate.memory(weights: entry.variants[0].size, traits: entry.traits, contextLimit: context)
        return Estimate.fit(required: required, hardware: testMac)
    }

    func testFitOnA16GBMac() throws {
        XCTAssertEqual(try fit("gpt2-xl"), .great)
        XCTAssertEqual(try fit("qwen3.5-9b"), .great)
        XCTAssertEqual(try fit("mistral-small-24b"), .tooBig)
        XCTAssertEqual(try fit("qwen3.5-35b-a3b"), .tooBig)
    }

    func testContextChangesTheAnswer() throws {
        XCTAssertEqual(try fit("mistral-nemo-12b", context: 8192), .great)
        XCTAssertEqual(try fit("mistral-nemo-12b", context: 16384), .tight)
        XCTAssertEqual(try fit("mistral-nemo-12b", context: 32768), .tooBig)
    }

    func testNotTiedToOneMac() throws {
        let small = Hardware(chip: "Apple M1", memory: 8_589_934_592, gpuMemory: 5_700_000_000, bandwidth: 68)
        let large = Hardware(chip: "Apple M4 Max", memory: 68_719_476_736, gpuMemory: 51_500_000_000, bandwidth: 546)
        let entry = try XCTUnwrap(Catalog.bundled.model("qwen3.5-9b"))
        let required = Estimate.memory(weights: entry.variants[0].size, traits: entry.traits, contextLimit: 8192)
        XCTAssertEqual(Estimate.fit(required: required, hardware: small), .tooBig)
        XCTAssertEqual(Estimate.fit(required: required, hardware: large), .great)
    }

    func testContextIsCapped() {
        XCTAssertEqual(Estimate.context(limit: Estimate.defaultContext, modelMaximum: 262_144), 8192)
        XCTAssertEqual(Estimate.context(limit: Estimate.defaultContext, modelMaximum: 1024), 1024)
    }

    func testSpeed() throws {
        let xl = try XCTUnwrap(Estimate.speed(weights: 1_749_953_344, activeFraction: 1, hardware: testMac))
        XCTAssertEqual(xl, 59, accuracy: 6, "GPT-2 XL measured about 59 tokens/s")
        let moe = try XCTUnwrap(Estimate.speed(weights: 18_000_000_000, activeFraction: 0.11, hardware: testMac))
        let dense = try XCTUnwrap(Estimate.speed(weights: 18_000_000_000, activeFraction: 1, hardware: testMac))
        XCTAssertGreaterThan(moe, dense * 5)
        let unknown = Hardware(chip: "Apple M99", memory: 1, gpuMemory: 1, bandwidth: nil)
        XCTAssertNil(Estimate.speed(weights: 1_000_000, activeFraction: 1, hardware: unknown))
    }

    func testBandwidthTable() {
        XCTAssertEqual(Hardware.bandwidth(chip: "Apple M5", gpuCores: 8), 153)
        XCTAssertEqual(Hardware.bandwidth(chip: "Apple M4 Max", gpuCores: 32), 410)
        XCTAssertEqual(Hardware.bandwidth(chip: "Apple M4 Max", gpuCores: 40), 546)
        XCTAssertNil(Hardware.bandwidth(chip: "Apple M4 Max", gpuCores: nil))
        XCTAssertNil(Hardware.bandwidth(chip: "Apple M12", gpuCores: 10))
    }

    func testThisMac() {
        let mac = Hardware.current
        print("GENERATED: \(mac.chip), memory \(mac.memory), GPU \(mac.gpuMemory), bandwidth \(mac.bandwidth ?? 0)")
        XCTAssertGreaterThan(mac.gpuMemory, 0)
    }
}

final class CatalogTests: XCTestCase {
    func testEveryEntryIsUsable() {
        let catalog = Catalog.bundled
        XCTAssertEqual(Set(catalog.models.map(\.id)).count, catalog.models.count)
        XCTAssertEqual(catalog.visible.count, 22)
        XCTAssertEqual(catalog.models.filter { $0.recommended == true }.map(\.id), ["gpt2-xl"])
        for model in catalog.models {
            XCTAssertFalse(model.name.localizedCaseInsensitiveContains("instruct"), model.id)
            XCTAssertFalse(model.repo.localizedCaseInsensitiveContains("instruct"), model.id)
            for file in model.variants.flatMap(\.files) {
                XCTAssertGreaterThan(file.size, 0, file.name)
                XCTAssertTrue(file.sha256?.count == 64 || file.gitSha1?.count == 40, file.name)
            }
            if model.format == .gguf {
                XCTAssertTrue(ModelImport.ggufArchitectures.contains(model.architecture), model.architecture)
            }
        }
    }

    /// The name says the size, so a count far from it is a catalog mistake.
    func testParameterCountsMatchTheNames() {
        let expected = ["gpt2-small": "124M", "gpt2-medium": "355M", "gpt2-large": "774M", "gpt2-xl": "1.6B",
                        "smollm2-135m": "135M", "smollm2-360m": "362M", "qwen3-0.6b": "596M"]
        for (id, count) in expected {
            XCTAssertEqual(Catalog.bundled.model(id).map { Format.parameters($0.parameters) }, count, id)
        }
        for model in Catalog.bundled.models {
            guard let size = model.name.split(separator: " ").compactMap({ part -> Double? in
                part.hasSuffix("B") ? Double(part.dropLast()) : nil
            }).first else { continue }
            XCTAssertEqual(Double(model.parameters) / 1e9, size, accuracy: size * 0.2, model.id)
        }
    }

    func testSetupOffersExist() {
        for id in SetupGuide.offered { XCTAssertNotNil(Catalog.bundled.model(id), id) }
    }
}

@MainActor
final class ImportTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    private func file(_ name: String, _ data: Data) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    /// A GGUF header with one key: the architecture.
    private func gguf(architecture: String) -> Data {
        var data = Data("GGUF".utf8)
        func add<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        func add(_ text: String) { add(UInt64(text.utf8.count)); data.append(contentsOf: text.utf8) }
        add(UInt32(3)); add(UInt64(0)); add(UInt64(1))
        add("general.architecture"); add(UInt32(8)); add(architecture)
        return data
    }

    func testWrongFilesAreExplained() throws {
        let store = ModelStore(support: folder.appendingPathComponent("support"))
        let cases: [(URL, String)] = [
            (try file("notes.txt", Data("hello".utf8)), ".gguf"),
            (try file("broken.gguf", Data("hello".utf8)), "not a complete GGUF"),
            (try file("speech.gguf", gguf(architecture: "t5encoder")), "cannot write text"),
            (try file("vision.gguf", gguf(architecture: "clip")), "image-reading"),
        ]
        for (url, expected) in cases {
            XCTAssertThrowsError(try store.add(url)) { error in
                XCTAssertTrue(error.localizedDescription.contains(expected), error.localizedDescription)
            }
        }
        XCTAssertTrue(store.installed.isEmpty)
    }

    func testAddedModelStaysWhereItIsAndIsOnlyForgotten() throws {
        let url = try file("tiny.gguf", gguf(architecture: "gpt2"))
        let support = folder.appendingPathComponent("support")
        let store = ModelStore(support: support)
        let added = try store.add(url)
        XCTAssertEqual(try store.add(url).id, added.id, "Adding the same file twice keeps one entry")
        XCTAssertEqual(ModelStore(support: support).installed.map(\.id), [added.id])
        try store.delete(added)
        XCTAssertTrue(store.installed.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    /// The file header and the catalog must agree, or added and downloaded models
    /// would get different estimates.
    func testHeaderMatchesCatalog() throws {
        let url = LlamaBackendTests.modelURL
        try XCTSkipUnless(FileManager.default.fileExists(atPath: url.path))
        let store = ModelStore(support: folder.appendingPathComponent("support"))
        let added = try store.add(url)
        XCTAssertEqual(added.name, "GPT-2 XL")
        XCTAssertEqual(added.traits, Catalog.bundled.model("gpt2-xl")?.traits)
    }
}

/// Downloads from a local server that can be slowed, cut off or made to corrupt files.
@MainActor
final class DownloadTests: XCTestCase {
    private var folder: URL!
    private var server: Process!
    private var base: URL!
    private var log: URL!
    private var store: ModelStore!
    private var catalog: Catalog!
    private var manager: DownloadManager!

    private let weights = Data((0..<600_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) })
    private let config = Data("{\"n\": 1}\n".utf8)

    private var model: CatalogModel { catalog.models[0] }
    private var variant: ModelVariant { model.variants[0] }
    private var key: String { model.key(for: variant) }
    private var support: URL { folder.appendingPathComponent("support") }

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let files = folder.appendingPathComponent("hub/test/tiny/resolve/abc")
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        try weights.write(to: files.appendingPathComponent("tiny.gguf"))
        try config.write(to: files.appendingPathComponent("config.json"))

        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("scripts/test-server.py")
        log = folder.appendingPathComponent("server.log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        server = Process()
        server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        server.arguments = ["-I", script.path, folder.appendingPathComponent("hub").path]
        let output = Pipe()
        server.standardOutput = output
        server.standardError = try FileHandle(forWritingTo: log)
        try server.run()
        let line = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
        let port = try XCTUnwrap(Int(line.trimmingCharacters(in: .whitespacesAndNewlines)))
        base = URL(string: "http://127.0.0.1:\(port)")!

        func hex(_ digest: some Sequence<UInt8>) -> String { digest.map { String(format: "%02x", $0) }.joined() }
        let json: [String: Any] = ["models": [[
            "id": "tiny", "group": "small", "name": "Tiny", "summary": "", "format": "gguf",
            "repo": "test/tiny", "revision": "abc", "license": "mit", "parameters": 1, "architecture": "gpt2",
            "contextLength": 64, "cacheLayers": 1, "cacheHeads": 1, "keyLength": 1, "valueLength": 1,
            "activeFraction": 1.0,
            "variants": [["quant": "Q8_0", "files": [
                ["name": "tiny.gguf", "size": weights.count, "sha256": hex(SHA256.hash(data: weights))],
                ["name": "config.json", "size": config.count,
                 "gitSha1": hex(Insecure.SHA1.hash(data: Data("blob \(config.count)\u{0}".utf8) + config))],
            ]]],
        ]]]
        catalog = try JSONDecoder().decode(Catalog.self, from: JSONSerialization.data(withJSONObject: json))
        store = ModelStore(support: support)
        manager = DownloadManager(store: store, catalog: catalog, base: base, support: support)
    }

    override func tearDown() async throws {
        server.terminate()
        try? FileManager.default.removeItem(at: folder)
    }

    private func control(_ query: String) async throws {
        _ = try await URLSession.shared.data(from: URL(string: "\(base.absoluteString)/_control?\(query)")!)
    }

    private func wait(_ what: String, timeout: TimeInterval = 10, until condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > end { return XCTFail("Timed out waiting for \(what)") }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    private var partSize: Int64 {
        FileFetcher.size(of: store.folder.appendingPathComponent("\(key)/tiny.gguf.part"))
    }

    private var failure: String? {
        if case .failed(let message) = manager.job(key)?.state { return message }
        return nil
    }

    private func assertInstalled(file: StaticString = #filePath, line: UInt = #line) throws {
        let installed = try XCTUnwrap(store.model(key), file: file, line: line)
        XCTAssertEqual(try Data(contentsOf: store.url(of: installed)), weights, file: file, line: line)
        XCTAssertTrue(manager.jobs.isEmpty, file: file, line: line)
    }

    private var requests: String { (try? String(contentsOf: log, encoding: .utf8)) ?? "" }

    func testDownloadVerifiesAndInstalls() async throws {
        var announced: InstalledModel?
        manager.onInstalled = { announced = $0 }
        manager.start(model, variant)
        try await wait("install") { store.model(key) != nil }
        try assertInstalled()
        XCTAssertEqual(announced?.id, key)
    }

    func testPauseAndResumeContinueFromWhereItStopped() async throws {
        try await control("rate=300000")
        manager.start(model, variant)
        try await wait("first bytes") { partSize > 50_000 }
        manager.pause(key)
        XCTAssertEqual(manager.job(key)?.state, .paused)
        try await Task.sleep(nanoseconds: 300_000_000)
        let paused = partSize
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(partSize, paused, "Nothing arrives while paused")
        XCTAssertLessThan(paused, Int64(weights.count))
        XCTAssertNil(store.model(key), "An unfinished download is not installed")

        try await control("rate=0")
        manager.resume(key)
        try await wait("install") { store.model(key) != nil }
        try assertInstalled()
        XCTAssertTrue(requests.contains("tiny.gguf from \(paused)"), requests)
    }

    func testLostConnectionKeepsThePartAndRetryFinishes() async throws {
        try await control("drop=200000")
        manager.start(model, variant)
        try await wait("failure") { failure != nil }
        XCTAssertTrue(failure?.contains("connection was lost") == true, failure ?? "")
        XCTAssertGreaterThan(partSize, 0)
        XCTAssertNil(store.model(key))

        try await control("drop=0")
        manager.resume(key)
        try await wait("install") { store.model(key) != nil }
        try assertInstalled()
    }

    func testCancelRemovesTheFiles() async throws {
        try await control("rate=300000")
        manager.start(model, variant)
        try await wait("first bytes") { partSize > 0 }
        manager.cancel(key)
        XCTAssertTrue(manager.jobs.isEmpty)
        let target = store.folder.appendingPathComponent(key)
        try await wait("removal") { !FileManager.default.fileExists(atPath: target.path) }
        XCTAssertTrue(store.installed.isEmpty)
    }

    func testDamagedFileIsRejected() async throws {
        try await control("corrupt=1")
        manager.start(model, variant)
        try await wait("failure") { failure != nil }
        XCTAssertEqual(failure, DownloadError.damaged.message)
        XCTAssertNil(store.model(key))
        XCTAssertEqual(partSize, 0)
    }

    func testResumesAfterRelaunch() async throws {
        // What a quit in the middle of a download leaves behind.
        let target = store.folder.appendingPathComponent(key)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try weights.prefix(100_000).write(to: target.appendingPathComponent("tiny.gguf.part"))
        try Data("[{\"modelID\":\"tiny\",\"quant\":\"Q8_0\",\"paused\":false}]".utf8)
            .write(to: support.appendingPathComponent("downloads.json"))
        XCTAssertNil(store.model(key))

        manager.restore()
        try await wait("install") { store.model(key) != nil }
        try assertInstalled()
        XCTAssertTrue(requests.contains("tiny.gguf from 100000"), requests)
    }

    func testUnreachableServerGivesAPlainMessage() async throws {
        manager = DownloadManager(store: store, catalog: catalog,
                                  base: URL(string: "http://127.0.0.1:1")!, support: support)
        manager.start(model, variant)
        try await wait("failure") { failure != nil }
        XCTAssertTrue(failure?.contains("could not be reached") == true, failure ?? "")
    }
}

@MainActor
final class RecognitionTests: XCTestCase {
    /// The user's own copy of a catalog file shows up as that model.
    func testAnAddedCatalogFileIsRecognized() throws {
        let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("gpt2/gpt2-xl.gguf")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: file.path), "No GPT-2 XL on this Mac")
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: support) }
        let store = ModelStore(support: support)
        let added = try store.add(file)
        XCTAssertEqual(added.catalogID, "gpt2-xl")
        XCTAssertEqual(added.name, "GPT-2 XL")
        let entry = try XCTUnwrap(Catalog.bundled.model("gpt2-xl"))
        XCTAssertEqual(store.model(entry, entry.variants[0])?.id, added.id)
        XCTAssertTrue(added.isExternal)
    }
}
