import SwiftUI

/// One block of a Markdown document.
enum MarkdownBlock: Equatable {
    case heading(level: Int, text: String)
    case paragraph(String)
    case item(marker: String, indent: Int, text: String)
    case quote(String)
    case code(String)
    case rule

    static func parse(_ source: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var quote: [String] = []
        var code: [String]?

        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))) }
            if !quote.isEmpty { blocks.append(.quote(quote.joined(separator: "\n"))) }
            paragraph = []
            quote = []
        }

        for line in source.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if code != nil {
                if trimmed.hasPrefix("```") {
                    blocks.append(.code(code!.joined(separator: "\n")))
                    code = nil
                } else {
                    code!.append(line)
                }
                continue
            }
            let indent = line.prefix { $0 == " " }.count / 2
            if trimmed.hasPrefix("```") {
                flush()
                code = []
            } else if trimmed.isEmpty {
                flush()
            } else if let match = trimmed.wholeMatch(of: /(#{1,6})\s+(.*)/) {
                flush()
                blocks.append(.heading(level: match.1.count, text: String(match.2)))
            } else if trimmed.wholeMatch(of: /(-\s*){3,}|(\*\s*){3,}|(_\s*){3,}/) != nil {
                flush()
                blocks.append(.rule)
            } else if let match = trimmed.wholeMatch(of: /[-*+]\s+(.*)/) {
                flush()
                blocks.append(.item(marker: "•", indent: indent, text: String(match.1)))
            } else if let match = trimmed.wholeMatch(of: /(\d{1,9}[.)])\s+(.*)/) {
                flush()
                blocks.append(.item(marker: String(match.1), indent: indent, text: String(match.2)))
            } else if trimmed.hasPrefix(">") {
                if !paragraph.isEmpty { flush() }
                quote.append(String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces))
            } else {
                if !quote.isEmpty { flush() }
                paragraph.append(line)
            }
        }
        if let code { blocks.append(.code(code.joined(separator: "\n"))) }
        flush()
        return blocks
    }
}

struct MarkdownPreview: View {
    let text: String
    let font: EditorFont
    let size: Double

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: size * 0.8) {
                ForEach(Array(MarkdownBlock.parse(text).enumerated()), id: \.offset) { _, block in
                    view(for: block)
                }
            }
            .textSelection(.enabled)
            .lineSpacing(size * 0.3)
            .frame(maxWidth: Theme.columnWidth - 10, alignment: .leading)
            .padding(.horizontal, 36)
            .padding(.vertical, IncipitTextView.topInset)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.paper)
    }

    private func body(_ size: Double) -> Font { Font(font.font(size: size)) }

    private func inline(_ source: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return Text((try? AttributedString(markdown: source, options: options)) ?? AttributedString(source))
    }

    @ViewBuilder
    private func view(for block: MarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let text):
            inline(text)
                .font(body(size * max(1.05, 1.8 - Double(level - 1) * 0.22)))
                .bold()
                .accessibilityAddTraits(.isHeader)
        case .paragraph(let text):
            inline(text).font(body(size))
        case .item(let marker, let indent, let text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(marker).foregroundStyle(.secondary)
                inline(text)
            }
            .font(body(size))
            .padding(.leading, Double(indent) * size + 4)
        case .quote(let text):
            inline(text)
                .font(body(size))
                .foregroundStyle(.secondary)
                .padding(.leading, 14)
                .overlay(alignment: .leading) {
                    Rectangle().fill(.quaternary).frame(width: 3)
                }
        case .code(let text):
            Text(text)
                .font(.system(size: size * 0.82, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        case .rule:
            Divider()
        }
    }
}
