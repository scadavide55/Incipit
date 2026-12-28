import SwiftUI
import AppKit
import UniformTypeIdentifiers

enum ModelState: Equatable {
    case none
    case loading(String)
    case ready(String)
    case failed(String)

    var name: String? {
        switch self {
        case .loading(let name), .ready(let name): name
        case .none, .failed: nil
        }
    }
}

/// The token the user clicked, and where it is on screen.
struct TokenSelection: Equatable {
    let mark: TokenMark
    let rect: NSRect
}

@MainActor
@Observable
final class AppModel {
    let settings = Settings()
    let history: HistoryStore
    let catalog = Catalog.bundled
    let hardware = Hardware.current
    let store: ModelStore
    let downloads: DownloadManager
    let setup = SetupGuide()
    @ObservationIgnored let editor = EditorController()

    private(set) var modelState: ModelState = .none
    /// The model that is loaded or loading.
    private(set) var loadedModel: InstalledModel?
    /// Why a file the user chose could not be added.
    var importProblem: String?
    /// The one place that shows `importProblem`, so it never appears twice.
    private(set) var importProblemHost = ImportHost.main

    enum ImportHost { case main, setup, library }
    private(set) var isGenerating = false
    private(set) var waitingForFirstToken = false
    private(set) var tokensPerSecond: Double?
    private(set) var contextUsed: Int?
    private(set) var contextSize: Int?
    private(set) var isTextEmpty = true
    private(set) var canUndoGeneration = false
    private(set) var documentID = UUID()
    /// Shown above the bottom bar until the next action.
    var notice: String?
    var showPreview = false
    var showInspector = false
    var sidebarVisibility: NavigationSplitViewVisibility = .detailOnly

    @ObservationIgnored private var backend: TextBackend?
    @ObservationIgnored private var generation: Task<Void, Never>?
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var counting: Task<Void, Never>?
    @ObservationIgnored private var documentCreated = Date()
    /// Texts emptied in this session, so that Undo goes back to the same one.
    @ObservationIgnored private var cleared: [TextDocument] = []
    @ObservationIgnored private var tokenPopover: NSPopover?

    var isReady: Bool { if case .ready = modelState { true } else { false } }
    var canContinue: Bool { isReady && !isGenerating && !isTextEmpty }

    /// Starts the engine for a model. Tests put their own in.
    typealias Loader = (InstalledModel, URL, Int) async throws -> TextBackend

    static let engine: Loader = { model, url, contextLimit in
        switch model.format {
        case .gguf: try await LlamaBackend.load(modelURL: url, contextLimit: contextLimit)
        case .mlx: try await MLXBackend.load(folder: url, contextLimit: contextLimit)
        }
    }

    @ObservationIgnored private let loader: Loader

    init(history: HistoryStore? = nil, store: ModelStore? = nil, loader: @escaping Loader = AppModel.engine) {
        self.history = history ?? HistoryStore()
        self.loader = loader
        let store = store ?? ModelStore()
        self.store = store
        downloads = DownloadManager(store: store, catalog: Catalog.bundled)
        downloads.onInstalled = { [weak self] in self?.downloadFinished($0) }
        editor.onChange = { [weak self] in self?.textChanged() }
        editor.onClear = { [weak self] in self?.textCleared($0) }
        editor.onTokenClick = { [weak self] in self?.showAlternatives(for: $0, at: $1) }
        editor.onEscape = { [weak self] in
            guard let self, isGenerating else { return false }
            stop()
            return true
        }
        if let latest = self.history.documents.first { open(latest) }
    }

    // MARK: Model

