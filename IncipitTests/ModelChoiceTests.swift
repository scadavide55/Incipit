import XCTest
@testable import Incipit

final class IsolationTests: XCTestCase {
    func testTestsNeverUseTheRealDataFolderOrSettings() {
        let real = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Incipit", isDirectory: true)
        XCTAssertTrue(AppPaths.isTesting)
        XCTAssertNotEqual(AppPaths.support.standardizedFileURL.path, real.standardizedFileURL.path)
        XCTAssertFalse(AppPaths.defaults === UserDefaults.standard)
        #if DEBUG
        XCTAssertEqual(Bundle.main.bundleIdentifier, "io.github.scadavide55.incipit.debug")
        #endif
    }
}

private final class FakeBackend: TextBackend {
    let contextSize = 64
    func tokenize(_ text: String) async throws -> [Int] { [] }
    func generate(prompt: [Int], parameters: SamplingParameters) -> AsyncThrowingStream<GenerationEvent, Error> {
        AsyncThrowingStream { $0.finish() }
    }
    func shutdown() {}
}

/// Which model the app opens with.
@MainActor
final class ModelChoiceTests: XCTestCase {
    private var folder = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    private lazy var store = ModelStore(support: folder)
    /// Models the pretend engine refuses to open.
    private var broken: Set<String> = []

    override func setUp() async throws { forgetLastModel() }

    override func tearDown() async throws {
        forgetLastModel()
        try? FileManager.default.removeItem(at: folder)
    }

    private func forgetLastModel() {
        AppPaths.defaults.removeObject(forKey: "modelKey")
        AppPaths.defaults.removeObject(forKey: "modelName")
    }

    private func remember(_ id: String, _ name: String) {
        AppPaths.defaults.set(id, forKey: "modelKey")
        AppPaths.defaults.set(name, forKey: "modelName")
    }

    private var lastUsed: String? { AppPaths.defaults.string(forKey: "modelKey") }

    /// A downloaded model as the app leaves it on disk.
    @discardableResult
    private func install(_ id: String, name: String, size: Int64, format: ModelFormat = .gguf) throws -> InstalledModel {
        let directory = store.folder.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if format == .gguf {
            try Data("GGUF".utf8).write(to: directory.appendingPathComponent("model.gguf"))
        } else {
            try Data(#"{"model_type": "openai-gpt"}"#.utf8).write(to: directory.appendingPathComponent("config.json"))
            try Data().write(to: directory.appendingPathComponent("model.safetensors"))
        }
        let traits = ModelTraits(architecture: "gpt2", contextLength: 64, cacheLayers: 1, cacheHeads: 1,
                                 keyLength: 1, valueLength: 1, activeFraction: 1)
        let model = InstalledModel(id: id, name: name, format: format,
                                   fileName: format == .gguf ? "model.gguf" : nil,
                                   size: size, parameters: 1, traits: traits)
        try store.register(model)
        return model
    }

    /// Opens the app's model and waits for it to finish loading.
    private func open() async throws -> AppModel {
        let app = AppModel(
            history: HistoryStore(directory: folder.appendingPathComponent("History")), store: store,
            loader: { [unowned self] model, _, _ in
                if await broken.contains(model.id) { throw BackendError("The engine refused it.") }
                return FakeBackend()
            })
        app.restoreModel()
        try await settle(app)
        return app
    }

    private func settle(_ app: AppModel) async throws {
        for _ in 0..<1000 {
            guard case .loading = app.modelState else { return }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        XCTFail("The model never finished loading.")
    }

    func testTheLastModelOpensWithoutAMessage() async throws {
        try install("small", name: "Small", size: 1)
        try install("big", name: "Big", size: 2)
        remember("big", "Big")
        let app = try await open()
        XCTAssertEqual(app.modelState, .ready("Big"))
        XCTAssertNil(app.notice)
    }

    func testAMissingModelIsReplacedAndNamed() async throws {
        try install("small", name: "Small", size: 1)
        try install("big", name: "Big", size: 2)
        remember("gone", "GPT-1")
        let app = try await open()
        XCTAssertEqual(app.modelState, .ready("Small"))
        XCTAssertEqual(app.notice, "“GPT-1” could not be opened, so Incipit loaded “Small” instead.")
        XCTAssertEqual(lastUsed, "small")
    }

    func testAModelWithoutItsConfigIsReplaced() async throws {
        let damaged = try install("gpt1", name: "GPT-1", size: 1, format: .mlx)
        try install("other", name: "Other", size: 2)
        try FileManager.default.removeItem(at: store.url(of: damaged).appendingPathComponent("config.json"))
        remember("gpt1", "GPT-1")
        let app = try await open()
        XCTAssertEqual(app.modelState, .ready("Other"))
        XCTAssertEqual(app.notice, "“GPT-1” could not be opened, so Incipit loaded “Other” instead.")
    }

    func testAModelTheEngineRefusesIsReplaced() async throws {
        try install("a", name: "A", size: 1)
        try install("b", name: "B", size: 2)
        try install("c", name: "C", size: 3)
        remember("c", "C")
        broken = ["c", "a"]
        let app = try await open()
        XCTAssertEqual(app.modelState, .ready("B"))
        XCTAssertEqual(app.notice, "“C” could not be opened, so Incipit loaded “B” instead.")
    }

    func testWithNothingElseInstalledItSaysWhy() async throws {
        remember("gone", "GPT-1")
        let app = try await open()
        XCTAssertEqual(app.modelState,
                       .failed("“GPT-1” is missing or damaged, and there is no other model to load."))
    }

    func testAModelThatFailsToOpenDoesNotBecomeTheLastUsed() async throws {
        try install("a", name: "A", size: 1)
        let b = try install("b", name: "B", size: 2)
        remember("a", "A")
        let app = try await open()
        broken = ["b"]
        app.load(b)
        try await settle(app)
        XCTAssertEqual(app.modelState, .failed("The engine refused it."))
        XCTAssertEqual(lastUsed, "a")
    }

    func testDeletingTheLastModelLeavesNothingToReport() async throws {
        try install("a", name: "A", size: 1)
        let b = try install("b", name: "B", size: 2)
        remember("b", "B")
        try await open().delete(b)
        let app = try await open()
        XCTAssertEqual(app.modelState, .ready("A"))
        XCTAssertNil(app.notice)
    }

    func testCancellingWithNoDownloadKeepsTheInstalledModel() async throws {
        let model = try install("tiny-q8_0", name: "Tiny", size: 1)
        let downloads = DownloadManager(store: store, catalog: .bundled, support: folder)
        downloads.cancel(model.id)
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertTrue(store.exists(model))
    }
}
