import SwiftUI

struct SetupView: View {
    @Bindable var model: AppModel
    @State private var selection = SetupGuide.offered[0]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var setup: SetupGuide { model.setup }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                switch setup.step {
                case .welcome: welcome.transition(slide)
                case .choose: choose.transition(slide)
                case .download: download.transition(slide)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            Divider()
            footer
        }
        .frame(width: 580, height: 480)
        .interactiveDismissDisabled()
        .background(QuitAllowed())
        .importProblemAlert(model, host: .setup)
        .onAppear { finishIfReady() }
        .onChange(of: model.isReady) { finishIfReady() }
        .onChange(of: model.loadedModel?.id) { finishIfReady() }
    }

    private var slide: AnyTransition {
        reduceMotion ? .opacity : .asymmetric(
            insertion: .move(edge: .trailing).combined(with: .opacity),
            removal: .move(edge: .leading).combined(with: .opacity))
    }

    private func go(_ step: SetupGuide.Step) {
        withAnimation(reduceMotion ? nil : .spring(duration: 0.35)) { setup.step = step }
    }

    // MARK: Steps

    private var welcome: some View {
        VStack(spacing: 24) {
            Text("Welcome to Incipit").font(.largeTitle.weight(.semibold))
            Text("Incipit continues your text: you write the beginning and it writes what comes next. It does not answer questions or follow instructions.")
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            TypingExample()
        }
        .padding(40)
    }

    private var choose: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Choose a model").font(.title.weight(.semibold))
            Text("A model is the part that writes. It is downloaded once and then works without the internet.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(SetupGuide.offered.compactMap(model.catalog.model)) { entry in
                choice(entry)
            }
            Button("Use a model already on this Mac…") { useLocalModel() }
                .buttonStyle(.link)
        }
        .padding(32)
    }

    private func choice(_ entry: CatalogModel) -> some View {
        let variant = entry.variants[0]
        let selected = selection == entry.id
        return Button {
            selection = entry.id
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(entry.name).font(.headline)
                        if entry.recommended == true {
                            Label("Recommended", systemImage: "star.fill")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(Color.accentColor)
                        }
                        Spacer()
                        Text("\(Format.bytes(variant.size)) download")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text(entry.summary)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    CompatibilityLine(model: model, key: entry.key(for: variant), size: variant.size,
                                      traits: entry.traits)
                }
            }
            .padding(12)
            .background(Color.accentColor.opacity(selected ? 0.1 : 0),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(selected ? Color.accentColor.opacity(0.6) : Color.secondary.opacity(0.25)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var chosenName: String {
        guard let key = setup.chosenKey else { return "the model" }
        return model.store.model(key)?.name ?? model.downloads.job(key)?.name ?? "the model"
    }

    /// Which of its faces the download step shows, so that changes between them animate.
    private var downloadPhase: Int {
        guard let key = setup.chosenKey else { return 0 }
        if model.store.model(key) != nil {
            if case .failed = model.modelState { return 3 }
            return 2
        }
        return model.downloads.job(key) != nil ? 1 : 0
    }

    private var arrive: AnyTransition {
        reduceMotion ? .opacity : .scale(scale: 0.92).combined(with: .opacity)
    }

    private var download: some View {
        VStack(spacing: 20) {
            if let key = setup.chosenKey, model.store.model(key) != nil {
                if case .failed(let message) = model.modelState {
                    Text("\(chosenName) could not be loaded").font(.title.weight(.semibold))
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                    Button("Try Again") { loadChosen() }
                } else {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 44))
                        .foregroundStyle(Color.accentColor)
                        .accessibilityHidden(true)
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.3).combined(with: .opacity))
                    Text("Loading \(chosenName)…").font(.title.weight(.semibold))
                    ProgressView()
                    Text("This takes a few seconds.").foregroundStyle(.secondary)
                }
            } else if let key = setup.chosenKey, let job = model.downloads.job(key) {
                Group {
                    Text("Downloading \(job.name)").font(.title.weight(.semibold))
                    DownloadProgress(model: model, job: job)
                    Text("You can close Incipit; the download continues where it stopped next time.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .transition(arrive)
            } else {
                Text("The download was cancelled").font(.title.weight(.semibold))
                Button("Choose a Model") { go(.choose) }
            }
        }
        .padding(40)
        .animation(reduceMotion ? nil : .spring(duration: 0.45, bounce: 0.35), value: downloadPhase)
        .onAppear { resumeChosen() }
    }

    // MARK: Actions

    private var footer: some View {
        HStack {
            Button("Skip Setup") { setup.finish() }
                .buttonStyle(.link)
            Spacer()
            switch setup.step {
            case .welcome:
                Button("Continue") { go(.choose) }
                    .keyboardShortcut(.defaultAction)
            case .choose:
                Button("Back") { go(.welcome) }
                Button(chooseButtonTitle) { startChosen() }
                    .keyboardShortcut(.defaultAction)
            case .download:
                Button("Back") { go(.choose) }
            }
        }
        .controlSize(.large)
        .padding(16)
    }

    private var chooseButtonTitle: String {
        guard let entry = model.catalog.model(selection) else { return "Download" }
        return model.store.model(entry.key(for: entry.variants[0])) == nil ? "Download" : "Use This Model"
    }

    private func startChosen() {
        guard let entry = model.catalog.model(selection) else { return }
        let variant = entry.variants[0]
        let key = entry.key(for: variant)
        setup.chosenKey = key
        go(.download)
        if let installed = model.store.model(key) {
            model.load(installed)
        } else {
            model.downloads.start(entry, variant)
        }
        finishIfReady()
    }

    private func useLocalModel() {
        model.chooseModel()
        guard model.importProblem == nil, let loaded = model.loadedModel else { return }
        setup.chosenKey = loaded.id
        go(.download)
        finishIfReady()
    }

    private func loadChosen() {
        if let key = setup.chosenKey, let installed = model.store.model(key) { model.load(installed) }
    }

    /// After a relaunch the chosen model may be installed but not loaded yet.
    private func resumeChosen() {
        guard let key = setup.chosenKey else { return }
        if model.loadedModel?.id != key { loadChosen() }
        finishIfReady()
    }

    /// Step four: the text box, with an opening ready to continue.
    private func finishIfReady() {
        guard setup.step == .download, let key = setup.chosenKey,
              model.loadedModel?.id == key, model.isReady else { return }
        setup.finish()
        model.prepareFirstText()
    }
}