    /// Loads the last model used and continues unfinished downloads.
    func start() {
        guard !AppPaths.isTesting else { return }
        downloads.restore()
        setup.presentIfNeeded()
        guard backend == nil, loading == nil else { return }
        #if DEBUG
        // Only as a launch argument: a saved setting must not pick the model.
        let arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        if let path = arguments["modelPath"] as? String {
            return addModel(from: URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
        }
        #endif
        restoreModel()
    }

    /// Loads the model used last. If it is missing or cannot be opened, loads another
    /// installed one and says so.
    func restoreModel() {
        let key = AppPaths.defaults.string(forKey: "modelKey")
        let last = key.flatMap(store.model)
        let lost: String? = key.map { _ in
            (last?.name ?? AppPaths.defaults.string(forKey: "modelName")).map { "“\($0)”" }
                ?? "The model you used last"
        }
        if let last, store.isUsable(last) {
            load(last, restoring: Restore(lost: lost))
        } else if let other = fallback(excluding: key.map { [$0] } ?? []) {
            load(other, restoring: Restore(lost: lost, tried: key.map { [$0] } ?? []))
        } else if let lost {
            modelState = .failed("\(lost) is missing or damaged, and there is no other model to load.")
        }
    }

    /// The smallest other model that looks whole: the quickest to load and the most
    /// likely to fit in memory.
    private func fallback(excluding tried: Set<String>) -> InstalledModel? {
        store.installed
            .filter { !tried.contains($0.id) && store.isUsable($0) }
            .min { $0.size < $1.size }
    }

    func chooseModel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "gguf") ?? .data]
        panel.canChooseDirectories = true
        panel.message = "Choose a model file ending in .gguf, or an MLX model folder"
        panel.prompt = "Add Model"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        addModel(from: url)
    }

    /// Adds a model from disk to the library and loads it.
    func addModel(from url: URL, reportingIn host: ImportHost? = nil) {
        do {
            load(try store.add(url))
        } catch {
            report(error.localizedDescription, in: host)
        }
    }

    private func report(_ problem: String, in host: ImportHost?) {
        let inLibrary = NSApp.keyWindow?.identifier?.rawValue.hasPrefix(LibraryView.windowID) == true
        importProblemHost = host ?? (setup.isPresented ? .setup : inLibrary ? .library : .main)
        importProblem = problem
    }

    /// Loads a model the user chose.
    func load(_ model: InstalledModel) {
        notice = nil
        load(model, restoring: nil)
    }

    /// Set when the app, not the user, is choosing the model.
    private struct Restore {
        /// How to name the model that was wanted, if there was one.
        var lost: String?
        var tried: Set<String> = []
    }

    private func load(_ model: InstalledModel, restoring: Restore?) {
        stop()
        closeAlternatives()
        loading?.cancel()
        backend?.shutdown()
        backend = nil
        contextUsed = nil
        contextSize = nil
        tokensPerSecond = nil
        loadedModel = model
        let name = model.name
        let url = store.url(of: model)
        let limit = settings.contextLimit
        modelState = .loading(name)
        loading = Task {
            do {
                guard store.isUsable(model) else {
                    throw BackendError("“\(name)” is missing or damaged. Download it or add it again from the library.")
                }
                let loaded = try await loader(model, url, limit)
                guard !Task.isCancelled else { return loaded.shutdown() }
                backend = loaded
                contextSize = loaded.contextSize
                modelState = .ready(name)
                // Only a model that opened counts as the last one used.
                AppPaths.defaults.set(model.id, forKey: "modelKey")
                AppPaths.defaults.set(name, forKey: "modelName")
                if let restoring, let lost = restoring.lost, !restoring.tried.isEmpty {
                    notice = "\(lost) could not be opened, so Incipit loaded “\(name)” instead."
                }
                countContext()
            } catch {
                if Task.isCancelled { return }
                store.refresh()
                if var restoring {
                    restoring.tried.insert(model.id)
                    if let other = fallback(excluding: restoring.tried) {
                        return load(other, restoring: restoring)
                    }
                }
                modelState = .failed(error.localizedDescription)
            }
            loading = nil
        }
    }

    func unload() {
        stop()
        closeAlternatives()
        loading?.cancel()
        loading = nil
        backend?.shutdown()
        backend = nil
        loadedModel = nil
        contextUsed = nil
        contextSize = nil
        tokensPerSecond = nil
        modelState = .none
    }

    func delete(_ model: InstalledModel) {
        if loadedModel?.id == model.id { unload() }
        do {
            try store.delete(model)
            // Removed on purpose, so the next launch has nothing to report.
            if AppPaths.defaults.string(forKey: "modelKey") == model.id {
                AppPaths.defaults.removeObject(forKey: "modelKey")
                AppPaths.defaults.removeObject(forKey: "modelName")
            }
        } catch {
            report("The model could not be deleted: \(error.localizedDescription)", in: .library)
        }
    }

    /// The model engine sets aside memory for the context when it loads.
    func contextLimitChanged() {
        guard let model = loadedModel else { return }
        let wanted = Estimate.context(limit: settings.contextLimit, modelMaximum: model.traits.contextLength)
        if wanted != contextSize { load(model, restoring: Restore(lost: "“\(model.name)”")) }
    }

    private func downloadFinished(_ model: InstalledModel) {
        // The setup guide loads the model the user picked there.
        if setup.isPresented {
            if setup.chosenKey == model.id { load(model) }
        } else if loadedModel == nil {
            load(model)
        } else if case .failed = modelState {
            load(model)
        }
    }

    func shutdown() {
        stop()
        loading?.cancel()
        flushSave()
        backend?.shutdown()
        backend = nil
    }

    // MARK: Generation

    func continueText() {
        guard canContinue else { return }
        generate(at: editor.length, generation: editor.nextGeneration, forced: nil)
    }

    func undoGeneration() {
        guard !isGenerating else { return }
        closeAlternatives()
        editor.undoLastGeneration()
    }

    func retry() {
        guard isReady, !isGenerating, canUndoGeneration else { return }
        closeAlternatives()
        let generationID = editor.nextGeneration
        guard let location = editor.undoLastGeneration() else { return }
        // A fixed seed would only repeat the same words.
        generate(at: location, generation: generationID, forced: nil, newSeed: true)
    }

    /// Puts another token in place of a generated one and continues from there.
    func replace(_ mark: TokenMark, with candidate: TokenCandidate) {
        closeAlternatives()
        guard isReady, !isGenerating, let id = editor.generation(at: mark.location) else { return }
        editor.removeGenerated(from: mark.location)
        guard !candidate.isEndOfText else { return }
        let alternatives = mark.token.alternatives
        let token = GeneratedToken(id: candidate.id, bytes: candidate.bytes,
                                   probability: candidate.probability, alternatives: alternatives)
        generate(at: mark.location, generation: id, forced: token)
    }

    private func generate(at location: Int, generation id: Int, forced: GeneratedToken?, newSeed: Bool = false) {
        guard let backend else { return }
        var parameters = settings.effectiveParameters
        if newSeed, parameters.seed != nil { parameters.seed = Int.random(in: 0..<Int(Int32.max)) }
        let before = editor.text(upTo: location)
        guard !before.isEmpty else { return }

        notice = nil
        isGenerating = true
        waitingForFirstToken = true
        tokensPerSecond = nil
        editor.beginGeneration(id, at: location)

        generation = Task {
            var produced = 0
            var firstToken: Date?
            var spaces = TrailingSpaces(before)
            do {
                var prompt = try await backend.tokenize(spaces.prompt)
                try Task.checkCancellation()
                if let forced {
                    prompt.append(forced.id)
                    let (text, tokens) = spaces.absorb(String(decoding: forced.bytes, as: UTF8.self), [forced])
                    editor.append(text: text, tokens: tokens, highlight: true)
                    produced = 1
                    parameters.maxTokens -= 1
                }
                let window = ContextWindow.fit(prompt: prompt, contextSize: backend.contextSize,
                                               maxTokens: max(1, parameters.maxTokens))
                parameters.maxTokens = window.maxTokens
                contextUsed = window.prompt.count
                if window.prompt.count < prompt.count {
                    notice = "The text is longer than this model can read, so it continues from the most recent part."
                }
                for try await event in backend.generate(prompt: window.prompt, parameters: parameters) {
                    try Task.checkCancellation()
                    switch event {
                    case .chunk(let piece, let new):
                        let (text, tokens) = spaces.absorb(piece, new)
                        waitingForFirstToken = false
                        editor.append(text: text, tokens: tokens)
                        produced += tokens.count
                        contextUsed = window.prompt.count + produced
                        if let firstToken {
                            tokensPerSecond = Double(produced) / max(0.001, -firstToken.timeIntervalSinceNow)
                        } else {
                            firstToken = Date()
                        }
                    case .finished(let stats):
                        if stats.tokensPerSecond > 0 {
                            tokensPerSecond = stats.tokensPerSecond
                            // A handful of tokens says little about speed.
                            if stats.generatedTokens >= 16, let id = loadedModel?.id {
                                store.recordSpeed(stats.tokensPerSecond, for: id)
                            }
                        }
                        if produced == 0 {
                            notice = "The model had nothing to add here. Try changing the last words."
                        }
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                if Task.isCancelled { return }
                notice = error.localizedDescription
            }
            await editor.finishWriting()
            // Stop during the last words has already tidied up.
            guard !Task.isCancelled else { return }
            finishGeneration()
        }
    }

    func stop() {
        guard isGenerating else { return }
        generation?.cancel()
        finishGeneration(stopped: true)
    }

    private func finishGeneration(stopped: Bool = false) {
        generation = nil
        isGenerating = false
        waitingForFirstToken = false
        editor.endGeneration(discardingUnseen: stopped)
    }

    // MARK: Alternatives

    private func showAlternatives(for mark: TokenMark, at rect: NSRect) {
        closeAlternatives()
        guard !isGenerating, !mark.token.alternatives.isEmpty else { return }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        popover.contentViewController = NSHostingController(rootView: TokenPopover(
            token: mark.token,
            canChoose: isReady,
            choose: { [weak self] in self?.replace(mark, with: $0) }
        ))
        popover.show(relativeTo: rect, of: editor.textView, preferredEdge: .maxY)
        tokenPopover = popover
    }

    private func closeAlternatives() {
        tokenPopover?.close()
        tokenPopover = nil
    }

    // MARK: Documents

    /// The user removed the whole text. What it said stays in history, and what
    /// comes next is a new text.
    private func textCleared(_ before: TextContent) {
        let previous = TextDocument(id: documentID, created: documentCreated, content: before)
        guard !previous.isEmpty else { return }
        saving?.cancel()
        history.save(previous)
        cleared.append(previous)
        documentID = UUID()
        documentCreated = Date()
    }

    private func textChanged() {
        if let index = cleared.lastIndex(where: { $0.content.text == editor.text }) {
            let restored = cleared.remove(at: index)
            documentID = restored.id
            documentCreated = restored.created
        }
        closeAlternatives()
        refreshFlags()
        scheduleSave()
        countContext()
    }

    private func refreshFlags() {
        isTextEmpty = editor.text.isEmpty
        canUndoGeneration = editor.canUndoGeneration
    }

    /// Updates the context figure in the status line while the user edits.
    private func countContext() {
        counting?.cancel()
        guard let backend, !isGenerating else { return }
        let text = editor.text
        counting = Task {
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            if text.isEmpty {
                contextUsed = 0
            } else if let tokens = try? await backend.tokenize(text), !Task.isCancelled {
                contextUsed = tokens.count
            }
        }
    }

    private func scheduleSave() {
        saving?.cancel()
        saving = Task {
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled else { return }
            saveNow()
        }
    }

    private func saveNow() {
        history.save(TextDocument(id: documentID, created: documentCreated, content: editor.content()))
    }

    private func flushSave() {
        saving?.cancel()
        saveNow()
    }

    private func open(_ document: TextDocument) {
        documentID = document.id
        documentCreated = document.created
        editor.load(document.content)
        notice = nil
        tokensPerSecond = nil
        refreshFlags()
        countContext()
    }

    func select(_ id: UUID) {
        guard id != documentID, let document = history.documents.first(where: { $0.id == id }) else { return }
        stop()
        closeAlternatives()
        flushSave()
        open(document)
    }

    func newText() {
        stop()
        closeAlternatives()
        flushSave()
        showPreview = false
        open(TextDocument())
        editor.textView.window?.makeFirstResponder(editor.textView)
    }

    /// Moves a text to Recently Deleted.
    func delete(_ id: UUID) {
        cleared.removeAll { $0.id == id }
        if id == documentID {
            stop()
            flushSave()
            history.delete(id)
            open(history.documents.first ?? TextDocument())
        } else {
            history.delete(id)
        }
    }

    func restore(_ id: UUID) {
        history.restore(id)
        select(id)
    }

    /// Fills the empty box with an example opening.
    func useOpening(_ text: String) {
        guard !isGenerating else { return }
        let view = editor.textView
        view.insertText(text, replacementRange: NSRange(location: 0, length: editor.length))
        view.window?.makeFirstResponder(view)
    }

    /// Leaves the text box with an opening ready, so one click on Continue writes.
    func prepareFirstText() {
        if !editor.text.isEmpty { newText() }
        useOpening(ExampleOpenings.all[0])
    }

    func export(markdown: Bool) {
        let content = editor.text
        guard !content.isEmpty else { return }
        let panel = NSSavePanel()
        let title = TextDocument(content: TextContent(text: content)).title
        let safe = title.components(separatedBy: CharacterSet(charactersIn: "/:\\…")).joined()
        panel.nameFieldStringValue = "\(safe.prefix(40)).\(markdown ? "md" : "txt")"
        panel.allowedContentTypes = [markdown ? UTType(filenameExtension: "md") ?? .plainText : .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try content.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            notice = "The file could not be saved: \(error.localizedDescription)"
        }
    }
}

extension TokenCandidate {
    var isEndOfText: Bool { bytes.isEmpty || bytes == Array("<|endoftext|>".utf8) }
}

enum ModelName {
    /// Model files often spell the family without its hyphen: "GPT 2 XL".
    static func tidy(_ name: String) -> String {
        name.replacingOccurrences(of: "(?i)\\bgpt[ _]?2\\b", with: "GPT-2", options: .regularExpression)
    }
}
