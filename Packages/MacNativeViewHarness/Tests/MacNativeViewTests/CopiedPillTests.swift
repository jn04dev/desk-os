import AppKit
import DeskCore
@testable import MacNativeViews
import SwiftUI
import XCTest

/// The "Copied" pill (JND-181) over the real Feed text view: it appears after a copy, stays out of the way
/// of focus, clicks and selection, never stacks, and leaves on its own.
@MainActor
final class CopiedPillTests: XCTestCase {
    func testADragCopyShowsAPillThatTakesNothingFromTheSelection() throws {
        clearSharedPill()
        defer { clearSharedPill() }
        let hosted = LinkRoutingTests.host(recorder: LinkRecorder())
        defer { hosted.close() }
        let textView = try LinkRoutingTests.onlyTextView(in: hosted)
        XCTAssertEqual(pills(in: hosted.window).count, 0)
        XCTAssertTrue(hosted.window.makeFirstResponder(textView))

        try select("drag selection", byDraggingIn: textView)

        XCTAssertEqual(DeskMacClipboard.copies.count, 1)
        let pill = try XCTUnwrap(pills(in: hosted.window).first, "a copy shows the pill over its window")
        XCTAssertTrue(pill.isVisible)
        XCTAssertTrue(pill.ignoresMouseEvents, "clicks and scrolls pass through")
        XCTAssertFalse(pill.canBecomeKey)
        XCTAssertFalse(pill.canBecomeMain)
        XCTAssertFalse(pill.isKeyWindow)
        XCTAssertTrue(hosted.window.firstResponder === textView, "keyboard focus stays in the text")
        XCTAssertEqual(
            (textView.string as NSString).substring(with: textView.selectedRange()),
            "drag selection",
            "the selection is left as it was"
        )
        XCTAssertEqual(labels(in: pill), ["Copied"])
    }

    func testAPlainClickShowsNothing() throws {
        clearSharedPill()
        defer { clearSharedPill() }
        let hosted = LinkRoutingTests.host(recorder: LinkRecorder())
        defer { hosted.close() }
        let textView = try LinkRoutingTests.onlyTextView(in: hosted)
        let plain = (textView.string as NSString).range(of: "Plain words")
        MacHarness.click(textView, at: MacHarness.windowPoint(ofCharacterAt: plain.location + 2, in: textView))
        XCTAssertEqual(pills(in: hosted.window).count, 0)
    }

    func testQuickCopiesKeepOnePill() throws {
        clearSharedPill()
        defer { clearSharedPill() }
        let hosted = LinkRoutingTests.host(recorder: LinkRecorder())
        defer { hosted.close() }
        let textView = try LinkRoutingTests.onlyTextView(in: hosted)
        textView.setSelectedRange((textView.string as NSString).range(of: "Plain words"))

        textView.copy(nil)
        let first = try XCTUnwrap(pills(in: hosted.window).first)
        textView.copy(nil)
        textView.copy(nil)

        XCTAssertEqual(pills(in: hosted.window).count, 1, "pills never stack")
        XCTAssertTrue(pills(in: hosted.window).first === first, "the pill on screen is kept, not replaced")
    }

    /// The Feed's composer sits under its scroll view, so the pill belongs inside that viewport.
    func testThePillSitsAtTheBottomCentreOfTheScrollingArea() throws {
        clearSharedPill()
        defer { clearSharedPill() }
        let hosted = HostedWindow(ScrollingMessageAboveAComposer(), size: NSSize(width: 720, height: 600))
        defer { hosted.close() }
        let textView = try LinkRoutingTests.onlyTextView(in: hosted)
        let scroll = try XCTUnwrap(textView.enclosingScrollView, "the message scrolls")
        let viewport = hosted.window.convertToScreen(scroll.convert(scroll.bounds, to: nil))
        textView.setSelectedRange(NSRange(location: 0, length: 5))

        let presenter = MacCopiedPill(reduceMotion: { true })
        defer { presenter.remove() }
        presenter.show(from: textView)

        let pill = try XCTUnwrap(presenter.panel)
        XCTAssertEqual(pill.frame.midX, viewport.midX, accuracy: 1)
        XCTAssertEqual(pill.frame.minY, viewport.minY + CGFloat(CopiedFeedback.bottomClearance), accuracy: 1)
        XCTAssertTrue(viewport.contains(pill.frame), "clear of the composer below the scroll view")
    }

    func testReduceMotionFadesWithoutMoving() throws {
        clearSharedPill()
        defer { clearSharedPill() }
        let hosted = LinkRoutingTests.host(recorder: LinkRecorder())
        defer { hosted.close() }
        let textView = try LinkRoutingTests.onlyTextView(in: hosted)

        for reduced in [false, true] {
            let presenter = MacCopiedPill(reduceMotion: { reduced })
            defer { presenter.remove() }
            presenter.show(from: textView)
            XCTAssertEqual(presenter.lastRise, reduced ? 0 : MacCopiedPill.entranceRise)
        }
    }

