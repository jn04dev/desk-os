import Foundation
import Testing
@testable import DeskCore

/// GFM pipe tables (JND-161): the morning briefing's "Working Right Now" table arrived as raw pipe text.
@Suite("Markdown tables")
struct MarkdownTableTests {
    static let briefing = """
    ## 1. Working Right Now (This Morning)

    | Space | Ticket | Status | What It Is Doing |
    | :--- | :---: | :--- | :--- |
    | **DESK** | JND-161 | `working` | Turning pipe tables into real tables on Mac and iPhone; brief in [BRIEF.md](file:///Users/demo/01%20JN%20VAULT/Plan%20Notes/BRIEF.md). |
    | **FLEET** | [JND-158](https://linear.app/demo/issue/JND-158) | *review* | Token popover shipped as PR #37, and the [report](file:///Users/demo/Demo Notes/report.html) lists every machine with `a | b` pipes kept whole, so this cell is long enough to wrap over several lines at any realistic Feed width. |
    | **VAULT** | PAT-42 | blocked | Waiting for Jake |

    Next: ship it.
    """

    private func table(_ source: String, sourceLocation: SourceLocation = #_sourceLocation) throws -> MarkdownTable {
        let blocks = MarkdownBlockParser.parse(source)
        guard blocks.count == 1, case .table(let table) = blocks[0] else {
            Issue.record("expected one table, got \(blocks)", sourceLocation: sourceLocation)
            throw CancellationError()
        }
        return table
    }

    @Test("The briefing table parses between its heading and the prose after it")
    func briefingTable() throws {
        let blocks = MarkdownBlockParser.parse(Self.briefing)
        try #require(blocks.count == 3)
        #expect(blocks[0] == .heading(level: 2, text: "1. Working Right Now (This Morning)"))
        #expect(blocks[2] == .paragraph("Next: ship it."))
        guard case .table(let table) = blocks[1] else {
            Issue.record("not a table: \(blocks[1])")
            return
        }
        #expect(table.header == ["Space", "Ticket", "Status", "What It Is Doing"])
        #expect(table.alignments == [.leading, .center, .leading, .leading])
        #expect(table.rows.count == 3)
        #expect(table.rows[0][0] == "**DESK**")
        #expect(table.rows[0][3].contains("[BRIEF.md](file:///Users/demo/01%20JN%20VAULT/Plan%20Notes/BRIEF.md)"))
        #expect(table.rows[1][1] == "[JND-158](https://linear.app/demo/issue/JND-158)")
        #expect(table.rows[1][3].contains("`a | b`"))
        #expect(table.rows[2] == ["**VAULT**", "PAT-42", "blocked", "Waiting for Jake"])
    }

    @Test("Cell links with spaces, encoded or not, resolve to the same kind of file URL as in prose")
    func cellLinks() throws {
        let blocks = MarkdownBlockParser.parse(Self.briefing)
        guard case .table(let table) = blocks[1] else {
            Issue.record("not a table")
            return
        }
        func links(_ cell: String) throws -> [URL] {
            try #require(FeedSelectableLinkRules.inlineAttributedString(cell)).runs.compactMap(\.link)
        }
        #expect(try links(table.rows[0][3]).map(\.path) == ["/Users/demo/01 JN VAULT/Plan Notes/BRIEF.md"])
        #expect(try links(table.rows[1][3]).map(\.path) == ["/Users/demo/Demo Notes/report.html"])
        #expect(try links(table.rows[1][1]).map(\.absoluteString) == ["https://linear.app/demo/issue/JND-158"])
    }

    @Test("Alignment markers, with and without outer pipes or spaces")
    func alignments() throws {
        #expect(try table("|a|b|c|d|\n|:---|:---:|---:|---|").alignments == [.leading, .center, .trailing, .leading])
        let bare = try table("a | b\n--- | ---:\n1 | 2")
        #expect(bare.alignments == [.leading, .trailing])
        #expect(bare.rows == [["1", "2"]])
        #expect(try table("| one |\n|-|\n| 1 |").rows == [["1"]])
        #expect(try table("| a | b |\n|:-:|-:|").rows.isEmpty)
    }

