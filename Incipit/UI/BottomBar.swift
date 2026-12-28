import SwiftUI

/// Status on the left, the Continue button in the middle of attention.
struct BottomBar: View {
    @Bindable var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 8) {
            if let notice = model.notice {
                Text(notice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                    .transition(.opacity)
            }
            // Side by side, so a narrow window shortens the status instead of
            // letting the buttons cover it.
            HStack(spacing: 10) {
                StatusLine(model: model)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if model.canUndoGeneration && !model.isGenerating && !model.showPreview {
                    Button { model.undoGeneration() } label: {
                        Label("Undo Last Generation", systemImage: "arrow.uturn.backward")
                            .labelStyle(.iconOnly)
                    }
                    .help("Undo the last generation (⌥⌘Z)")
                    Button { model.retry() } label: {
                        Label("Retry", systemImage: "arrow.clockwise")
                            .labelStyle(.iconOnly)
                    }
                    .disabled(!model.isReady)
                    .help("Try a different continuation (⌘R)")
                }
                mainButton
                    .fixedSize()
            }
        }
        .controlSize(.large)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .animation(reduceMotion ? nil : .spring(duration: 0.3, bounce: 0.25), value: model.isGenerating)
        .animation(reduceMotion ? nil : .spring(duration: 0.3), value: model.canUndoGeneration)
    }

    private var mainButton: some View {
        Button {
            if model.isGenerating {
                model.stop()
            } else {
                model.showPreview = false
                model.continueText()
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: model.isGenerating ? "stop.fill" : "text.append")
                    .contentTransition(.symbolEffect(.replace))
                Text(model.isGenerating ? "Stop" : "Continue")
                    .contentTransition(.opacity)
            }
            .frame(minWidth: 96)
        }
        .buttonStyle(.borderedProminent)
        .disabled(!model.isGenerating && !model.canContinue)
        .help(model.isGenerating ? "Stop writing (Esc)" : "Continue the text (⌘↩)")
    }
}

/// Model name, speed and context use.
struct StatusLine: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 10) {
        HStack(spacing: 6) {
            switch model.modelState {
            case .none:
                Button("Choose a model…") { openWindow(id: LibraryView.windowID) }.buttonStyle(.link)
            case .loading(let name):
                ProgressView().controlSize(.small)
                Text("Loading \(name)…")
            case .ready(let name):
                // In a narrow window, leave out whole parts instead of cutting one short.
                ViewThatFits(in: .horizontal) {
                    Text(summary(name)).fixedSize()
                    Text(summary(name, context: false)).fixedSize()
                    Text(name).lineLimit(1)
                }
                .help("\(summary(name))\nModel, writing speed, and how much of the text the model can see at once (in tokens)")
            case .failed(let message):
                Text(message).lineLimit(2)
                Button("Choose another…") { openWindow(id: LibraryView.windowID) }.buttonStyle(.link)
            }
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
        if let job = model.downloads.jobs.first(where: \.isActive) {
            Button {
                openWindow(id: LibraryView.windowID)
            } label: {
                Label("\(job.name) \(Int(job.fraction * 100))%", systemImage: "arrow.down.circle")
            }
            .buttonStyle(.link)
            .font(.caption.monospacedDigit())
            .help("Downloading. Click to see progress.")
        }
    }
        .animation(reduceMotion ? nil : .spring(duration: 0.35), value: model.modelState)
    }

    /// One string, so every separator has the same space around it.
    private func summary(_ name: String, context: Bool = true) -> String {
        var parts = [name]
        if let speed = model.tokensPerSecond {
            parts.append("\(Int(speed.rounded())) tokens/s")
        }
        if context, let used = model.contextUsed, let size = model.contextSize {
            parts.append("\(used.formatted()) of \(size.formatted()) context")
        }
        return parts.joined(separator: " · ")
    }
}
