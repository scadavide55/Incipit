import XCTest
import AppKit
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

final class InterfaceTextTests: XCTestCase {
    func testOpeningsEndWithoutPunctuation() {
        for opening in ExampleOpenings.all {
            XCTAssertEqual(opening.last?.isLetter, true, opening)
        }
    }

    func testModelNames() {
        XCTAssertEqual(ModelName.tidy("GPT 2 XL"), "GPT-2 XL")
        XCTAssertEqual(ModelName.tidy("gpt2-medium"), "GPT-2-medium")
        XCTAssertEqual(ModelName.tidy("SmolLM2 1.7B"), "SmolLM2 1.7B")
    }

    func testSpaceSymbolOnlyWhereItSaysSomething() {
        XCTAssertEqual(TokenLabel(" wave"), TokenLabel(mark: "", word: "wave"))
        XCTAssertEqual(TokenLabel(","), TokenLabel(mark: "␣", word: ","))
        XCTAssertEqual(TokenLabel(" "), TokenLabel(mark: "", word: "␣"))
        XCTAssertEqual(TokenLabel("\n\n"), TokenLabel(mark: "", word: "↵↵"))
    }
}

private extension TokenLabel {
    init(mark: String, word: String) {
        self.init(" ")
        self.mark = mark
        self.word = word
    }
}

@MainActor
final class ToolbarTests: XCTestCase {
    /// Tooltips cannot be seen in a screenshot, so read them from the window.
    func testToolbarItemsHaveTooltips() async throws {
        try await Task.sleep(nanoseconds: 1_500_000_000)
        let toolbar = try XCTUnwrap(NSApp.windows.compactMap(\.toolbar).first)
        var report: [String] = []
        for item in toolbar.items {
            var tips = [item.toolTip]
            var queue = item.view.map { [$0] } ?? []
            while let view = queue.popLast() {
                tips.append(view.toolTip)
                queue += view.subviews
            }
            report.append("\(item.itemIdentifier.rawValue) x=\(Int(item.view?.convert(item.view!.bounds, to: nil).minX ?? -1)) tip=\(tips.compactMap { $0 }.first ?? "-")")
        }
        // Spacers and split view separators are not buttons.
        let buttons = report.filter { !$0.contains("FlexibleSpace") && !$0.contains("Separator") }
        XCTAssertGreaterThanOrEqual(buttons.count, 4)
        XCTAssertTrue(buttons.allSatisfy { !$0.hasSuffix("tip=-") }, report.joined(separator: "\n"))
    }
}

/// The openings sit on top of the AppKit text view, which must not swallow their clicks.
@MainActor
final class OpeningClickTests: XCTestCase {
    func testAClickOnAnOpeningDoesNotReachTheTextView() async throws {
        try await Task.sleep(nanoseconds: 1_500_000_000)
        let window = try XCTUnwrap(NSApp.windows.first { $0.toolbar != nil })
        if let sheet = window.attachedSheet { window.endSheet(sheet) }
        let frameView = try XCTUnwrap(window.contentView?.superview)

        var queue: [NSView] = [frameView]
        var textView: IncipitTextView?
        while let view = queue.popLast() {
            if let found = view as? IncipitTextView { textView = found }
            queue += view.subviews
        }
        let editor = try XCTUnwrap(textView)
        // The window may have restored a text: empty it the way typing would.
        editor.insertText("", replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
        try await Task.sleep(nanoseconds: 700_000_000)
        let scroll = try XCTUnwrap(editor.enclosingScrollView)
        let area = scroll.convert(scroll.bounds, to: nil)
        // Window coordinates grow upward; the first opening is about 157 points down.
        let point = NSPoint(x: area.midX - 150, y: area.maxY - 157)

        let hit = frameView.hitTest(frameView.convert(point, from: nil))
        XCTAssertFalse(hit?.isDescendant(of: scroll) ?? true,
                       "the click goes to \(hit.map { String(describing: type(of: $0)) } ?? "nothing")")
    }
}

final class RevealPacerTests: XCTestCase {
    private func run(tokensPerSecond: Double, seconds: Double) -> (worst: Int, shown: Int) {
        var pacer = RevealPacer()
        var received = 0.0, shown = 0, worst = 0
        for _ in 0..<Int(seconds * 60) {
            received += tokensPerSecond * 4 / 60
            shown += pacer.characters(waiting: Int(received) - shown, elapsed: 1.0 / 60)
            worst = max(worst, Int(received) - shown)
        }
        return (worst, shown)
    }

