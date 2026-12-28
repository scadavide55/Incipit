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
        /// How much of `length` is visible so far. The rest is in place but unseen,
        /// so words never jump to the next line halfway through.
        var shown = 0
        /// Recently shown pieces that are still fading in.
        var fading: [(offset: Int, length: Int, since: CFTimeInterval)] = []
        var pacer = RevealPacer()
        var lastFrame: CFTimeInterval = 0
        var lastShown: CFTimeInterval = 0
        var follows = true
        var drained: CheckedContinuation<Void, Never>?
        /// Set once the model is done: what is left goes out at this steady pace.
        var finishingRate = 0.0
        var spans = TokenSpans()
        let before: NSAttributedString
    }

    let scrollView = WritingScrollView()
    let textView = IncipitTextView(usingTextLayoutManager: true)

    var onChange: (() -> Void)?
    var onTokenClick: ((TokenMark, NSRect) -> Void)?
    var onEscape: (() -> Bool)?
    /// The whole text was removed or written over. Carries what it said before.
    var onClear: ((TextContent) -> Void)?

    /// The text as it was before the removing now going on began.
    private var beforeRemoval: TextContent?
    /// Set when one edit writes over everything.
    private var writtenOver: TextContent?
    private var beforeUndo: TextContent?

    private var session: Session?
    private var frames: Timer?
    #if DEBUG
    /// Lets tests animate in a window that is not on screen.
    var animatesUnseen = false
    #endif
    private let indicator = WritingIndicator()
    private static let fadeDuration = 0.18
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

        indicator.hide()
        textView.addSubview(indicator)
        scrollView.onUserScroll = { [weak self] in self?.userScrolled() }
        NotificationCenter.default.addObserver(
            forName: NSScrollView.didLiveScrollNotification, object: scrollView, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.userScrolled() }
        }

        // Undo and Redo change the text without telling the delegate.
        let center = NotificationCenter.default
        for name in [Notification.Name.NSUndoManagerWillUndoChange, .NSUndoManagerWillRedoChange] {
            center.addObserver(self, selector: #selector(willUndo), name: name, object: nil)
        }
        for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            center.addObserver(self, selector: #selector(didUndo), name: name, object: nil)
        }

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
        stopAnimating()
        session = nil
        beforeRemoval = nil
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
        startAnimating()
    }

    func append(text: String, tokens: [GeneratedToken], highlight: Bool = false) {
        guard var current = session, let storage = textView.textStorage else { return }
        let added = NSRange(location: current.start + current.length, length: (text as NSString).length)
        if !text.isEmpty {
            var attributes = baseAttributes
            attributes[.foregroundColor] = animates ? NSColor.clear : Theme.generatedText
            attributes[Self.generationKey] = current.generation
            storage.replaceCharacters(in: NSRange(location: added.location, length: 0),
                                      with: NSAttributedString(string: text, attributes: attributes))
            current.length += added.length
            if !animates { current.shown = current.length }
            textView.didChangeText()
        }
        for mark in current.spans.add(text: text, tokens: tokens) {
            let range = NSRange(location: current.start + mark.location, length: mark.length)
            if NSMaxRange(range) <= storage.length {
                storage.addAttribute(Self.tokenKey, value: TokenBox(mark.token), range: range)
            }
        }
        session = current
        if highlight && !text.isEmpty { flash(added) }
        if !animates { placeIndicatorAndScroll(elapsed: 1) }
    }

    /// Waits until everything received is on screen, which takes a moment at most.
    func finishWriting() async {
        guard let current = session, current.shown < current.length || !current.fading.isEmpty else { return }
        await withCheckedContinuation { continuation in
            session?.drained = continuation
            session?.finishingRate = Double(current.length - current.shown) / 0.2
        }
    }

    /// Ends the current generation and makes it a single step for Edit > Undo.
    /// With `discardingUnseen`, what has not appeared yet never does: Stop means now.
    func endGeneration(discardingUnseen: Bool = false) {
        guard var current = session, let storage = textView.textStorage else { return }
        stopAnimating()
        if discardingUnseen && current.shown < current.length {
            storage.deleteCharacters(in: NSRange(location: current.start + current.shown,
                                                 length: current.length - current.shown))
            current.length = current.shown
            textView.didChangeText()
        }
        storage.addAttribute(.foregroundColor, value: Theme.generatedText,
                             range: NSRange(location: current.start, length: current.length))
        session = nil
        textView.isEditable = true
        textView.setSelectedRange(NSRange(location: min(current.start + current.length, length), length: 0))
        textView.typingAttributes = baseAttributes
        textView.undoManager?.removeAllActions()
        registerUndo(restoring: current.before, name: "Generation")
        onChange?()
    }

    // MARK: Animation

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// Nothing is animated that nobody can see.
    private var animates: Bool {
        #if DEBUG
        if animatesUnseen { return true }
        #endif
        return !reduceMotion && textView.window?.occlusionState.contains(.visible) == true
    }

    private func startAnimating() {
        frames?.invalidate()
        session?.lastFrame = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.frame() }
        }
        RunLoop.main.add(timer, forMode: .common)
        frames = timer
        placeIndicatorAndScroll(elapsed: 0)
    }

    private func stopAnimating() {
        frames?.invalidate()
        frames = nil
        indicator.hide()
        session?.drained?.resume()
        session?.drained = nil
    }

    private func frame() {
        guard var current = session, let storage = textView.textStorage else { return }
        let now = CACurrentMediaTime()
        let elapsed = min(0.1, now - current.lastFrame)
        current.lastFrame = now

        let waiting = current.length - current.shown
        var count = animates ? current.pacer.characters(waiting: waiting, elapsed: elapsed) : waiting
        count = max(count, min(waiting, Int((current.finishingRate * elapsed).rounded(.up))))
        if count > 0 {
            // Whole characters only: never half of an emoji or an accented letter.
            let text = storage.mutableString
            let from = current.start + current.shown
            var to = from
            let end = current.start + current.length
            while count > 0 && to < end {
                to = min(end, NSMaxRange(text.rangeOfComposedCharacterSequence(at: to)))
                count -= 1
            }
            current.fading.append((current.shown, to - from, animates ? now : 0))
            current.shown = to - current.start
            current.lastShown = now
        }
        if !current.fading.isEmpty {
            storage.beginEditing()
            for piece in current.fading {
                // Faintly there from the first frame, so the caret never runs ahead of the ink.
                let progress = max(0.25, (now - piece.since) / Self.fadeDuration)
                storage.addAttribute(.foregroundColor, value: Theme.generatedText(opacity: progress),
                                     range: NSRange(location: current.start + piece.offset, length: piece.length))
            }
            storage.endEditing()
            current.fading.removeAll { now - $0.since >= Self.fadeDuration }
        }
        session = current
        placeIndicatorAndScroll(elapsed: elapsed)
        if current.shown == current.length && current.fading.isEmpty {
            session?.drained = nil
            current.drained?.resume()
        }
    }

    private func placeIndicatorAndScroll(elapsed: Double) {
        guard let current = session,
              let line = textView.rect(for: NSRange(location: current.start + current.shown, length: 0))
        else { return indicator.hide() }
        let mode: WritingIndicator.Mode = current.length == 0 ? .thinking
            : CACurrentMediaTime() - current.lastShown < 0.4 ? .writing : .waiting
        indicator.show(mode, at: line, font: font, reduceMotion: reduceMotion)

        guard current.follows else { return }
        let clip = scrollView.contentView
        let target = line.maxY + 56 - clip.bounds.height
        let distance = target - clip.bounds.origin.y
        guard distance > 0.5 else { return }
        // Glides toward the writing instead of jumping a line at a time.
        let step = reduceMotion ? distance : distance * min(1, CGFloat(elapsed) * 14)
        var bounds = clip.bounds
        bounds.origin.y += max(step, 0.5)
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        scrollView.reflectScrolledClipView(clip)
    }

    /// Scrolling away from the writing stops the following; scrolling back resumes it.
    private func userScrolled() {
        guard let current = session,
              let line = textView.rect(for: NSRange(location: current.start + current.shown, length: 0))
        else { return }
        session?.follows = line.maxY <= scrollView.contentView.bounds.maxY + 8
    }

    /// Draws the eye to a word that was just swapped for another.
    private func flash(_ range: NSRange) {
        guard let rect = textView.rect(for: range) else { return }
        textView.wantsLayer = true
        let mark = CALayer()
        mark.frame = rect.insetBy(dx: -2, dy: -1)
        mark.cornerRadius = 4
        textView.effectiveAppearance.performAsCurrentDrawingAppearance {
            mark.backgroundColor = (NSColor(named: "AccentColor") ?? .controlAccentColor)
                .withAlphaComponent(0.35).cgColor
        }
        mark.opacity = 0
        textView.layer?.addSublayer(mark)
        CATransaction.begin()
        CATransaction.setCompletionBlock { mark.removeFromSuperlayer() }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = 0.7
        mark.add(fade, forKey: "fade")
        if !reduceMotion {
            let spring = CASpringAnimation(keyPath: "transform.scale")
            spring.fromValue = 1.35
            spring.toValue = 1
            spring.damping = 12
            spring.duration = spring.settlingDuration
            mark.add(spring, forKey: "spring")
        }
        CATransaction.commit()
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
        let saved = content()
        for range in ranges.reversed() { storage.deleteCharacters(in: range) }
        storage.endEditing()
        reportIfBlank(saved)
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
        if let replacementString, !restoring { watchRemoval(of: range, replacement: replacementString) }
        return true
    }

    /// Remembers what an edit is about to remove, so that emptying the box or writing
    /// over all of it never loses the text.
    private func watchRemoval(of range: NSRange, replacement: String) {
        // An accent or an input method still being composed replaces its own text.
        guard !textView.hasMarkedText() else { return }
        let added = (replacement as NSString).length
        let everything = range.length > 0 && range.length == length
        if added < range.length {
            if beforeRemoval == nil { beforeRemoval = content() }
        } else if !everything {
            beforeRemoval = nil
        }
        if everything && added > 0 && !replacement.hasPrefix(textView.string) {
            writtenOver = beforeRemoval ?? content()
            beforeRemoval = nil
        }
    }

    private var isBlank: Bool { textView.string.allSatisfy(\.isWhitespace) }

    /// For changes made by the app, which do not pass through the delegate.
    private func reportIfBlank(_ saved: TextContent) {
        guard isBlank else { return }
        // The user may already have been removing text: keep what was there first.
        let before = beforeRemoval ?? saved
        beforeRemoval = nil
        onClear?(before)
    }

    func textDidChange(_ notification: Notification) {
        markAsTyped()
        let restoring = textView.undoManager?.isUndoing == true || textView.undoManager?.isRedoing == true
        if !restoring, let before = writtenOver ?? (isBlank ? beforeRemoval : nil) {
            writtenOver = nil
            beforeRemoval = nil
            onClear?(before)
        }
        if session == nil { onChange?() }
    }

    @objc private func willUndo(_ notification: Notification) {
        guard notification.object as AnyObject === textView.undoManager else { return }
        beforeUndo = content()
    }

    @objc private func didUndo(_ notification: Notification) {
        guard notification.object as AnyObject === textView.undoManager, let before = beforeUndo else { return }
        beforeUndo = nil
        beforeRemoval = nil
        if isBlank && !before.text.isEmpty { onClear?(before) }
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
