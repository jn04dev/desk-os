import DeskCore
@testable import IOSNativeViews
import SwiftUI
import UIKit
import XCTest

/// The "Copied" pill (JND-181) over the real Feed text view: it appears after a copy, stays out of the way
/// of focus, touches and selection, never stacks, and leaves on its own.
@MainActor
final class CopiedPillTests: XCTestCase {
    func testCopyShowsAPillThatTakesNothingFromTheSelection() throws {
        clearSharedPill()
        defer { clearSharedPill() }
        let (hosted, textView) = try hostedText()
        defer { hosted.close() }
        XCTAssertTrue(textView.becomeFirstResponder())
        let selection = (textView.text as NSString).range(of: "Plain words")
        textView.selectedRange = selection
        XCTAssertEqual(pills(in: hosted.window).count, 0)

        textView.copy(nil)

        XCTAssertEqual(DeskIOSClipboard.copies.count, 1)
        let pill = try XCTUnwrap(pills(in: hosted.window).first, "a copy shows the pill over its window")
        XCTAssertTrue(hosted.window.subviews.last === pill, "nothing covers it")
        XCTAssertFalse(pill.isUserInteractionEnabled, "touches and scrolls pass through")
        let hit = hosted.window.hitTest(pill.center, with: nil)
        XCTAssertFalse(hit === pill || hit?.isDescendant(of: pill) == true)
        XCTAssertTrue(textView.isFirstResponder, "focus stays in the text")
        XCTAssertEqual(textView.selectedRange, selection, "the selection is left as it was")
        XCTAssertEqual(labels(in: pill), ["Copied"])
    }

    func testAnEmptySelectionShowsNothing() throws {
        clearSharedPill()
        defer { clearSharedPill() }
        let (hosted, textView) = try hostedText()
        defer { hosted.close() }
        textView.selectedRange = NSRange(location: 0, length: 0)
        textView.copy(nil)
        XCTAssertEqual(pills(in: hosted.window).count, 0)
    }

    func testCopyLinkShowsThePillOverTheTextItCameFrom() throws {
        clearSharedPill()
        defer { clearSharedPill() }
        let (hosted, textView) = try hostedText()
        defer { hosted.close() }
        let coordinator = try XCTUnwrap(textView.delegate as? IOSSelectableRichTextView.Coordinator)
        let url = try XCTUnwrap(URL(string: "https://example.com/docs"))
        // The long press that names the text view, then the menu's Copy Link.
        let item = try TextItemFactory.make(type: .link, link: url)
        _ = coordinator.textView(textView, menuConfigurationFor: item, defaultMenu: UIMenu())

        let copyLink = try XCTUnwrap(
            coordinator.linkMenu(for: url).children.compactMap { $0 as? UIAction }.first { $0.title == "Copy Link" }
        )
        copyLink.performWithSender(nil, target: nil)

        XCTAssertEqual(DeskIOSClipboard.copies.count, 1)
        XCTAssertEqual(pills(in: hosted.window).count, 1)
    }

    func testQuickCopiesKeepOnePill() throws {
        clearSharedPill()
        defer { clearSharedPill() }
        let (hosted, textView) = try hostedText()
        defer { hosted.close() }
        textView.selectedRange = (textView.text as NSString).range(of: "Plain words")

        textView.copy(nil)
        let first = try XCTUnwrap(pills(in: hosted.window).first)
        textView.copy(nil)
        textView.copy(nil)

        XCTAssertEqual(pills(in: hosted.window).count, 1, "pills never stack")
        XCTAssertTrue(pills(in: hosted.window).first === first, "the pill on screen is kept, not replaced")
    }

    func testThePillSitsAtTheBottomCentreOfTheScrollingArea() throws {
        clearSharedPill()
        defer { clearSharedPill() }
        let hosted = HostedController(ScrollingMessageAboveAComposer())
        defer { hosted.close() }
        let textView = try XCTUnwrap(hosted.textViews.first)
        let scroll = try XCTUnwrap(outermostScrollView(of: textView))
        let viewport = scroll.convert(scroll.bounds, to: hosted.window)

        let presenter = IOSCopiedPill(reduceMotion: { true })
        defer { presenter.remove() }
        presenter.show(from: textView)

        let pill = try XCTUnwrap(presenter.pill)
        XCTAssertEqual(pill.center.x, viewport.midX, accuracy: 1)
        XCTAssertLessThanOrEqual(pill.frame.maxY, viewport.maxY - CGFloat(CopiedFeedback.bottomClearance) + 1)
        XCTAssertGreaterThan(pill.frame.minY, viewport.midY, "near the bottom, clear of the composer")
    }

