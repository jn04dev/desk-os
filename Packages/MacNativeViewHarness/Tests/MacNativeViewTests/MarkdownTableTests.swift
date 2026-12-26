import AppKit
import DeskCore
@testable import MacNativeViews
import SwiftUI
import XCTest

/// Messages with a Markdown table (JND-161): the real finished-message view hosted in a window, with every
/// cell a native text view that must fit its row, keep clear of its neighbours and route links as prose does.
@MainActor
final class MarkdownTableTests: XCTestCase {
    static let table = """
    | Space | Ticket | Status | What It Is Doing |
    | :--- | :---: | ---: | :--- |
    | **DESK** | JND-161 | `working` | Turning pipe tables into real tables; brief in [vault plan](file:///Users/demo/01%20JN%20VAULT/Plan%20Notes/plan.md) and [html review](file:///Users/demo/Demo Notes/review.html). |
    | **FLEET** | [docs](https://example.com/docs) | review | Token popover shipped as PR #37. This cell is long enough to wrap over several lines at any realistic Feed width, so its row must grow with it and the rows below must move down, however often the rail opens and closes or the window changes size while somebody reads it. |
    | **VAULT** | PAT-42 | blocked | [script link](javascript:alert) must stay dead |
    """
    static let message = "## 1. Working Right Now\n\nWhat every Space is doing.\n\n" + table + "\n\nNext: ship it."
    /// Two prose segments, then a header and three rows of four cells.
    static let viewCount = 2 + 16

    // MARK: - Layout

    func testTableMessagesReflowWithoutClippingOrOverlapAcrossRailAndWindowChanges() {
        let rail = RailState()
        let hosted = HostedWindow(
            TableFeedView(messages: [Self.message, "A plain reply between two tables.", Self.message], rail: rail),
            size: NSSize(width: 1200, height: 2400)
        )
        defer { hosted.close() }

        let open = checkLayout("rail open", hosted)
        rail.reservesLane = false
        MacHarness.settle(hosted.host)
        let closed = checkLayout("rail closed", hosted)
        XCTAssertGreaterThan(closed.proseWidth, open.proseWidth + 250, "closing the rail must widen the prose column")
        XCTAssertLessThan(closed.height, open.height, "a wider prose column needs fewer lines")
        rail.reservesLane = true
        MacHarness.settle(hosted.host)
        XCTAssertEqual(checkLayout("rail reopened", hosted).height, open.height, accuracy: 0.5)

        for width in [CGFloat(1500), 1013.5, 900, 760, 640] {
            hosted.resize(to: NSSize(width: width, height: 2400))
            checkLayout("window \(width)", hosted)
        }
    }

    /// Too narrow for the columns: the table scrolls inside the message instead of leaving it.
    func testNarrowTableScrollsInsideItsMessage() throws {
        let rail = RailState()
        rail.reservesLane = false
        let hosted = HostedWindow(TableFeedView(messages: [Self.message], rail: rail), size: NSSize(width: 400, height: 1600))
        defer { hosted.close() }
        checkLayout("narrow", hosted)

        let last = try cell("What It Is Doing", in: hosted)
        let scroll = try XCTUnwrap(last.enclosingScrollView, "a narrow table needs its own scroll view")
        XCTAssertLessThan(scroll.frame.width, 400)
        XCTAssertGreaterThan(scroll.documentView?.frame.width ?? 0, scroll.frame.width)
        XCTAssertEqual(scroll.documentView?.frame.height ?? 0, scroll.frame.height, accuracy: 0.5, "it only scrolls sideways")

        hosted.resize(to: NSSize(width: 900, height: 1600))
        let wide = try cell("What It Is Doing", in: hosted)
        XCTAssertTrue(wide.enclosingScrollView === hosted.textViews.first?.enclosingScrollView, "a table that fits only sits in the Feed's scroll view")
    }

