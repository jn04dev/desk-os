import AppKit
import DeskCore
@testable import MacNativeViews
import SwiftUI
import XCTest

/// The Desk 1.5.2 overlap (JND-132): closing the Agenda rail widened the Feed, but the native text
/// views kept text laid out for the old width, drew it past their frames and over the next message.
/// These tests host real `MacSelectableRichTextView` rows in a window, open and close the rail's
/// lane, drag the sidebars' dividers and resize the window, and check every row after each step.
@MainActor
final class FeedReflowTests: XCTestCase {
    private static let windowHeight: CGFloat = 2400

    func testFeedRowsReflowWithoutOverflowOrOverlapAcrossRailAndWindowChanges() {
        checkReflow(railWidth: CGFloat(SidebarSlidePolicy.agendaRailWidth))
    }

    /// The same with the rail dragged to its narrowest and its widest (JND-202).
    func testFeedRowsReflowBesideAResizedRail() {
        let range = SidebarWidthPolicy.range(.agenda)
        checkReflow(railWidth: CGFloat(range.lowerBound))
        checkReflow(railWidth: CGFloat(range.upperBound))
    }

    private func checkReflow(railWidth: CGFloat) {
        let rail = RailState()
        rail.width = railWidth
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
            railWidth,
            accuracy: 1.5,
            "closing the rail must widen every Feed text view by the rail's lane"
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

    // MARK: - Dragging the sidebars' own dividers (JND-202)

    private func workspace(_ widths: SidebarWidths, width: CGFloat = 1440) -> (HostedWindow<some View>, WorkspaceState) {
        let state = WorkspaceState()
        state.widths = widths
        let view = SlidingWorkspaceView(messages: FeedFixtures.messages, state: state)
            // The test process is never the active app, and gestures skip the events of an inactive window.
            .allowsWindowActivationEvents(true)
        return (HostedWindow(view, size: NSSize(width: width, height: 3200)), state)
    }

    private func frame(_ name: String, _ hosted: HostedWindow<some View>) throws -> NSRect {
        MacHarness.windowFrame(of: try XCTUnwrap(hosted.marker(name), name))
    }

    /// The middle of a sidebar's divider.
    private func grip(_ sidebar: WorkspaceSidebars.Sidebar, _ hosted: HostedWindow<some View>) throws -> NSPoint {
        let half = MacEdgeResizeDivider.hitWidth / 2
        let x = sidebar == .spaces ? try frame("spaces", hosted).maxX - half : try frame("agenda", hosted).minX + half
        return NSPoint(x: x, y: 1600)
    }

    private func send(_ type: NSEvent.EventType, _ point: NSPoint, _ hosted: HostedWindow<some View>) {
        hosted.window.sendEvent(MacHarness.mouseEvent(type, at: point, in: hosted.window))
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
    }

    /// SwiftUI draws a dragged width on a later turn of the run loop, on a loaded machine later than
    /// `send` waits. Turns it until the divider is at `x`; the caller still asserts where it is.
    private func waitForGrip(_ sidebar: WorkspaceSidebars.Sidebar, at x: CGFloat, _ hosted: HostedWindow<some View>) throws {
        let deadline = Date().addingTimeInterval(5)
        while try abs(grip(sidebar, hosted).x - x) > 0.01, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            hosted.host.layoutSubtreeIfNeeded()
        }
    }

    private func checkSeams(_ step: String, _ hosted: HostedWindow<some View>) throws {
        let column = try frame("column", hosted)
        XCTAssertEqual(try frame("spaces", hosted).maxX, column.minX, accuracy: 0.01, "[\(step)] Spaces sidebar and Feed")
        XCTAssertEqual(try frame("agenda", hosted).minX, column.maxX, accuracy: 0.01, "[\(step)] Feed and Agenda rail")
        let textEnd = hosted.textViews.map { MacHarness.windowFrame(of: $0).maxX }.max() ?? .infinity
        XCTAssertLessThanOrEqual(textEnd, column.maxX, "[\(step)] text under the rail")
    }

