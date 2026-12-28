import XCTest
import AppKit
@testable import Incipit

private func temporaryFolder() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
}

private let day: TimeInterval = 86_400

@MainActor
final class HistoryStoreTests: XCTestCase {
    private var folder = temporaryFolder()

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private var files: [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    }

    func testAnEmptyTextNeverRemovesASavedOne() {
        let history = HistoryStore(directory: folder)
        var document = TextDocument(content: TextContent(text: "Keep me"))
        history.save(document)
        document.content = TextContent(text: " \n")
        history.save(document)
        XCTAssertEqual(HistoryStore(directory: folder).documents.map(\.content.text), ["Keep me"])
    }

    func testADeletedTextCanBeRestoredForThirtyDays() {
        let start = Date()
        let document = TextDocument(content: TextContent(text: "Deleted by mistake"))
        let history = HistoryStore(directory: folder)
        history.save(document)
        history.delete(document.id, now: start)
        XCTAssertTrue(history.documents.isEmpty)

        let later = HistoryStore(directory: folder, now: start + 29 * day)
        XCTAssertEqual(later.recentlyDeleted.map(\.id), [document.id])
        XCTAssertEqual(later.daysLeft(later.recentlyDeleted[0], now: start + 29 * day), 1)
        later.restore(document.id)
        XCTAssertEqual(HistoryStore(directory: folder).documents.map(\.content.text), ["Deleted by mistake"])

        later.delete(document.id, now: start)
        XCTAssertTrue(HistoryStore(directory: folder, now: start + 30 * day).recentlyDeleted.isEmpty)
        XCTAssertTrue(files.isEmpty, "\(files)")
    }
}

/// What happens to a text when the user clears the box, starts another or reopens the app.
@MainActor
final class ClearingTests: XCTestCase {
    private var folder = temporaryFolder()

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func launch() -> AppModel { AppModel(history: HistoryStore(directory: folder)) }

    /// Every text on disk, the newest first.
    private var saved: [String] { HistoryStore(directory: folder).documents.map(\.content.text) }

    private func type(_ text: String, into model: AppModel) {
        model.editor.textView.insertText(text, replacementRange: NSRange(location: model.editor.length, length: 0))
    }

    private func selectAllAndDelete(_ model: AppModel) {
        model.editor.textView.setSelectedRange(NSRange(location: 0, length: model.editor.length))
        model.editor.textView.deleteBackward(nil)
    }

    func testSelectAllAndDeleteKeepsTheTextAndStartsANewOne() {
        let model = launch()
        type("The first story", into: model)
        let first = model.documentID
        selectAllAndDelete(model)
        XCTAssertNotEqual(model.documentID, first)
        XCTAssertEqual(saved, ["The first story"])

        type("Second", into: model)
        model.shutdown()
        XCTAssertEqual(saved, ["Second", "The first story"])
    }

    func testBackspacingEverythingKeepsTheWholeText() {
        let model = launch()
        type("Once upon a time", into: model)
        model.shutdown()
        for _ in 0..<8 { model.editor.textView.deleteBackward(nil) }
        // An autosave halfway through writes the shorter text.
        model.shutdown()
        XCTAssertEqual(saved, ["Once upo"])
        while model.editor.length > 0 { model.editor.textView.deleteBackward(nil) }
        model.shutdown()
        XCTAssertEqual(saved, ["Once upon a time"])
    }

    func testWritingOverEverythingKeepsTheOldText() {
        let model = launch()
        type("An old draft", into: model)
        model.editor.textView.insertText("N", replacementRange: NSRange(location: 0, length: model.editor.length))
        model.shutdown()
        XCTAssertEqual(saved, ["N", "An old draft"])
    }

    func testEditingPartOfATextStaysTheSameText() {
        let model = launch()
        type("A long sentence", into: model)
        let id = model.documentID
        model.editor.textView.setSelectedRange(NSRange(location: 2, length: 5))
        model.editor.textView.deleteBackward(nil)
        model.shutdown()
        XCTAssertEqual(model.documentID, id)
        XCTAssertEqual(saved, ["A sentence"])
    }

    func testUndoAfterClearingReturnsToTheSameText() throws {
        let model = launch()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                              styleMask: .titled, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = model.editor.scrollView
        let undo = try XCTUnwrap(model.editor.textView.undoManager)
        // Without real events nothing ends an undo step, so each is grouped by hand.
        undo.groupsByEvent = false
        func step(_ action: () -> Void) {
            undo.beginUndoGrouping()
            action()
            undo.endUndoGrouping()
        }
        step { type("Bring me back", into: model) }
        let id = model.documentID
        model.editor.textView.breakUndoCoalescing()
        step { selectAllAndDelete(model) }
        XCTAssertNotEqual(model.documentID, id)
        undo.undo()
        XCTAssertEqual(model.editor.text, "Bring me back")
        XCTAssertEqual(model.documentID, id)
        model.shutdown()
        XCTAssertEqual(saved, ["Bring me back"])

        // Redo clears it again, and Undo returns to it once more.
        undo.redo()
        XCTAssertNotEqual(model.documentID, id)
        undo.undo()
        XCTAssertEqual(model.documentID, id)
        XCTAssertEqual(saved, ["Bring me back"])
    }

