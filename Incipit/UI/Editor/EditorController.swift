import AppKit
import SwiftUI

/// Owns the text view and everything that knows which characters the model wrote.
@MainActor
final class EditorController: NSObject, NSTextViewDelegate {
    private static let generationKey = NSAttributedString.Key("incipit.generation")
    private static let tokenKey = NSAttributedString.Key("incipit.token")

    /// Attribute value holding one token. Identity keeps neighbouring tokens apart.
    private final class TokenBox: NSObject {
        let token: GeneratedToken
        init(_ token: GeneratedToken) { self.token = token }
    }

    private struct Session {
        let generation: Int
        let start: Int
        var length = 0
        var spans = TokenSpans()
        let before: NSAttributedString
    }

    let scrollView = NSScrollView()
    let textView = IncipitTextView(usingTextLayoutManager: true)

    var onChange: (() -> Void)?
    var onTokenClick: ((TokenMark, NSRect) -> Void)?
    var onEscape: (() -> Bool)?

    private var session: Session?
    private var typedRange: NSRange?
    private var font = EditorFont.newYork.font(size: CGFloat(Settings.defaultTextSize))

    override init() {
        super.init()
        textView.delegate = self
        textView.isRichText = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.drawsBackground = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.insertionPointColor = NSColor(named: "AccentColor") ?? .controlAccentColor
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainerInset = NSSize(width: 36, height: IncipitTextView.topInset)
        textView.setAccessibilityLabel("Text")
        textView.onClickCharacter = { [weak self] in self?.clicked(at: $0) }
        textView.onEscape = { [weak self] in self?.onEscape?() ?? false }

        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.automaticallyAdjustsContentInsets = true
        applyStyle()
    }

    // MARK: Appearance

    private var baseAttributes: [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = (font.pointSize * 0.36).rounded()
        return [.font: font, .paragraphStyle: paragraph, .foregroundColor: Theme.typedText]
    }

    func apply(font: NSFont) {
        guard font != self.font else { return }
        self.font = font
        applyStyle()
    }

    private func applyStyle() {
        textView.typingAttributes = baseAttributes
        textView.placeholder.font = font
        if let storage = textView.textStorage {
            let style = baseAttributes.filter { $0.key != .foregroundColor }
            storage.addAttributes(style, range: NSRange(location: 0, length: storage.length))
        }
        textView.layoutPlaceholder()
    }

    // MARK: Content

    var text: String { textView.string }
    var length: Int { textView.textStorage?.length ?? 0 }
    var isGenerating: Bool { session != nil }

    func text(upTo location: Int) -> String {
        (textView.string as NSString).substring(to: min(location, length))
    }

    func load(_ content: TextContent) {
        session = nil
        textView.isEditable = true
        let string = NSMutableAttributedString(string: content.text, attributes: baseAttributes)
        let whole = NSRange(location: 0, length: string.length)
        func valid(_ location: Int, _ length: Int) -> NSRange? {
            let range = NSRange(location: location, length: length)
            return location >= 0 && length > 0 && NSMaxRange(range) <= whole.length ? range : nil
        }
        for run in content.runs {
            guard let range = valid(run.location, run.length) else { continue }
            string.addAttributes([Self.generationKey: run.generation, .foregroundColor: Theme.generatedText], range: range)
        }
        for mark in content.tokens {
            guard let range = valid(mark.location, mark.length) else { continue }
            string.addAttribute(Self.tokenKey, value: TokenBox(mark.token), range: range)
        }
        textView.textStorage?.setAttributedString(string)
        textView.undoManager?.removeAllActions()
        textView.setSelectedRange(NSRange(location: string.length, length: 0))
        textView.typingAttributes = baseAttributes
        textView.layoutPlaceholder()
        // The view has no size yet when a text is opened at launch.
        DispatchQueue.main.async { [textView] in
            textView.scrollRangeToVisible(textView.selectedRange())
        }
    }

    func content() -> TextContent {
        var content = TextContent(text: textView.string)
        guard let storage = textView.textStorage else { return content }
        let whole = NSRange(location: 0, length: storage.length)
        storage.enumerateAttribute(Self.generationKey, in: whole) { value, range, _ in
            if let generation = value as? Int {
                content.runs.append(GeneratedRun(location: range.location, length: range.length, generation: generation))
            }
        }
        storage.enumerateAttribute(Self.tokenKey, in: whole) { value, range, _ in
            if let box = value as? TokenBox, isIntact(box, range) {
                content.tokens.append(TokenMark(location: range.location, length: range.length, token: box.token))
            }
        }
        return content
    }

    /// Editing inside a token leaves a range that no longer reads as that token.
    private func isIntact(_ box: TokenBox, _ range: NSRange) -> Bool {
        // A token holding only part of a character cannot be compared as text.
        guard let token = String(bytes: box.token.bytes, encoding: .utf8) else { return true }
        return (textView.string as NSString).substring(with: range) == token
    }

    // MARK: Generations

    private var latestGeneration: Int? {
        guard let storage = textView.textStorage else { return nil }
        var latest: Int?
        storage.enumerateAttribute(Self.generationKey, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
            if let generation = value as? Int { latest = max(latest ?? generation, generation) }
        }
        return latest
    }

    var nextGeneration: Int { (latestGeneration ?? 0) + 1 }
    var canUndoGeneration: Bool { latestGeneration != nil }

    func generation(at location: Int) -> Int? {
        guard location < length else { return nil }
        return textView.textStorage?.attribute(Self.generationKey, at: location, effectiveRange: nil) as? Int
    }

