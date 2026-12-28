import CoreGraphics
import Foundation
import Testing
@testable import DeskCore

/// Table forms real agents and reports use beyond plain GFM (JND-186): `<br>` in cells, blank lines
/// between rows, and tables drawn with box characters.
@Suite("Markdown table forms (JND-186)")
struct MarkdownTableFormsTests {
    private func table(_ source: String, sourceLocation: SourceLocation = #_sourceLocation) throws -> MarkdownTable {
        let blocks = MarkdownBlockParser.parse(source)
        guard blocks.count == 1, case .table(let table) = blocks[0] else {
            Issue.record("expected one table, got \(blocks)", sourceLocation: sourceLocation)
            throw CancellationError()
        }
        return table
    }

    /// Every chunking of `text` must give the blocks a full parse gives.
    private func expectStreamingMatches(_ text: String, sourceLocation: SourceLocation = #_sourceLocation) {
        for size in [1, 3, 7] {
            var document = StreamingMarkdownDocument()
            for prefix in StreamingMarkdownDocumentTests.scalarPrefixes(of: text, size: size) {
                document.update(to: prefix)
                guard document.blocks == MarkdownBlockParser.parse(prefix) else {
                    Issue.record("chunks of \(size) differ after \(prefix.suffix(40).debugDescription)", sourceLocation: sourceLocation)
                    return
                }
            }
        }
    }

    // MARK: - Line breaks

