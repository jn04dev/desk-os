import Foundation

/// The parts of a finished Feed message that holds a card: a table, a draft message or a quote worth copying.
///
/// A message without a card stays one native text view, so selection runs through all of it. A card
/// cannot live in that view, so a message with one becomes a stack: a text view for each stretch of
/// Markdown source between cards, and a view of its own for each card.
public indirect enum MarkdownFeedSegment: Equatable, Sendable {
    /// Markdown source without a card; it parses to the same blocks as in the whole message.
    case text(String)
    case table(MarkdownTable)
    case draft(MarkdownDraftMessage)
    /// A blockquote with another card somewhere inside, or one worth copying: `plainText` is what its Copy
    /// button copies, nil when the card inside has its own.
    case quote([MarkdownFeedSegment], plainText: String?)

    /// The segments of `text`, or nil when it holds no card.
    public static func segments(of text: String) -> [MarkdownFeedSegment]? {
        segments(of: text, quoteDepth: 0)
    }

    /// `text` for a preview of a few lines, which has no room for a card: each table row becomes one line
    /// with its cells set apart by dots, and a draft its plain text. A text without a card is returned as it is.
    public static func previewText(of text: String) -> String {
        guard let segments = segments(of: text) else { return text }
        return segments.map(\.previewText).filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private var previewText: String {
        switch self {
        case .text(let source):
            return source.trimmingCharacters(in: .whitespacesAndNewlines)
        case .table(let table):
            return ([table.header] + table.rows).map { row in
                row.filter { !$0.isEmpty }.map { $0.replacingOccurrences(of: "\n", with: " ") }.joined(separator: " · ")
            }.filter { !$0.isEmpty }.joined(separator: "\n")
        case .draft(let draft):
            return draft.text
        case .quote(let inner, _):
            return inner.map(\.previewText).filter { !$0.isEmpty }.joined(separator: "\n")
        }
    }

    private static func segments(of text: String, quoteDepth: Int) -> [MarkdownFeedSegment]? {
        guard mayContainTable(text) || mayContainDraftOrQuote(text) else { return nil }
        let lines = MarkdownBlockParser.sourceLines(text[...]).lines
        let spans = MarkdownBlockParser.cardSpans(in: lines, blockquoteDepth: quoteDepth)
        guard !spans.isEmpty else { return nil }

        var segments: [MarkdownFeedSegment] = []
        var nextLine = 0
        func appendText(upTo end: Int) {
            let source = lines[nextLine..<end].joined(separator: "\n")
            if !source.allSatisfy(\.isWhitespace) { segments.append(.text(source)) }
        }
        for span in spans {
            appendText(upTo: span.lines.lowerBound)
            switch span.content {
            case .table(let table):
                segments.append(.table(table))
            case .draft(let draft):
                segments.append(.draft(draft))
            case .quote(let source, let isCopyable):
                segments.append(.quote(
                    Self.segments(of: source, quoteDepth: quoteDepth + 1) ?? [.text(source)],
                    plainText: isCopyable ? MarkdownPlainText.text(from: source) : nil
                ))
            }
            nextLine = span.lines.upperBound
        }
        appendText(upTo: lines.count)
        return segments
    }

    /// Whether some line could be a delimiter row or a box-drawn separator. Every finished message is
    /// asked, and almost none hold a table, so this reads the bytes instead of parsing the message a
    /// second time.
    static func mayContainTable(_ text: String) -> Bool {
        var text = text
        return text.withUTF8 { bytes in
            if MarkdownBoxTableParser.mayContainTable(bytes) { return true }
            guard let base = bytes.baseAddress, memchr(base, 0x7C, bytes.count) != nil else { return false }
            var isCandidate = true
            var hasPipe = false
            var hasDash = false
            for byte in bytes {
                switch byte {
                case 0x0A, 0x0D: // \n \r
                    if isCandidate, hasPipe, hasDash { return true }
                    isCandidate = true
                    hasPipe = false
                    hasDash = false
                case 0x7C: hasPipe = true // |
                case 0x2D: hasDash = true // -
                case 0x20, 0x09, 0x3A, 0x3E: break // space, tab, colon, and > for a quoted table
                default: isCandidate = false
                }
            }
            return isCandidate && hasPipe && hasDash
        }
    }

    /// Whether some line starts with a quote mark or with the fence of a draft message. Like
    /// `mayContainTable`, it reads the bytes, because every finished message is asked.
    static func mayContainDraftOrQuote(_ text: String) -> Bool {
        var text = text
        return text.withUTF8 { bytes in
            var index = 0
            while index < bytes.count {
                while index < bytes.count, bytes[index] == 0x20 { index += 1 }
                guard index < bytes.count else { return false }
                let first = bytes[index]
                if first == 0x3E { return true } // >
                if first == 0x60 || first == 0x7E { // ` ~
                    let fence = index
                    while index < bytes.count, bytes[index] == first { index += 1 }
                    if index - fence >= 3 {
                        while index < bytes.count, bytes[index] == 0x20 || bytes[index] == 0x09 { index += 1 }
                        let tag = bytes[index...].prefix { ![0x20, 0x09, 0x0A, 0x0D].contains($0) }
                        if tag.count <= 8, MarkdownDraftMessage.Channel(rawValue: String(decoding: tag, as: UTF8.self).lowercased()) != nil {
                            return true
                        }
                    }
                }
                while index < bytes.count, bytes[index] != 0x0A, bytes[index] != 0x0D { index += 1 }
                index += 1
            }
            return false
        }
    }
}