    @Test("Escaped pipes and pipes inside code spans and links never split a cell", arguments: [
        (#"| a \| b | c |"#, ["a | b", "c"]),
        ("| `a | b` | c |", ["`a | b`", "c"]),
        (#"| `a \| b` | c |"#, ["`a | b`", "c"]),
        ("| ``a ` | b`` | c |", ["``a ` | b``", "c"]),
        ("| [x | y](https://example.com/?q=1|2) | c |", ["[x | y](https://example.com/?q=1|2)", "c"]),
        ("| [notes](file:///Users/demo/a (1)/b|c.md) | c |", ["[notes](file:///Users/demo/a (1)/b|c.md)", "c"]),
        // Not spans: an unclosed backtick, an escaped one, and brackets that are not a link.
        ("| it`s | c |", ["it`s", "c"]),
        (#"| \` | \` |"#, [#"\`"#, #"\`"#]),
        ("| [ ] todo | [x] |", ["[ ] todo", "[x]"]),
        ("| [open | c |", ["[open", "c"]),
        (#"| C:\dir | c |"#, [#"C:\dir"#, "c"]),
        ("| café ☕️ | 日本語 |", ["café ☕️", "日本語"]),
        ("|  | c |", ["", "c"]),
    ])
    func cellSplitting(row: String, cells: [String]) throws {
        #expect(MarkdownTableParser.splitRow(row).cells == cells)
        #expect(try table("| h1 | h2 |\n| --- | --- |\n" + row).rows == [cells])
    }

    @Test("Short rows are padded; extra cells are kept in the last column")
    func raggedRows() throws {
        let ragged = try table("| a | b | c |\n|---|---|---|\n| 1 |\n| 1 | 2 | 3 | 4 | 5 |\n| 1 | 2 | 3 | |\nno pipes")
        #expect(ragged.rows == [
            ["1", "", ""],
            ["1", "2", "3 | 4 | 5"],
            ["1", "2", "3"],
            ["no pipes", "", ""],
        ])
    }

    @Test("Pipe text without a matching delimiter row stays a paragraph", arguments: [
        "| a | b |",
        "| a | b |\n| c | d |",
        "| a | b |\n|---|",
        "| a | b |\n|---|---|---|",
        "| a | b |\n|---|--x|",
        "| a | b |\n| : | - |",
        "| a | b |\n\n|---|---|",
        "a\n|---|",
        "cat log | grep x\nthen wait",
    ])
    func notTables(source: String) {
        for block in MarkdownBlockParser.parse(source) {
            guard case .paragraph = block else {
                Issue.record("\(source.debugDescription) gave \(block)")
                return
            }
        }
    }

    @Test("Setext-like lines, code fences and lists keep their meaning")
    func otherBlocksWin() {
        #expect(MarkdownBlockParser.parse("a | b\n---") == [.paragraph("a | b"), .thematicBreak])
        #expect(MarkdownBlockParser.parse("```\n| a | b |\n|---|---|\n```") == [
            .codeBlock(language: "", code: "| a | b |\n|---|---|"),
        ])
        #expect(MarkdownBlockParser.parse("a | b\n- | -") == [
            .paragraph("a | b"),
            .list([MarkdownListItem(marker: .bullet, indentLevel: 0, text: "| -")]),
        ])
    }

    @Test("Any other block ends a table; prose above it stays prose")
    func tableBoundaries() {
        let expected = MarkdownBlock.table(MarkdownTable(alignments: [.leading, .leading], header: ["a", "b"], rows: [["1", "2"]]))
        let source = "| a | b |\n|---|---|\n| 1 | 2 |"
        for (after, block) in [
            ("# Title", MarkdownBlock.heading(level: 1, text: "Title")),
            ("---", .thematicBreak),
            ("> quote", .blockquote([.paragraph("quote")])),
            ("- item", .list([MarkdownListItem(marker: .bullet, indentLevel: 0, text: "item")])),
            ("```\nx\n```", .codeBlock(language: "", code: "x")),
        ] {
            #expect(MarkdownBlockParser.parse("Intro\n" + source + "\n" + after) == [.paragraph("Intro"), expected, block])
        }
        let item = MarkdownBlock.list([MarkdownListItem(marker: .bullet, indentLevel: 0, text: "Results:")])
        let indented = source.replacingOccurrences(of: "\n", with: "\n    ")
        #expect(MarkdownBlockParser.parse("- Results:\n    " + indented) == [item, expected])
        #expect(MarkdownBlockParser.parse("- Results:\n\n    " + indented) == [item, expected])
        #expect(MarkdownBlockParser.parse("> " + source.replacingOccurrences(of: "\n", with: "\n> ")) == [.blockquote([expected])])
    }

    @Test("A streaming table is a paragraph until its delimiter row matches, then grows row by row")
    func streamingTransition() {
        var document = StreamingMarkdownDocument()
        func kind(after text: String) -> String {
            document.update(to: text)
            #expect(document.blocks == MarkdownBlockParser.parse(text))
            switch document.blocks.last {
            case .table(let table): return "table \(table.rows.count)"
            case .paragraph: return "paragraph"
            default: return "other"
            }
        }
        #expect(kind(after: "Now:\n\n| Space | Sta") == "paragraph")
        #expect(kind(after: "Now:\n\n| Space | Status |\n") == "paragraph")
        #expect(kind(after: "Now:\n\n| Space | Status |\n| --- ") == "paragraph")
        #expect(kind(after: "Now:\n\n| Space | Status |\n| --- | ---") == "table 0")
        #expect(kind(after: "Now:\n\n| Space | Status |\n| --- | --- |\n| DE") == "table 1")
        let settledBefore = document.settledBlockCount
        #expect(kind(after: "Now:\n\n| Space | Status |\n| --- | --- |\n| DESK | ok |\n| VAULT") == "table 2")
        #expect(document.settledBlockCount == settledBefore, "an open table is never settled")
        #expect(kind(after: "Now:\n\n| Space | Status |\n| --- | --- |\n| DESK | ok |\n| VAULT | ok |\n\nDone") == "paragraph")
        #expect(document.settledBlockCount == 2, "the blank line settles the table")
    }

    @Test("A table reveals one row at a time")
    func revealPieces() {
        let table = MarkdownTable(alignments: [.leading, .leading], header: ["ab", "c"], rows: [["", ""], ["1234", "5"]])
        #expect(MarkdownBlock.table(table).revealPieceLengths == [3, 1, 5])
    }

    @Test("Padding cannot multiply: columns and cells are limited, and no row is lost")
    func tableLimits() throws {
        func source(columns: Int, rows: Int) -> String {
            String(repeating: "|h", count: columns) + "|\n" + String(repeating: "|-", count: columns) + "|\n"
                + (0..<rows).map { "|r\($0)" }.joined(separator: "\n")
        }
        #expect(try table(source(columns: 64, rows: 3)).columnCount == 64)
        #expect(MarkdownBlockParser.parse(source(columns: 65, rows: 3)) == [.paragraph(source(columns: 65, rows: 3))])

        let long = source(columns: 40, rows: 5_000)
        let blocks = MarkdownBlockParser.parse(long)
        try #require(blocks.count == 2)
        guard case .table(let table) = blocks[0], case .paragraph(let rest) = blocks[1] else {
            Issue.record("expected a table and its remaining rows")
            return
        }
        #expect(table.rows.count == 99)
        #expect(rest.hasPrefix("|r99\n") && rest.hasSuffix("|r4999"))
        var document = StreamingMarkdownDocument(text: String(long.prefix(900)))
        document.update(to: long)
        #expect(document.blocks == blocks)
    }

    @Test("Splitting a hostile line stays fast")
    func hostileLines() {
        let start = ContinuousClock.now
        for unit in ["[", "`", "[a](", "`` ` ", #"\"#] {
            _ = MarkdownTableParser.splitRow(String(repeating: unit, count: 20_000))
        }
        #expect(ContinuousClock.now - start < .seconds(10))
    }
}

