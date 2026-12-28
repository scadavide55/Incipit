import SwiftUI

/// The most likely words at one position, with their probabilities.
struct TokenPopover: View {
    let token: GeneratedToken
    let canChoose: Bool
    let choose: (TokenCandidate) -> Void

    var body: some View {
        let largest = token.alternatives.map(\.probability).max() ?? 1
        VStack(alignment: .leading, spacing: 1) {
            Text("Other words the model considered")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.bottom, 4)
            ForEach(token.alternatives, id: \.self) { candidate in
                Row(candidate: candidate, share: candidate.probability / max(largest, .leastNonzeroMagnitude),
                    isCurrent: candidate.id == token.id,
                    isEnabled: canChoose && candidate.id != token.id && String(bytes: candidate.bytes, encoding: .utf8) != nil) {
                    choose(candidate)
                }
            }
        }
        .padding(10)
        .frame(width: 320)
    }

    private struct Row: View {
        let candidate: TokenCandidate
        /// Length of the bar, relative to the most likely candidate.
        let share: Double
        let isCurrent: Bool
        let isEnabled: Bool
        let action: () -> Void
        @State private var hovering = false

        private static let barWidth: CGFloat = 100

        var body: some View {
            Button(action: action) {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(Color.accentColor)
                        .opacity(isCurrent ? 1 : 0)
                    label
                        .font(.system(.body, design: .serif))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    ZStack(alignment: .leading) {
                        Capsule().fill(.quaternary)
                        Capsule().fill(Color.accentColor)
                            .frame(width: max(2, Self.barWidth * share))
                    }
                    .frame(width: Self.barWidth, height: 6)
                    Text(percentage)
                        .font(.caption.monospacedDigit())
                        .frame(width: 44, alignment: .trailing)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.accentColor.opacity(hovering && isEnabled ? 0.18 : 0),
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // Not `.disabled`: that would dim the chosen word and its bar.
            .allowsHitTesting(isEnabled)
            .onHover { hovering = $0 }
            .accessibilityLabel("\(spokenName), \(percentage)")
            .accessibilityAddTraits(isCurrent ? .isSelected : [])
        }

        private var label: Text {
            if candidate.isEndOfText { return Text("End of text").italic() }
            guard let text = String(bytes: candidate.bytes, encoding: .utf8) else {
                return Text("Part of a character").italic()
            }
            let shown = TokenLabel(text)
            return Text(shown.mark).foregroundColor(.secondary) + Text(shown.word)
        }

        private var spokenName: String {
            if candidate.isEndOfText { return "End of text" }
            return String(bytes: candidate.bytes, encoding: .utf8) ?? "Part of a character"
        }

        private var percentage: String {
            let value = candidate.probability * 100
            return value < 0.1 ? "<0.1%" : String(format: "%.1f%%", value)
        }
    }
}

/// How one token is written in the list of alternatives.
struct TokenLabel: Equatable {
    /// The space symbol, shown only when the token has no leading space.
    var mark = ""
    var word: String

    init(_ text: String) {
        let visible = { (string: Substring) in
            string.replacingOccurrences(of: "\n", with: "↵").replacingOccurrences(of: "\t", with: "⇥")
        }
        if text.allSatisfy(\.isWhitespace) {
            word = visible(text[...]).replacingOccurrences(of: " ", with: "␣")
        } else if text.hasPrefix(" ") {
            word = visible(text.dropFirst())
        } else {
            mark = "␣"
            word = visible(text[...])
        }
    }
}
