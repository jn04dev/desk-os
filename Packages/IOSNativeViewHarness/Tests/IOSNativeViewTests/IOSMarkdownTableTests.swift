import DeskCore
@testable import IOSNativeViews
import SwiftUI
import UIKit
import XCTest

/// Messages with a Markdown table on iPhone and iPad widths (JND-161): the real finished-message view, with
/// every cell a native text view that must fit its row, keep clear of its neighbours and route links as
/// prose does.
@MainActor
final class IOSMarkdownTableTests: XCTestCase {
    private static let table = """
    | Space | Ticket | Status | What It Is Doing |
    | :--- | :---: | ---: | :--- |
    | **DESK** | JND-161 | `working` | Turning pipe tables into real tables; brief in [vault plan](file:///Users/demo/01%20JN%20VAULT/Plan%20Notes/plan.md) and [html review](file:///Users/demo/Demo Notes/review.html). |
    | **FLEET** | [docs](https://example.com/docs) | review | Token popover shipped as PR #37. This cell is long enough to wrap over several lines at any realistic Feed width, so its row must grow with it. |
    | **VAULT** | PAT-42 | blocked | [script link](javascript:alert) must stay dead |
    """
    private static let message = "## 1. Working Right Now\n\nWhat every Space is doing.\n\n" + table + "\n\nNext: ship it."
    private static let small = "Totals:\n\n| Item | Count |\n|---|---:|\n| Spaces | 12 |\n| Tickets with a long description that must wrap on a phone | 7 |\n\nDone."

    func testTableMessagesFitAtPhoneAndTabletWidths() throws {
        for width in [CGFloat(390), 430, 744, 1024] {
            let hosted = host([Self.message, Self.small, "Plain reply."], width: width)
            defer { hosted.close() }
            XCTAssertTrue(hosted.settled, "[\(width)] the layout must settle, not go round in circles")
            let views = hosted.textViews
            XCTAssertEqual(views.count, 18 + 8 + 1, "[\(width)] text views")
            checkTexts("\(width)", views)

            let scrollers = Set(views.compactMap(Self.scroller(around:)))
            for scroller in scrollers where scroller.contentSize.width > scroller.bounds.width + 0.5 {
                let frame = scroller.convert(scroller.bounds, to: nil)
                XCTAssertGreaterThanOrEqual(frame.minX, 16, "[\(width)] the table leaves its message")
                XCTAssertLessThanOrEqual(frame.maxX, width - 16, "[\(width)] the table leaves its message")
                XCTAssertEqual(scroller.contentSize.height, scroller.bounds.height, accuracy: 0.5, "[\(width)] it only scrolls sideways")
            }
            let prose = try XCTUnwrap(Self.scroller(around: try text("Token popover", in: hosted)))
            // At 430 pt the four columns only just fit or only just scroll, depending on the system font.
            if width != 430 {
                XCTAssertEqual(prose.contentSize.width > prose.bounds.width + 0.5, width == 390, "[\(width)] four columns scroll on a phone and fit on a tablet")
            }
            let count = try XCTUnwrap(Self.scroller(around: try text("Tickets with", in: hosted)))
            XCTAssertLessThanOrEqual(count.contentSize.width, count.bounds.width + 0.5, "[\(width)] two columns wrap instead of scrolling")
        }
    }

    func testCellLinksOpenInDeskAndOtherSchemesAreDropped() throws {
        let recorder = LinkRecorder()
        let hosted = host([Self.message], width: 744, recorder: recorder)
        defer { hosted.close() }
        for label in ["vault plan", "html review", "docs", "script link"] {
            let expected = try XCTUnwrap(LinkFixtures.expected.first { $0.label == label })
            let view = try text(label, in: hosted)
            let url = try XCTUnwrap(LinkFixtures.links(in: view.attributedText)[label], "\(label) is not a link")
            LinkFixtures.assertLink(url, matches: expected)
            let coordinator = try XCTUnwrap(view.delegate as? IOSSelectableRichTextView.Coordinator)
            let before = recorder.urls.count
            coordinator.linkPrimaryAction(for: url).performWithSender(nil, target: nil)
            XCTAssertEqual(recorder.urls.count, before + (expected.routable ? 1 : 0), label)
        }
    }

    func testCellTextSelectsCopiesWithItsPrivacyAndOpensReferenceCodes() throws {
        for isLocal in [true, false] {
            DeskIOSClipboard.reset()
            FeedFinishedTextStore.shared.removeAll()
            var codes: [String] = []
            let hosted = host([Self.table], width: 744, isLocal: isLocal) { codes.append($0) }
            defer { hosted.close() }
            let prose = try text("Token popover", in: hosted)
            XCTAssertTrue(prose.isSelectable)
            prose.selectedRange = (prose.text as NSString).range(of: "popover shipped")
            prose.copy(nil)
            XCTAssertEqual(DeskIOSClipboard.copies, [DeskIOSClipboard.Copy(text: "popover shipped", isLocal: isLocal)])

            let code = try XCTUnwrap(try text("JND-161", in: hosted) as? IOSSelectableRichTextView.SelectableTextView)
            let start = try XCTUnwrap(code.position(from: code.beginningOfDocument, offset: 3))
            let end = try XCTUnwrap(code.position(from: start, offset: 1))
            let rect = code.firstRect(for: try XCTUnwrap(code.textRange(from: start, to: end)))
            XCTAssertTrue(code.handleReferenceCodeTap(at: CGPoint(x: rect.midX, y: rect.midY)))
            XCTAssertEqual(codes, ["JND-161"])
            XCTAssertEqual(FeedFinishedTextStore.shared.stats.count, 0, "cells stay out of the shared store")
        }
    }

