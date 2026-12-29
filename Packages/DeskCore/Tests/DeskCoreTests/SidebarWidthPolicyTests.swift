import Foundation
import Testing
@testable import DeskCore

/// JND-202: the Spaces sidebar and the Agenda rail take the width the user drags them to, and never crush the
/// workspace between them.
@Suite("Mac sidebar widths (JND-202)")
struct SidebarWidthPolicyTests {
    private typealias Sidebar = WorkspaceSidebars.Sidebar
    private static let center = SidebarWidthPolicy.minimumCenter
    private static let divider = SidebarWidthPolicy.dividerWidth

    private static func sidebars(_ open: Set<WorkspaceSidebars.Sidebar>, preview: Bool = false) -> WorkspaceSidebars {
        var sidebars = WorkspaceSidebars()
        sidebars.filePreviewChanged(isOpen: preview, autoHides: false)
        for sidebar in Sidebar.allCases { sidebars.setExpanded(open.contains(sidebar), sidebar) }
        return sidebars
    }

    private static func fit(
        _ container: Double, _ chosen: SidebarWidths = SidebarWidths(),
        open: Set<WorkspaceSidebars.Sidebar> = [.spaces, .agenda], preview: Bool = false
    ) -> SidebarFit {
        SidebarFit(containerWidth: container, chosen: chosen, sidebars: sidebars(open, preview: preview))
    }

    private static func centerWidth(_ container: Double, _ fit: SidebarFit) -> Double {
        container - fit.spaces - divider - fit.agenda
    }

    private static func widths(_ spaces: Double, _ agenda: Double, last: WorkspaceSidebars.Sidebar) -> SidebarWidths {
        var widths = SidebarWidths(spaces: spaces, agenda: agenda)
        widths.resize(last, to: widths[last])
        return widths
    }

    // MARK: - Defaults and limits

    @Test("Defaults and limits are the ones Jake asked for")
    func defaults() {
        let widths = SidebarWidths()
        #expect(widths[.spaces] == 245)
        #expect(widths[.agenda] == 305)
        #expect(widths[.agenda] == SidebarSlidePolicy.agendaRailWidth)
        #expect(SidebarWidthPolicy.range(.spaces) == 200...440)
        #expect(SidebarWidthPolicy.range(.agenda) == 260...520)
        #expect(SidebarWidthPolicy.minimumCenter == 360)
    }

    @Test("A width is kept in whole points inside its sidebar's range", arguments: [
        (WorkspaceSidebars.Sidebar.spaces, 10.0, 200.0), (.spaces, 200, 200), (.spaces, 311.4, 311), (.spaces, 440, 440),
        (.spaces, 900, 440), (.spaces, .nan, 245), (.spaces, .infinity, 245),
        (.agenda, -4, 260), (.agenda, 260, 260), (.agenda, 400.6, 401), (.agenda, 520, 520), (.agenda, 521, 520), (.agenda, .nan, 305),
    ])
    func clamping(sidebar: WorkspaceSidebars.Sidebar, width: Double, expected: Double) {
        #expect(SidebarWidthPolicy.clamped(width, sidebar) == expected)
        var widths = SidebarWidths()
        widths.resize(sidebar, to: width)
        #expect(widths[sidebar] == expected)
    }

    // MARK: - Dragging

    @Test("Dragging right widens the Spaces sidebar and narrows the Agenda rail")
    func dragDirections() {
        #expect(SidebarWidthPolicy.dragged(.spaces, from: 245, translation: 40, limit: 440) == 285)
        #expect(SidebarWidthPolicy.dragged(.spaces, from: 245, translation: -30, limit: 440) == 215)
        #expect(SidebarWidthPolicy.dragged(.agenda, from: 305, translation: 40, limit: 520) == 265)
        #expect(SidebarWidthPolicy.dragged(.agenda, from: 305, translation: -40, limit: 520) == 345)
    }

    @Test("A drag stops at the range and at the window's limit")
    func dragLimits() {
        #expect(SidebarWidthPolicy.dragged(.spaces, from: 245, translation: 999, limit: 440) == 440)
        #expect(SidebarWidthPolicy.dragged(.spaces, from: 245, translation: 999, limit: 300) == 300)
        #expect(SidebarWidthPolicy.dragged(.spaces, from: 245, translation: -999, limit: 440) == 200)
        #expect(SidebarWidthPolicy.dragged(.agenda, from: 305, translation: 999, limit: 520) == 260)
        #expect(SidebarWidthPolicy.dragged(.agenda, from: 305, translation: -999, limit: 410) == 410)
        // A window too small for the minimums holds the sidebar below its own.
        #expect(SidebarWidthPolicy.dragged(.agenda, from: 256, translation: -50, limit: 256) == 256)
    }