    func testCompactColumnsStayOnOneLineBesideWrappingProse() throws {
        let hosted = Self.host(Self.message, width: 700)
        defer { hosted.close() }
        func lines(_ text: String) throws -> Int {
            let view = try cell(text, in: hosted)
            let layout = try XCTUnwrap(view.layoutManager)
            var count = 0
            layout.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layout.numberOfGlyphs)) { _, _, _, _, _ in count += 1 }
            return count
        }
        for text in ["Space", "DESK", "JND-161", "working", "blocked", "PAT-42"] {
            XCTAssertEqual(try lines(text), 1, "\(text) must not wrap")
        }
        XCTAssertGreaterThan(try lines("Token popover"), 1)
    }

    /// A reply that streams keeps its table view; new rows never clip or overlap what follows.
    func testGrowingTableKeepsItsCellsAndLayout() throws {
        let state = GrowingTable(table: try Self.parse(Self.table, rows: 1))
        let hosted = HostedWindow(GrowingTableView(state: state), size: NSSize(width: 700, height: 900))
        defer { hosted.close() }
        XCTAssertEqual(hosted.textViews.count, 8 + 1)
        let desk = try cell("DESK", in: hosted)

        for rows in 2...3 {
            state.table = try Self.parse(Self.table, rows: rows)
            state.visibleRows = rows
            MacHarness.settle(hosted.host)
            XCTAssertEqual(hosted.textViews.count, 4 * (rows + 1) + 1)
            XCTAssertTrue(try cell("DESK", in: hosted) === desk, "a finished row keeps its text view while the table grows")
            checkCells("\(rows) rows", hosted.textViews)
        }
        let hidden = try cell("PAT-42", in: hosted)
        let code = MacHarness.windowPoint(ofCharacterAt: 2, in: hidden)
        XCTAssertFalse(hosted.host.hitTest(code) === hidden, "a row still hidden must not take clicks")
        let reserved = MacHarness.windowFrame(of: try cell("After the table", in: hosted))
        state.visibleRows = nil
        MacHarness.settle(hosted.host)
        XCTAssertEqual(MacHarness.windowFrame(of: try cell("After the table", in: hosted)), reserved, "revealing a row moves nothing")
        XCTAssertTrue(hosted.host.hitTest(code) === hidden, "a revealed row takes clicks")
    }

    /// A Markdown document in the preview pane can hold a table far longer than any message's. Only the rows
    /// near the visible part may exist, and scrolling must bring in the others in the same places.
    func testLongTableMountsOnlyTheRowsNearTheVisiblePart() throws {
        let rows = (1...900).map { "| row \($0). | JND-\($0) | ok | Some text for row \($0) that says a little |" }
        let source = "| a | b | c | d |\n|---|---|---|---|\n" + rows.joined(separator: "\n")
        let start = Date()
        let hosted = HostedWindow(
            ScrollView { MacFinishedMarkdownView(text: source, isLocal: false).padding(20) },
            size: NSSize(width: 900, height: 800)
        )
        defer { hosted.close() }
        let seconds = Date().timeIntervalSince(start)
        print("[native-view harness] 3,604-cell table: \(hosted.textViews.count) cells mounted in \(seconds)s")
        XCTAssertLessThan(seconds, 5)
        let scroll = try XCTUnwrap(hosted.textViews.first?.enclosingScrollView)
        let height = try XCTUnwrap(scroll.documentView).frame.height

        for (offset, row) in [(CGFloat(0), "row 1."), (height / 2, nil), (height - 800, "row 900."), (0, "row 1.")] {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: offset))
            scroll.reflectScrolledClipView(scroll.contentView)
            MacHarness.settle(hosted.host)
            let views = hosted.textViews
            XCTAssertLessThan(views.count, 300, "[\(offset)] too many cells mounted")
            let shown = views.filter { !$0.visibleRect.isEmpty }.map { MacHarness.windowFrame(of: $0) }
            XCTAssertLessThan(shown.map(\.minY).min() ?? .infinity, 70, "[\(offset)] rows missing at one edge")
            XCTAssertGreaterThan(shown.map(\.maxY).max() ?? 0, 730, "[\(offset)] rows missing at the other edge")
            if let row { XCTAssertFalse(try cell(row, in: hosted).visibleRect.isEmpty, "\(row) must show") }
            XCTAssertEqual(scroll.documentView?.frame.height ?? 0, height, accuracy: 0.5, "scrolling never changes the height")
            checkCells("offset \(offset)", views)
        }
    }

    // MARK: - Interaction

    func testCellLinksOpenInDeskAndOtherSchemesAreDropped() throws {
        DeskMacClipboard.reset()
        let recorder = LinkRecorder()
        let hosted = Self.host(Self.message, width: 900, recorder: recorder)
        defer { hosted.close() }
        for label in ["vault plan", "html review", "docs", "script link"] {
            let expected = try XCTUnwrap(FeedFixtures.expectedLinks.first { $0.label == label })
            let view = try cell(label, in: hosted)
            let link = try XCTUnwrap(FeedFixtures.links(in: view.attributedString())[label], "\(label) is not a link")
            FeedFixtures.assertLink(link.value, matches: expected)
            let before = recorder.urls.count
            let point = MacHarness.windowPoint(ofCharacterAt: link.range.location + link.range.length / 2, in: view)
            XCTAssertTrue(hosted.host.hitTest(point) === view, "\(label) must receive its own clicks")
            MacHarness.click(view, at: point)
            XCTAssertEqual(recorder.urls.count, before + (expected.routable ? 1 : 0), label)
            if expected.routable, let opened = recorder.urls.last { FeedFixtures.assertLink(opened, matches: expected) }
        }
        XCTAssertEqual(DeskMacClipboard.copies, [], "a link click must never auto-copy")
    }

    func testCellTextSelectsCopiesWithItsPrivacyAndOpensReferenceCodes() throws {
        for isLocal in [true, false] {
            DeskMacClipboard.reset()
            FeedFinishedTextStore.shared.removeAll()
            var codes: [String] = []
            let hosted = Self.host(Self.table, width: 900, isLocal: isLocal) { codes.append($0) }
            defer { hosted.close() }

            let prose = try cell("Token popover", in: hosted)
            let word = (prose.string as NSString).range(of: "popover shipped")
            MacHarness.drag(
                prose,
                from: MacHarness.windowPoint(ofCharacterAt: word.location, in: prose, edge: .leading),
                to: MacHarness.windowPoint(ofCharacterAt: NSMaxRange(word) - 1, in: prose, edge: .trailing)
            )
            XCTAssertEqual(DeskMacClipboard.copies, [DeskMacClipboard.Copy(text: "popover shipped", isLocal: isLocal)])

            let code = try cell("JND-161", in: hosted)
            MacHarness.click(code, at: MacHarness.windowPoint(ofCharacterAt: 3, in: code))
            XCTAssertEqual(codes, ["JND-161"])
            XCTAssertEqual(FeedFinishedTextStore.shared.stats.count, 0, "cells stay out of the shared store")
        }
    }

    func testCellsFollowTheirColumnAlignmentAndInlineStyle() throws {
        let hosted = Self.host(Self.table, width: 900)
        defer { hosted.close() }
        func alignment(_ text: String) throws -> NSTextAlignment? {
            (try cell(text, in: hosted).attributedString().attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.alignment
        }
        XCTAssertEqual(try alignment("Space"), .natural)
        XCTAssertEqual(try alignment("PAT-42"), .center)
        XCTAssertEqual(try alignment("blocked"), .right)
        let bold = try cell("DESK", in: hosted).attributedString().attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        XCTAssertTrue(bold?.fontDescriptor.symbolicTraits.contains(.bold) == true)
        let code = try cell("working", in: hosted).attributedString().attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        XCTAssertTrue(code?.fontDescriptor.symbolicTraits.contains(.monoSpace) == true)
    }

    func testMessagesWithoutATableKeepOneTextView() {
        for text in FeedFixtures.messages + [FeedFixtures.linkMessage, "| not | a table |"] {
            let hosted = Self.host(text, width: 700)
            XCTAssertEqual(hosted.textViews.count, 1)
            hosted.close()
        }
    }

    func testQuotedTableIsATable() {
        let hosted = Self.host("> Look:\n>\n> | a | b |\n> |---|---|\n> | 1 | 2 |", width: 700)
        defer { hosted.close() }
        XCTAssertEqual(hosted.textViews.map(\.string), ["Look:", "a", "b", "1", "2"])
        checkCells("quoted", hosted.textViews)
    }

    // MARK: - Helpers

    private static func host(
        _ text: String,
        width: CGFloat,
        height: CGFloat = 1400,
        isLocal: Bool = false,
        recorder: LinkRecorder? = nil,
        onReferenceCodeTapped: ((String) -> Void)? = nil
    ) -> HostedWindow<AnyView> {
        HostedWindow(
            AnyView(
                MacFinishedMarkdownView(text: text, isLocal: isLocal, onReferenceCodeTapped: onReferenceCodeTapped)
                    .padding(20)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .environment(\.openURL, (recorder ?? LinkRecorder()).action)
            ),
            size: NSSize(width: width, height: height)
        )
    }

    private static func parse(_ source: String, rows: Int) throws -> MarkdownTable {
        guard case .table(let table)? = MarkdownBlockParser.parse(source).first else { throw XCTSkip("no table") }
        return MarkdownTable(alignments: table.alignments, header: table.header, rows: Array(table.rows.prefix(rows)))
    }

    private func cell<Root: View>(_ text: String, in hosted: HostedWindow<Root>, line: UInt = #line) throws -> NSTextView {
        try XCTUnwrap(hosted.textViews.first { $0.string == text } ?? hosted.textViews.first { $0.string.contains(text) }, "no text view holds \"\(text)\"", line: line)
    }

    private struct Layout {
        let proseWidth: CGFloat
        let height: CGFloat
    }

    @discardableResult
    private func checkLayout(_ step: String, _ hosted: HostedWindow<TableFeedView>, line: UInt = #line) -> Layout {
        let views = hosted.textViews
        let expected = hosted.host.rootView.messages.reduce(0) { $0 + ($1 == Self.message ? Self.viewCount : 1) }
        XCTAssertEqual(views.count, expected, "[\(step)] text views", line: line)
        checkCells(step, views, line: line)
        // Nothing shows past the message it belongs to, scrolled tables included.
        for view in views {
            let shown = view.convert(view.visibleRect, to: nil)
            XCTAssertLessThanOrEqual(shown.maxX, hosted.window.frame.width - 24, "[\(step)] \(view.string.prefix(20)) leaves its message", line: line)
        }
        let frames = views.map(MacHarness.windowFrame)
        return Layout(
            proseWidth: views.first { $0.string.hasPrefix("Token popover") }?.frame.width ?? 0,
            height: (frames.map(\.maxY).max() ?? 0) - (frames.map(\.minY).min() ?? 0)
        )
    }

    /// Every text fits the frame it is drawn in, and no two frames touch.
    private func checkCells(_ step: String, _ views: [NSTextView], line: UInt = #line) {
        let frames = views.map(MacHarness.windowFrame)
        for (index, view) in views.enumerated() {
            guard let layout = view.layoutManager, let container = view.textContainer else {
                XCTFail("[\(step)] no TextKit 1 layout", line: line)
                continue
            }
            layout.ensureLayout(for: container)
            let used = layout.usedRect(for: container)
            let name = view.string.prefix(20)
            XCTAssertLessThanOrEqual(used.height, view.frame.height, "[\(step)] \(name) is clipped", line: line)
            XCTAssertLessThanOrEqual(used.maxX, view.frame.width + 0.5, "[\(step)] \(name) is cut off", line: line)
            XCTAssertEqual(container.containerSize.width, view.frame.width, accuracy: 0.5, "[\(step)] \(name) container", line: line)
            for other in frames[(index + 1)...] {
                XCTAssertFalse(frames[index].intersects(other), "[\(step)] \(name) overlaps another text", line: line)
            }
        }
    }
}

/// Finished messages in bubbles beside the Agenda rail's lane, as in the Feed.
private struct TableFeedView: View {
    let messages: [String]
    let rail: RailState

    var body: some View {
        MacEdgeSlideLayout(edge: .trailing, panelWidth: CGFloat(SidebarSlidePolicy.agendaRailWidth), progress: rail.reservesLane ? 1 : 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(messages.indices, id: \.self) { index in
                        VStack(alignment: .leading, spacing: 6) {
                            MacFinishedMarkdownView(text: messages[index], isLocal: false)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 18)
            }
            Color.clear
        }
    }
}

@MainActor @Observable
private final class GrowingTable {
    var table: MarkdownTable
    var visibleRows: Int? = 1

    init(table: MarkdownTable) { self.table = table }
}

private struct GrowingTableView: View {
    let state: GrowingTable

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            MacMarkdownTableView(table: state.table, visibleRows: state.visibleRows)
            MacSelectableRichTextView(text: "After the table", isLocal: false, fontSize: 13.5, foregroundColor: .labelColor, isDark: false)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