    /// The animation never trails a fast model by more than a moment.
    func testKeepsUpWithAFastModel() {
        for speed in [8.0, 60, 250] {
            let result = run(tokensPerSecond: speed, seconds: 10)
            XCTAssertLessThanOrEqual(Double(result.worst), speed * 4 * RevealPacer.lag + 8, "\(speed) tokens/s")
        }
    }

    func testShowsEverythingThatArrives() {
        var pacer = RevealPacer()
        var waiting = 500
        var frames = 0
        while waiting > 0 && frames < 600 {
            waiting -= pacer.characters(waiting: waiting, elapsed: 1.0 / 60)
            frames += 1
        }
        XCTAssertEqual(waiting, 0)
        XCTAssertLessThan(frames, 120)
    }
}

/// The animation in a real text view, without putting a window on screen.
@MainActor
final class TypingAnimationTests: XCTestCase {
    private func makeEditor() -> (EditorController, NSWindow) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        let editor = EditorController()
        editor.animatesUnseen = true
        editor.scrollView.frame = window.contentLayoutRect
        window.contentView = editor.scrollView
        return (editor, window)
    }

    private func alpha(_ editor: EditorController, at index: Int) -> CGFloat {
        let color = editor.textView.textStorage?.attribute(.foregroundColor, at: index, effectiveRange: nil) as? NSColor
        return color?.usingColorSpace(.sRGB)?.alphaComponent ?? -1
    }

    private func save(_ view: NSView, as name: String) throws {
        let image = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: image)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("IncipitFrames")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try image.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name))
    }

    private let story = String(repeating: "and the light went round over the water once more, ", count: 8)

    func testTextAppearsGraduallyAndStopKeepsOnlyWhatWasSeen() async throws {
        let (editor, window) = makeEditor()
        defer { window.close() }
        editor.load(TextContent(text: "The keeper waited"))
        let start = editor.length
        editor.beginGeneration(1, at: start)
        editor.append(text: " " + story, tokens: [])
        XCTAssertEqual(editor.length, start + story.utf16.count + 1)
        XCTAssertEqual(alpha(editor, at: editor.length - 1), 0, "the end has not appeared yet")

        try await Task.sleep(nanoseconds: 120_000_000)
        try save(editor.scrollView, as: "mid-fade.png")
        XCTAssertGreaterThan(alpha(editor, at: start), 0)
        XCTAssertEqual(alpha(editor, at: editor.length - 1), 0)

        editor.endGeneration(discardingUnseen: true)
        XCTAssertGreaterThan(editor.length, start)
        XCTAssertLessThan(editor.length, start + story.utf16.count / 2)
        for index in start..<editor.length { XCTAssertEqual(alpha(editor, at: index), 1) }
        XCTAssertTrue(editor.canUndoGeneration)
    }

    func testFinishingShowsEverythingQuicklyAndFollowsTheText() async throws {
        let (editor, window) = makeEditor()
        defer { window.close() }
        editor.load(TextContent(text: "The keeper waited"))
        editor.beginGeneration(1, at: editor.length)
        let long = String(repeating: "\nOne more night passed by.", count: 30)
        editor.append(text: long, tokens: [])
        let began = Date()
        await editor.finishWriting()
        XCTAssertLessThan(-began.timeIntervalSinceNow, 0.7, "the model is done, so the rest comes at once")
        XCTAssertEqual(alpha(editor, at: editor.length - 1), 1)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertGreaterThan(editor.scrollView.contentView.bounds.origin.y, 100, "the view follows the writing")
        try save(editor.scrollView, as: "followed.png")
        editor.endGeneration()
        XCTAssertEqual(editor.text, "The keeper waited" + long)
    }

    func testAnEmojiIsNeverCutInHalf() async throws {
        let (editor, window) = makeEditor()
        defer { window.close() }
        editor.load(TextContent(text: "A"))
        editor.beginGeneration(1, at: 1)
        editor.append(text: String(repeating: "👩‍👩‍👧é", count: 40), tokens: [])
        try await Task.sleep(nanoseconds: 90_000_000)
        editor.endGeneration(discardingUnseen: true)
        XCTAssertTrue(editor.text.dropFirst().allSatisfy { $0 == "👩‍👩‍👧" || $0 == "é" }, editor.text)
    }
}
