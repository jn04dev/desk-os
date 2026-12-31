import Foundation

/// Marker distinguishing unordered bullets from numbered list entries.
public enum MarkdownListMarker: Equatable, Sendable {
    case bullet
    case ordered(Int)
}

/// A single item inside a Markdown list block, preserving nesting depth and inline Markdown text.
public struct MarkdownListItem: Equatable, Sendable {
    public let marker: MarkdownListMarker
    public let indentLevel: Int
    public let text: String

    public init(marker: MarkdownListMarker, indentLevel: Int, text: String) {
        self.marker = marker
        self.indentLevel = indentLevel
        self.text = text
    }
}

/// Platform-agnostic block-level Markdown AST node rendered by both Desk iOS and Desk macOS.
public enum MarkdownBlock: Equatable, Sendable {
    case heading(level: Int, text: String)
    case paragraph(String)
    case list([MarkdownListItem])
    case blockquote([MarkdownBlock])
    case codeBlock(language: String, code: String)
    case draftMessage(MarkdownDraftMessage)
    case table(MarkdownTable)
    case thematicBreak
}

/// Pure-Foundation, single-pass block-level Markdown parser designed for CLI agent output and artifacts.
///
/// Supports ATX headings (`#`..`######`), unordered lists (`-`, `*`, `+`, `•` with nested indentation),
/// ordered lists (`1.`, `2.`), blockquotes (`>`), thematic breaks (`---`, `***`, `___`), fenced code
/// blocks (```` ``` ```` and `~~~`), fenced draft messages (`MarkdownDraftMessage`), GFM pipe tables
/// (`MarkdownTableParser`), tables drawn with box characters (`MarkdownBoxTableParser`), and multi-line
/// paragraphs while preserving inline Markdown spans.
public enum MarkdownBlockParser {
    private static let maxBlockquoteDepth = 4
    private static let maxListIndentLevel = 4

    public static func parse(_ input: String) -> [MarkdownBlock] {
        guard !input.isEmpty else { return [] }
        let signpostState = DeskSignpost.signposter.beginInterval(
            DeskSignpost.markdownParse,
            id: DeskSignpost.signposter.makeSignpostID()
        )
        defer { DeskSignpost.signposter.endInterval(DeskSignpost.markdownParse, signpostState) }
        var tracker: SafeResumeTracker?
        var spans: [CardSpan]?
        return parseLines(sourceLines(input[...]).lines, blockquoteDepth: 0, tracker: &tracker, cardSpans: &spans)
    }

    // MARK: - Source Lines

    /// The lines of a Markdown source, split on `\r\n`, `\r` and `\n` (the same lines the parser has
    /// always seen after normalising line endings), plus where each line starts in the source's UTF-8.
    struct SourceLines: Equatable {
        /// Line texts without their terminators. Always at least one element.
        var lines: [String]
        /// UTF-8 offset (from the start of the source) at which each line starts; one per line.
        var lineStartOffsets: [Int]
        /// Lines `0..<completeLineCount` end in a terminator that later text can never change. The
        /// last line is never complete; nor is a line ending in a lone `\r` at the very end of the
        /// source, because the next chunk may start with the `\n` of a `\r\n`.
        var completeLineCount: Int
    }

    static func sourceLines(_ text: Substring) -> SourceLines {
        if let split = text.utf8.withContiguousStorageIfAvailable({ splitLines(utf8: $0) }) {
            return split
        }
        var contiguous = String(text)
        contiguous.makeContiguousUTF8()
        return contiguous.utf8.withContiguousStorageIfAvailable { splitLines(utf8: $0) }
            ?? SourceLines(lines: [contiguous], lineStartOffsets: [0], completeLineCount: 0)
    }

    private static func splitLines(utf8 bytes: UnsafeBufferPointer<UInt8>) -> SourceLines {
        let lineFeed: UInt8 = 0x0A
        let carriageReturn: UInt8 = 0x0D
        var lines: [String] = []
        var starts: [Int] = [0]
        var lineStart = 0
        var endsWithLoneCR = false
        var index = 0
        let count = bytes.count
        while index < count {
            let byte = bytes[index]
            guard byte == lineFeed || byte == carriageReturn else {
                index += 1
                continue
            }
            // Terminators are ASCII, so both ends of the line sit on scalar (and grapheme) boundaries.
            lines.append(String(decoding: UnsafeBufferPointer(rebasing: bytes[lineStart..<index]), as: UTF8.self))
            var next = index + 1
            if byte == carriageReturn {
                if next < count, bytes[next] == lineFeed {
                    next += 1
                } else if next == count {
                    endsWithLoneCR = true
                }
            }
            starts.append(next)
            lineStart = next
            index = next
        }
        lines.append(String(decoding: UnsafeBufferPointer(rebasing: bytes[lineStart..<count]), as: UTF8.self))
        let terminated = lines.count - 1
        return SourceLines(
            lines: lines,
            lineStartOffsets: starts,
            completeLineCount: endsWithLoneCR ? terminated - 1 : terminated
        )
    }

