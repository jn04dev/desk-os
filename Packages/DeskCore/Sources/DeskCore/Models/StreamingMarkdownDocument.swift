import Foundation

/// Incremental Markdown parse of a reply that grows while an agent streams it (JND-113, audit B-01,
/// D-04, A-08).
///
/// Keeps the blocks that can no longer change ("settled") and the UTF-8 offset where they end. An
/// update whose text still starts with that settled source re-parses only the open tail after it,
/// so the cost of an update depends on the size of the open tail, not on the length of the reply.
/// Any other update (the server rewrote earlier text) falls back to a full parse.
///
/// The result always equals `MarkdownBlockParser.parse(text)`; `StreamingMarkdownDocumentTests`
/// checks that for every chunking of several realistic documents.
///
/// A value type with no shared state, so a copy can be updated off the main actor.
public struct StreamingMarkdownDocument: Equatable, Sendable {
    /// How an update related to the previous text.
    public enum UpdateKind: Equatable, Sendable {
        /// Same text as before. Nothing was parsed.
        case unchanged
        /// The new text is the old text with more appended. Only the open tail was parsed.
        case appended
        /// The new text keeps the settled source but rewrites the open tail. Only the tail was parsed.
        case tailRewritten
        /// The new text does not keep the settled source. Everything was parsed again.
        case replaced
    }

    /// The source text the blocks were parsed from.
    public private(set) var text: String = ""
    /// Blocks for `text`, equal to `MarkdownBlockParser.parse(text)`.
    public private(set) var blocks: [MarkdownBlock] = []
    /// `blocks[0..<settledBlockCount]` are final as long as the text keeps its first
    /// `settledUTF8Count` bytes.
    public private(set) var settledBlockCount: Int = 0
    /// Number of leading UTF-8 bytes of `text` covered by the settled blocks.
    public private(set) var settledUTF8Count: Int = 0

    public init() {}

    public init(text: String) {
        update(to: text)
    }

    /// Brings the document to `newText`, re-parsing as little as the settled prefix allows.
    @discardableResult
    public mutating func update(to newText: String) -> UpdateKind {
        let signpostState = DeskSignpost.signposter.beginInterval(
            DeskSignpost.markdownParse,
            id: DeskSignpost.signposter.makeSignpostID()
        )
        defer { DeskSignpost.signposter.endInterval(DeskSignpost.markdownParse, signpostState) }

        let oldCount = text.utf8.count
        let newCount = newText.utf8.count
        let kind: UpdateKind
        if newCount >= oldCount, Self.utf8PrefixesMatch(newText, text, length: oldCount) {
            if newCount == oldCount { return .unchanged }
            kind = .appended
        } else if newCount >= settledUTF8Count, Self.utf8PrefixesMatch(newText, text, length: settledUTF8Count) {
            kind = .tailRewritten
        } else {
            kind = .replaced
            settledBlockCount = 0
            settledUTF8Count = 0
        }

        blocks.removeSubrange(settledBlockCount...)
        let utf8 = newText.utf8
        let tailStart = utf8.index(utf8.startIndex, offsetBy: settledUTF8Count)
        let tail = MarkdownBlockParser.parseOpenTail(newText[tailStart...])
        blocks.append(contentsOf: tail.blocks)
        if let resume = tail.resumePoint {
            settledBlockCount += resume.blockCount
            settledUTF8Count += resume.utf8Offset
        }
        text = newText
        return kind
    }

    /// Whether the first `length` UTF-8 bytes of `a` and `b` are equal (both must be that long).
    static func utf8PrefixesMatch(_ a: String, _ b: String, length: Int) -> Bool {
        guard length > 0 else { return true }
        guard a.utf8.count >= length, b.utf8.count >= length else { return false }
        let fast: Bool?? = a.utf8.withContiguousStorageIfAvailable { lhs in
            b.utf8.withContiguousStorageIfAvailable { rhs in
                guard let lhsBase = lhs.baseAddress, let rhsBase = rhs.baseAddress else { return false }
                return memcmp(lhsBase, rhsBase, length) == 0
            }
        }
        if let fast, let result = fast {
            return result
        }
        return a.utf8.prefix(length).elementsEqual(b.utf8.prefix(length))
    }
}
