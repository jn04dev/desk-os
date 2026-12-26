import Foundation

/// The parts of a finished Feed message that holds a table.
///
/// A message without a table stays one native text view, so selection runs through all of it. A table
/// cannot live in that view, so a message with one becomes a stack: a text view for each stretch of
/// Markdown source between tables, and a table view for each table.
public indirect enum MarkdownFeedSegment: Equatable, Sendable {
    /// Markdown source without a table; it parses to the same blocks as in the whole message.
    case text(String)
    case table(MarkdownTable)
    /// A blockquote with a table somewhere inside.
    case quote([MarkdownFeedSegment])

    /// The segments of `text`, or nil when it holds no table.
    public static func segments(of text: String) -> [MarkdownFeedSegment]? {
        segments(of: text, quoteDepth: 0)
    }

    private static func segments(of text: String, quoteDepth: Int) -> [MarkdownFeedSegment]? {
        guard mayContainTable(text) else { return nil }
        let lines = MarkdownBlockParser.sourceLines(text[...]).lines
        let spans = MarkdownBlockParser.tableSpans(in: lines, blockquoteDepth: quoteDepth)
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
            case .quote(let source):
                segments.append(.quote(Self.segments(of: source, quoteDepth: quoteDepth + 1) ?? [.text(source)]))
            }
            nextLine = span.lines.upperBound
        }
        appendText(upTo: lines.count)
        return segments
    }

    /// Whether some line could be a delimiter row. Every finished message is asked, and almost none hold
    /// a table, so this reads the bytes once instead of parsing the message a second time.
    static func mayContainTable(_ text: String) -> Bool {
        var text = text
        return text.withUTF8 { bytes in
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
}