    @Test("The dragged divider stays under the mouse there and back, and the workspace keeps its minimum", arguments: [
        (WorkspaceSidebars.Sidebar.spaces, 1180.0), (.agenda, 1180), (.spaces, 1000), (.agenda, 1000), (.spaces, 1600), (.agenda, 1600),
    ])
    func dragTracksTheMouse(sidebar: WorkspaceSidebars.Sidebar, container: Double) {
        let other: Sidebar = sidebar == .spaces ? .agenda : .spaces
        // The other sidebar was sized last and both ask for all they can get: the hardest start.
        var chosen = Self.widths(440, 520, last: other)
        let before = Self.fit(container, chosen)
        let (start, limit) = (before[sidebar], before.limit(sidebar))
        for step in Array(stride(from: 0.0, through: -400, by: -7)) + Array(stride(from: -400.0, through: 60, by: 7)) {
            let translation = sidebar == .spaces ? step : -step
            let width = SidebarWidthPolicy.dragged(sidebar, from: start, translation: translation, limit: limit)
            chosen.resize(sidebar, to: width)
            let fit = Self.fit(container, chosen)
            #expect(fit[sidebar] == width, "at \(step)")
            #expect(Self.centerWidth(container, fit) >= Self.center, "at \(step)")
            #expect(fit[other] >= before[other], "the other sidebar never loses width to a drag")
        }
    }

    @Test("Taking hold of a divider moves nothing, whichever sidebar was sized last")
    func dragStartsWhereItIs() {
        for container in stride(from: 820.0, through: 1700, by: 10) {
            for (last, dragged) in [(Sidebar.spaces, Sidebar.agenda), (.agenda, .spaces)] {
                var chosen = Self.widths(440, 520, last: last)
                let before = Self.fit(container, chosen)
                guard SidebarWidthPolicy.range(dragged).contains(before[dragged]) else { continue }
                chosen.resize(dragged, to: before[dragged])
                let after = Self.fit(container, chosen)
                #expect(after.spaces == before.spaces && after.agenda == before.agenda, "\(dragged) at \(container)")
            }
        }
    }

    @Test("A double-click brings back the default width of that sidebar only")
    func reset() {
        var widths = SidebarWidths(spaces: 400, agenda: 480)
        widths.reset(.agenda)
        #expect(widths[.agenda] == 305 && widths[.spaces] == 400)
        #expect(widths.lastResized == .agenda)
        widths.reset(.spaces)
        #expect(widths[.agenda] == 305 && widths[.spaces] == 245)
    }

    // MARK: - Fitting a window

    @Test("A window with room shows the chosen widths")
    func roomForBoth() {
        let standard = Self.fit(1180)
        #expect(standard.spaces == 245 && standard.agenda == 305)
        let wide = Self.fit(1440, SidebarWidths(spaces: 440, agenda: 520))
        #expect(wide.spaces == 440 && wide.agenda == 520)
        #expect(wide.limit(.spaces) == 440 && wide.limit(.agenda) == 520)
    }

    @Test("At every window size the workspace keeps 360 pt, and narrowing never makes a sidebar jump")
    func centerIsNeverCrushed() {
        let choices: [(Double, Double)] = [(245, 305), (200, 260), (440, 520), (440, 260), (200, 520), (317, 411)]
        let openings: [Set<Sidebar>] = [[.spaces, .agenda], [.spaces], [.agenda], []]
        for (spaces, agenda) in choices {
            for last in Sidebar.allCases {
                let chosen = Self.widths(spaces, agenda, last: last)
                for open in openings {
                    var previous = Self.fit(2000, chosen, open: open)
                    for container in stride(from: 1999.0, through: 400, by: -1) {
                        let fit = Self.fit(container, chosen, open: open)
                        let left = open.contains(.spaces) ? fit.spaces + Self.divider : 0
                        let right = open.contains(.agenda) ? fit.agenda : 0
                        #expect(container - left - right >= Self.center, "\(open) at \(container)")
                        for sidebar in Sidebar.allCases {
                            #expect(fit[sidebar] <= previous[sidebar] && previous[sidebar] - fit[sidebar] <= 2, "\(sidebar) at \(container)")
                            #expect(fit[sidebar] == fit[sidebar].rounded(), "whole points")
                        }
                        previous = fit
                    }
                }
            }
        }
    }

