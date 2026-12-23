import AppKit
import DeskCore
@testable import MacNativeViews
import SwiftUI
import XCTest

/// JND-137: the Spaces sidebar, the Agenda rail and the split file preview slide in lockstep with the Feed. The
/// app's own layout (`MacEdgeSlide`), width hold and text views run here in a real window. At every step no text
/// may leave its frame, no row may touch the next, and each panel must meet the Feed at one edge.
@MainActor
final class SidebarSlideTests: XCTestCase {
    private typealias Panel = WorkspaceState.Panel
    private static let windowWidth: CGFloat = 1180

    // MARK: - Step by step

    func testSpacesSidebarSteps() throws {
        try stepThrough("spaces slide", from: [.spaces: 1, .agenda: 1], to: [.spaces: 0, .agenda: 1])
    }

    func testAgendaRailSteps() throws {
        try stepThrough("agenda slide", from: [.spaces: 1, .agenda: 1], to: [.spaces: 1, .agenda: 0])
    }

    func testBothSidebarsStep() throws {
        try stepThrough("both slide", from: [.spaces: 1, .agenda: 1], to: [.spaces: 0, .agenda: 0])
    }

    func testBothSidebarsHideWhileAFilePreviewOpensSteps() throws {
        try stepThrough("preview opens", from: [.spaces: 1, .agenda: 1, .preview: 0], to: [.spaces: 0, .agenda: 0, .preview: 1])
    }

    // MARK: - The running animation

    func testLiveSlidesStayInLockstep() throws {
        let (hosted, state) = host()
        defer { hosted.close() }
        let rows = hosted.textViews.map { ObjectIdentifier($0) }
        let markers = (Panel.allCases.map(\.rawValue) + ["column"]).map { hosted.marker($0).map { ObjectIdentifier($0) } }
        let open = checkFeedRows("live, at rest", hosted)

        let toggles: [(String, () -> Void)] = [
            ("spaces closes", { state.sidebars.setExpanded(false, .spaces) }),
            ("spaces opens", { state.sidebars.setExpanded(true, .spaces) }),
            ("agenda closes", { state.sidebars.setExpanded(false, .agenda) }),
            ("agenda opens", { state.sidebars.setExpanded(true, .agenda) }),
            ("preview opens, sidebars hide", { state.hasPreviewRequest = true }),
            ("preview closes, sidebars return", { state.hasPreviewRequest = false }),
        ]
        for (name, toggle) in toggles {
            let start = try column(hosted).width
            let widths = try follow(name, hosted, state, toggle)
            let end = try column(hosted).width
            // A slow runner may show only a few frames, but never just the last one.
            XCTAssertGreaterThan(widths.count, 1, "[\(name)] the Feed must pass widths between the ends, not snap")
            if name.contains("preview") {
                // Half of the space the Spaces sidebar gives back goes to the preview, so the Feed is up to 16 pt
                // wider on the way. More would mean the three slides are not in step.
                for width in widths {
                    XCTAssertTrue((min(start, end)...max(start, end) + 16).contains(width), "[\(name)] \(width) pt between \(start) and \(end)")
                }
            } else {
                XCTAssertEqual(widths, start < end ? widths.sorted() : widths.sorted(by: >), "[\(name)] never turns back")
            }
        }

        let back = checkFeedRows("live, back at rest", hosted)
        XCTAssertEqual(back.textWidth, open.textWidth)
        XCTAssertEqual(back.totalTextHeight, open.totalTextHeight)
        // Nothing was rebuilt on the way: a new view would mean a lost scroll position, draft or terminal.
        XCTAssertEqual(hosted.textViews.map { ObjectIdentifier($0) }, rows)
        XCTAssertEqual((Panel.allCases.map(\.rawValue) + ["column"]).map { hosted.marker($0).map { ObjectIdentifier($0) } }, markers)
    }

