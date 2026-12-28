import Foundation

/// Recognises tables drawn with box characters (`┌─┬─┐`, `│ a │ b │`) or as an ASCII grid (`+---+---+`),
/// the form terminal agents and command-line tools print them in.
///
/// Only a full frame counts: a top border, a header, a separator with the same columns, then rows. A
/// panel around some text or a diagram made of boxes lacks one of these and stays prose.
enum MarkdownBoxTableParser {
    /// The table whose top border is `lines[index]`, or nil when that line does not start one.
    static func match(in lines: [String], at index: Int) -> MarkdownTableParser.Match? {
        guard let top = border(lines[index]), top.kind == .top,
              (2...MarkdownTableParser.maxColumns).contains(top.columnCount)
        else { return nil }

        var next = index + 1
        var headerLines: [[String]] = []
        while next < lines.count, let cells = cells(of: lines[next]) {
            headerLines.append(cells)
            next += 1
        }
        guard !headerLines.isEmpty, next < lines.count, let separator = border(lines[next]),
              separator.kind == .inner || isGrid(lines[next]), separator.columnCount == top.columnCount
        else { return nil }
        next += 1

        // The lines between two separators.
        var groups: [[[String]]] = [[]]
        var lineCount = 0
        let maxRows = MarkdownTableParser.maxCells / top.columnCount - 1
        scan: while next < lines.count {
            if let cells = cells(of: lines[next]) {
                guard lineCount < maxRows else { break scan }
                groups[groups.count - 1].append(cells)
                lineCount += 1
            } else if let line = border(lines[next]) {
                if line.kind == .top, !isGrid(lines[next]) { break scan }
                if line.kind == .bottom {
                    next += 1
                    break scan
                }
                groups.append([])
            } else {
                break scan
            }
            next += 1
        }

        return MarkdownTableParser.Match(
            table: MarkdownTable(
                alignments: Array(repeating: .leading, count: top.columnCount),
                header: joined(headerLines, columnCount: top.columnCount),
                rows: rows(from: groups.filter { !$0.isEmpty }, columnCount: top.columnCount)
            ),
            endLine: next,
            lastExaminedLine: next
        )
    }

    /// Whether `text` holds a character or line start only a table of this kind has. Asked of every
    /// finished message, so it only searches bytes.
    static func mayContainTable(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        guard let base = bytes.baseAddress else { return false }
        return needles.contains { needle in
            needle.withUnsafeBufferPointer { memmem(base, bytes.count, $0.baseAddress!, $0.count) != nil }
        }
    }

    // The left ends of a separator, and the start of an ASCII grid's border.
    private static let needles = ["├", "┝", "┞", "┟", "┠", "┡", "┢", "┣", "╞", "╟", "╠", "+-", "+="].map { Array($0.utf8) }

    // MARK: - Rows

    /// A tool either prints one line per row, or wraps rows over several lines and separates every row.
    private static func rows(from groups: [[[String]]], columnCount: Int) -> [[String]] {
        switch groups.count {
        case 0, 1:
            return groups.first ?? []
        case 2:
            // Two wrapped rows, or plain rows with a total under them. A line with an empty cell is the
            // rest of the row above it; a full line is a row.
            return groups.flatMap { group -> [[String]] in
                var rows: [[[String]]] = []
                for line in group {
                    if !rows.isEmpty, line.count == columnCount, line.contains("") {
                        rows[rows.count - 1].append(line)
                    } else {
                        rows.append([line])
                    }
                }
                return rows.map { joined($0, columnCount: columnCount) }
            }
        default:
            return groups.map { joined($0, columnCount: columnCount) }
        }
    }

    /// One row from the lines it was wrapped over.
    private static func joined(_ lines: [[String]], columnCount: Int) -> [String] {
        guard lines.count > 1 else { return lines.first ?? [] }
        let padded = lines.map { MarkdownTable.normalized($0, columnCount: columnCount) }
        return (0..<columnCount).map { column in
            padded.map { $0[column] }.filter { !$0.isEmpty }.joined(separator: " ")
        }
    }

    // MARK: - Lines

    /// The trimmed cells of a row line (`│ a │ b │`), or nil for any other line.
    private static func cells(of line: String) -> [String]? {
        let text = line.trimmingCharacters(in: .whitespaces)
        guard let first = text.unicodeScalars.first, isVertical(first) else { return nil }
        var cells: [String] = []
        var cell = String.UnicodeScalarView()
        var endedWithBar = false
        for scalar in text.unicodeScalars.dropFirst() {
            endedWithBar = isVertical(scalar)
            if endedWithBar {
                cells.append(String(cell).trimmingCharacters(in: .whitespaces))
                cell.removeAll()
            } else {
                cell.append(scalar)
            }
        }
        if !endedWithBar { cells.append(String(cell).trimmingCharacters(in: .whitespaces)) }
        return cells
    }

    private struct Border {
        enum Kind { case top, inner, bottom }
        let kind: Kind
        let columnCount: Int
    }

    /// A line of box characters only. Its junctions tell the number of columns.
    private static func border(_ line: String) -> Border? {
        let text = line.trimmingCharacters(in: .whitespaces)
        guard let first = text.unicodeScalars.first else { return nil }
        let kind: Border.Kind
        switch first {
        case "┌", "┍", "┎", "┏", "╒", "╓", "╔", "╭": kind = .top
        case "├", "┝", "┞", "┟", "┠", "┡", "┢", "┣", "╞", "╟", "╠": kind = .inner
        case "└", "┕", "┖", "┗", "╘", "╙", "╚", "╰": kind = .bottom
        case "+": return gridBorder(text)
        default: return nil
        }
        var junctions = 0
        for scalar in text.unicodeScalars {
            guard (0x2500...0x257F).contains(scalar.value), !isVertical(scalar) else { return nil }
            if !isHorizontal(scalar) { junctions += 1 }
        }
        return Border(kind: kind, columnCount: junctions - 1)
    }

    /// An ASCII grid draws all its borders alike, so each can open the table or separate its rows.
    private static func gridBorder(_ text: String) -> Border? {
        guard text.count > 2, text.last == "+", !text.contains("++"),
              text.utf8.allSatisfy({ $0 == UInt8(ascii: "+") || $0 == UInt8(ascii: "-") || $0 == UInt8(ascii: "=") })
        else { return nil }
        return Border(kind: .top, columnCount: text.utf8.count { $0 == UInt8(ascii: "+") } - 1)
    }

    private static func isGrid(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces).hasPrefix("+")
    }

    private static func isVertical(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case "│", "┃", "║", "┆", "┇", "┊", "┋", "╎", "╏", "|": return true
        default: return false
        }
    }

    private static func isHorizontal(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case "─", "━", "═", "┄", "┅", "┈", "┉", "╌", "╍", "╴", "╶", "╸", "╺", "╼", "╾": return true
        default: return false
        }
    }
}
