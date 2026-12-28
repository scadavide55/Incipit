import SwiftUI
import AppKit
import UniformTypeIdentifiers

@MainActor
@Observable
final class AppModel {
    var text = ""
    var status = "No model loaded"
    var isGenerating = false
    private var backend: TextBackend?
    private var generation: Task<Void, Never>?

    func loadSavedModel() {
        guard backend == nil, let path = UserDefaults.standard.string(forKey: "modelPath") else { return }
        load(URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
    }

    func chooseModel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "gguf") ?? .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        UserDefaults.standard.set(url.path, forKey: "modelPath")
        load(url)
    }

    private func load(_ url: URL) {
        backend?.shutdown()
        backend = nil
        status = "Loading \(url.lastPathComponent)…"
        Task {
            do {
                backend = try await LlamaBackend.load(modelURL: url)
                status = "\(url.lastPathComponent) · context \(backend?.contextSize ?? 0)"
            } catch {
                status = error.localizedDescription
            }
        }
    }

    func continueText() {
        guard let backend, !isGenerating, !text.isEmpty else { return }
        isGenerating = true
        generation = Task {
            defer { isGenerating = false }
            do {
                let parameters = SamplingParameters()
                let tokens = try await backend.tokenize(text)
                let window = ContextWindow.fit(prompt: tokens, contextSize: backend.contextSize, maxTokens: parameters.maxTokens)
                var limited = parameters
                limited.maxTokens = window.maxTokens
                for try await event in backend.generate(prompt: window.prompt, parameters: limited) {
                    if case .chunk(let piece, _) = event { text += piece }
                }
            } catch is CancellationError {
            } catch {
                status = error.localizedDescription
            }
        }
    }

    func stop() { generation?.cancel() }

    func shutdown() {
        generation?.cancel()
        backend?.shutdown()
        backend = nil
    }
}