    func testMessagesWithoutATableKeepOneTextView() {
        for source in [LinkFixtures.message, "Short reply.", "| not | a table |"] {
            let hosted = host([source], width: 390)
            XCTAssertEqual(hosted.textViews.count, 1)
            hosted.close()
        }
    }

    /// A Markdown document can hold a table far longer than any message's. Mounting every cell would stall
    /// the app and exhaust its memory, so only the rows near the visible part may exist.
    func testLongTableMountsOnlyTheRowsNearTheVisiblePart() throws {
        let rows = (1...900).map { "| row \($0). | JND-\($0) | ok | Some text for row \($0) that says a little |" }
        let source = "| a | b | c | d |\n|---|---|---|---|\n" + rows.joined(separator: "\n")
        guard case .table(let table)? = MarkdownBlockParser.parse(source).first else { return XCTFail("no table") }

        // Styling and measuring every cell, mounted or not.
        var clock = Date()
        var used = threadCPUSeconds()
        _ = IOSMarkdownTableContent(table: table, palette: .studioDark, isBoldText: false, reusing: nil).geometry(available: 358)
        print("[native-view harness] 3,604 cells measured: cpu \(threadCPUSeconds() - used)s, wall \(Date().timeIntervalSince(clock))s")

        clock = Date()
        used = threadCPUSeconds()
        let hosted = host([source], width: 390)
        defer { hosted.close() }
        let mounting = threadCPUSeconds() - used
        var load = [0.0, 0, 0]
        getloadavg(&load, 3)
        print("[native-view harness] 3,604-cell table: \(hosted.textViews.count) cells mounted, cpu \(mounting)s, wall \(Date().timeIntervalSince(clock))s, \(hosted.settlePasses) passes, load \(load[0]) on \(ProcessInfo.processInfo.activeProcessorCount) cores")
        XCTAssertTrue(hosted.settled, "the layout must settle")
        XCTAssertLessThan(mounting, 5, "processor seconds to show the table")

        var scroll = try XCTUnwrap(Self.scroller(around: try text("row 1.", in: hosted)))
        while let outer = Self.scroller(around: scroll) { scroll = outer }
        let height = scroll.contentSize.height
        for (offset, row) in [(CGFloat(0), "row 1."), (height / 2, nil), (height - scroll.bounds.height, "row 900."), (0, "row 1.")] {
            scroll.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
            hosted.settle()
            let views = hosted.textViews
            XCTAssertLessThan(views.count, 500, "[\(offset)] too many cells mounted")
            let frames = views.map { $0.convert($0.bounds, to: nil) }
            XCTAssertLessThan(frames.map(\.minY).min() ?? .infinity, 120, "[\(offset)] rows missing at the top")
            XCTAssertGreaterThan(frames.map(\.maxY).max() ?? 0, 1300, "[\(offset)] rows missing at the bottom")
            if let row { XCTAssertNoThrow(try text(row, in: hosted)) }
            XCTAssertEqual(scroll.contentSize.height, height, accuracy: 0.5, "scrolling never changes the height")
            checkTexts("offset \(offset)", views)
        }
    }

    // MARK: - Helpers

    private func host(
        _ messages: [String],
        width: CGFloat,
        isLocal: Bool = false,
        recorder: LinkRecorder? = nil,
        onReferenceCodeTapped: ((String) -> Void)? = nil
    ) -> HostedController<AnyView> {
        HostedController(
            AnyView(
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(messages.indices, id: \.self) { index in
                            IOSFinishedMarkdownView(text: messages[index], isLocal: isLocal, onReferenceCodeTapped: onReferenceCodeTapped)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(16)
                }
                .environment(\.openURL, (recorder ?? LinkRecorder()).action)
            ),
            size: CGSize(width: width, height: 1400)
        )
    }

    private func text<Root: View>(_ text: String, in hosted: HostedController<Root>, line: UInt = #line) throws -> UITextView {
        try XCTUnwrap(hosted.textViews.first { $0.text.contains(text) }, "no text view holds \"\(text)\"", line: line)
    }

    /// The nearest scroll view around a text view (which is one itself): its table's, or the Feed's.
    private static func scroller(around view: UIView) -> UIScrollView? {
        var next = view.superview
        while let current = next {
            if let scroll = current as? UIScrollView { return scroll }
            next = current.superview
        }
        return nil
    }

    /// Every text fits the frame it is drawn in, and no two frames touch.
    private func checkTexts(_ step: String, _ views: [UITextView], line: UInt = #line) {
        let frames = views.map { $0.convert($0.bounds, to: nil) }
        for (index, view) in views.enumerated() {
            let name = view.text.prefix(20)
            let needed = view.sizeThatFits(CGSize(width: view.bounds.width, height: .greatestFiniteMagnitude))
            XCTAssertLessThanOrEqual(needed.height, view.bounds.height + 0.5, "[\(step)] \(name) is clipped", line: line)
            XCTAssertLessThanOrEqual(needed.width, view.bounds.width + 0.5, "[\(step)] \(name) is cut off", line: line)
            for other in frames[(index + 1)...] {
                let overlap = frames[index].intersection(other)
                XCTAssertTrue(overlap.isNull || overlap.width < 0.5 || overlap.height < 0.5, "[\(step)] \(name) overlaps another text", line: line)
            }
        }
    }
}