    @Test("<br> in a cell is a line break, in every spelling", arguments: [
        ("| a<br>b | c |", ["a\nb", "c"]),
        ("| a<br/>b | c<br />d |", ["a\nb", "c\nd"]),
        ("| a <BR> b | c |", ["a\nb", "c"]),
        ("| a<br><br>b | c |", ["a\n\nb", "c"]),
        ("| <br>a<br> | <br/> |", ["a", ""]),
        ("| **a<br>b** | c |", ["**a\nb**", "c"]),
        // Not breaks: code, an escaped tag, and other tags.
        ("| `a<br>b` | c |", ["`a<br>b`", "c"]),
        (#"| a\<br>b | c |"#, [#"a\<br>b"#, "c"]),
        ("| a<brx>b | <b>c</b> |", ["a<brx>b", "<b>c</b>"]),
        ("| a<br | c |", ["a<br", "c"]),
    ])
    func lineBreaks(row: String, cells: [String]) throws {
        #expect(try table("| h1 | h2 |\n| --- | --- |\n" + row).rows == [cells])
    }

    @Test("A line break survives inline styling, so the cell view shows two lines")
    func lineBreakIsShown() throws {
        let cell = try table("| h |\n|---|\n| **Go.** Now<br>Then [docs](https://example.com) |").rows[0][0]
        let styled = try #require(FeedSelectableLinkRules.inlineAttributedString(cell))
        #expect(String(styled.characters) == "Go. Now\nThen docs")
    }

    // MARK: - Blank lines between rows

    private let looseRows: [[String]] = [["1", "2"], ["3", "4"], ["5", "6"]]

    @Test("One blank line between rows does not end the table")
    func looseTable() throws {
        #expect(try table("| a | b |\n|---|---|\n\n| 1 | 2 |\n\n| 3 | 4 |\n| 5 | 6 |").rows == looseRows)
        #expect(try table("| a | b |\n|---|---|\n| 1 | 2 |\n  \n| 3 | 4 |\n\n| 5 | 6 |").rows == looseRows)
    }

    @Test("Prose, two blank lines, another shape or a new header still end it", arguments: [
        ("Done.", MarkdownBlock.paragraph("Done.")),
        ("\n| 3 | 4 |\nx", .paragraph("| 3 | 4 |\nx")),
        ("| 3 |\nx", .paragraph("| 3 |\nx")),
        ("3 | 4\nx", .paragraph("3 | 4\nx")),
        ("| c | d |\n|---|---|", .table(MarkdownTable(alignments: [.leading, .leading], header: ["c", "d"], rows: []))),
        ("```\n| 3 | 4 |\n```", .codeBlock(language: "", code: "| 3 | 4 |")),
    ])
    func looseTableEnds(after: String, block: MarkdownBlock) {
        let first = MarkdownBlock.table(MarkdownTable(alignments: [.leading, .leading], header: ["a", "b"], rows: [["1", "2"]]))
        let text = "| a | b |\n|---|---|\n| 1 | 2 |\n\n" + after
        #expect(MarkdownBlockParser.parse(text) == [first, block])
        expectStreamingMatches(text + "\n\nEnd")
    }

    // MARK: - Drawn tables

    static let boxed = """
    ┌───────┬──────────────┐
    │ Space │ Status       │
    ├───────┼──────────────┤
    │ DESK  │ Working on   │
    │       │ tables       │
    ├───────┼──────────────┤
    │ FLEET │ Review       │
    ├───────┼──────────────┤
    │ VAULT │ Blocked      │
    └───────┴──────────────┘
    """

    @Test("A box-drawn table is a table, with its wrapped rows put together")
    func boxTable() throws {
        let expected = MarkdownTable(
            alignments: [.leading, .leading],
            header: ["Space", "Status"],
            rows: [["DESK", "Working on tables"], ["FLEET", "Review"], ["VAULT", "Blocked"]]
        )
        #expect(try table(Self.boxed) == expected)
        let blocks = MarkdownBlockParser.parse("Now:\n" + Self.boxed + "\nNext.")
        #expect(blocks == [.paragraph("Now:"), .table(expected), .paragraph("Next.")])
    }

    @Test("Heavy, double, rounded and ASCII frames, one line per row", arguments: [
        "┏━━━┳━━━┓\n┃ a ┃ b ┃\n┡━━━╇━━━┩\n│ 1 │ 2 │\n│ 3 │   │\n└───┴───┘",
        "╔═══╦═══╗\n║ a ║ b ║\n╠═══╬═══╣\n║ 1 ║ 2 ║\n║ 3 ║   ║\n╚═══╩═══╝",
        "╭───┬───╮\n│ a │ b │\n├───┼───┤\n│ 1 │ 2 │\n│ 3 │   │\n╰───┴───╯",
        "+---+---+\n| a | b |\n+===+===+\n| 1 | 2 |\n| 3 |   |\n+---+---+",
        "  +---+---+\n  | a | b |\n  +---+---+\n  | 1 | 2 |\n  +---+---+\n  | 3 |   |\n  +---+---+",
    ])
    func frames(source: String) throws {
        let table = try table(source)
        #expect(table.header == ["a", "b"])
        #expect(table.rows == [["1", "2"], ["3", ""]])
    }

    @Test("A total under its own separator stays a row of its own")
    func totalRow() throws {
        let source = "┌───┬───┐\n│ a │ b │\n├───┼───┤\n│ x │ 1 │\n│ y │ 2 │\n├───┼───┤\n│ z │ 3 │\n└───┴───┘"
        #expect(try table(source).rows == [["x", "1"], ["y", "2"], ["z", "3"]])
    }

    /// A box-drawn table of two or more columns; every group is a list of `;` separated lines.
    private func drawn(_ groups: [[String]], widths: [Int]) -> String {
        func rule(_ left: String, _ middle: String, _ right: String) -> String {
            left + widths.map { String(repeating: "─", count: $0 + 2) }.joined(separator: middle) + right
        }
        func line(_ cells: String) -> String {
            let padded = zip(cells.components(separatedBy: ";"), widths).map { cell, width in
                " " + cell.padding(toLength: width, withPad: " ", startingAt: 0) + " "
            }
            return "│" + padded.joined(separator: "│") + "│"
        }
        let separator = "\n" + rule("├", "┼", "┤") + "\n"
        let header = line(widths.map { _ in "h" }.joined(separator: ";"))
        let body = groups.map { $0.map(line).joined(separator: "\n") }.joined(separator: separator)
        return rule("┌", "┬", "┐") + "\n" + header + separator + body + "\n" + rule("└", "┴", "┘")
    }

    @Test("Rows are only put together when one is plainly the rest of the other")
    func separateRows() throws {
        // An empty cell in a list with a total, and lists of several rows between separators.
        let cash = ["Cash;$1,000;OK", "Payroll;$5,000;"]
        let rows = [["Cash", "$1,000", "OK"], ["Payroll", "$5,000", ""]]
        #expect(try table(drawn([cash, ["Total;$6,000;"]], widths: [7, 6, 2])).rows == rows + [["Total", "$6,000", ""]])
        #expect(try table(drawn([cash, cash, ["Total;$12,000;"]], widths: [7, 7, 2])).rows
            == rows + rows + [["Total", "$12,000", ""]])
        // A group name written once: neither the next amount nor the next short name is wrapped text.
        #expect(try table(drawn([["Q1;a;1", ";b;2"], ["Q2;long name;3"]], widths: [2, 9, 1])).rows
            == [["Q1", "a", "1"], ["", "b", "2"], ["Q2", "long name", "3"]])
        // Really wrapped, also with the first column centred beside a taller cell.
        let wrapped = [[";Working on the;", "DESK;tables this;7", ";afternoon;"], ["VAULT;Blocked;1"], ["FLEET;Review;2"]]
        #expect(try table(drawn(wrapped, widths: [5, 14, 1])).rows
            == [["DESK", "Working on the tables this afternoon", "7"], ["VAULT", "Blocked", "1"], ["FLEET", "Review", "2"]])
    }

    @Test("A pipe inside a drawn cell is text, and two grids stay two tables")
    func barsAndGrids() throws {
        #expect(try table(drawn([["ls | wc;1"]], widths: [7, 1])).rows == [["ls | wc", "1"]])
        let two = "+---+---+\n| a | b |\n+---+---+\n| 1 | 2 |\n+---+---+\n"
        let three = "+---+---+---+\n| c | d | e |\n+---+---+---+\n| 3 | 4 | 5 |\n+---+---+---+\n"
        func headers(_ source: String) -> [[String]] {
            MarkdownBlockParser.parse(source).map { if case .table(let table) = $0 { table.header } else { [] } }
        }
        #expect(headers(two + three) == [["a", "b"], ["c", "d", "e"]])
        #expect(headers(two + two) == [["a", "b"], ["a", "b"]])
        // A grid without its last border does not take the frame of the box table under it.
        #expect(headers(String(two.dropLast(10)) + drawn([["1;2"]], widths: [1, 1])) == [["a", "b"], ["h", "h"]])
        expectStreamingMatches(two + three + "\n" + two + two + "\nEnd.")
    }

    @Test("Panels, diagrams, unfinished frames and fenced drawings are not tables", arguments: [
        "╭──────────╮\n│ Reviewed │\n├──────────┤\n│ Fine     │\n╰──────────╯",
        "┌───┐ ┌───┐\n│ A │ │ B │\n├───┤ ├───┤\n│ C │ │ D │\n└───┘ └───┘",
        "┌───┬───┐\n│ a │ b │\n└───┴───┘",
        "┌───┬───┐\n│ a │ b │\n├───┤\n│ 1 │ 2 │",
        "│ a │ b │\n├───┼───┤\n│ 1 │ 2 │",
        "+---+\n| a |\n+---+",
        "+-- src\n| +-- a\n+-- b",
    ])
    func notDrawnTables(source: String) {
        #expect(!MarkdownBlockParser.parse(source).contains { if case .table = $0 { true } else { false } })
        #expect(MarkdownBlockParser.parse("```\n\(Self.boxed)\n```") == [.codeBlock(language: "", code: Self.boxed)])
    }

    @Test("Drawn and loose tables stream to the same blocks as a full parse, and settle")
    func streaming() {
        let loose = "| a | b |\n|---|---|\n\n| 1 | 2 |\n\n| 3 | 4<br>5 |\n\n| c | d |\n|---|---|\n| 6 | 7 |\n\n"
        let grid = "+---+---+\n| a | b |\n+---+---+\n| 1 | 2 |\n+---+---+\n"
        let text = "Intro\n\n" + Self.boxed + "\n\n" + loose + grid + "\n> " + Self.boxed.replacingOccurrences(of: "\n", with: "\n> ") + "\n\nEnd.\n\nMore"
        expectStreamingMatches(text)
        expectStreamingMatches(text.replacingOccurrences(of: "\n", with: "\r\n"))
        var document = StreamingMarkdownDocument(text: text)
        document.update(to: text + " text")
        #expect(document.settledBlockCount == MarkdownBlockParser.parse(text).count - 1)
    }

    @Test("The finished message is split at drawn tables too, and prose with a stray dash is not")
    func segments() throws {
        let segments = try #require(MarkdownFeedSegment.segments(of: "Now:\n\n" + Self.boxed + "\n\nNext."))
        #expect(segments.count == 3)
        #expect(MarkdownFeedSegment.segments(of: "Costs 5 +- 2, tree:\n├ a\n└ b") == nil)
    }

    @Test("A long drawn table keeps the cell limit and loses no row")
    func boxLimit() throws {
        let rows = (1...5_000).map { "│ \($0) │ x │" }.joined(separator: "\n")
        let blocks = MarkdownBlockParser.parse("┌──┬──┐\n│ a │ b │\n├──┼──┤\n" + rows)
        guard blocks.count == 2, case .table(let table) = blocks[0], case .paragraph(let rest) = blocks[1] else {
            Issue.record("expected a table and its remaining rows")
            return
        }
        #expect(table.rows.count == 1_999)
        #expect(rest.hasPrefix("│ 2000 │"))
    }

    // MARK: - Previews

    @Test("A preview shows a table's cells without its markup")
    func previewText() {
        let text = "Pick one:\n\n| Option | Cost |\n|---|---:|\n| A<br>small | 1 |\n| B | |"
        #expect(MarkdownFeedSegment.previewText(of: text) == "Pick one:\nOption · Cost\nA small · 1\nB")
        #expect(MarkdownFeedSegment.previewText(of: "a | b\n\nplain ") == "a | b\n\nplain ")
    }
}

