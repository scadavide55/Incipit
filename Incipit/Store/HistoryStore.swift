import Foundation

/// Texts autosaved as one JSON file each. A saved text leaves the disk only after
/// spending 30 days in Recently Deleted.
@MainActor
@Observable
final class HistoryStore {
    nonisolated static let daysKept = 30

    private(set) var documents: [TextDocument] = []
    /// Newest deletion first.
    private(set) var recentlyDeleted: [TextDocument] = []
    private let directory: URL

    init(directory: URL = AppPaths.support.appendingPathComponent("History", isDirectory: true),
         now: Date = Date()) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let all = files.filter { $0.pathExtension == "json" }
            .compactMap { try? JSONDecoder().decode(TextDocument.self, from: Data(contentsOf: $0)) }
        documents = all.filter { $0.deleted == nil }.sorted { $0.modified > $1.modified }
        recentlyDeleted = all.filter { $0.deleted != nil }.sorted { $0.deleted! > $1.deleted! }
        purge(now: now)
    }

    /// Saves the document. An empty one is not written, so whatever was saved stays.
    func save(_ document: TextDocument) {
        guard !document.isEmpty else { return }
        if let index = documents.firstIndex(where: { $0.id == document.id }) {
            guard documents[index].content != document.content else { return }
            documents.remove(at: index)
        }
        var updated = document
        updated.modified = Date()
        documents.insert(updated, at: 0)
        write(updated)
    }

    /// Moves a text to Recently Deleted.
    func delete(_ id: UUID, now: Date = Date()) {
        purge(now: now)
        guard let index = documents.firstIndex(where: { $0.id == id }) else { return }
        var document = documents.remove(at: index)
        document.deleted = now
        recentlyDeleted.insert(document, at: 0)
        write(document)
    }

    func restore(_ id: UUID) {
        guard let index = recentlyDeleted.firstIndex(where: { $0.id == id }) else { return }
        var document = recentlyDeleted.remove(at: index)
        document.deleted = nil
        documents.append(document)
        documents.sort { $0.modified > $1.modified }
        write(document)
    }

    /// Whole days before a deleted text is removed for good.
    func daysLeft(_ document: TextDocument, now: Date = Date()) -> Int {
        guard let deleted = document.deleted else { return Self.daysKept }
        let passed = Int(now.timeIntervalSince(deleted) / 86_400)
        return max(0, Self.daysKept - passed)
    }

    private func purge(now: Date) {
        let expired = recentlyDeleted.filter { daysLeft($0, now: now) == 0 }
        for document in expired {
            try? FileManager.default.removeItem(at: file(document.id))
        }
        recentlyDeleted.removeAll { daysLeft($0, now: now) == 0 }
    }

    /// Atomically: a crash in the middle leaves the previous version in place.
    private func write(_ document: TextDocument) {
        do {
            try JSONEncoder().encode(document).write(to: file(document.id), options: .atomic)
        } catch {
            NSLog("Could not save text: %@", error.localizedDescription)
        }
    }

    private func file(_ id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).json")
    }
}
