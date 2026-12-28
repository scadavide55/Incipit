import Foundation

/// A range of text, in UTF-16 units, written by the model during one generation.
struct GeneratedRun: Codable, Equatable {
    var location: Int
    var length: Int
    var generation: Int
}

/// A range of text that is exactly one generated token.
struct TokenMark: Codable, Equatable {
    var location: Int
    var length: Int
    var token: GeneratedToken
}

struct TextContent: Codable, Equatable {
    var text = ""
    var runs: [GeneratedRun] = []
    var tokens: [TokenMark] = []
}

struct TextDocument: Codable, Identifiable, Equatable {
    var id = UUID()
    var created = Date()
    var modified = Date()
    var content = TextContent()
    /// Set while the text sits in Recently Deleted.
    var deleted: Date?

    var title: String {
        let line = content.text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "# \t")) }
            .first { !$0.isEmpty }
        guard let line else { return "Untitled" }
        return line.count > 60 ? String(line.prefix(60)) + "…" : line
    }

    var isEmpty: Bool { content.text.allSatisfy(\.isWhitespace) }
}