    func testUndoingAPasteEmptiesTheBoxWithoutLosingThePastedText() throws {
        let model = launch()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                              styleMask: .titled, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = model.editor.scrollView
        let undo = try XCTUnwrap(model.editor.textView.undoManager)
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        type("Pasted from elsewhere", into: model)
        undo.endUndoGrouping()
        model.shutdown()
        undo.undo()
        XCTAssertEqual(model.editor.text, "")
        undo.beginUndoGrouping()
        type("Something else", into: model)
        undo.endUndoGrouping()
        model.shutdown()
        XCTAssertEqual(saved, ["Something else", "Pasted from elsewhere"])
    }

    func testUndoingAGenerationThatEmptiesTheBoxKeepsTheText() {
        let model = launch()
        type("A", into: model)
        model.editor.beginGeneration(model.editor.nextGeneration, at: 1)
        model.editor.append(text: " tale", tokens: [])
        model.editor.endGeneration()
        model.shutdown()
        model.editor.textView.setSelectedRange(NSRange(location: 0, length: 1))
        model.editor.textView.deleteBackward(nil)
        model.undoGeneration()
        XCTAssertEqual(model.editor.text, "")
        XCTAssertEqual(saved, ["A tale"])
    }

    func testNewTextKeepsThePreviousOne() {
        let model = launch()
        type("Before", into: model)
        model.newText()
        XCTAssertEqual(model.editor.text, "")
        type("After", into: model)
        model.shutdown()
        XCTAssertEqual(saved, ["After", "Before"])
    }

    func testRelaunchingOpensTheTextAndClearingItThereKeepsIt() {
        let first = launch()
        type("Still here tomorrow", into: first)
        first.shutdown()

        let second = launch()
        XCTAssertEqual(second.editor.text, "Still here tomorrow")
        selectAllAndDelete(second)
        second.shutdown()

        XCTAssertEqual(launch().editor.text, "Still here tomorrow")
        XCTAssertEqual(saved, ["Still here tomorrow"])
    }

    func testDeletingTheOpenTextAndRestoringIt() {
        let model = launch()
        type("Delete me", into: model)
        let id = model.documentID
        model.delete(id)
        XCTAssertEqual(model.editor.text, "")
        XCTAssertEqual(model.history.recentlyDeleted.map(\.content.text), ["Delete me"])
        model.restore(id)
        XCTAssertEqual(model.editor.text, "Delete me")
    }
}

final class InstanceTests: XCTestCase {
    private var folder = temporaryFolder()

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    func testOneLockPerDataFolder() {
        var first = InstanceLock(folder: folder)
        XCTAssertNotNil(first)
        XCTAssertNil(InstanceLock(folder: folder))
        XCTAssertNotNil(InstanceLock(folder: temporaryFolder()))
        first = nil
        XCTAssertNotNil(InstanceLock(folder: folder))
    }

    /// Starts the app a second time, as another process, on a folder already in use.
    func testASecondCopyAsksTheFirstToShowItselfAndQuits() throws {
        #if !DEBUG
        // A release build ignores INCIPIT_HOME: the second copy would use the real folder.
        throw XCTSkip("Debug builds only.")
        #endif
        let lock = try XCTUnwrap(InstanceLock(folder: folder))
        let asked = expectation(description: "asked to come to the front")
        let observer = DistributedNotificationCenter.default().addObserver(
            forName: InstanceLock.showRequest, object: InstanceLock.name(of: folder), queue: .main
        ) { _ in asked.fulfill() }
        defer { DistributedNotificationCenter.default().removeObserver(observer) }

        let second = Process()
        second.executableURL = Bundle.main.executableURL
        second.environment = ["INCIPIT_HOME": folder.path, "HOME": NSHomeDirectory()]
        let quit = expectation(description: "second copy quit")
        second.terminationHandler = { _ in quit.fulfill() }
        try second.run()
        defer { if second.isRunning { second.terminate() } }

        wait(for: [asked, quit], timeout: 20)
        XCTAssertEqual(second.terminationStatus, 0)
        // It opened nothing and wrote nothing.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["instance.lock"])
        withExtendedLifetime(lock) {}
    }
}
