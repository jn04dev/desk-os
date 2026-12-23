import DeskCore
@testable import IOSNativeViews
import SwiftUI
import UIKit
import XCTest

/// Every Space switch drops the Feed's rows and mounts new ones. A message shown before must come
/// back from `FeedFinishedTextStore` without a new parse or a new measuring pass, at the same height,
/// and a different width, font size or palette must never get another one's text or height.
@MainActor
final class FinishedTextReuseTests: XCTestCase {
    private static let messages = [
        LinkFixtures.message,
        "Short reply.",
        "## Summary\n\n- First item that is long enough to wrap across more than one line\n- Second item with `inline code` and **bold** text\n\n```\nlet x = 1\n```\n\n"
            + String(repeating: "Another paragraph of reasonably long assistant prose. ", count: 9),
    ]

    func testRemountingAMessageNeitherParsesNorMeasuresItAgain() throws {
        for text in Self.messages {
            FeedFinishedTextStore.shared.removeAll()
            let first = try mount(text)
            XCTAssertGreaterThan(first.measuredWidths, 0)

            let misses = FeedFinishedTextStore.shared.stats.misses
            let again = try mount(text)
            XCTAssertEqual(FeedFinishedTextStore.shared.stats.misses, misses, "the finished text must be reused")
            XCTAssertEqual(again.measuredWidths, first.measuredWidths, "the known height must be reused")
            XCTAssertEqual(again.height, first.height, "a remounted row keeps its height")
            XCTAssertEqual(again.text, first.text)
            XCTAssertEqual(again.fittingHeight, again.height, accuracy: 1, "the text fits the reused height")
        }
    }

    func testAnotherWidthFontSizeOrPaletteGetsItsOwnTextAndHeight() throws {
        let text = Self.messages[2]
        FeedFinishedTextStore.shared.removeAll()
        let base = try mount(text)
        XCTAssertEqual(base.color, .black)

        let narrow = try mount(text, width: 220)
        XCTAssertGreaterThan(narrow.height, base.height)
        let large = try mount(text, fontSize: 20)
        XCTAssertGreaterThan(large.height, base.height)
        let dark = try mount(text, isDark: true)
        XCTAssertEqual(dark.color, .white)
        XCTAssertEqual(dark.height, base.height)

        // Each is what a mount with nothing stored gives.
        for (warm, width, fontSize, isDark) in [(narrow, 220, 14, false), (large, 340, 20, false), (dark, 340, 14, true)] {
            FeedFinishedTextStore.shared.removeAll()
            let cold = try mount(text, width: CGFloat(width), fontSize: CGFloat(fontSize), isDark: isDark)
            XCTAssertEqual(warm.height, cold.height)
            XCTAssertEqual(warm.text, cold.text)
            XCTAssertEqual(warm.fittingHeight, warm.height, accuracy: 1)
        }
    }

    private struct Mounted {
        let height: CGFloat
        /// What the text view itself asks for at its width.
        let fittingHeight: CGFloat
        let text: NSAttributedString
        let measuredWidths: Int

        var color: UIColor? { text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor }
    }

    /// Hosts one message in a new window, as a Space switch mounts a row, and reads it back.
    private func mount(_ text: String, width: CGFloat = 340, fontSize: CGFloat = 14, isDark: Bool = false) throws -> Mounted {
        let hosted = HostedController(MessageAtWidth(text: text, width: width, fontSize: fontSize, isDark: isDark))
        defer { hosted.close() }
        let view = try XCTUnwrap(hosted.textViews.first, "the hosted message has no text view")
        let height = view.bounds.height
        let measuredWidths = FeedFinishedTextStore.shared
            .text(for: FeedTextKey(text: text, fontSize: Double(fontSize), isDark: isDark)) {
                XCTFail("the view stored its text under another key")
                return NSAttributedString()
            }
            .measuredWidthCount
        return Mounted(
            height: height,
            fittingHeight: ceil(view.sizeThatFits(CGSize(width: view.bounds.width, height: .greatestFiniteMagnitude)).height),
            text: NSAttributedString(attributedString: view.attributedText),
            measuredWidths: measuredWidths
        )
    }
}

private struct MessageAtWidth: View {
    let text: String
    let width: CGFloat
    let fontSize: CGFloat
    let isDark: Bool

    var body: some View {
        ScrollView {
            IOSSelectableRichTextView(
                text: text,
                isLocal: false,
                fontSize: fontSize,
                foregroundColor: isDark ? .white : .black,
                isDark: isDark
            )
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: width)
        }
    }
}