    func testRapidTogglesEndWhereTheyShould() throws {
        let (hosted, state) = host()
        defer { hosted.close() }
        let start = try column(hosted)
        for round in 0..<6 {
            try follow("interrupted \(round)", hosted, state, for: 0.07) {
                state.sidebars.setExpanded(!state.sidebars.isExpanded(.spaces), .spaces)
                state.sidebars.setExpanded(!state.sidebars.isExpanded(.agenda), .agenda)
            }
        }
        try follow("preview opened and closed at once", hosted, state, for: 0.07) { state.hasPreviewRequest = true }
        try follow("settles", hosted, state) { state.hasPreviewRequest = false }
        XCTAssertEqual(try column(hosted), start)
        checkFeedRows("after rapid toggles", hosted)
    }

    func testReduceMotionChangesPlaceAtOnce() throws {
        let (hosted, state) = host(reduceMotion: true)
        defer { hosted.close() }
        XCTAssertEqual(try follow("reduced", hosted, state) { state.sidebars.setExpanded(false, .agenda) }.count, 1)
        XCTAssertEqual(try follow("reduced back", hosted, state) { state.sidebars.setExpanded(true, .agenda) }.count, 1)
    }

    func testACoveredFeedTakesItsNewWidthOnlyOnce() throws {
        let (hosted, state) = host()
        defer { hosted.close() }
        state.isFeedVisible = false
        MacHarness.settle(hosted.host)
        let before = hosted.textViews.map(\.frame.width).max() ?? 0
        var widths: Set<CGFloat> = []
        try follow("covered", hosted, state, rows: false, each: { widths.insert(hosted.textViews.map(\.frame.width).max() ?? 0) }) {
            state.sidebars.setExpanded(false, .agenda)
        }
        XCTAssertEqual(widths, [before, before + CGFloat(SidebarSlidePolicy.agendaRailWidth)], "nobody sees the steps between")
    }