@Suite("Table PNG card (JND-186)")
struct MarkdownTableCardTests {
    private func columns(_ count: Int, ideal: Double) -> [MarkdownTableColumnMetrics] {
        Array(repeating: MarkdownTableColumnMetrics(ideal: ideal, longestWord: min(ideal, 60)), count: count)
    }

    private func card(_ columns: [MarkdownTableColumnMetrics], rows: Int, scale: Double = 2, line: Double = 16) throws -> MarkdownTableCard {
        try MarkdownTableCard(columns: columns, rowCount: rows, preferredScale: scale) { _, column, width in
            line * (columns[column].ideal / width).rounded(.up)
        }
    }

    @Test("The card holds the full table and its margins, wider than any phone when it must be")
    func fullSize() throws {
        let small = try card(columns(2, ideal: 50), rows: 3)
        #expect(small.size == CGSize(width: 100 + 4 * 14 + 56, height: 3 * (16 + 18) + 56))
        #expect(small.pixelWidth == Int(small.size.width) * 2)

        let wide = try card(columns(12, ideal: 600), rows: 3)
        #expect(wide.geometry.scrolls, "no window shows it whole")
        #expect(wide.geometry.contentWidth == 12 * (260 + 28))
        #expect(Double(wide.size.width) == wide.geometry.contentWidth + 56)
        #expect(wide.size.width > 1_100)
    }