@Suite("Finished message segments (JND-161)")
struct MarkdownFeedSegmentTests {
    @Test("A message without a table has no segments, so it keeps its single text view", arguments: [
        "", "Plain", "Run `a | b` and\n\n---\n\nthen stop", "| a | b |\n| c | d |", "```\n| a | b |\n|---|---|\n```",
    ])
    func noTable(text: String) {
        #expect(MarkdownFeedSegment.segments(of: text) == nil)
    }

    @Test("Every existing fixture without a table takes the fast path")
    func existingDocuments() {
        for text in [StreamingMarkdownDocumentTests.fencesListsQuotes, StreamingMarkdownDocumentTests.unclosedAndTricky] {
            #expect(!MarkdownFeedSegment.mayContainTable(text))
        }
    }

    @Test("Segments keep every block of the message, in order")
    func segmentsCoverTheMessage() throws {
        let quoted = "> Before\n>\n> | a | b |\n> |---|---|\n> | 1 | 2 |\n>\n> After"
        for ending in ["\n", "\r\n", "\r"] {
            let text = (MarkdownTableTests.briefing + "\n\n1. one\n2. two\n| x |\n|---|\n# End\n" + quoted)
                .replacingOccurrences(of: "\n", with: ending)
            let segments = try #require(MarkdownFeedSegment.segments(of: text))
            #expect(blocks(of: segments) == MarkdownBlockParser.parse(text))
            #expect(segments.count == 6)
        }
    }