/// A sheet normally blocks quitting. The guide resumes on the next launch, so
/// quitting in the middle of it is fine.
private struct QuitAllowed: NSViewRepresentable {
    final class Marker: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.preventsApplicationTerminationWhenModal = false
        }
    }

    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ view: Marker, context: Context) {}
}

/// A sentence that finishes itself, to show what "continuing" means.
private struct TypingExample: View {
    private static let typed = "The night train was almost empty, so "
    private static let continued = "I took the seat by the window and watched the little towns go by."
    @State private var count = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // The hidden full sentence keeps the box from growing while it types.
        ZStack(alignment: .topLeading) {
            sentence(Self.continued.count).hidden()
            sentence(reduceMotion ? Self.continued.count : count)
        }
        .font(.system(size: 17, design: .serif))
        .lineSpacing(4)
        .frame(maxWidth: 420, alignment: .leading)
        .padding(16)
        .background(Theme.paper, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(Color.secondary.opacity(0.25)))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Example. You write: \(Self.typed) Incipit continues: \(Self.continued)")
        .task(id: reduceMotion) {
            guard !reduceMotion else { return }
            while !Task.isCancelled {
                count = 0
                try? await Task.sleep(nanoseconds: 900_000_000)
                while count < Self.continued.count, !Task.isCancelled {
                    count += 1
                    try? await Task.sleep(nanoseconds: 35_000_000)
                }
                try? await Task.sleep(nanoseconds: 2_500_000_000)
            }
        }
    }

    private func sentence(_ length: Int) -> Text {
        Text(Self.typed)
            + Text(Self.continued.prefix(length)).foregroundColor(Color(nsColor: Theme.generatedText))
    }
}
