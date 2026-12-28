import AppKit

/// The writing surface: a TextKit 2 text view with a centered column.
final class IncipitTextView: NSTextView {
    var onClickCharacter: ((Int) -> Void)?
    var onEscape: (() -> Bool)?

    let placeholder: NSTextField = {
        let field = NSTextField(labelWithString: "Write something…")
        field.textColor = .placeholderTextColor
        field.setAccessibilityElement(false)
        return field
    }()

    static let topInset: CGFloat = 44

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        let side = max(36, ((newSize.width - Theme.columnWidth) / 2).rounded())
        if textContainerInset.width != side {
            textContainerInset = NSSize(width: side, height: Self.topInset)
        }
        layoutPlaceholder()
    }

    func layoutPlaceholder() {
        if placeholder.superview == nil { addSubview(placeholder) }
        placeholder.isHidden = !string.isEmpty
        placeholder.sizeToFit()
        let padding = textContainer?.lineFragmentPadding ?? 0
        placeholder.setFrameOrigin(NSPoint(x: textContainerOrigin.x + padding - 2, y: textContainerOrigin.y))
    }

    override func didChangeText() {
        super.didChangeText()
        placeholder.isHidden = !string.isEmpty
    }

    override func mouseDown(with event: NSEvent) {
        // `super` tracks the mouse until the button is released.
        super.mouseDown(with: event)
        guard event.clickCount == 1, selectedRange().length == 0,
              let index = character(at: convert(event.locationInWindow, from: nil)) else { return }
        onClickCharacter?(index)
    }

    override func cancelOperation(_ sender: Any?) {
        if onEscape?() != true { super.cancelOperation(sender) }
    }

    /// The character drawn under a point, if any.
    func character(at point: NSPoint) -> Int? {
        let insertion = characterIndexForInsertion(at: point)
        let count = (string as NSString).length
        for index in [insertion, insertion - 1] where index >= 0 && index < count {
            if let rect = rect(for: NSRange(location: index, length: 1)), rect.contains(point) {
                return index
            }
        }
        return nil
    }

    /// The area covered by the first line of a range, in view coordinates.
    func rect(for range: NSRange) -> NSRect? {
        guard let window else { return nil }
        let screen = firstRect(forCharacterRange: range, actualRange: nil)
        guard screen.height > 0 else { return nil }
        return convert(window.convertFromScreen(screen), from: nil)
    }
}
