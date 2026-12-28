import SwiftUI

struct HistorySidebar: View {
    @Bindable var model: AppModel
    @State private var pendingDelete: TextDocument?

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
        }
        .overlay {
            if model.history.documents.isEmpty {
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
            Text("This text will be removed from your history. This cannot be undone.")
        }
    }
}