    @Test("A table at every level of hundreds of quotes stops at the parser's nesting limit")
    func deepQuotes() throws {
        let text = (1...300).map { level in
            let mark = String(repeating: "> ", count: level)
            return "\(mark)| a | b |\n\(mark)|---|---|\n\(mark)"
        }.joined(separator: "\n")
        func depth(_ segments: [MarkdownFeedSegment]) -> Int {
            segments.map { segment -> Int in
                if case .quote(let inner, _) = segment { return 1 + depth(inner) }
                return 0
            }.max() ?? 0
        }
        let segments = try #require(MarkdownFeedSegment.segments(of: text))
        #expect(depth(segments) <= 4)
    }

    private func blocks(of segments: [MarkdownFeedSegment]) -> [MarkdownBlock] {
        segments.flatMap { segment -> [MarkdownBlock] in
            switch segment {
            case .text(let source): return MarkdownBlockParser.parse(source)
            case .table(let table): return [.table(table)]
            case .draft(let draft): return [.draftMessage(draft)]
            case .quote(let inner, _): return [.blockquote(blocks(of: inner))]
            }
        }
    }
}

@Suite("Markdown table geometry (JND-161)")
struct MarkdownTableGeometryTests {
    /// Space, ticket, status and a long prose column, as in the briefing.
    private let columns = [
        MarkdownTableColumnMetrics(ideal: 60, longestWord: 60),
        MarkdownTableColumnMetrics(ideal: 58, longestWord: 58),
        MarkdownTableColumnMetrics(ideal: 64, longestWord: 64),
        MarkdownTableColumnMetrics(ideal: 1_400, longestWord: 90),
    ]
    private let insets = MarkdownTableInsets(horizontal: 10, vertical: 6)

    /// Text 16 pt a line, the last column wrapping by its ideal width.
    private func geometry(_ available: Double?) -> MarkdownTableGeometry {
        MarkdownTableGeometry(columns: columns, rowCount: 3, insets: insets, available: available) { row, column, width in
            row == 0 ? 16 : 16 * (columns[column].ideal / width).rounded(.up)
        }
    }

    @Test("Short columns stay on one line and the prose column takes the rest of the width")
    func proseColumnWraps() {
        for available in [500.0, 723.4, 1_100] {
            let result = geometry(available)
            #expect(Array(result.columnWidths.prefix(3)) == [60, 58, 64])
            #expect(result.contentWidth == available.rounded(.down))
            #expect(!result.scrolls)
        }
    }

