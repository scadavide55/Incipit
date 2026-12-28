import Foundation

/// Texts autosaved as one JSON file each.
@MainActor
@Observable
final class HistoryStore {
    private(set) var documents: [TextDocument] = []
    private let directory: URL

    init(directory: URL = AppPaths.support.appendingPathComponent("History", isDirectory: true)) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        documents = files.filter { $0.pathExtension == "json" }
            .compactMap { try? JSONDecoder().decode(TextDocument.self, from: Data(contentsOf: $0)) }
            .sorted { $0.modified > $1.modified }
    }

    /// Saves the document, or removes it once it has been emptied.
    func save(_ document: TextDocument) {
        if document.isEmpty {
            delete(document.id)
            return
        }
        if let index = documents.firstIndex(where: { $0.id == document.id }) {
            guard documents[index].content != document.content else { return }
            documents.remove(at: index)
        }
        var updated = document
        updated.modified = Date()
        documents.insert(updated, at: 0)
        do {
            try JSONEncoder().encode(updated).write(to: file(updated.id), options: .atomic)
        } catch {
            NSLog("Could not save text: %@", error.localizedDescription)
        }
    }

    func delete(_ id: UUID) {
        documents.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: file(id))
    }

    private func file(_ id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).json")
    }
}