    func testDraggingASidebarDividerKeepsTheFeedStillUntilTheRelease() throws {
        for sidebar in WorkspaceSidebars.Sidebar.allCases {
            let (hosted, state) = workspace(SidebarWidths())
            defer { hosted.close() }
            let start = checkFeedRows("\(sidebar) before the drag", hosted)
            let from = try grip(sidebar, hosted)
            let outwards: CGFloat = sidebar == .spaces ? 1 : -1
            let standard = SidebarWidthPolicy.defaultWidth(sidebar)

            send(.leftMouseDown, from, hosted)
            var textWidths: Set<CGFloat> = []
            let steps = Array(stride(from: CGFloat(10), through: 130, by: 10)) + Array(stride(from: CGFloat(120), through: 90, by: -10))
            for step in steps {
                send(.leftMouseDragged, NSPoint(x: from.x + outwards * step, y: from.y), hosted)
                XCTAssertTrue(state.isDividerMoving)
                XCTAssertEqual(state.widths[sidebar], standard + Double(step), "[\(sidebar) +\(step)] follows the mouse")
                try waitForGrip(sidebar, at: from.x + outwards * step, hosted)
                XCTAssertEqual(try grip(sidebar, hosted).x, from.x + outwards * step, accuracy: 0.01, "[\(sidebar) +\(step)] the divider is under it")
                textWidths.insert(checkFeedRows("\(sidebar) +\(step)", hosted).textWidth)
                try checkSeams("\(sidebar) +\(step)", hosted)
            }
            XCTAssertLessThanOrEqual(textWidths.count, 4, "17 drag steps must not lay the text out 17 times")
            XCTAssertEqual(state.saved, [], "nothing is saved during the drag")

            send(.leftMouseUp, NSPoint(x: from.x + outwards * 90, y: from.y), hosted)
            MacHarness.settle(hosted.host)
            XCTAssertFalse(state.isDividerMoving)
            XCTAssertEqual(state.saved, [sidebar], "saved once, at the release")
            let end = checkFeedRows("\(sidebar) released", hosted)
            try checkSeams("\(sidebar) released", hosted)
            XCTAssertEqual(end.textWidth, start.textWidth - 90, accuracy: 0.5, "the release takes the lane's exact width")
            XCTAssertEqual(end.textWidth, try frame("column", hosted).width - 76, accuracy: 0.5, "the text fills its column")
        }
    }

    func testADragStopsAtTheLimitsAndLeavesTheWorkspaceItsMinimum() throws {
        for sidebar in WorkspaceSidebars.Sidebar.allCases {
            let (hosted, state) = workspace(SidebarWidths(), width: 1040)
            defer { hosted.close() }
            let from = try grip(sidebar, hosted)
            let outwards: CGFloat = sidebar == .spaces ? 1 : -1
            let other: WorkspaceSidebars.Sidebar = sidebar == .spaces ? .agenda : .spaces
            send(.leftMouseDown, from, hosted)
            send(.leftMouseDragged, NSPoint(x: from.x + outwards * 330, y: from.y), hosted)
            XCTAssertEqual(try frame("column", hosted).width, 360, "[\(sidebar)] stops where the workspace has its minimum")
            send(.leftMouseDragged, NSPoint(x: from.x - outwards * 200, y: from.y), hosted)
            XCTAssertEqual(state.widths[sidebar], SidebarWidthPolicy.range(sidebar).lowerBound)
            send(.leftMouseUp, NSPoint(x: from.x - outwards * 200, y: from.y), hosted)
            MacHarness.settle(hosted.host)
            XCTAssertEqual(state.widths[other], SidebarWidthPolicy.defaultWidth(other), "the other sidebar keeps its width")
            checkFeedRows("\(sidebar) at its minimum", hosted)
            try checkSeams("\(sidebar) at its minimum", hosted)
        }
    }

    func testADoubleClickRestoresTheDefaultWidth() throws {
        let (hosted, state) = workspace(SidebarWidths(spaces: 400, agenda: 480))
        defer { hosted.close() }
        for sidebar in WorkspaceSidebars.Sidebar.allCases {
            let point = try grip(sidebar, hosted)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp, .leftMouseDown, .leftMouseUp] {
                send(type, point, hosted)
            }
            MacHarness.settle(hosted.host)
            XCTAssertEqual(state.widths[sidebar], SidebarWidthPolicy.defaultWidth(sidebar))
            XCTAssertFalse(state.isDividerMoving)
        }
        XCTAssertEqual(state.saved, [.spaces, .agenda])
        let reset = checkFeedRows("both reset", hosted)
        try checkSeams("both reset", hosted)
        XCTAssertEqual(reset.textWidth, 1440 - 251 - 305 - 76, accuracy: 0.5)
    }

    /// A closed sidebar stays mounted, so nothing but `isEnabled` tells its divider that the drag is over.
    func testClosingASidebarUnderTheMouseEndsTheDragAndFreesTheCursor() throws {
        for sidebar in WorkspaceSidebars.Sidebar.allCases {
            let (hosted, state) = workspace(SidebarWidths())
            defer { hosted.close() }
            let cursor = NSCursor.current
            let from = try grip(sidebar, hosted)
            let to = NSPoint(x: from.x + (sidebar == .spaces ? 40 : -40), y: from.y)
            send(.leftMouseDown, from, hosted)
            send(.leftMouseDragged, to, hosted)
            XCTAssertTrue(state.isDividerMoving)
            XCTAssertEqual(NSCursor.current, NSCursor.resizeLeftRight, "[\(sidebar)] the resize cursor shows during the drag")
            state.sidebars.setExpanded(false, sidebar)
            MacHarness.settle(hosted.host)
            XCTAssertFalse(state.isDividerMoving, "[\(sidebar)] the Feed must not wait for a drag that is over")
            XCTAssertEqual(NSCursor.current, cursor, "[\(sidebar)] the resize cursor is stuck")
            send(.leftMouseUp, to, hosted)
            MacHarness.settle(hosted.host)
            XCTAssertEqual(state.saved, [sidebar])
            XCTAssertEqual(NSCursor.current, cursor, "[\(sidebar)] popped once, not twice")
            checkFeedRows("\(sidebar) closed during a drag", hosted)
        }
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