    @Test("The sidebar sized last gives way last")
    func whoGivesWay() {
        // 1180 - 360 - 6 leaves 814 for the 960 both ask for.
        let spacesLast = Self.fit(1180, Self.widths(440, 520, last: .spaces))
        #expect(spacesLast.spaces == 440 && spacesLast.agenda == 374)
        let agendaLast = Self.fit(1180, Self.widths(440, 520, last: .agenda))
        #expect(agendaLast.spaces == 294 && agendaLast.agenda == 520)
        // The other one at its minimum, it gives way too.
        let tighter = Self.fit(1000, Self.widths(440, 520, last: .spaces))
        #expect(tighter.spaces == 374 && tighter.agenda == 260)
    }

    @Test("The smallest window narrows both a little below their minimums, not the workspace")
    func smallestWindow() {
        let fit = Self.fit(820)
        #expect(fit.spaces == 197 && fit.agenda == 256)
        #expect(Self.centerWidth(820, fit) == 361)
        #expect(fit.limit(.spaces) >= fit.spaces && fit.limit(.agenda) >= fit.agenda)
    }

    @Test("A narrow window never changes what the user chose")
    func choiceSurvives() {
        let chosen = SidebarWidths(spaces: 420, agenda: 500)
        #expect(Self.fit(820, chosen).agenda < 500)
        #expect(chosen[.spaces] == 420 && chosen[.agenda] == 500)
        let back = Self.fit(1600, chosen)
        #expect(back.spaces == 420 && back.agenda == 500)
    }

    @Test("A sidebar alone gets its chosen width back, and a closed one already has the width it opens at")
    func openingAndClosing() {
        let chosen = Self.widths(440, 520, last: .spaces)
        let both = Self.fit(1180, chosen)
        #expect(Self.fit(1180, chosen, open: [.agenda]).agenda == 520)
        #expect(Self.fit(1180, chosen, open: [.spaces]).agenda == both.agenda)
        #expect(Self.fit(1180, chosen, open: [.agenda]).spaces == both.spaces)
    }

    @Test("A drag can not take the room of the other sidebar or of the workspace")
    func dragLimitInAWindow() {
        let fit = Self.fit(1180, SidebarWidths(spaces: 400, agenda: 305))
        #expect(fit.limit(.spaces) == 440)
        #expect(fit.limit(.agenda) == 414)
        #expect(Self.fit(1180, SidebarWidths(spaces: 400, agenda: 305), open: [.agenda]).limit(.agenda) == 520)
    }

    @Test("A drag in a window too small for the minimums moves nothing, so it never replaces the chosen width")
    func dragBelowTheMinimum() {
        let chosen = SidebarWidths(spaces: 420, agenda: 500)
        #expect(Self.fit(820, chosen).spaces < 200 && Self.fit(820, chosen).agenda < 260)
        for container in stride(from: 700.0, through: 1300, by: 0.5) {
            let fit = Self.fit(container, chosen)
            for sidebar in Sidebar.allCases {
                #expect(fit.limit(sidebar) == fit.limit(sidebar).rounded(), "whole points at \(container)")
                guard fit[sidebar] < SidebarWidthPolicy.range(sidebar).lowerBound else { continue }
                for translation in [-80.0, -1, 1, 80] {
                    let width = SidebarWidthPolicy.dragged(sidebar, from: fit[sidebar], translation: translation, limit: fit.limit(sidebar))
                    #expect(width == fit[sidebar], "\(sidebar) by \(translation) at \(container)")
                }
            }
        }
    }

    @Test("Before the first layout the chosen widths stand", arguments: [0.0, -10, .infinity, .nan])
    func noContainerYet(container: Double) {
        let fit = Self.fit(container, SidebarWidths(spaces: 300, agenda: 400))
        #expect(fit.spaces == 300 && fit.agenda == 400)
    }

    // MARK: - Beside an open file preview

