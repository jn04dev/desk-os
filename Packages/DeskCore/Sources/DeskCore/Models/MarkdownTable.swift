import Foundation

/// Horizontal alignment of one table column, from its delimiter cell (`:---`, `:---:`, `---:`).
public enum MarkdownTableAlignment: Hashable, Sendable {
    case leading
    case center
    case trailing
}

/// A GFM pipe table. Cells hold inline Markdown source (escaped pipes already unescaped), and every row
/// has exactly one cell per column.
public struct MarkdownTable: Equatable, Sendable {
    public let alignments: [MarkdownTableAlignment]
    public let header: [String]
    public let rows: [[String]]

    /// Rows that are too short are padded with empty cells. Cells past the last column are kept by
    /// joining them onto the last cell, so no text an agent wrote disappears.
    public init(alignments: [MarkdownTableAlignment], header: [String], rows: [[String]]) {
        self.alignments = alignments
        self.header = Self.normalized(header, columnCount: alignments.count)
        self.rows = rows.map { Self.normalized($0, columnCount: alignments.count) }
    }

    public var columnCount: Int { alignments.count }

    /// Characters in each row, header first. A streaming table reveals row by row.
    var revealRowLengths: [Int] {
        ([header] + rows).map { row in max(1, row.reduce(0) { $0 + $1.count }) }
    }

    private static func normalized(_ cells: [String], columnCount: Int) -> [String] {
        guard columnCount > 0, cells.count != columnCount else { return cells }
        if cells.count < columnCount {
            return cells + Array(repeating: "", count: columnCount - cells.count)
        }
        let overflow = cells[(columnCount - 1)...].filter { !$0.isEmpty }
        return cells[..<(columnCount - 1)] + [overflow.joined(separator: " | ")]
    }
}

/// Recognises GFM pipe tables for `MarkdownBlockParser`.
///
/// A table is a header row and a delimiter row with the same number of cells, then every line up to a
/// blank line or the start of another block. Two rules are kinder than GFM: pipes inside a code span or
/// a Markdown link never split a cell, and cells past the last column are kept (`MarkdownTable.init`).
enum MarkdownTableParser {
    /// A wider delimiter row is prose. Short rows are padded to full width, so without a limit a few
    /// kilobytes of text could ask for millions of cells.
    static let maxColumns = 64
    /// A table ends here, padding included; the rows after it stay readable as prose.
    static let maxCells = 4_000

    struct Match {
        let table: MarkdownTable
        /// The line after the table's last row.
        let endLine: Int
    }

    /// The table whose header is `lines[index]`, or nil when that line does not start one.
    /// `startsOtherBlock` tells whether a line begins a different block, which ends the table.
    static func match(
        in lines: [String],
        at index: Int,
        startsOtherBlock: (String) -> Bool
    ) -> Match? {
        guard index + 1 < lines.count,
              let alignments = alignments(ofDelimiterRow: lines[index + 1]),
              alignments.count <= maxColumns,
              !startsOtherBlock(lines[index + 1])
        else { return nil }
        let header = splitRow(lines[index])
        guard header.hasPipe, header.cells.count == alignments.count else { return nil }

        var rows: [[String]] = []
        let maxRows = maxCells / alignments.count - 1
        var next = index + 2
        while next < lines.count, rows.count < maxRows, !startsOtherBlock(lines[next]) {
            rows.append(splitRow(lines[next]).cells)
            next += 1
        }
        return Match(
            table: MarkdownTable(alignments: alignments, header: header.cells, rows: rows),
            endLine: next
        )
    }

    /// Column alignments of a delimiter row (`| :--- | ---: |`), or nil for any other line.
    static func alignments(ofDelimiterRow line: String) -> [MarkdownTableAlignment]? {
        // Runs for every prose line, so most are turned away without splitting them.
        var hasPipe = false
        for byte in line.utf8 {
            switch byte {
            case pipe: hasPipe = true
            case dash, colon, space, tab: continue
            default: return nil
            }
        }
        guard hasPipe else { return nil }

        var alignments: [MarkdownTableAlignment] = []
        for cell in splitRow(line).cells {
            var dashes = Substring(cell)
            let opens = dashes.first == ":"
            if opens { dashes.removeFirst() }
            let closes = dashes.last == ":"
            if closes { dashes.removeLast() }
            guard !dashes.isEmpty, dashes.allSatisfy({ $0 == "-" }) else { return nil }
            switch (opens, closes) {
            case (true, true): alignments.append(.center)
            case (false, true): alignments.append(.trailing)
            default: alignments.append(.leading)
            }
        }
        return alignments.isEmpty ? nil : alignments
    }