    func testReduceMotionFadesWithoutMoving() throws {
        clearSharedPill()
        defer { clearSharedPill() }
        let (hosted, textView) = try hostedText()
        defer { hosted.close() }

        for reduced in [false, true] {
            let presenter = IOSCopiedPill(reduceMotion: { reduced })
            defer { presenter.remove() }
            presenter.show(from: textView)
            XCTAssertEqual(presenter.lastRise, reduced ? 0 : IOSCopiedPill.entranceRise)
        }
    }

    func testThePillLeavesWhenItsTimeIsUp() throws {
        clearSharedPill()
        defer { clearSharedPill() }
        let (hosted, textView) = try hostedText()
        defer { hosted.close() }
        let clock = PillClock()
        defer { clock.endAll() }
        let presenter = IOSCopiedPill(timer: CopiedFeedbackTimer(sleep: clock.sleep))
        defer { presenter.remove() }

        presenter.show(from: textView)
        XCTAssertTrue(spin { clock.waits == 1 })
        clock.endWait(0)

        XCTAssertTrue(spin { presenter.pill == nil }, "the pill fades out and is removed")
        XCTAssertEqual(pills(in: hosted.window).count, 0)
    }

    /// A copy made while the last pill is fading must not be taken down by that fade finishing.
    func testACopyDuringTheFadeKeepsThePillUp() throws {
        clearSharedPill()
        defer { clearSharedPill() }
        let (hosted, textView) = try hostedText()
        defer { hosted.close() }
        let clock = PillClock()
        defer { clock.endAll() }
        let presenter = IOSCopiedPill(timer: CopiedFeedbackTimer(sleep: clock.sleep))
        defer { presenter.remove() }

        presenter.show(from: textView)
        XCTAssertTrue(spin { clock.waits == 1 })
        clock.endWait(0)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        presenter.show(from: textView)
        RunLoop.main.run(until: Date().addingTimeInterval(IOSCopiedPill.fadeDuration * 3))

        let pill = try XCTUnwrap(presenter.pill, "the newer copy keeps its pill")
        XCTAssertEqual(pill.alpha, 1, accuracy: 0.01)
        XCTAssertEqual(pills(in: hosted.window).count, 1)
    }

    /// A sheet is a view UIKit adds to the window over everything already there. This test window has no
    /// scene, so a real presentation never attaches here; a covering view stands in for it.
    func testThePillGoesAboveWhatCoversTheWindowAsASheetDoes() throws {
        clearSharedPill()
        defer { clearSharedPill() }
        let (hosted, _) = try hostedText()
        defer { hosted.close() }
        let sheet = UIView(frame: hosted.window.bounds)
        hosted.window.addSubview(sheet)
        defer { sheet.removeFromSuperview() }
        let presenter = IOSCopiedPill()
        defer { presenter.remove() }

        presenter.show(from: sheet)
        XCTAssertTrue(hosted.window.subviews.last === presenter.pill, "above a sheet already up")

        let second = UIView(frame: hosted.window.bounds)
        hosted.window.addSubview(second)
        defer { second.removeFromSuperview() }
        presenter.show(from: second)
        XCTAssertTrue(hosted.window.subviews.last === presenter.pill, "raised above a sheet that came after it")
        XCTAssertEqual(pills(in: hosted.window).count, 1)
    }

    // MARK: - Helpers

    /// Clears the shared pill (the one the real views show) and the recorded copies.
    private func clearSharedPill() {
        IOSCopiedPill.shared.remove()
        DeskIOSClipboard.reset()
    }

    private func hostedText() throws -> (HostedController<SingleMessageView>, UITextView) {
        let hosted = HostedController(SingleMessageView(text: LinkFixtures.message, isLocal: false, openURL: LinkRecorder().action))
        hosted.window.makeKeyAndVisible()
        return (hosted, try XCTUnwrap(hosted.textViews.first))
    }

    private func pills(in window: UIWindow) -> [IOSCopiedPill.PillView] {
        window.subviews.compactMap { $0 as? IOSCopiedPill.PillView }
    }

    private func labels(in pill: UIView) -> [String] {
        pill.subviews.flatMap(\.subviews).compactMap { ($0 as? UILabel)?.text }
    }

    private func outermostScrollView(of view: UIView) -> UIScrollView? {
        var found: UIScrollView?
        var node = view.superview
        while let current = node {
            if let scroll = current as? UIScrollView { found = scroll }
            node = current.superview
        }
        return found
    }

    private func spin(timeout: TimeInterval = 10, until condition: () -> Bool) -> Bool {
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
                IOSSelectableRichTextView(
                    text: Array(repeating: "A line of the reply.", count: 80).joined(separator: "\n\n"),
                    isLocal: false,
                    fontSize: 15,
                    foregroundColor: .label,
                    isDark: false
                )
                .fixedSize(horizontal: false, vertical: true)
                .padding(16)
            }
            Color.gray.frame(height: 90)
        }
    }
}
