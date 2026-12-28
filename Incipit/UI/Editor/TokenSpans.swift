import Foundation

/// Finds where each generated token sits in the generated text. The text and the token
/// bytes arrive separately: a character can be split across several tokens.
struct TokenSpans {
    private var bytes: [UInt8] = []
    private var pending: [(start: Int, token: GeneratedToken)] = []
    private var tokenEnd = 0
    private var byteCursor = 0
    private var utf16Cursor = 0

    mutating func add(text: String, tokens: [GeneratedToken]) -> [TokenMark] {
        bytes.append(contentsOf: text.utf8)
        for token in tokens {
            pending.append((tokenEnd, token))
            tokenEnd += token.bytes.count
        }
        var marks: [TokenMark] = []
        while let next = pending.first, next.start + next.token.bytes.count <= bytes.count {
            pending.removeFirst()
            let location = utf16Offset(of: next.start)
            let length = utf16Offset(of: next.start + next.token.bytes.count) - location
            if length > 0 {
                marks.append(TokenMark(location: location, length: length, token: next.token))
            }
        }
        return marks
    }

    /// UTF-16 offset of a byte offset, rounded up to the next whole character.
    /// Offsets must be asked in increasing order.
    private mutating func utf16Offset(of target: Int) -> Int {
        while byteCursor < target, byteCursor < bytes.count {
            let lead = bytes[byteCursor]
            let width = lead < 0x80 ? 1 : lead < 0xE0 ? 2 : lead < 0xF0 ? 3 : 4
            byteCursor += width
            utf16Cursor += width == 4 ? 2 : 1
        }
        return utf16Cursor
    }
}
