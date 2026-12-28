import XCTest
@testable import Incipit

private func token(_ text: String) -> GeneratedToken {
    GeneratedToken(id: 1, bytes: Array(text.utf8), probability: 1, alternatives: [])
}

final class TrailingSpacesTests: XCTestCase {
    func testSpacesAtTheEndAreNotSentButLineBreaksAre() {
        XCTAssertEqual(TrailingSpaces("Assistant: ").prompt, "Assistant:")
        XCTAssertEqual(TrailingSpaces("Assistant:   ").prompt, "Assistant:")
        XCTAssertEqual(TrailingSpaces("One \n \n  ").prompt, "One\n\n")
        XCTAssertEqual(TrailingSpaces("  indented, then\n").prompt, "  indented, then\n")
        XCTAssertEqual(TrailingSpaces("   ").prompt, "   ")
    }

    func testTheModelsSpaceIsNotAddedTwice() {
        var spaces = TrailingSpaces("Assistant: ")
        let (text, tokens) = spaces.absorb(" Hello", [token(" Hello")])
        XCTAssertEqual(text, "Hello")
        XCTAssertEqual(tokens.map(\.bytes), [Array("Hello".utf8)])
        // Only the first word is touched.
        XCTAssertEqual(spaces.absorb(" there", [token(" there")]).0, " there")
    }

    func testIndentationArrivingInPiecesIsCountedOnce() {
        var spaces = TrailingSpaces("def f():\n    ")
        XCTAssertEqual(spaces.absorb("   ", [token("   ")]).0, "")
        XCTAssertEqual(spaces.absorb(" return", [token(" return")]).0, "return")
    }

    func testAFirstWordWithoutASpaceKeepsTheUsersSpace() {
        var spaces = TrailingSpaces("He said ")
        XCTAssertEqual(spaces.absorb("\"No", [token("\"No")]).0, "\"No")
        XCTAssertEqual(spaces.absorb(" way", [token(" way")]).0, " way")
    }

    func testNothingIsRemovedWhenThereWasNoSpace() {
        var spaces = TrailingSpaces("Assistant:")
        XCTAssertEqual(spaces.absorb(" Hello", [token(" Hello")]).0, " Hello")
    }
}

/// "Assistant:" and "Assistant: " against a real model, with one seed.
@MainActor
final class TrailingSpaceModelTests: XCTestCase {
    private var folder = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    func testWithAndWithoutTheSpaceTheContinuationIsTheSame() async throws {
        let url = LlamaBackendTests.modelURL
        try XCTSkipUnless(FileManager.default.fileExists(atPath: url.path), "Test model missing")
        let app = AppModel(history: HistoryStore(directory: folder.appendingPathComponent("History")),
                           store: ModelStore(support: folder))
        app.settings.parameters.seed = 42
        app.settings.parameters.maxTokens = 24
        app.load(try ModelImport.inspect(url))
        try await wait { app.isReady }
        defer { app.shutdown() }

        func continued(_ text: String) async throws -> String {
            app.editor.load(TextContent(text: ""))
            app.editor.textView.insertText(text, replacementRange: NSRange(location: 0, length: 0))
            app.continueText()
            try await wait { !app.isGenerating }
            return app.editor.text
        }

        let without = try await continued("Assistant:")
        let with = try await continued("Assistant: ")
        print("WITHOUT SPACE:", without.debugDescription)
        print("WITH SPACE:", with.debugDescription)
        XCTAssertEqual(with, without)
        XCTAssertGreaterThan(with.count, "Assistant: ".count)
        XCTAssertFalse(with.hasPrefix("Assistant:  "))
    }

    private func wait(until done: () -> Bool) async throws {
        for _ in 0..<6000 {
            if done() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("Timed out.")
    }
}
