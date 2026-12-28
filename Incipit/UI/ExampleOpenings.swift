import SwiftUI

/// Openings offered while the text box is empty.
struct ExampleOpenings: View {
    /// Each one stops mid-sentence, without punctuation: the ellipsis is added when shown.
    static let all = [
        "The lighthouse keeper had not spoken to anyone in forty days when",
        "In a discovery that surprised even the researchers, scientists announced that",
        "Dear neighbor, I am writing to you about the goat",
        "The recipe had been in our family for generations, and the first step was always",
    ]

    let choose: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Or start from an opening")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(.bottom, 6)
            ForEach(Self.all, id: \.self) { opening in
                Row(text: opening) { choose(opening) }
            }
        }
        .frame(maxWidth: Theme.columnWidth - 10, alignment: .leading)
        .padding(.horizontal, 36)
        .padding(.top, 120)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private struct Row: View {
        let text: String
        let action: () -> Void
        @State private var hovering = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            Button(action: action) {
                Text(text + "…")
                    .font(.system(size: 16, design: .serif))
                    .multilineTextAlignment(.leading)
                    .foregroundStyle(.primary.opacity(hovering ? 1 : 0.78))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.accentColor.opacity(hovering ? 0.2 : 0),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // The highlight reaches into the margin so the words stay on the text column.
            .padding(.leading, -10)
            .onHover { hovering = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovering)
        }
    }
}
