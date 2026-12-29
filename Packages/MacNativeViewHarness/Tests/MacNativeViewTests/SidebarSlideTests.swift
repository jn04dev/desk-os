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

    // MARK: - Resized sidebars (JND-202)

    private static let resized: [(name: String, widths: SidebarWidths)] = [
        ("minimum", SidebarWidths(spaces: 200, agenda: 260)),
        ("custom", SidebarWidths(spaces: 317, agenda: 411)),
        ("maximum", SidebarWidths(spaces: 440, agenda: 520)),
    ]

    func testResizedSidebarsStep() throws {
        for (name, widths) in Self.resized {
            try stepThrough(
                "\(name) widths slide", from: [.spaces: 1, .agenda: 1], to: [.spaces: 0, .agenda: 0],
                widths: widths, windowWidth: 1500
            )
        }
    }

    func testResizedSidebarsStayInLockstepWhileTheySlide() throws {
        for (name, widths) in Self.resized {
            let (hosted, state) = host(widths: widths, windowWidth: 1500)
            defer { hosted.close() }
            let open = checkFeedRows("\(name) at rest", hosted)
            for sidebar in WorkspaceSidebars.Sidebar.allCases {
                for isExpanded in [false, true] {
                    let feed = try follow("\(name) \(sidebar) to \(isExpanded)", hosted, state) {
                        state.sidebars.setExpanded(isExpanded, sidebar)
                    }
                    XCTAssertGreaterThan(feed.count, 1, "[\(name)] the Feed must pass widths between the ends")
                    XCTAssertEqual(feed, isExpanded ? feed.sorted(by: >) : feed.sorted(), "[\(name)] never turns back")
                }
            }
            XCTAssertEqual(checkFeedRows("\(name) back at rest", hosted).totalTextHeight, open.totalTextHeight)
        }
    }

    /// Too small a window for both chosen widths: the Agenda rail gives way, and takes its width back in step with
    /// the Spaces slide that makes the room.
    func testASidebarTakesItsWidthBackInStepWithTheSlide() throws {
        let (hosted, state) = host(widths: SidebarWidths(spaces: 440, agenda: 520))
        defer { hosted.close() }
        XCTAssertEqual(try column(hosted).width, 360)
        XCTAssertEqual(try frame("agenda", hosted).width, 374)
        let slides: [(isExpanded: Bool, agenda: CGFloat, column: CGFloat)] = [(false, 520, 660), (true, 374, 360)]
        for (isExpanded, agendaEnd, columnEnd) in slides {
            var agendaWidths: [CGFloat] = []
            let feed = try follow("spaces to \(isExpanded)", hosted, state, fixedPanels: false, each: {
                let width = hosted.marker("agenda")?.frame.width ?? 0
                if agendaWidths.last != width { agendaWidths.append(width) }
            }) {
                state.sidebars.setExpanded(isExpanded, .spaces)
            }
            XCTAssertGreaterThan(agendaWidths.count, 2, "the rail must pass widths between the ends, not snap")
            XCTAssertEqual(agendaWidths, isExpanded ? agendaWidths.sorted(by: >) : agendaWidths.sorted())
            XCTAssertEqual(agendaWidths.last, agendaEnd)
            XCTAssertEqual(feed.last, columnEnd)
            // Two whole-point roundings on the way.
            XCTAssertGreaterThanOrEqual(feed.min() ?? 0, 359, "the workspace is never crushed")
        }
    }

    func testANarrowWindowKeepsTheWorkspaceAndAWideOneGivesTheWidthsBack() throws {
        let (hosted, state) = host(widths: SidebarWidths(spaces: 400, agenda: 480), windowWidth: 1500)
        defer { hosted.close() }
        for width in [1240, 1100, 960, 820, 1000, 1500] as [CGFloat] {
            hosted.resize(to: NSSize(width: width, height: 3200))
            checkFeedRows("window \(width) pt", hosted)
            // 400 + 6 + 480 + 360: from there on both have their chosen widths.
            try checkSeams("window \(width) pt", hosted, state, fixedPanels: width >= 1246)
            XCTAssertGreaterThanOrEqual(try column(hosted).width, 360, "window \(width) pt")
        }
        XCTAssertEqual(state.widths, SidebarWidths(spaces: 400, agenda: 480), "the chosen widths are kept")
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
        messages: [String] = FeedFixtures.messages, height: CGFloat = 3200, reduceMotion: Bool = false,
        widths: SidebarWidths? = nil, windowWidth: CGFloat = SidebarSlideTests.windowWidth
    ) -> (HostedWindow<some View>, WorkspaceState) {
        let state = WorkspaceState()
        if let widths { state.widths = widths }
        let view = SlidingWorkspaceView(messages: messages, state: state)
            .environment(\._accessibilityReduceMotion, reduceMotion)
        return (HostedWindow(view, size: NSSize(width: windowWidth, height: height)), state)
    }

    private func frame(_ name: String, _ hosted: HostedWindow<some View>) throws -> NSRect {
        MacHarness.windowFrame(of: try XCTUnwrap(hosted.marker(name), name))
    }

    private func column(_ hosted: HostedWindow<some View>) throws -> NSRect {
        try frame("column", hosted)
    }

    /// Every panel meets its neighbour at one edge, and no text passes the Feed's own edge.
    /// - Parameter fixedPanels: false when the window has no room for the chosen widths.
    private func checkSeams(
        _ step: String, _ hosted: HostedWindow<some View>, _ state: WorkspaceState, fixedPanels: Bool = true
    ) throws {
        let column = try column(hosted)
        let spaces = try frame("spaces", hosted)
        let agenda = try frame("agenda", hosted)
        let preview = try frame("preview", hosted)
        XCTAssertEqual(spaces.maxX, column.minX, accuracy: 0.01, "[\(step)] Spaces sidebar and Feed")
        XCTAssertEqual(agenda.minX, column.maxX, accuracy: 0.01, "[\(step)] Feed and Agenda rail")
        XCTAssertGreaterThanOrEqual(agenda.maxX + 0.01, preview.minX, "[\(step)] Agenda rail and preview")
        XCTAssertGreaterThanOrEqual(preview.maxX + 0.01, hosted.host.frame.width, "[\(step)] preview and window edge")
        if fixedPanels {
            XCTAssertEqual(spaces.width, CGFloat(state.widths[.spaces]) + 6, "[\(step)] the sidebar moves, it is not squeezed")
            XCTAssertEqual(agenda.width, CGFloat(state.widths[.agenda]), "[\(step)] the rail moves, it is not squeezed")
        }
        let textEnd = hosted.textViews.map { MacHarness.windowFrame(of: $0).maxX }.max() ?? .infinity
        XCTAssertLessThanOrEqual(textEnd, column.maxX, "[\(step)] text under the rail")
    }

    /// Stands still at every tenth of the way there and back.
    private func stepThrough(
        _ name: String, from start: [Panel: CGFloat], to end: [Panel: CGFloat],
        widths chosen: SidebarWidths? = nil, windowWidth: CGFloat = SidebarSlideTests.windowWidth
    ) throws {
        let state = WorkspaceState()
        if let chosen { state.widths = chosen }
        state.progress = start
        let hosted = HostedWindow(
            SlidingWorkspaceView(messages: FeedFixtures.messages, state: state),
            size: NSSize(width: windowWidth, height: 3200)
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
            try checkSeams(step, hosted, state)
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
        fixedPanels: Bool = true,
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
            try checkSeams(step, hosted, state, fixedPanels: fixedPanels)
        }
        return widths
    }
}