    // MARK: - Incremental (open tail) parsing

    /// Result of parsing the open tail of a streaming document.
    struct OpenTailParse {
        var blocks: [MarkdownBlock]
        /// The last point inside the tail after which parsing can restart from scratch and still
        /// produce exactly what a full parse would: `blockCount` blocks are final and the rest of the
        /// source starts `utf8Offset` bytes into the tail. `nil` when no such point exists yet.
        var resumePoint: (utf8Offset: Int, blockCount: Int)?
    }

    /// Parses `tail` as if it were a whole document (it must start where the parser's state is
    /// empty, at a previous resume point or at the start of the text) and reports the last safe
    /// resume point inside it.
    ///
    /// Safe resume point rule, derived from `parseLines`: at the top level the scanner holds no open
    /// paragraph or list right after a blank line, a heading, a thematic break, a closed fence or a
    /// blockquote, and blocks it has appended are never changed again. Such a point is safe only if
    /// every line the scanner looked at to get there is complete (terminated), because a later chunk
    /// can still change an unterminated line: a fence closer can gain an info string and stop
    /// closing, a blank line can gain text, a heading can grow. A blockquote or a table looks one line
    /// past its end (the line that ended it), so that line must be complete too. A fence that is not
    /// closed yet never yields a point.
    /// A table looks past a blank line for one more row, so nothing after it is safe until the lines it
    /// looked at are complete (`SafeResumeTracker.record`).
    ///
    /// A table's header also looks at the line below it, but until that line makes it a table it is
    /// open paragraph text, which never yields a point.
    static func parseOpenTail(_ tail: Substring) -> OpenTailParse {
        guard !tail.isEmpty else { return OpenTailParse(blocks: [], resumePoint: nil) }
        let source = sourceLines(tail)
        var tracker: SafeResumeTracker? = SafeResumeTracker(completeLineCount: source.completeLineCount)
        var spans: [CardSpan]?
        let blocks = parseLines(source.lines, blockquoteDepth: 0, tracker: &tracker, cardSpans: &spans)
        let resume = tracker?.latest.map { point in
            (utf8Offset: source.lineStartOffsets[point.nextLine], blockCount: point.blockCount)
        }
        return OpenTailParse(blocks: blocks, resumePoint: resume)
    }

    struct SafeResumeTracker {
        struct Point {
            let nextLine: Int
            let blockCount: Int
        }

        let completeLineCount: Int
        private(set) var latest: Point?
        /// The furthest line any block looked at. No later point is safe before that line is complete,
        /// because the block may still turn out to go on.
        private var furthestExaminedLine = 0

        init(completeLineCount: Int) {
            self.completeLineCount = completeLineCount
        }

        /// Records that the top-level scanner is about to read `nextLine` with no open paragraph or
        /// list, having examined lines up to and including `lastExaminedLine`.
        mutating func record(nextLine: Int, lastExaminedLine: Int, blockCount: Int) {
            furthestExaminedLine = max(furthestExaminedLine, lastExaminedLine)
            guard furthestExaminedLine < completeLineCount else { return }
            latest = Point(nextLine: nextLine, blockCount: blockCount)
        }
    }

    // MARK: - Cards in the source

    /// The lines of one top-level block that gets a view of its own in a finished message: a table, a draft
    /// message, a blockquote with one of those inside, or a blockquote long enough to be worth copying.
    struct CardSpan {
        enum Content {
            case table(MarkdownTable)
            case draft(MarkdownDraftMessage)
            /// The quoted source, without its `>` markers. A quote around another card leaves the copying
            /// to that card.
            case quote(String, isCopyable: Bool)
        }

        let lines: Range<Int>
        let content: Content
    }