    func testAFollowingFeedStaysAtItsBottomInEveryFrame() throws {
        let messages = (0..<5).flatMap { _ in FeedFixtures.messages }
        let (hosted, state) = host(messages: messages, height: 700)
        defer { hosted.close() }
        let scroll = try XCTUnwrap(hosted.scrollView())
        // SwiftUI holds the initial bottom position by itself until the user scrolls, so scroll.
        for _ in 0..<40 {
            let wheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 160, wheel2: 0, wheel3: 0))
            scroll.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: wheel)))
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        MacHarness.settle(hosted.host)
        let clip = scroll.contentView
        clip.scroll(to: NSPoint(x: 0, y: (scroll.documentView?.frame.height ?? 0) - clip.bounds.height))
        scroll.reflectScrolledClipView(clip)
        MacHarness.settle(hosted.host)
        for isExpanded in [false, true, false, true] {
            var trail: CGFloat = 0
            try follow("following", hosted, state, rows: false, each: {
                trail = max(trail, (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.maxY)
            }) {
                state.sidebars.setExpanded(isExpanded, .spaces)
                state.sidebars.setExpanded(isExpanded, .agenda)
            }
            XCTAssertLessThanOrEqual(trail, 2, "the latest message left the bottom by \(trail) pt during the slide")
        }
    }

    // MARK: - Helpers

    private func host(
        messages: [String] = FeedFixtures.messages, height: CGFloat = 3200, reduceMotion: Bool = false
    ) -> (HostedWindow<some View>, WorkspaceState) {
        let state = WorkspaceState()
        let view = SlidingWorkspaceView(messages: messages, state: state)
            .environment(\._accessibilityReduceMotion, reduceMotion)
        return (HostedWindow(view, size: NSSize(width: Self.windowWidth, height: height)), state)
    }

    private func frame(_ name: String, _ hosted: HostedWindow<some View>) throws -> NSRect {
        MacHarness.windowFrame(of: try XCTUnwrap(hosted.marker(name), name))
    }

    private func column(_ hosted: HostedWindow<some View>) throws -> NSRect {
        try frame("column", hosted)
    }

    /// Every panel meets its neighbour at one edge, and no text passes the Feed's own edge.
    private func checkSeams(_ step: String, _ hosted: HostedWindow<some View>) throws {
        let column = try column(hosted)
        let spaces = try frame("spaces", hosted)
        let agenda = try frame("agenda", hosted)
        let preview = try frame("preview", hosted)
        XCTAssertEqual(spaces.maxX, column.minX, accuracy: 0.01, "[\(step)] Spaces sidebar and Feed")
        XCTAssertEqual(agenda.minX, column.maxX, accuracy: 0.01, "[\(step)] Feed and Agenda rail")
        XCTAssertGreaterThanOrEqual(agenda.maxX + 0.01, preview.minX, "[\(step)] Agenda rail and preview")
        XCTAssertGreaterThanOrEqual(preview.maxX + 0.01, Self.windowWidth, "[\(step)] preview and window edge")
        XCTAssertEqual(spaces.width, SlidingWorkspaceView.sidebarWidth, "[\(step)] the sidebar moves, it is not squeezed")
        XCTAssertEqual(agenda.width, CGFloat(SidebarSlidePolicy.agendaRailWidth), "[\(step)] the rail moves, it is not squeezed")
        let textEnd = hosted.textViews.map { MacHarness.windowFrame(of: $0).maxX }.max() ?? .infinity
        XCTAssertLessThanOrEqual(textEnd, column.maxX, "[\(step)] text under the rail")
    }

    /// Stands still at every tenth of the way there and back.
    private func stepThrough(_ name: String, from start: [Panel: CGFloat], to end: [Panel: CGFloat]) throws {
        let state = WorkspaceState()
        state.progress = start
        let hosted = HostedWindow(
            SlidingWorkspaceView(messages: FeedFixtures.messages, state: state),
            size: NSSize(width: Self.windowWidth, height: 3200)
        )
        defer { hosted.close() }
        var widths: [Int: CGFloat] = [:]
        for tenth in Array(0...10) + Array((0...9).reversed()) {
            let part = CGFloat(tenth) / 10
            state.progress = Dictionary(uniqueKeysWithValues: Panel.allCases.map { panel in
                let (from, to) = (start[panel] ?? 0, end[panel] ?? 0)
                return (panel, from + (to - from) * part)
            })
            MacHarness.settle(hosted.host, minimum: 0.05)
            let step = "\(name) \(tenth * 10)%"
            let summary = checkFeedRows(step, hosted)
            try checkSeams(step, hosted)
            XCTAssertEqual(summary.textWidth, try column(hosted).width - 76, accuracy: 0.5, "[\(step)] the text fills its column")
            if let there = widths[tenth] {
                XCTAssertEqual(summary.textWidth, there, "[\(step)] the way back passes the same widths")
            }
            widths[tenth] = summary.textWidth
        }
        XCTAssertGreaterThan(Set(widths.values).count, 5, "the steps must really change the Feed's width")
    }

    /// Runs `change` and checks every frame the window shows until the slide is over (or only for the time until
    /// an `interruption`). Returns the Feed's widths.
    @discardableResult
    private func follow(
        _ name: String,
        _ hosted: HostedWindow<some View>,
        _ state: WorkspaceState,
        for interruption: TimeInterval? = nil,
        rows: Bool = true,
        each: () -> Void = {},
        _ change: () -> Void
    ) throws -> [CGFloat] {
        var widths: [CGFloat] = []
        var last = try column(hosted)
        change()
        let start = Date()
        var lastChange = start
        let duration = interruption ?? SidebarSlidePolicy.duration + 0.1
        // A slide that has shown nothing new for a while is over.
        while Date().timeIntervalSince(start) < duration || (interruption == nil && Date().timeIntervalSince(lastChange) < 0.2) {
            RunLoop.main.run(until: Date().addingTimeInterval(0.002))
            let now = try column(hosted)
            each()
            guard now != last else { continue }
            lastChange = Date()
            last = now
            widths.append(now.width)
            let step = "\(name) \(now.width) pt"
            if rows { checkFeedRows(step, hosted) }
            try checkSeams(step, hosted)
        }
        return widths
    }
}
