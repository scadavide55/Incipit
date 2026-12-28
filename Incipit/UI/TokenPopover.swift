import SwiftUI

/// The most likely words at one position, with their probabilities.
struct TokenPopover: View {
    let token: GeneratedToken
    let canChoose: Bool
    let choose: (TokenCandidate) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Other words the model considered")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.bottom, 4)
            ForEach(token.alternatives, id: \.self) { candidate in
                Row(candidate: candidate, isCurrent: candidate.id == token.id,
                    isEnabled: canChoose && candidate.id != token.id && String(bytes: candidate.bytes, encoding: .utf8) != nil) {
                    choose(candidate)
                }
            }
        }
        .padding(10)
        .frame(width: 280)
    }

    private struct Row: View {
        let candidate: TokenCandidate
        let isCurrent: Bool
        let isEnabled: Bool
        let action: () -> Void
        @State private var hovering = false

        var body: some View {
            Button(action: action) {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(Color.accentColor)
                        .opacity(isCurrent ? 1 : 0)
                    Text(label)
                        .font(.system(.body, design: .serif))
                        .lineLimit(1)
                    Spacer()
                    Text(percentage)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(alignment: .leading) {
                    GeometryReader { space in
                        RoundedRectangle(cornerRadius: 5)
                            .fill(Color.accentColor.opacity(hovering && isEnabled ? 0.55 : 0.3))
                            .frame(width: max(4, space.size.width * min(1, candidate.probability)))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .allowsHitTesting(isEnabled)
            .onHover { hovering = $0 }
            .accessibilityLabel("\(label), \(percentage)")
            .accessibilityAddTraits(isCurrent ? .isSelected : [])
        }

        /// Spaces and line breaks are made visible, or the words would look alike.
        private var label: String {
            if candidate.isEndOfText { return "End of text" }
            guard let text = String(bytes: candidate.bytes, encoding: .utf8) else { return "Part of a character" }
            return text.replacingOccurrences(of: " ", with: "␣")
                .replacingOccurrences(of: "\n", with: "↵")
                .replacingOccurrences(of: "\t", with: "⇥")
        }

        private var percentage: String {
            let value = candidate.probability * 100
            return value < 0.1 ? "<0.1%" : String(format: "%.1f%%", value)
        }
    }
}
