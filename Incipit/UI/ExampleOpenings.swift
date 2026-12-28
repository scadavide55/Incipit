import SwiftUI

/// Openings offered while the text box is empty.
struct ExampleOpenings: View {
    static let all = [
        "The lighthouse keeper had not spoken to anyone in forty days when",
        "In a discovery that surprised even the researchers, scientists announced that",
        "Dear neighbor, I am writing to you about the goat.",
        "The recipe had been in our family for generations, and the first step was always",
    ]

    let choose: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Or start from an opening")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            ForEach(Self.all, id: \.self) { opening in
                Button { choose(opening) } label: {
                    Text(opening + "…")
                        .font(.system(size: 15, design: .serif))
                        .italic()
                        .multilineTextAlignment(.leading)
                        .foregroundStyle(.secondary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(OpeningButtonStyle())
            }
        }
        .frame(maxWidth: Theme.columnWidth - 10, alignment: .leading)
        .padding(.horizontal, 36)
        .padding(.top, 120)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

private struct OpeningButtonStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.6 : 1)
            .underline(hovering, color: .secondary)
            .onHover { hovering = $0 }
    }
}
