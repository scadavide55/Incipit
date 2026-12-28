import SwiftUI
import AppKit

/// Downloads under way and the models ready to use.
struct InstalledList: View {
    @Bindable var model: AppModel
    @State private var deleting: InstalledModel?
    @State private var spaceUsed: Int64 = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(model.downloads.jobs) { job in
                        VStack(alignment: .leading, spacing: 5) {
                            Text("\(job.name) · \(job.quant)").font(.headline)
                            DownloadProgress(model: model, job: job)
                        }
                        .padding(.vertical, 12)
                        Divider()
                    }
                    ForEach(model.store.installed) { installed in
                        row(installed)
                            .transition(.opacity)
                        Divider()
                    }
                    if model.store.installed.isEmpty && model.downloads.jobs.isEmpty {
                        Text("No models yet. Download one under Discover, or drop a .gguf file or MLX folder on this window.")
                            .foregroundStyle(.secondary)
                            .padding(.top, 40)
                            .frame(maxWidth: .infinity)
                    }
                }
                .padding(.horizontal, 20)
                .animation(reduceMotion ? nil : .spring(duration: 0.3), value: model.store.installed)
            }
            Divider()
            HStack {
                Text("Downloaded models use \(Format.bytes(spaceUsed)) of disk space.")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Add Model from Disk…") { model.chooseModel() }
            }
            .font(.callout)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
        }
        .onAppear { model.store.refresh(); spaceUsed = model.store.diskSpaceUsed() }
        .onChange(of: model.store.installed) { spaceUsed = model.store.diskSpaceUsed() }
        .onChange(of: model.downloads.jobs.count) { spaceUsed = model.store.diskSpaceUsed() }
        .confirmationDialog(deleteTitle, isPresented: Binding(
            get: { deleting != nil },
            set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { installed in
            Button(installed.isExternal ? "Remove" : "Delete", role: .destructive) { model.delete(installed) }
            Button("Cancel", role: .cancel) {}
        } message: { installed in
            Text(installed.isExternal
                 ? "The file stays where it is. Only Incipit forgets it."
                 : "This frees \(Format.bytes(installed.size)). You can download it again later.")
        }
    }

    private var deleteTitle: String {
        guard let deleting else { return "" }
        return deleting.isExternal ? "Remove \(deleting.name) from the library?" : "Delete \(deleting.name)?"
    }

    private func row(_ installed: InstalledModel) -> some View {
        let url = model.store.url(of: installed)
        let missing = !model.store.exists(installed)
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(installed.name).font(.headline)
                Text(details(installed))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if missing {
                    Label("The file is no longer there.", systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.red)
                } else {
                    CompatibilityLine(model: model, key: installed.id, size: installed.size, traits: installed.traits)
                }
            }
            Spacer(minLength: 8)
            if model.loadedModel?.id == installed.id {
                Label("In use", systemImage: "checkmark").foregroundStyle(.secondary)
            } else {
                Button("Use") { model.load(installed) }
                    .disabled(missing)
            }
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } label: {
                Image(systemName: "folder")
            }
            .help("Show in Finder")
            .accessibilityLabel("Show \(installed.name) in Finder")
            .disabled(missing)
            Button {
                deleting = installed
            } label: {
                Image(systemName: "trash")
            }
            .help(installed.isExternal ? "Remove from the library" : "Delete")
            .accessibilityLabel("Delete \(installed.name)")
        }
        .padding(.vertical, 12)
    }

    private func details(_ installed: InstalledModel) -> String {
        var parts = ["\(Format.parameters(installed.parameters)) parameters",
                     [installed.format.title, installed.quant].compactMap { $0 }.joined(separator: " "),
                     Format.bytes(installed.size)]
        if let path = installed.externalPath {
            parts.append("Added from \((path as NSString).abbreviatingWithTildeInPath)")
        }
        return parts.joined(separator: " · ")
    }
}
