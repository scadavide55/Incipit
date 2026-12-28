import SwiftUI

struct HistorySidebar: View {
    @Bindable var model: AppModel
    @State private var pendingDelete: TextDocument?
    @State private var showDeleted = false

    var body: some View {
        List(selection: Binding(
            get: { model.documentID },
            set: { if let id = $0 { model.select(id) } }
        )) {
            Section("History") {
                ForEach(model.history.documents) { document in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(document.title).lineLimit(1)
                        Text(document.modified, format: .relative(presentation: .named))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                    .tag(document.id)
                    .contextMenu {
                        Button("Delete…", role: .destructive) { pendingDelete = document }
                    }
                }
            }
            if !model.history.recentlyDeleted.isEmpty {
                Section("Recently Deleted", isExpanded: $showDeleted) {
                    ForEach(model.history.recentlyDeleted) { deletedRow($0) }
                }
            }
        }
        .overlay {
            if model.history.documents.isEmpty && model.history.recentlyDeleted.isEmpty {
                Text("Your texts are saved here as you write.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding()
            }
        }
        .safeAreaInset(edge: .bottom) {
            HStack {
                Button { model.newText() } label: {
                    Label("New Text", systemImage: "square.and.pencil")
                }
                .buttonStyle(.borderless)
                Spacer()
            }
            .padding(12)
        }
        .onDeleteCommand {
            pendingDelete = model.history.documents.first { $0.id == model.documentID }
        }
        .confirmationDialog(
            "Delete “\(pendingDelete?.title ?? "")”?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })
        ) {
            Button("Delete", role: .destructive) {
                if let pendingDelete { model.delete(pendingDelete.id) }
                pendingDelete = nil
            }
        } message: {
            Text("It moves to Recently Deleted, where you can restore it for \(HistoryStore.daysKept) days.")
        }
    }

    private func deletedRow(_ document: TextDocument) -> some View {
        let days = model.history.daysLeft(document)
        return HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text(document.title).lineLimit(1)
                Text(days == 1 ? "1 day left" : "\(days) days left")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button("Restore") { model.restore(document.id) }
                .controlSize(.small)
        }
        .foregroundStyle(.secondary)
        .padding(.vertical, 2)
        .selectionDisabled()
        .contextMenu {
            Button("Restore") { model.restore(document.id) }
        }
    }
}