    @Test("A small table hugs its content")
    func hugsContent() {
        let result = geometry(4_000)
        #expect(result.columnWidths == columns.map(\.ideal))
        #expect(result.visibleWidth == 1_582 + 80)
        #expect(geometry(nil) == result)
        #expect(geometry(.infinity) == result)
        #expect(geometry(result.visibleWidth) == result, "the drawn width gives the reserved layout back")
    }

    @Test("Too narrow for readable prose: the table keeps its width and scrolls")
    func scrollsWhenNarrow() {
        for available in [0, 40, 330.0] {
            let result = geometry(available)
            #expect(result.scrolls)
            #expect(result.visibleWidth == max(1, available))
            #expect(result.columnWidths == [60, 58, 64, MarkdownTableGeometry.scrollingColumnMaximum])
        }
    }

    @Test("At every width, columns fit the visible width or scroll, and rows hold their tallest cell")
    func everyWidth() {
        for available in stride(from: 1.0, through: 1_800, by: 0.5) {
            let result = geometry(available)
            #expect(result.visibleWidth <= max(1, available))
            #expect(result.columnWidths.allSatisfy { $0 >= 1 && $0 == $0.rounded() })
            #expect(result.rowHeights[1] == 16 * (1_400 / result.columnWidths[3]).rounded(.up))
            #expect(result.rowOrigins.last! + result.rowHeights.last! + 12 == result.height)
            #expect(result.columnOrigins.last! + result.columnWidths.last! + 10 == result.contentWidth)
            if !result.scrolls { #expect(geometry(result.visibleWidth) == result) }
        }
    }

    @Test("A small table mounts every row; a large one mounts those near the visible part")
    func mountedRows() {
        func table(rows: Int) -> MarkdownTableGeometry {
            // Every row is 20 pt tall: 8 of text and 12 of insets.
            MarkdownTableGeometry(columns: columns, rowCount: rows, insets: insets, available: 900) { _, _, _ in 8 }
        }
        #expect(table(rows: 50).mountedRows(visible: (top: 5_000, bottom: 5_100)) == 0..<50)
        let large = table(rows: 1_000)
        #expect(large.mountedRows(visible: nil) == 0..<1_000)
        #expect(large.mountedRows(visible: (top: -50, bottom: 350)) == 0..<28)
        #expect(large.mountedRows(visible: (top: 10_000, bottom: 10_400)) == 489..<531)
        #expect(large.mountedRows(visible: (top: 19_900, bottom: 20_300)) == 984..<1_000)
        #expect(large.mountedRows(visible: (top: 30_000, bottom: 30_400)).isEmpty)
        #expect(large.mountedRows(visible: (top: -9_000, bottom: -8_600)).isEmpty)
        // Whatever is visible is mounted.
        for top in stride(from: 0.0, through: 19_600, by: 7) {
            let rows = large.mountedRows(visible: (top: top, bottom: top + 400))
            #expect(rows.contains(Int(top / 20)) && rows.contains(min(999, Int((top + 400) / 20))))
        }
    }

    @Test("Wide columns share the room; a long path may break instead of forcing a scroll")
    func sharing() {
        let two = [MarkdownTableColumnMetrics(ideal: 900, longestWord: 50), MarkdownTableColumnMetrics(ideal: 700, longestWord: 700)]
        #expect(MarkdownTableGeometry.columnWidths(two, available: 601) == [301, 300])
        #expect(MarkdownTableGeometry.columnWidths(two, available: 360) == [140, 220])
        #expect(MarkdownTableGeometry.columnWidths(two, available: 359) == [260, 260])
    }

    @Test("The longest words of a cell")
    func longestWords() {
        let text = "a bbb cc\ndddd eeeee"
        let words = MarkdownTableWords.longest(in: text, count: 2).map { (text as NSString).substring(with: $0) }
        #expect(words == ["eeeee", "dddd"])
        #expect(MarkdownTableWords.longest(in: "").isEmpty)
    }
}