    /// Splits a row into trimmed cells, without the empty ones outside its outer pipes.
    static func splitRow(_ line: String) -> (cells: [String], hasPipe: Bool) {
        let bytes = trimmed(Array(line.utf8)[...])
        var cells: [String] = []
        var cell: [UInt8] = []
        var index = bytes.startIndex
        var hasPipe = false
        var endedWithPipe = false
        /// Backtick run lengths known to have no closing run in the rest of the line.
        var unclosedRuns: Set<Int> = []

        func finishCell() {
            cells.append(String(decoding: trimmed(cell[...]), as: UTF8.self))
            cell.removeAll(keepingCapacity: true)
        }

        if bytes.first == pipe {
            hasPipe = true
            index += 1
        }
        while index < bytes.endIndex {
            endedWithPipe = false
            switch bytes[index] {
            case backslash where index + 1 < bytes.endIndex:
                if bytes[index + 1] != pipe { cell.append(backslash) }
                cell.append(bytes[index + 1])
                index += 2
            case pipe:
                hasPipe = true
                endedWithPipe = true
                finishCell()
                index += 1
            case backtick:
                let length = runLength(of: backtick, in: bytes, at: index)
                if !unclosedRuns.contains(length), let end = codeSpanEnd(in: bytes, openedAt: index, length: length) {
                    appendUnescapingPipes(bytes[index..<end], to: &cell)
                    index = end
                } else {
                    unclosedRuns.insert(length)
                    cell.append(contentsOf: bytes[index..<(index + length)])
                    index += length
                }
            case openBracket:
                if let end = linkEnd(in: bytes, openedAt: index) {
                    appendUnescapingPipes(bytes[index..<end], to: &cell)
                    index = end
                } else {
                    cell.append(openBracket)
                    index += 1
                }
            default:
                cell.append(bytes[index])
                index += 1
            }
        }
        if !endedWithPipe { finishCell() }
        return (cells, hasPipe)
    }

    // MARK: - Spans that protect their pipes

    /// The index after the backtick run that closes a code span, or nil when nothing closes it.
    private static func codeSpanEnd(in bytes: ArraySlice<UInt8>, openedAt start: Int, length: Int) -> Int? {
        var index = start + length
        while index < bytes.endIndex {
            guard bytes[index] == backtick else {
                index += 1
                continue
            }
            let run = runLength(of: backtick, in: bytes, at: index)
            index += run
            if run == length { return index }
        }
        return nil
    }

    /// The index after `[label](target)` opened at `start`, or nil when the bracket is not a link.
    private static func linkEnd(in bytes: ArraySlice<UInt8>, openedAt start: Int) -> Int? {
        guard let labelEnd = balancedEnd(in: bytes, openedAt: start, open: openBracket, close: closeBracket),
              labelEnd < bytes.endIndex, bytes[labelEnd] == openParen
        else { return nil }
        return balancedEnd(in: bytes, openedAt: labelEnd, open: openParen, close: closeParen)
    }

    /// Longest label or target looked at, so a line full of open brackets stays cheap to split.
    private static let maxLinkPartLength = 4096

    private static func balancedEnd(in bytes: ArraySlice<UInt8>, openedAt start: Int, open: UInt8, close: UInt8) -> Int? {
        var depth = 0
        var index = start
        let limit = min(bytes.endIndex, start + maxLinkPartLength)
        while index < limit {
            switch bytes[index] {
            case backslash: index += 1
            case open: depth += 1
            case close:
                depth -= 1
                if depth == 0 { return index + 1 }
            default: break
            }
            index += 1
        }
        return nil
    }

    private static func appendUnescapingPipes(_ span: ArraySlice<UInt8>, to cell: inout [UInt8]) {
        for (index, byte) in zip(span.indices, span) {
            if byte == backslash, index + 1 < span.endIndex, span[index + 1] == pipe { continue }
            cell.append(byte)
        }
    }

    private static func runLength(of byte: UInt8, in bytes: ArraySlice<UInt8>, at start: Int) -> Int {
        var index = start
        while index < bytes.endIndex, bytes[index] == byte { index += 1 }
        return index - start
    }

    private static func trimmed(_ bytes: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
        var slice = bytes
        while let first = slice.first, first == space || first == tab { slice.removeFirst() }
        while let last = slice.last, last == space || last == tab { slice.removeLast() }
        return slice
    }

    // Every byte the splitter acts on is ASCII, so cells are always cut on character boundaries.
    private static let pipe = UInt8(ascii: "|")
    private static let backslash = UInt8(ascii: "\\")
    private static let backtick = UInt8(ascii: "`")
    private static let openBracket = UInt8(ascii: "[")
    private static let closeBracket = UInt8(ascii: "]")
    private static let openParen = UInt8(ascii: "(")
    private static let closeParen = UInt8(ascii: ")")
    private static let dash = UInt8(ascii: "-")
    private static let colon = UInt8(ascii: ":")
    private static let space = UInt8(ascii: " ")
    private static let tab = UInt8(ascii: "\t")
}
