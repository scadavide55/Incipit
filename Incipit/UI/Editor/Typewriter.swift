import AppKit

/// Decides how many characters to show on each frame. The pace follows what is waiting:
/// steady when the model is slow, faster when a lot has piled up, so the animation
/// never falls more than a moment behind.
struct RevealPacer {
    /// The longest the animation may trail the model, in seconds.
    static let lag = 0.25
    /// Characters per second when almost nothing is waiting.
    static let minimumRate = 30.0

    private var carry = 0.0

    mutating func characters(waiting: Int, elapsed: Double) -> Int {
        guard waiting > 0 else {
            carry = 0
            return 0
        }
        carry += max(Self.minimumRate, Double(waiting) / Self.lag) * elapsed
        let count = min(waiting, Int(carry))
        carry -= Double(count)
        return count
    }
}

/// What marks the spot where the model is writing: three dots while it thinks,
/// then a caret that blinks when the words pause.
final class WritingIndicator: NSView {
    enum Mode: Equatable { case thinking, writing, waiting }

    private var mode: Mode?
    private let dots = (0..<3).map { _ in CALayer() }
    private let caret = CALayer()

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityElement(false)
        for dot in dots {
            dot.cornerRadius = 2.5
            layer?.addSublayer(dot)
        }
        caret.cornerRadius = 1
        layer?.addSublayer(caret)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// `line` is the empty rectangle where the next character will appear.
    func show(_ mode: Mode, at line: NSRect, font: NSFont, reduceMotion: Bool) {
        let height = (font.ascender - font.descender).rounded()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frame = NSRect(x: line.minX + 1, y: line.minY, width: 32, height: line.height)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let accent = (NSColor(named: "AccentColor") ?? .controlAccentColor).cgColor
            caret.backgroundColor = accent
            for dot in dots { dot.backgroundColor = accent }
        }
        caret.frame = NSRect(x: 0, y: 1, width: 2, height: height)
        for (index, dot) in dots.enumerated() {
            dot.frame = NSRect(x: 3 + CGFloat(index) * 9, y: (height / 2).rounded(), width: 5, height: 5)
        }
        CATransaction.commit()
        isHidden = false
        guard mode != self.mode else { return }
        self.mode = mode
        apply(mode, reduceMotion: reduceMotion)
    }

    func hide() {
        isHidden = true
        mode = nil
    }

    private func apply(_ mode: Mode, reduceMotion: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        caret.isHidden = mode == .thinking
        for dot in dots { dot.isHidden = mode != .thinking }
        caret.removeAllAnimations()
        dots.forEach { $0.removeAllAnimations() }
        CATransaction.commit()
        guard !reduceMotion else { return }
        switch mode {
        case .thinking:
            for (index, dot) in dots.enumerated() {
                let pulse = CAKeyframeAnimation(keyPath: "opacity")
                pulse.values = [0.25, 1, 0.25, 0.25]
                pulse.keyTimes = [0, 0.25, 0.5, 1]
                pulse.duration = 1.0
                pulse.repeatCount = .infinity
                pulse.beginTime = CACurrentMediaTime() + Double(index) * 0.16
                dot.add(pulse, forKey: "pulse")
            }
        case .waiting:
            let blink = CAKeyframeAnimation(keyPath: "opacity")
            blink.values = [1, 1, 0, 0]
            blink.keyTimes = [0, 0.5, 0.6, 1]
            blink.duration = 1.0
            blink.repeatCount = .infinity
            caret.add(blink, forKey: "blink")
        case .writing:
            break
        }
    }
}

/// The scroll view tells apart the user's scrolling from the app's own.
final class WritingScrollView: NSScrollView {
    var onUserScroll: (() -> Void)?

    override func scrollWheel(with event: NSEvent) {
        super.scrollWheel(with: event)
        onUserScroll?()
    }
}
