import SwiftUI
import AppKit

/// One catalog model: what it is, whether it fits, and what can be done with it.
struct ModelRow: View {
    @Bindable var model: AppModel
    let entry: CatalogModel
    /// Chosen under "Other sizes"; nil follows what is installed or downloading.
    @State private var chosenQuant: String?
    @State private var confirmingLarge = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var variant: ModelVariant {
        if let chosenQuant { return entry.variant(for: chosenQuant) }
        let active = entry.variants.first { candidate in
            model.store.model(entry, candidate) != nil || model.downloads.job(entry.key(for: candidate)) != nil
        }
        return active ?? entry.variants[0]
    }

    private var key: String { entry.key(for: variant) }

    private var requiredMemory: Int64 {
        Estimate.memory(weights: variant.size, traits: entry.traits, contextLimit: model.settings.contextLimit)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(entry.name).font(.headline)
                if entry.recommended == true {
                    Label("Recommended", systemImage: "star.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color.accentColor)
                }
                Spacer(minLength: 8)
                if model.downloads.job(key) == nil { action }
            }
            Text(entry.summary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Text(details)
                Link("Source", destination: entry.sourceURL)
                    .help(entry.sourceURL.absoluteString)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .help(entry.licenseNote ?? "")
            HStack(spacing: 12) {
                CompatibilityLine(model: model, key: model.store.model(entry, variant)?.id ?? key,
                                  size: variant.size, traits: entry.traits)
                Spacer(minLength: 8)
                if entry.variants.count > 1 { otherSizes }
            }
            if let job = model.downloads.job(key) {
                DownloadProgress(model: model, job: job)
            }
        }
        .padding(.vertical, 12)
        // The progress bar slides open, and "Download" gives way to "In use" with a little bounce.
        .animation(reduceMotion ? nil : .spring(duration: 0.35, bounce: 0.3), value: model.downloads.job(key) != nil)
        .animation(reduceMotion ? nil : .spring(duration: 0.35, bounce: 0.3), value: model.store.model(entry, variant)?.id)
        .animation(reduceMotion ? nil : .spring(duration: 0.35, bounce: 0.3), value: model.loadedModel?.id)
        .confirmationDialog("\(entry.name) is too big for this Mac", isPresented: $confirmingLarge) {
            Button("Download Anyway") { model.downloads.start(entry, variant) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It needs about \(Format.memory(requiredMemory)) of memory. This Mac has \(Format.memory(model.hardware.memory)) and can give a model about \(Format.memory(min(model.hardware.gpuMemory, model.hardware.memory))). It may be very slow or fail to load.")
        }
    }

    private var details: String {
        [
            "\(Format.parameters(entry.parameters)) parameters",
            "\(entry.format.title) \(variant.quant)",
            "\(Format.bytes(variant.size)) download",
            "\(Format.context(entry.contextLength)) context",
            entry.licenseTitle,
        ].joined(separator: " · ")
    }

    @ViewBuilder
    private var action: some View {
        if let installed = model.store.model(entry, variant) {
            if model.loadedModel?.id == installed.id {
                Label("In use", systemImage: "checkmark")
                    .foregroundStyle(.secondary)
                    .transition(.scale.combined(with: .opacity))
            } else {
                Button("Use") { model.load(installed) }
            }
        } else {
            Button("Download") {
                let fit = Estimate.fit(required: requiredMemory, hardware: model.hardware)
                if fit == .tooBig {
                    confirmingLarge = true
                } else {
                    model.downloads.start(entry, variant)
                }
            }
            .accessibilityLabel("Download \(entry.name)")
        }
    }

    private var otherSizes: some View {
        Menu("Other sizes") {
            Picker("Size", selection: Binding(get: { variant.quant }, set: { chosenQuant = $0 })) {
                ForEach(entry.variants) { candidate in
                    Text(label(for: candidate)).tag(candidate.quant)
                }
            }
            .pickerStyle(.inline)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Smaller files use less memory; larger ones are a little more faithful to the original model.")
    }

    private func label(for candidate: ModelVariant) -> String {
        let required = Estimate.memory(weights: candidate.size, traits: entry.traits,
                                       contextLimit: model.settings.contextLimit)
        let fit = Estimate.fit(required: required, hardware: model.hardware)
        return "\(candidate.quant) · \(Format.bytes(candidate.size)) · \(fit.title)"
    }
}

/// Progress of one download, with its controls.
struct DownloadProgress: View {
    let model: AppModel
    let job: DownloadJob
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                ProgressView(value: job.fraction)
                    .animation(reduceMotion ? nil : .spring(duration: 0.3), value: job.fraction)
                switch job.state {
                case .downloading:
                    Button("Pause") { model.downloads.pause(job.id) }
                case .paused:
                    Button("Resume") { model.downloads.resume(job.id) }
                case .failed:
                    Button("Retry") { model.downloads.resume(job.id) }
                case .verifying:
                    ProgressView().controlSize(.small)
                }
                Button("Cancel") { model.downloads.cancel(job.id) }
            }
            .controlSize(.small)
            status
                .font(.caption.monospacedDigit())
        }
    }

    @ViewBuilder
    private var status: some View {
        let amount = "\(Format.bytes(job.received)) of \(Format.bytes(job.total))"
        switch job.state {
        case .downloading:
            Text([amount,
                  job.speed > 0 ? "\(Format.bytes(Int64(job.speed)))/s" : nil,
                  job.secondsLeft.map { "\(Format.duration($0)) left" }]
                .compactMap { $0 }.joined(separator: " · "))
                .foregroundStyle(.secondary)
        case .paused:
            Text("Paused · \(amount)").foregroundStyle(.secondary)
        case .verifying:
            Text("Checking the files…").foregroundStyle(.secondary)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