    /// Starts writing model output at `location`.
    func beginGeneration(_ generation: Int, at location: Int) {
        guard let storage = textView.textStorage else { return }
        textView.breakUndoCoalescing()
        session = Session(generation: generation, start: min(location, storage.length),
                          before: NSAttributedString(attributedString: storage))
        textView.isEditable = false
        textView.scrollRangeToVisible(NSRange(location: session!.start, length: 0))
    }

    func append(text: String, tokens: [GeneratedToken]) {
        guard var current = session, let storage = textView.textStorage else { return }
        if !text.isEmpty {
            var attributes = baseAttributes
            attributes[.foregroundColor] = Theme.generatedText
            attributes[Self.generationKey] = current.generation
            let follow = isScrolledToEnd
            storage.replaceCharacters(in: NSRange(location: current.start + current.length, length: 0),
                                      with: NSAttributedString(string: text, attributes: attributes))
            current.length += (text as NSString).length
            textView.didChangeText()
            if follow {
                textView.scrollRangeToVisible(NSRange(location: current.start + current.length, length: 0))
            }
        }
        for mark in current.spans.add(text: text, tokens: tokens) {
            let range = NSRange(location: current.start + mark.location, length: mark.length)
            if NSMaxRange(range) <= storage.length {
                storage.addAttribute(Self.tokenKey, value: TokenBox(mark.token), range: range)
            }
        }
        session = current
    }

    /// Ends the current generation and makes it a single step for Edit > Undo.
    func endGeneration() {
        guard let current = session else { return }
        session = nil
        textView.isEditable = true
        textView.setSelectedRange(NSRange(location: min(current.start + current.length, length), length: 0))
        textView.typingAttributes = baseAttributes
        textView.undoManager?.removeAllActions()
        registerUndo(restoring: current.before, name: "Generation")
        onChange?()
    }

    private var isScrolledToEnd: Bool {
        let visible = scrollView.contentView.bounds
        return textView.frame.maxY - visible.maxY < 60
    }

    /// Removes everything the last generation wrote. Returns where it started.
    @discardableResult
    func undoLastGeneration() -> Int? {
        guard session == nil, let latest = latestGeneration, let storage = textView.textStorage else { return nil }
        var ranges: [NSRange] = []
        storage.enumerateAttribute(Self.generationKey, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            if value as? Int == latest { ranges.append(range) }
        }
        remove(ranges, name: "Undo Generation")
        return ranges.first?.location
    }

    /// Removes a token and the generated text that directly follows it.
    func removeGenerated(from location: Int) {
        guard session == nil, let generation = generation(at: location) else { return }
        var end = location
        while end < length, self.generation(at: end) == generation { end += 1 }
        remove([NSRange(location: location, length: end - location)], name: "Replace Word")
    }

    private func remove(_ ranges: [NSRange], name: String) {
        guard let storage = textView.textStorage, !ranges.isEmpty else { return }
        let before = NSAttributedString(attributedString: storage)
        storage.beginEditing()
        for range in ranges.reversed() { storage.deleteCharacters(in: range) }
        storage.endEditing()
        textView.setSelectedRange(NSRange(location: ranges[0].location, length: 0))
        textView.undoManager?.removeAllActions()
        registerUndo(restoring: before, name: name)
        textView.didChangeText()
        textView.typingAttributes = baseAttributes
        onChange?()
    }

    private func registerUndo(restoring snapshot: NSAttributedString, name: String) {
        guard let manager = textView.undoManager else { return }
        manager.registerUndo(withTarget: self) { controller in
            MainActor.assumeIsolated {
                guard let storage = controller.textView.textStorage else { return }
                controller.registerUndo(restoring: NSAttributedString(attributedString: storage), name: name)
                storage.setAttributedString(snapshot)
                controller.textView.didChangeText()
                controller.onChange?()
            }
        }
        manager.setActionName(name)
    }

    // MARK: Delegate

    func textView(_ view: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
        // Undo restores text along with who wrote it, so it is left alone.
        let restoring = view.undoManager?.isUndoing == true || view.undoManager?.isRedoing == true
        if let replacementString, !restoring {
            typedRange = NSRange(location: range.location, length: (replacementString as NSString).length)
        }
        return true
    }

    func textDidChange(_ notification: Notification) {
        markAsTyped()
        if session == nil { onChange?() }
    }

    /// Typed or pasted text is never marked as generated, even inside generated text.
    private func markAsTyped() {
        guard let range = typedRange, let storage = textView.textStorage else { return }
        typedRange = nil
        guard range.length > 0, NSMaxRange(range) <= storage.length else { return }
        storage.removeAttribute(Self.generationKey, range: range)
        storage.removeAttribute(Self.tokenKey, range: range)
        storage.addAttributes(baseAttributes, range: range)
    }

    func textView(_ textView: NSTextView, shouldChangeTypingAttributes oldTypingAttributes: [String: Any],
                  toAttributes newTypingAttributes: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] {
        baseAttributes
    }

    private func clicked(at index: Int) {
        guard session == nil, let storage = textView.textStorage, index < storage.length else { return }
        var range = NSRange()
        guard let box = storage.attribute(Self.tokenKey, at: index, longestEffectiveRange: &range,
                                          in: NSRange(location: 0, length: storage.length)) as? TokenBox,
              isIntact(box, range), let rect = textView.rect(for: range) else { return }
        onTokenClick?(TokenMark(location: range.location, length: range.length, token: box.token), rect)
    }
}

/// Puts the controller's text view into SwiftUI.
struct EditorView: NSViewRepresentable {
    let controller: EditorController
    let font: NSFont

    func makeNSView(context: Context) -> NSScrollView { controller.scrollView }

    func updateNSView(_ view: NSScrollView, context: Context) {
        controller.apply(font: font)
    }
}