    /// Where the cards are in `lines`, for `MarkdownFeedSegment`. `blockquoteDepth` is how many quotes the
    /// lines were taken out of, so the nesting limit holds for the whole message.
    static func cardSpans(in lines: [String], blockquoteDepth: Int = 0) -> [CardSpan] {
        var tracker: SafeResumeTracker?
        var spans: [CardSpan]? = []
        _ = parseLines(lines, blockquoteDepth: blockquoteDepth, tracker: &tracker, cardSpans: &spans)
        return spans ?? []
    }

    private static func containsCard(_ block: MarkdownBlock) -> Bool {
        switch block {
        case .table, .draftMessage: return true
        case .blockquote(let inner): return inner.contains(where: containsCard)
        case .heading, .paragraph, .list, .codeBlock, .thematicBreak: return false
        }
    }

    /// Whether a quote is long enough that somebody may want to copy it: two lines, or 120 characters.
    private static func isWorthCopying(_ quotedLines: [String]) -> Bool {
        let lines = quotedLines.map(trimSpacesAndTabs).filter { !$0.isEmpty }
        return lines.count >= 2 || (lines.first?.count ?? 0) >= 120
    }

    // MARK: - Core Line Scanner

    private static func parseLines(
        _ lines: [String],
        blockquoteDepth: Int,
        tracker: inout SafeResumeTracker?,
        cardSpans: inout [CardSpan]?
    ) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraphLines: [String] = []
        var listItems: [MarkdownListItem] = []
        var listIndentStack: [Int] = []

        func flushParagraph() {
            guard !paragraphLines.isEmpty else { return }
            blocks.append(.paragraph(paragraphLines.joined(separator: "\n")))
            paragraphLines.removeAll(keepingCapacity: true)
        }

        func flushList() {
            guard !listItems.isEmpty else { return }
            blocks.append(.list(listItems))
            listItems.removeAll(keepingCapacity: true)
            listIndentStack.removeAll(keepingCapacity: true)
        }

        /// Whether `line` is anything but prose, which ends the table above it.
        func startsOtherBlock(_ line: String) -> Bool {
            isBlankLine(line)
                || parseCodeFenceOpener(line) != nil
                || parseATXHeading(line) != nil
                || isThematicBreak(line)
                || (blockquoteDepth < maxBlockquoteDepth && parseBlockquoteLine(line) != nil)
                || parseListItemLine(line) != nil
        }