    @Test("A table that needs more room gets the wider layout before it keeps its full width")
    func layoutWidths() throws {
        #expect(try card(columns(3, ideal: 600), rows: 2).geometry.contentWidth == 760)
        #expect(try card(columns(6, ideal: 600), rows: 2).geometry.contentWidth == 1_100)
    }

    @Test("Too many rows or pixels are refused; a scale of 3 falls to 2 first")
    func limits() throws {
        #expect(MarkdownTableCard.mayFit(rowCount: 500))
        #expect(!MarkdownTableCard.mayFit(rowCount: 501))
        var measured = false
        #expect(throws: MarkdownTableImageError.tooLarge) {
            try MarkdownTableCard(columns: columns(2, ideal: 50), rowCount: 2_000, preferredScale: 2) { _, _, _ in
                measured = true
                return 16
            }
        }
        #expect(!measured, "refused before any cell is measured")
        #expect(throws: MarkdownTableImageError.tooLarge) { try card(columns(4, ideal: 900), rows: 400, line: 60) }
        #expect(throws: MarkdownTableImageError.tooLarge) { try card(columns(64, ideal: 900), rows: 60, line: 60) }

        #expect(try card(columns(2, ideal: 50), rows: 3, scale: 3).scale == 3)
        #expect(try card(columns(2, ideal: 50), rows: 300, scale: 3).scale == 2)
    }

    @Test("Every pixel is opaque, whatever was there before, and cells land inside the table")
    func drawing() throws {
        let card = try card(columns(3, ideal: 40), rows: 4)
        let context = try #require(CGContext(
            data: nil, width: card.pixelWidth, height: card.pixelHeight, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.translateBy(x: 0, y: CGFloat(card.pixelHeight))
        context.scaleBy(x: card.scale, y: -card.scale)
        var frames: [CGRect] = []
        card.draw(in: context) { _, _, frame in frames.append(frame) }

        #expect(frames.count == 12)
        let table = CGRect(origin: .zero, size: card.size).insetBy(dx: MarkdownTableCard.margin, dy: MarkdownTableCard.margin)
        #expect(frames.allSatisfy { table.contains($0) })
        for (index, frame) in frames.enumerated() {
            #expect(!frames[(index + 1)...].contains { $0.intersects(frame) })
        }

        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        func pixel(_ x: Double, _ y: Double) -> [UInt8] {
            let offset = Int(y * card.scale) * context.bytesPerRow + Int(x * card.scale) * 4
            return (0..<4).map { bytes[offset + $0] }
        }
        for y in 0..<card.pixelHeight {
            for x in 0..<card.pixelWidth where bytes[y * context.bytesPerRow + x * 4 + 3] != 255 {
                Issue.record("clear pixel at \(x), \(y)")
                return
            }
        }
        // Row 0 is the header, row 2 the first tinted one, and a divider stands between two columns.
        let header = pixel(table.minX + 5, table.minY + 12)
        let body = pixel(table.minX + 5, table.minY + 34 + 12)
        let tinted = pixel(table.minX + 5, table.minY + 68 + 12)
        let divider = pixel(table.minX + card.geometry.columnDividers[0] + 0.5, table.minY + 34 + 12)
        #expect(body == [255, 255, 255, 255])
        #expect(Set([header, body, tinted, divider]).count == 4)
    }

    @Test("A table that is one empty row still draws")
    func emptyTable() throws {
        let card = try MarkdownTableCard(columns: columns(1, ideal: 0), rowCount: 1, preferredScale: 2) { _, _, _ in 0 }
        let context = try #require(CGContext(
            data: nil, width: card.pixelWidth, height: card.pixelHeight, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        var cells = 0
        card.draw(in: context) { _, _, _ in cells += 1 }
        #expect(cells == 1)
    }

    @Test("Dividers sit midway between two columns' text; every other body row is tinted")
    func decorations() throws {
        let geometry = try card(columns(3, ideal: 40), rows: 5).geometry
        #expect(geometry.columnDividers == [68, 136])
        #expect((0..<5).map(MarkdownTableGeometry.isTinted) == [false, false, true, false, true])
    }

    @Test("The export file is a private, timestamped PNG")
    func exportFile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("desk-table-\(UUID().uuidString)")
        defer { DeskArtifactExporter.cleanupAll(rootDirectory: root) }
        let url = try DeskArtifactExporter.exportTableImage(
            Data([1, 2, 3]),
            now: Date(timeIntervalSince1970: 1_798_470_309),
            timeZone: TimeZone(identifier: "UTC")!,
            rootDirectory: root
        )
        #expect(url.lastPathComponent == "Desk-Table-20261228-150509.png")
        #expect(try Data(contentsOf: url) == Data([1, 2, 3]))
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }
}

