import XCTest
@testable import Incipit

final class TokenSpanTests: XCTestCase {
    private func token(_ bytes: [UInt8]) -> GeneratedToken {
        GeneratedToken(id: 0, bytes: bytes, probability: 1, alternatives: [])
    }

    func testCharacterSplitAcrossTokens() {
        var spans = TokenSpans()
        let wave = Array(" 🌊".utf8)  // 5 bytes: space and a four-byte character
        // The text is held back until the character is complete.
        XCTAssertTrue(spans.add(text: "", tokens: [token(Array(wave[0..<3]))]).isEmpty == true)
        var marks = spans.add(text: "", tokens: [token(Array(wave[3..<4]))])
        marks += spans.add(text: " 🌊", tokens: [token(Array(wave[4...]))])
        marks += spans.add(text: " é!", tokens: [token(Array(" é".utf8)), token(Array("!".utf8))])
        XCTAssertEqual(marks.map(\.location), [0, 3, 5])
        XCTAssertEqual(marks.map(\.length), [3, 2, 1])
    }

    func testTextTrimmedByStopSequenceLeavesNoMark() {
        var spans = TokenSpans()
        let marks = spans.add(text: "a", tokens: [token(Array("a".utf8)), token(Array(" six".utf8))])
        XCTAssertEqual(marks.count, 1)
    }
}

@MainActor
final class EditorControllerTests: XCTestCase {
    private func token(_ text: String) -> GeneratedToken {
        GeneratedToken(id: 1, bytes: Array(text.utf8), probability: 0.5,
                       alternatives: [TokenCandidate(id: 1, bytes: Array(text.utf8), probability: 0.5)])
    }

    private func generate(_ editor: EditorController, _ pieces: [String]) {
        editor.beginGeneration(editor.nextGeneration, at: editor.length)
        for piece in pieces { editor.append(text: piece, tokens: [token(piece)]) }
        editor.endGeneration()
    }

    func testUndoRemovesOnlyTheLastGeneration() {
        let editor = EditorController()
        editor.load(TextContent(text: "Start"))
        generate(editor, [" one", " two"])
        generate(editor, [" three"])
        XCTAssertEqual(editor.text, "Start one two three")
        XCTAssertEqual(editor.undoLastGeneration(), 13)
        XCTAssertEqual(editor.text, "Start one two")
        XCTAssertEqual(editor.content().tokens.count, 2)
        editor.undoLastGeneration()
        XCTAssertEqual(editor.text, "Start")
        XCTAssertFalse(editor.canUndoGeneration)
    }

    func testContentSurvivesSaveAndLoad() throws {
        let editor = EditorController()
        editor.load(TextContent(text: "Café 🌊"))
        generate(editor, [" é", " 🌊"])
        let content = editor.content()
        XCTAssertEqual(content.runs, [GeneratedRun(location: 7, length: 5, generation: 1)])
        let decoded = try JSONDecoder().decode(TextContent.self, from: JSONEncoder().encode(content))
        let other = EditorController()
        other.load(decoded)
        XCTAssertEqual(other.content(), content)
    }

    func testRemovingFromATokenKeepsTypedText() {
        let editor = EditorController()
        editor.load(TextContent(text: "A"))
        generate(editor, [" b", " c", " d"])
        editor.textView.insertText(" typed", replacementRange: NSRange(location: editor.length, length: 0))
        editor.removeGenerated(from: 3)
        XCTAssertEqual(editor.text, "A b typed")
    }

    func testTypedTextIsNotMarkedAsGenerated() {
        let editor = EditorController()
        editor.load(TextContent(text: "A"))
        generate(editor, [" bb"])
        editor.textView.insertText("x", replacementRange: NSRange(location: 3, length: 0))
        let content = editor.content()
        XCTAssertEqual(content.text, "A bxb")
        XCTAssertEqual(content.runs.map(\.length).reduce(0, +), 3)
        XCTAssertTrue(content.tokens.isEmpty, "An edited token no longer offers alternatives")
    }
}

final class ContextAndMarkdownTests: XCTestCase {
    func testContextWindowKeepsRecentTokens() {
        let window = ContextWindow.fit(prompt: Array(0..<2000), contextSize: 1024, maxTokens: 120)
        XCTAssertEqual(window.prompt.count, 904)
        XCTAssertEqual(window.prompt.last, 1999)
        XCTAssertEqual(window.maxTokens, 120)
        let huge = ContextWindow.fit(prompt: Array(0..<2000), contextSize: 512, maxTokens: 2048)
        XCTAssertEqual(huge.prompt.count, 256)
        XCTAssertEqual(huge.maxTokens, 256)
    }

    func testMarkdownBlocks() {
        let blocks = MarkdownBlock.parse("# Title\n\nOne\ntwo\n- a\n2. b\n> q\n```\ncode\n```\n---")
        XCTAssertEqual(blocks, [
            .heading(level: 1, text: "Title"), .paragraph("One\ntwo"),
            .item(marker: "•", indent: 0, text: "a"), .item(marker: "2.", indent: 0, text: "b"),
            .quote("q"), .code("code"), .rule,
        ])
    }
}