        var index = 0
        while index < lines.count {
            let line = lines[index]

            // 1. Blank line flushes any open paragraph or list.
            if isBlankLine(line) {
                flushParagraph()
                flushList()
                tracker?.record(nextLine: index + 1, lastExaminedLine: index, blockCount: blocks.count)
                index += 1
                continue
            }

            // 2. Fenced code block (``` or ~~~).
            if let fence = parseCodeFenceOpener(line) {
                flushParagraph()
                flushList()
                var codeLines: [String] = []
                var closerLine: Int?
                let openerLine = index
                index += 1
                while index < lines.count {
                    let codeLine = lines[index]
                    if isCodeFenceCloser(codeLine, fenceChar: fence.char, minLength: fence.length) {
                        closerLine = index
                        index += 1
                        break
                    }
                    codeLines.append(stripLeadingSpaces(codeLine, maxSpaces: fence.leadingSpaces))
                    index += 1
                }
                let code = codeLines.joined(separator: "\n")
                if let draft = MarkdownDraftMessage(infoString: fence.language, source: code) {
                    blocks.append(.draftMessage(draft))
                    cardSpans?.append(CardSpan(lines: openerLine..<index, content: .draft(draft)))
                } else {
                    blocks.append(.codeBlock(language: fence.language, code: code))
                }
                if let closerLine {
                    tracker?.record(nextLine: index, lastExaminedLine: closerLine, blockCount: blocks.count)
                }
                continue
            }

            // 3. ATX Heading (# through ######, requiring whitespace or EOL after #).
            if let heading = parseATXHeading(line) {
                flushParagraph()
                flushList()
                blocks.append(.heading(level: heading.level, text: heading.text))
                tracker?.record(nextLine: index + 1, lastExaminedLine: index, blockCount: blocks.count)
                index += 1
                continue
            }

            // 4. Thematic break (---, ***, ___) — checked before bullet lists so `* * *` / `- - -` match here.
            if isThematicBreak(line) {
                flushParagraph()
                flushList()
                blocks.append(.thematicBreak)
                tracker?.record(nextLine: index + 1, lastExaminedLine: index, blockCount: blocks.count)
                index += 1
                continue
            }

            // 5. Blockquote (> ...) — collect consecutive blockquote lines and recursively parse inner blocks.
            if blockquoteDepth < maxBlockquoteDepth, let firstQuoted = parseBlockquoteLine(line) {
                flushParagraph()
                flushList()
                var quotedLines: [String] = [firstQuoted]
                let quoteStart = index
                index += 1
                while index < lines.count, let nextQuoted = parseBlockquoteLine(lines[index]) {
                    quotedLines.append(nextQuoted)
                    index += 1
                }
                var innerTracker: SafeResumeTracker?
                var innerSpans: [CardSpan]?
                let innerBlocks = parseLines(
                    quotedLines,
                    blockquoteDepth: blockquoteDepth + 1,
                    tracker: &innerTracker,
                    cardSpans: &innerSpans
                )
                if !innerBlocks.isEmpty {
                    blocks.append(.blockquote(innerBlocks))
                }
                if cardSpans != nil {
                    let holdsCard = innerBlocks.contains(where: containsCard)
                    // A quote inside a quote is copied with the one around it.
                    let isCopyable = !holdsCard && blockquoteDepth == 0 && isWorthCopying(quotedLines)
                    if holdsCard || isCopyable {
                        cardSpans?.append(CardSpan(
                            lines: quoteStart..<index,
                            content: .quote(quotedLines.joined(separator: "\n"), isCopyable: isCopyable)
                        ))
                    }
                }
                // The quote ended because line `index` is not quoted, so that line was examined too.
                if index < lines.count {
                    tracker?.record(nextLine: index, lastExaminedLine: index, blockCount: blocks.count)
                }
                continue
            }

            // 6. Unordered or ordered list item.
            if let parsedItem = parseListItemLine(line) {
                flushParagraph()

                let indentLevel: Int
                if listIndentStack.isEmpty {
                    listIndentStack = [parsedItem.indentColumns]
                    indentLevel = 0
                } else {
                    if parsedItem.indentColumns > listIndentStack[listIndentStack.count - 1] {
                        listIndentStack.append(parsedItem.indentColumns)
                    } else {
                        while listIndentStack.count > 1 && parsedItem.indentColumns < listIndentStack[listIndentStack.count - 1] {
                            listIndentStack.removeLast()
                        }
                        if parsedItem.indentColumns > listIndentStack[listIndentStack.count - 1] {
                            listIndentStack.append(parsedItem.indentColumns)
                        }
                    }
                    let candidateLevel = min(listIndentStack.count - 1, maxListIndentLevel)

                    // Top-level switch between unordered and ordered starts a fresh list block.
                    if candidateLevel == 0,
                       let firstExisting = listItems.first,
                       !sameListFamily(firstExisting.marker, parsedItem.marker)
                    {
                        flushList()
                        listIndentStack = [parsedItem.indentColumns]
                        indentLevel = 0
                    } else {
                        indentLevel = candidateLevel
                    }
                }

                listItems.append(
                    MarkdownListItem(
                        marker: parsedItem.marker,
                        indentLevel: indentLevel,
                        text: parsedItem.text
                    )
                )
                index += 1
                continue
            }

            // 7. GFM pipe table or box-drawn table, at any indentation: agents indent a table to belong to
            // the list item above it. It still becomes a block of its own.
            if let match = MarkdownTableParser.match(in: lines, at: index, startsOtherBlock: startsOtherBlock)
                ?? MarkdownBoxTableParser.match(in: lines, at: index) {
                flushParagraph()
                flushList()
                blocks.append(.table(match.table))
                cardSpans?.append(CardSpan(lines: index..<match.endLine, content: .table(match.table)))
                index = match.endLine
                // Line `index` ended the table, so it was examined too; a table may look further.
                tracker?.record(nextLine: index, lastExaminedLine: max(index, match.lastExaminedLine), blockCount: blocks.count)
                continue
            }

            // 8. Indented continuation line inside an active list item.
            if !listItems.isEmpty, leadingIndentColumns(of: line) > 0 {
                let continuation = trimLeadingSpacesAndTabs(line)
                if !continuation.isEmpty {
                    let last = listItems[listItems.count - 1]
                    listItems[listItems.count - 1] = MarkdownListItem(
                        marker: last.marker,
                        indentLevel: last.indentLevel,
                        text: last.text.isEmpty ? continuation : "\(last.text)\n\(continuation)"
                    )
                }
                index += 1
                continue
            }

            // 9. Ordinary prose line: flush any active list and accumulate into a paragraph.
            flushList()
            paragraphLines.append(line)
            index += 1
        }