@Suite("Privacy of card content (JND-186)")
@MainActor
struct CardPrivacyTests {
    typealias F = DeskChromeStateTests

    @Test("A card from a private Space is private, whatever its own flag says")
    func spaceDecides() {
        let store = F.makeStore()
        store.setPairedForTesting(true)
        store.handleSnapshotEvent(.snapshot(F.snapshot([
            F.space("athena", number: 0, isAthena: true, feed: F.feed("athena")),
            F.space("alpha", number: 1, feed: F.feed("alpha")),
            F.space("vault", number: 2, feed: F.feed("vault"), local: true),
        ])))
        func isPrivateArtifact(_ spaceKey: String, local: Bool = false, contentLocal: Bool? = nil) -> Bool {
            store.isPrivate(
                ArtifactPreview(
                    id: "a", spaceKey: spaceKey, kind: .markdown, title: "a", relativePath: "a.md",
                    sizeBytes: 1, updatedAt: 1, local: local
                ),
                content: ArtifactContentResponse(
                    ok: true, id: "a", kind: .markdown, title: "a", local: contentLocal, content: "", dataUrl: nil, error: nil
                )
            )
        }
        // A Space that is not known here counts as private.
        for (key, isPrivate) in [("alpha", false), ("vault", true), ("gone", true)] {
            #expect(store.isPrivate(F.decision("d", spaceKey: key)) == isPrivate)
            #expect(store.isPrivate(F.permission("p", spaceKey: key)) == isPrivate)
            #expect(store.isPrivate(ReviewQueueItem(id: "r", title: "Review", spaceId: key)) == isPrivate)
            #expect(store.isPrivate(ReviewQueueItem(id: "r", title: "Review", spaceId: "w-\(key)")) == isPrivate)
            #expect(isPrivateArtifact(key) == isPrivate)
        }
        #expect(isPrivateArtifact("alpha", local: true))
        #expect(isPrivateArtifact("alpha", contentLocal: true))
        #expect(!isPrivateArtifact("alpha", contentLocal: false))
        #expect(!store.isPrivate(ReviewQueueItem(id: "r", title: "A task of no Space")))
        #expect(!store.isPrivate(ReviewQueueItem(id: "r", title: "Review", spaceLabel: "Alpha")))
        #expect(store.isPrivate(ReviewQueueItem(id: "r", title: "Review", spaceLabel: "Vault")))
        #expect(store.isPrivate(ReviewQueueItem(id: "r", title: "Review", spaceId: "gone", spaceLabel: "Alpha")))
        #expect(store.isPrivate(ReviewQueueItem(id: "r", title: "Review", local: true)))
    }
}