    @Test("Beside a file preview the rail gives way to the Feed, but only to its minimum")
    func besideAPreview() {
        let chosen = SidebarWidths(spaces: 245, agenda: 520)
        for container in stride(from: 1000.0, through: 2600, by: 20) {
            let fit = Self.fit(container, chosen, preview: true)
            let split = SplitPreviewWidths(containerWidth: container - fit.spaces - Self.divider, fraction: 0.5, dividerWidth: Self.divider)
            #expect(fit.agenda >= 260 && fit.agenda <= 520, "at \(container)")
            #expect(split.content - fit.agenda >= Self.center || fit.agenda == 260, "at \(container)")
            #expect(split.content > fit.agenda, "the rail never covers the whole Feed at \(container)")
            #expect(fit.limit(.agenda) >= fit.agenda)
        }
        #expect(Self.fit(1180, chosen, open: [.spaces], preview: true).agenda == 520, "a closed rail does not change under a preview")
    }

    // MARK: - Across launches

    private static func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let suite = "desk.tests.sidebar-widths.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }

    @Test("Each width is saved under its own key and comes back at the next launch")
    func persistence() throws {
        try Self.withDefaults { defaults in
            #expect(SidebarWidths.load(from: defaults) == SidebarWidths())
            var widths = SidebarWidths()
            widths.resize(.agenda, to: 432)
            widths.save(.agenda, to: defaults)
            #expect(defaults.double(forKey: "desk.mac.agendaRailWidth") == 432)
            #expect(defaults.object(forKey: "desk.mac.spacesSidebarWidth") == nil, "only the resized sidebar is written")
            widths.resize(.spaces, to: 333)
            widths.save(.spaces, to: defaults)
            #expect(defaults.double(forKey: "desk.mac.spacesSidebarWidth") == 333)
            let loaded = SidebarWidths.load(from: defaults)
            #expect(loaded[.spaces] == 333 && loaded[.agenda] == 432)
        }
    }

    @Test("Saved values that make no sense are repaired")
    func damagedDefaults() throws {
        try Self.withDefaults { defaults in
            defaults.set("wide", forKey: "desk.mac.spacesSidebarWidth")
            defaults.set(9000, forKey: "desk.mac.agendaRailWidth")
            let loaded = SidebarWidths.load(from: defaults)
            #expect(loaded[.spaces] == 245 && loaded[.agenda] == 520)
            defaults.set(Double.nan, forKey: "desk.mac.agendaRailWidth")
            #expect(SidebarWidths.load(from: defaults)[.agenda] == 305)
        }
    }

    // MARK: - The resize cursor

    @Test("The resize cursor is pushed once and popped once, in whatever order hover and drag end")
    func cursorBalance() {
        var balance = ResizeCursorBalance()
        #expect(balance.update(isHovering: false, isDragging: false) == nil)
        #expect(balance.update(isHovering: true, isDragging: false) == .push)
        #expect(balance.update(isHovering: true, isDragging: true) == nil)
        #expect(balance.update(isHovering: false, isDragging: true) == nil, "the mouse may leave the strip during a drag")
        #expect(balance.update(isHovering: false, isDragging: false) == .pop)
        #expect(balance.update(isHovering: false, isDragging: false) == nil, "a second end pops nothing")

        var depth = 0
        var random = SystemRandomNumberGenerator()
        for _ in 0..<2000 {
            let (hover, drag) = (Bool.random(using: &random), Bool.random(using: &random))
            switch balance.update(isHovering: hover, isDragging: drag) {
            case .push: depth += 1
            case .pop: depth -= 1
            case nil: break
            }
            #expect(depth == (hover || drag ? 1 : 0))
        }
    }

    // MARK: - Source guards

    @Test("Both sidebars have the one divider, save their width, and slide at the width on screen")
    func workspaceWiring() throws {
        let workspace = try MacSourceGuard.structSource(named: "MacWorkspaceView", in: "DeskMacApp/Views/MacWorkspaceView.swift")
        #expect(workspace.contains("resizeDivider(.spaces, fit)"))
        #expect(workspace.contains("resizeDivider(.agenda, fit)"))
        #expect(workspace.contains("sidebarWidths.save($0, to: .standard)"))
        #expect(workspace.contains("panelWidth: CGFloat(fit.spaces) + MacEdgeResizeDivider.hitWidth"))
        #expect(workspace.contains("panelWidth: CGFloat(fit.agenda)"))
        #expect(!workspace.contains("agendaRailWidth"), "no fixed rail width")
        let divider = try MacSourceGuard.strippedSource("DeskMacApp/Views/MacEdgeResizeDivider.swift")
        #expect(divider.contains("coordinateSpace: .global"), "in its own space a moving divider jitters")
        #expect(divider.components(separatedBy: "NSCursor.").count == 3, "one push and one pop, both in syncCursor")
    }
}