        flushParagraph()
        flushList()
        return blocks
    }

    // MARK: - Block Matchers

    struct CodeFenceOpener {
        let char: Character
        let length: Int
        let leadingSpaces: Int
        let language: String
    }

    static func parseCodeFenceOpener(_ line: String) -> CodeFenceOpener? {
        var idx = line.startIndex
        var leadingSpaces = 0
        while idx < line.endIndex && line[idx] == " " {
            leadingSpaces += 1
            idx = line.index(after: idx)
        }
        guard idx < line.endIndex else { return nil }
        let fenceChar = line[idx]
        guard fenceChar == "`" || fenceChar == "~" else { return nil }

        var count = 0
        while idx < line.endIndex && line[idx] == fenceChar {
            count += 1
            idx = line.index(after: idx)
        }
        guard count >= 3 else { return nil }

        let infoRaw = String(line[idx...])
        // CommonMark: backtick fence info strings cannot contain backticks (prevents inline ```foo``` false positives).
        if fenceChar == "`" && infoRaw.contains("`") {
            return nil
        }

        let language = trimSpacesAndTabs(infoRaw)
        return CodeFenceOpener(char: fenceChar, length: count, leadingSpaces: leadingSpaces, language: language)
    }

    static func isCodeFenceCloser(_ line: String, fenceChar: Character, minLength: Int) -> Bool {
        var idx = line.startIndex
        while idx < line.endIndex && line[idx] == " " {
            idx = line.index(after: idx)
        }
        var count = 0
        while idx < line.endIndex && line[idx] == fenceChar {
            count += 1
            idx = line.index(after: idx)
        }
        guard count >= minLength else { return false }
        while idx < line.endIndex {
            let ch = line[idx]
            if ch != " " && ch != "\t" {
                return false
            }
            idx = line.index(after: idx)
        }
        return true
    }

    struct ATXHeading {
        let level: Int
        let text: String
    }

    static func parseATXHeading(_ line: String) -> ATXHeading? {
        var idx = line.startIndex
        var leadingSpaces = 0
        while idx < line.endIndex && line[idx] == " " {
            leadingSpaces += 1
            if leadingSpaces > 3 { return nil }
            idx = line.index(after: idx)
        }

        var level = 0
        while idx < line.endIndex && line[idx] == "#" {
            level += 1
            if level > 6 { return nil }
            idx = line.index(after: idx)
        }
        guard level >= 1 else { return nil }

        // Require space, tab, or EOL right after the opening # sequence so `#123` is never a heading.
        if idx < line.endIndex {
            let next = line[idx]
            guard next == " " || next == "\t" else { return nil }
        }

        var content = trimSpacesAndTabs(String(line[idx...]))

        // Strip optional CommonMark closing `#` sequence (must be preceded by space/tab or be the entire string).
        if content.hasSuffix("#") {
            var endIdx = content.endIndex
            while endIdx > content.startIndex {
                let prev = content.index(before: endIdx)
                if content[prev] == "#" {
                    endIdx = prev
                } else {
                    break
                }
            }
            if endIdx == content.startIndex {
                content = ""
            } else {
                let beforeHashes = content[content.index(before: endIdx)]
                if beforeHashes == " " || beforeHashes == "\t" {
                    content = trimSpacesAndTabs(String(content[..<endIdx]))
                }
            }
        }

        return ATXHeading(level: level, text: content)
    }

    static func isThematicBreak(_ line: String) -> Bool {
        var idx = line.startIndex
        var leadingSpaces = 0
        while idx < line.endIndex && line[idx] == " " {
            leadingSpaces += 1
            if leadingSpaces > 3 { return false }
            idx = line.index(after: idx)
        }
        guard idx < line.endIndex else { return false }
        let marker = line[idx]
        guard marker == "-" || marker == "*" || marker == "_" else { return false }

        var count = 0
        while idx < line.endIndex {
            let ch = line[idx]
            if ch == marker {
                count += 1
            } else if ch != " " && ch != "\t" {
                return false
            }
            idx = line.index(after: idx)
        }
        return count >= 3
    }

    private static func parseBlockquoteLine(_ line: String) -> String? {
        var idx = line.startIndex
        var leadingSpaces = 0
        while idx < line.endIndex && line[idx] == " " {
            leadingSpaces += 1
            if leadingSpaces > 3 { return nil }
            idx = line.index(after: idx)
        }
        guard idx < line.endIndex && line[idx] == ">" else { return nil }
        idx = line.index(after: idx)
        if idx < line.endIndex && line[idx] == " " {
            idx = line.index(after: idx)
        }
        return String(line[idx...])
    }

    private struct ParsedListItem {
        let indentColumns: Int
        let marker: MarkdownListMarker
        let text: String
    }

    private static func parseListItemLine(_ line: String) -> ParsedListItem? {
        var idx = line.startIndex
        var indentColumns = 0
        while idx < line.endIndex {
            let ch = line[idx]
            if ch == " " {
                indentColumns += 1
                idx = line.index(after: idx)
            } else if ch == "\t" {
                indentColumns += 4
                idx = line.index(after: idx)
            } else {
                break
            }
        }
        guard idx < line.endIndex else { return nil }

        let first = line[idx]

        // Unordered bullet markers: `-`, `*`, `+`, `•` followed by at least one space or tab.
        if first == "-" || first == "*" || first == "+" || first == "\u{2022}" {
            let afterMarker = line.index(after: idx)
            guard afterMarker < line.endIndex else { return nil }
            let sep = line[afterMarker]
            guard sep == " " || sep == "\t" else { return nil }
            let content = trimLeadingSpacesAndTabs(String(line[afterMarker...]))
            return ParsedListItem(indentColumns: indentColumns, marker: .bullet, text: content)
        }

        // Ordered markers: 1..9 ASCII digits + `.` + space or tab.
        if isASCIIDigit(first) {
            let digitStart = idx
            var digitCount = 0
            while idx < line.endIndex && isASCIIDigit(line[idx]) {
                digitCount += 1
                if digitCount > 9 { return nil }
                idx = line.index(after: idx)
            }
            guard idx < line.endIndex && line[idx] == "." else { return nil }
            let afterDot = line.index(after: idx)
            guard afterDot < line.endIndex else { return nil }
            let sep = line[afterDot]
            guard sep == " " || sep == "\t" else { return nil }
            guard let number = Int(line[digitStart..<idx]) else { return nil }
            let content = trimLeadingSpacesAndTabs(String(line[afterDot...]))
            return ParsedListItem(indentColumns: indentColumns, marker: .ordered(number), text: content)
        }

        return nil
    }

    // MARK: - String Helpers

    private static func sameListFamily(_ lhs: MarkdownListMarker, _ rhs: MarkdownListMarker) -> Bool {
        switch (lhs, rhs) {
        case (.bullet, .bullet), (.ordered, .ordered):
            return true
        case (.bullet, .ordered), (.ordered, .bullet):
            return false
        }
    }

    private static func isBlankLine(_ line: String) -> Bool {
        for ch in line {
            if ch != " " && ch != "\t" {
                return false
            }
        }
        return true
    }

    private static func isASCIIDigit(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else { return false }
        return scalar.value >= 0x30 && scalar.value <= 0x39
    }

    private static func leadingIndentColumns(of line: String) -> Int {
        var columns = 0
        for ch in line {
            if ch == " " {
                columns += 1
            } else if ch == "\t" {
                columns += 4
            } else {
                break
            }
        }
        return columns
    }

    private static func trimLeadingSpacesAndTabs(_ text: String) -> String {
        var idx = text.startIndex
        while idx < text.endIndex && (text[idx] == " " || text[idx] == "\t") {
            idx = text.index(after: idx)
        }
        return String(text[idx...])
    }

    private static func trimSpacesAndTabs(_ text: String) -> String {
        var start = text.startIndex
        while start < text.endIndex && (text[start] == " " || text[start] == "\t") {
            start = text.index(after: start)
        }
        var end = text.endIndex
        while end > start {
            let prev = text.index(before: end)
            if text[prev] == " " || text[prev] == "\t" {
                end = prev
            } else {
                break
            }
        }
        return String(text[start..<end])
    }

    private static func stripLeadingSpaces(_ line: String, maxSpaces: Int) -> String {
        guard maxSpaces > 0 else { return line }
        var idx = line.startIndex
        var stripped = 0
        while idx < line.endIndex && stripped < maxSpaces && line[idx] == " " {
            stripped += 1
            idx = line.index(after: idx)
        }
        return String(line[idx...])
    }
}
