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

    /// The same color while it is still appearing. A few fixed steps are enough for a
    /// fade this short, and they follow light and dark mode like the color itself.
    static func generatedText(opacity: Double) -> NSColor {
        fadeSteps[max(0, min(fadeSteps.count - 1, Int(opacity * Double(fadeSteps.count - 1))))]
    }

    private static let fadeSteps: [NSColor] = (0...8).map { step in
        guard step < 8 else { return generatedText }
        return NSColor(name: nil) { appearance in
            var color = generatedText
            appearance.performAsCurrentDrawingAppearance {
                color = generatedText.usingColorSpace(.sRGB) ?? generatedText
            }
            return color.withAlphaComponent(CGFloat(step) / 8)
        }
    }

    static let paper = Color(nsColor: .textBackgroundColor)
}