    func testThePillLeavesWhenItsTimeIsUp() throws {
        clearSharedPill()
        defer { clearSharedPill() }
        let hosted = LinkRoutingTests.host(recorder: LinkRecorder())
        defer { hosted.close() }
        let textView = try LinkRoutingTests.onlyTextView(in: hosted)
        let clock = PillClock()
        defer { clock.endAll() }
        let presenter = MacCopiedPill(timer: CopiedFeedbackTimer(sleep: clock.sleep))
        defer { presenter.remove() }

        presenter.show(from: textView)
        XCTAssertTrue(spin { clock.waits == 1 })
        clock.endWait(0)

        XCTAssertTrue(spin { presenter.panel == nil }, "the pill fades out and is removed")
        XCTAssertEqual(pills(in: hosted.window).count, 0)
    }

    /// A copy made while the last pill is fading must not be taken down by that fade finishing.
    func testACopyDuringTheFadeKeepsThePillUp() throws {
        clearSharedPill()
        defer { clearSharedPill() }
        let hosted = LinkRoutingTests.host(recorder: LinkRecorder())
        defer { hosted.close() }
        let textView = try LinkRoutingTests.onlyTextView(in: hosted)
        let clock = PillClock()
        defer { clock.endAll() }
        let presenter = MacCopiedPill(timer: CopiedFeedbackTimer(sleep: clock.sleep))
        defer { presenter.remove() }

        presenter.show(from: textView)
        XCTAssertTrue(spin { clock.waits == 1 })
        clock.endWait(0)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        presenter.show(from: textView)
        RunLoop.main.run(until: Date().addingTimeInterval(MacCopiedPill.fadeDuration * 3))

        let pill = try XCTUnwrap(presenter.panel, "the newer copy keeps its pill")
        XCTAssertTrue(pill.isVisible)
        XCTAssertEqual(pill.alphaValue, 1, accuracy: 0.01)
        XCTAssertEqual(pills(in: hosted.window).count, 1)
    }

    func testACopyInAnotherWindowMovesThePillThere() throws {
        clearSharedPill()
        defer { clearSharedPill() }
        let first = LinkRoutingTests.host(recorder: LinkRecorder())
        defer { first.close() }
        let second = LinkRoutingTests.host(recorder: LinkRecorder())
        defer { second.close() }
        let presenter = MacCopiedPill()
        defer { presenter.remove() }

        presenter.show(from: try LinkRoutingTests.onlyTextView(in: first))
        presenter.show(from: try LinkRoutingTests.onlyTextView(in: second))

        XCTAssertEqual(pills(in: first.window).count, 0)
        XCTAssertEqual(pills(in: second.window).count, 1)
    }

    // MARK: - Helpers

    /// Clears the shared pill (the one the real views show) and the recorded copies.
    private func clearSharedPill() {
        MacCopiedPill.shared.remove()
        DeskMacClipboard.reset()
    }

    private func select(_ words: String, byDraggingIn textView: NSTextView) throws {
        let target = (textView.string as NSString).range(of: words)
        guard target.location != NSNotFound else { return XCTFail("fixture text has no \"\(words)\"") }
        MacHarness.drag(
            textView,
            from: MacHarness.windowPoint(ofCharacterAt: target.location, in: textView, edge: .leading),
            to: MacHarness.windowPoint(ofCharacterAt: NSMaxRange(target) - 1, in: textView, edge: .trailing)
        )
    }

    private func pills(in window: NSWindow) -> [MacCopiedPill.Panel] {
        (window.childWindows ?? []).compactMap { $0 as? MacCopiedPill.Panel }
    }

    private func labels(in panel: NSPanel) -> [String] {
        (panel.contentView?.subviews ?? []).compactMap { ($0 as? NSTextField)?.stringValue }
    }

    private func spin(timeout: TimeInterval = 5, until condition: () -> Bool) -> Bool {
        let start = Date()
        while !condition() {
            if Date().timeIntervalSince(start) > timeout { return false }
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        return true
    }
}

/// Waits that end only when the test says so.
@MainActor
private final class PillClock {
    private var waiting: [CheckedContinuation<Void, Never>?] = []
    var waits: Int { waiting.count }

    var sleep: CopiedFeedbackTimer.Sleep {
        { _ in await self.wait() }
    }

    private func wait() async {
        await withCheckedContinuation { waiting.append($0) }
    }

    func endWait(_ index: Int) {
        waiting[index]?.resume()
        waiting[index] = nil
    }

    /// Ends the waits a test left open, so their tasks do not outlive it.
    func endAll() {
        waiting.indices.forEach(endWait)
    }
}

/// A long message in a scroll view with a composer-sized bar under it, as the Feed lays out.
private struct ScrollingMessageAboveAComposer: View {
    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                MacSelectableRichTextView(
                    text: Array(repeating: "A line of the reply.", count: 80).joined(separator: "\n\n"),
                    isLocal: false,
                    fontSize: 13.5,
                    foregroundColor: .labelColor,
                    isDark: false
                )
                .fixedSize(horizontal: false, vertical: true)
                .padding(20)
            }
            Color.gray.frame(height: 90)
        }
    }
}
