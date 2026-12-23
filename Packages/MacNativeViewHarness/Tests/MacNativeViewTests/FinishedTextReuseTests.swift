import AppKit
import DeskCore
@testable import MacNativeViews
import SwiftUI
import XCTest

/// Every Space switch drops the Feed's rows and mounts new ones. A message shown before must come
/// back from `FeedFinishedTextStore` without a new parse or a new measuring pass, at the same height,
/// and a different width, font size or palette must never get another one's text or height.
@MainActor
final class FinishedTextReuseTests: XCTestCase {
    func testRemountingAMessageNeitherParsesNorMeasuresItAgain() throws {
        for text in FeedFixtures.messages + [FeedFixtures.linkMessage] {
            FeedFinishedTextStore.shared.removeAll()
            let first = try mount(text)
            XCTAssertTrue(first.didMeasure, "the first appearance has to measure")

            let misses = FeedFinishedTextStore.shared.stats.misses
            let again = try mount(text)
            XCTAssertEqual(FeedFinishedTextStore.shared.stats.misses, misses, "the finished text must be reused")
            XCTAssertFalse(again.didMeasure, "the known height must be reused")
            XCTAssertEqual(again.height, first.height, "a remounted row keeps its height")
            XCTAssertEqual(again.text, first.text)
            XCTAssertLessThanOrEqual(again.usedHeight, again.height + 1, "the text fits the reused height")
        }
    }

    func testAnotherWidthFontSizeOrPaletteGetsItsOwnTextAndHeight() throws {
        let text = FeedFixtures.messages[0]
        FeedFinishedTextStore.shared.removeAll()
        let base = try mount(text)
        XCTAssertEqual(base.color, .black)

        let narrow = try mount(text, width: 260)
        XCTAssertGreaterThan(narrow.height, base.height)
        let large = try mount(text, fontSize: 19)
        XCTAssertGreaterThan(large.height, base.height)
        XCTAssertEqual(large.font?.pointSize, 19)
        let dark = try mount(text, isDark: true)
        XCTAssertEqual(dark.color, .white)
        XCTAssertEqual(dark.height, base.height)

        // Each is what a mount with nothing stored gives.
        for (warm, width, fontSize, isDark) in [(narrow, 260, 13.5, false), (large, 500, 19, false), (dark, 500, 13.5, true)] {
            FeedFinishedTextStore.shared.removeAll()
            let cold = try mount(text, width: CGFloat(width), fontSize: CGFloat(fontSize), isDark: isDark)
            XCTAssertEqual(warm.height, cold.height)
            XCTAssertEqual(warm.text, cold.text)
            XCTAssertLessThanOrEqual(warm.usedHeight, warm.height + 1)
        }
    }

    func testSwitchingThePaletteRecoloursAMountedRow() throws {
        FeedFinishedTextStore.shared.removeAll()
        let palette = PaletteState()
        let hosted = HostedWindow(RecolouredMessage(text: "Plain words.", palette: palette), size: NSSize(width: 600, height: 200))
        defer { hosted.close() }
        let view = try XCTUnwrap(hosted.textViews.first)
        for isDark in [true, false, true] {
            palette.isDark = isDark
            MacHarness.settle(hosted.host)
            let color = view.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
            let expected: NSColor = isDark ? .white : .black
            XCTAssertEqual(color, expected)
        }
    }

    /// A hidden row keeps its text and is restyled when the palette changes, possibly after a lock has
    /// emptied the shared store: a private one must not fill it again.
    func testPrivateMessageNeverEntersTheSharedStore() throws {
        FeedFinishedTextStore.shared.removeAll()
        let palette = PaletteState()
        let hosted = HostedWindow(
            RecolouredMessage(text: "Private words.", palette: palette, isLocal: true),
            size: NSSize(width: 600, height: 200)
        )
        defer { hosted.close() }
        let view = try XCTUnwrap(hosted.textViews.first)
        XCTAssertEqual(FeedFinishedTextStore.shared.stats.count, 0)
        for isDark in [true, false] {
            FeedFinishedTextStore.shared.removeAll()
            palette.isDark = isDark
            MacHarness.settle(hosted.host)
            let color = view.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
            let expected: NSColor = isDark ? .white : .black
            XCTAssertEqual(color, expected, "the row is still restyled")
            XCTAssertEqual(FeedFinishedTextStore.shared.stats.count, 0, "a private message must stay out of the shared store")
        }
    }

    private struct Mounted {
        let height: CGFloat
        let usedHeight: CGFloat
        let text: NSAttributedString
        let didMeasure: Bool

        var color: NSColor? { text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor }
        var font: NSFont? { text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont }
    }

    /// Hosts one message in a new window, as a Space switch mounts a row, and reads it back.
    private func mount(_ text: String, width: CGFloat = 500, fontSize: CGFloat = 13.5, isDark: Bool = false) throws -> Mounted {
        let hosted = HostedWindow(
            MessageAtWidth(text: text, width: width, fontSize: fontSize, isDark: isDark),
            size: NSSize(width: 700, height: 1600)
        )
        defer { hosted.close() }
        let view = try XCTUnwrap(hosted.textViews.first, "the hosted message has no text view")
        let coordinator = try XCTUnwrap(view.delegate as? MacSelectableRichTextView.Coordinator)
        let storage = try XCTUnwrap(view.textStorage)
        let layout = try XCTUnwrap(view.layoutManager)
        let container = try XCTUnwrap(view.textContainer)
        layout.ensureLayout(for: container)
        return Mounted(
            height: view.frame.height,
            usedHeight: layout.usedRect(for: container).height,
            text: NSAttributedString(attributedString: storage),
            didMeasure: coordinator.measurer != nil
        )
    }
}

private struct MessageAtWidth: View {
    let text: String
    let width: CGFloat
    let fontSize: CGFloat
    let isDark: Bool
    var isLocal = false

    var body: some View {
        MacSelectableRichTextView(
            text: text,
            isLocal: isLocal,
            fontSize: fontSize,
            foregroundColor: isDark ? .white : .black,
            isDark: isDark
        )
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: width)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

@MainActor @Observable
private final class PaletteState {
    var isDark = false
}

private struct RecolouredMessage: View {
    let text: String
    let palette: PaletteState
    var isLocal = false

    var body: some View {
        MessageAtWidth(text: text, width: 400, fontSize: 13.5, isDark: palette.isDark, isLocal: isLocal)
    }
}
