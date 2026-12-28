import SwiftUI
import AppKit

enum Theme {
    /// Width of the writing column.
    static let columnWidth: CGFloat = 660

    static let typedText = NSColor.textColor

    /// Text written by the model: the same ink, tinted toward the accent color.
    static let generatedText = NSColor(name: "generatedText") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.60, green: 0.77, blue: 0.93, alpha: 1)
            : NSColor(srgbRed: 0.16, green: 0.36, blue: 0.58, alpha: 1)
    }

    static let paper = Color(nsColor: .textBackgroundColor)
}
