import Foundation

/// How wide the text of one table column wants to be, in whole points.
public struct MarkdownTableColumnMetrics: Equatable, Sendable {
    /// Width of its widest cell on one line.
    public let ideal: Double
    /// Width of its longest word, below which that word would break.
    public let longestWord: Double

    public init(ideal: Double, longestWord: Double) {
        self.ideal = max(1, ideal.rounded(.up))
        self.longestWord = max(1, longestWord.rounded(.up))
    }
}

/// Finds the words that decide how narrow a column can get.
public enum MarkdownTableWords {
    /// The few longest words of `text`. More than one, because a shorter word in bold or in the
    /// monospaced font can be the wider one.
    public static func longest(in text: String, count: Int = 3) -> [NSRange] {
        var words: [NSRange] = []
        let whole = NSRange(location: 0, length: (text as NSString).length)
        wordRegex?.enumerateMatches(in: text, range: whole) { match, _, _ in
            if let match { words.append(match.range) }
        }
        guard words.count > count else { return words }
        return Array(words.sorted { $0.length > $1.length }.prefix(count))
    }

    private static let wordRegex = try? NSRegularExpression(pattern: #"\S+"#)
}

/// Spacing around the text of every cell.
public struct MarkdownTableInsets: Equatable, Sendable {
    public let horizontal: Double
    public let vertical: Double

    public init(horizontal: Double, vertical: Double) {
        self.horizontal = horizontal
        self.vertical = vertical
    }
}

/// Where everything in a table goes at one available width.
///
/// The view reserves `height` and places each cell in its rectangle from the same value, so a row can
/// never be taller than the space it was given, at any width.
public struct MarkdownTableGeometry: Equatable, Sendable {
    /// Prose columns wrap down to this width before the table scrolls sideways instead.
    public static let proseColumnMinimum: Double = 140
    /// Prose columns wrap at this width in a table that scrolls.
    public static let scrollingColumnMaximum: Double = 260
    /// A word longer than this (a path, a URL) may break.
    public static let longestWordMaximum: Double = 220

    /// Text width of each column.
    public let columnWidths: [Double]
    /// Text height available in each row; the header is row 0.
    public let rowHeights: [Double]
    public let insets: MarkdownTableInsets
    /// Width of all columns with their insets.
    public let contentWidth: Double
    /// Width the table takes in the message. Narrower than `contentWidth` when it scrolls.
    public let visibleWidth: Double
    public let height: Double

    public var scrolls: Bool { contentWidth > visibleWidth }

    /// Lays the table out in `available` points (nil: as wide as it likes). `cellHeight` measures the
    /// text of a cell (row, column) wrapped at a width.
    public init(
        columns: [MarkdownTableColumnMetrics],
        rowCount: Int,
        insets: MarkdownTableInsets,
        available: Double?,
        cellHeight: (_ row: Int, _ column: Int, _ width: Double) -> Double
    ) {
        let insetWidth = 2 * insets.horizontal * Double(columns.count)
        // Whole points, so columns never land between pixels; the slack absorbs float noise.
        let room = available.flatMap { $0.isFinite ? max(1, ($0 + 0.01).rounded(.down)) : nil }
        let widths = Self.columnWidths(columns, available: room.map { $0 - insetWidth })
        let contentWidth = widths.reduce(0, +) + insetWidth
        let heights = (0..<rowCount).map { row in
            widths.indices.reduce(0) { max($0, cellHeight(row, $1, widths[$1]).rounded(.up)) }
        }
        columnWidths = widths
        rowHeights = heights
        self.insets = insets
        self.contentWidth = contentWidth
        visibleWidth = min(contentWidth, room ?? contentWidth)
        height = heights.reduce(0) { $0 + $1 + 2 * insets.vertical }
    }

    /// Left edge of each column's text.
    public var columnOrigins: [Double] {
        var x = 0.0
        return columnWidths.map { width in
            defer { x += width + 2 * insets.horizontal }
            return x + insets.horizontal
        }
    }

    /// Top edge of each row, including its inset.
    public var rowOrigins: [Double] {
        var y = 0.0
        return rowHeights.map { height in
            defer { y += height + 2 * insets.vertical }
            return y
        }
    }

    /// Text widths that fit `available` points, or the widths to scroll when nothing readable fits.
    ///
    /// Columns that fit on one line keep that width. The wide ones share what is left equally, so a
    /// ticket or status column stays compact while the prose beside it wraps.
    static func columnWidths(_ columns: [MarkdownTableColumnMetrics], available: Double?) -> [Double] {
        let ideals = columns.map(\.ideal)
        guard let available, ideals.reduce(0, +) > available else { return ideals }

        let floors = columns.map { column in
            min(column.ideal, max(proseColumnMinimum, min(column.longestWord, longestWordMaximum)))
        }
        guard floors.reduce(0, +) <= available else {
            return ideals.map { min($0, scrollingColumnMaximum) }
        }

        func widths(sharing level: Double) -> [Double] {
            zip(ideals, floors).map { min($0, max($1, level)) }
        }
        // The widest whole-point share that still fits.
        var low = 0.0
        var high = available.rounded(.down)
        while low < high {
            let middle = ((low + high) / 2).rounded(.up)
            if widths(sharing: middle).reduce(0, +) <= available {
                low = middle
            } else {
                high = middle - 1
            }
        }
        // Fewer points than columns are left over; hand them out so the table fills its width.
        var result = widths(sharing: low)
        var spare = available - result.reduce(0, +)
        for index in result.indices where spare >= 1 && result[index] < ideals[index] {
            result[index] += 1
            spare -= 1
        }
        return result
    }
}
