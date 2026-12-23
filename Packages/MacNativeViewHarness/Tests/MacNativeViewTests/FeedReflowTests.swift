import AppKit
import DeskCore
@testable import MacNativeViews
import SwiftUI
import XCTest

/// The Desk 1.5.2 overlap (JND-132): closing the Agenda rail widened the Feed, but the native text
/// views kept text laid out for the old width, drew it past their frames and over the next message.
/// These tests host real `MacSelectableRichTextView` rows in a window, open and close the rail's
/// 305 pt lane and resize the window, and check every row after each step.
@MainActor
final class FeedReflowTests: XCTestCase {
    private static let windowHeight: CGFloat = 2400

    func testFeedRowsReflowWithoutOverflowOrOverlapAcrossRailAndWindowChanges() {
        let rail = RailState()
        let recorder = LinkRecorder()
        let hosted = HostedWindow(
            FeedColumnView(messages: FeedFixtures.messages, rail: rail, openURL: recorder.action),
            size: NSSize(width: 1200, height: Self.windowHeight)
        )
        defer { hosted.close() }

        let railOpen = checkFeedRows("rail open", hosted)
        rail.reservesLane = false
        MacHarness.settle(hosted.host)
        let railClosed = checkFeedRows("rail closed", hosted)

        // The step must really have widened the Feed by the rail's lane and reflowed the text,
        // otherwise every later check passes vacuously.
        XCTAssertEqual(
            railClosed.textWidth - railOpen.textWidth,
            CGFloat(SidebarSlidePolicy.agendaRailWidth),
            accuracy: 1.5,
            "closing the rail must widen every Feed text view by the 305 pt lane"
        )
        XCTAssertLessThan(railClosed.totalTextHeight, railOpen.totalTextHeight, "wider rows must reflow to fewer lines")

        rail.reservesLane = true
        MacHarness.settle(hosted.host)
        let reopened = checkFeedRows("rail reopened", hosted)
        XCTAssertEqual(reopened.textWidth, railOpen.textWidth, accuracy: 0.5, "reopening restores the original width")
        XCTAssertEqual(reopened.totalTextHeight, railOpen.totalTextHeight, accuracy: 1, "reopening restores the original layout")

        rail.reservesLane = false
        MacHarness.settle(hosted.host)
        checkFeedRows("rail closed again", hosted)

        hosted.resize(to: NSSize(width: 900, height: Self.windowHeight))
        checkFeedRows("window narrowed, rail closed", hosted)
        rail.reservesLane = true
        MacHarness.settle(hosted.host)
        checkFeedRows("window narrow, rail open", hosted)
        rail.reservesLane = false
        MacHarness.settle(hosted.host)
        checkFeedRows("window narrow, rail closed", hosted)
        hosted.resize(to: NSSize(width: 1500, height: Self.windowHeight))
        let widened = checkFeedRows("window widened, rail closed", hosted)
        XCTAssertGreaterThan(widened.textWidth, railClosed.textWidth, "widening the window must widen the rows")
    }

    /// Dragging a divider: the Feed keeps its width as long as it fits the lane (`MacFeedWidthHold`), so few
    /// steps lay text out again, and no step cuts text off or lets rows overlap.
    func testDividerDragReflowsInFewStepsWithoutCuttingText() {
        let drag = DragState()
        let hosted = HostedWindow(
            HeldFeedColumnView(messages: FeedFixtures.messages, drag: drag, openURL: LinkRecorder().action),
            size: NSSize(width: 1200, height: Self.windowHeight)
        )
        defer { hosted.close() }
        let start = checkFeedRows("before the drag", hosted)

        drag.isDividerMoving = true
        var widths: Set<CGFloat> = []
        for lane in stride(from: CGFloat(1180), through: 900, by: -20) {
            hosted.resize(to: NSSize(width: lane, height: Self.windowHeight))
            widths.insert(checkFeedRows("dragged to \(lane) pt", hosted).textWidth)
            let rightEdge = hosted.textViews.map { MacHarness.windowFrame(of: $0).maxX }.max() ?? .infinity
            XCTAssertLessThanOrEqual(rightEdge, lane, "text is cut off at \(lane) pt")
        }
        XCTAssertLessThanOrEqual(widths.count, 7, "15 drag steps must not lay the text out 15 times")

        drag.isDividerMoving = false
        MacHarness.settle(hosted.host)
        let narrow = checkFeedRows("released at 900 pt", hosted)
        XCTAssertEqual(narrow.textWidth, start.textWidth - 300, accuracy: 1.5, "the release takes the lane's exact width")

        drag.isDividerMoving = true
        for lane in stride(from: CGFloat(950), through: 1200, by: 50) {
            hosted.resize(to: NSSize(width: lane, height: Self.windowHeight))
            XCTAssertEqual(checkFeedRows("dragged back to \(lane) pt", hosted).textWidth, narrow.textWidth, accuracy: 0.5)
        }
        drag.isDividerMoving = false
        MacHarness.settle(hosted.host)
        let wide = checkFeedRows("released at 1200 pt", hosted)
        XCTAssertEqual(wide.textWidth, start.textWidth, accuracy: 0.5)
        XCTAssertEqual(wide.totalTextHeight, start.totalTextHeight, accuracy: 1)
    }

    func testWindowEdgeDragTakesTheNewWidthWhenItEnds() {
        let hosted = HostedWindow(
            HeldFeedColumnView(messages: FeedFixtures.messages, drag: DragState(), openURL: LinkRecorder().action),
            size: NSSize(width: 900, height: Self.windowHeight)
        )
        defer { hosted.close() }
        let start = checkFeedRows("before the resize", hosted)

        NotificationCenter.default.post(name: NSWindow.willStartLiveResizeNotification, object: hosted.window)
        hosted.resize(to: NSSize(width: 1100, height: Self.windowHeight))
        XCTAssertEqual(checkFeedRows("resizing", hosted).textWidth, start.textWidth, accuracy: 0.5)

        NotificationCenter.default.post(name: NSWindow.didEndLiveResizeNotification, object: hosted.window)
        MacHarness.settle(hosted.host)
        XCTAssertEqual(checkFeedRows("resized", hosted).textWidth, start.textWidth + 200, accuracy: 1.5)
    }
}
