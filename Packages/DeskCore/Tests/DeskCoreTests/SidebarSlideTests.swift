import Foundation
import Testing
@testable import DeskCore

/// JND-137: a sliding panel and the content beside it share one seam at every step.
@Suite("Mac sidebar slides (JND-137)")
struct SidebarSlideTests {
    private static let steps = stride(from: 0.0, through: 1.0, by: 0.01).map { $0 }

    @Test("Panel and content meet at one seam at every step: no gap, no overlap", arguments: [
        (EdgeSlideGeometry.Edge.leading, 1180.0, 250.0),
        (.leading, 820.0, 220.5),
        (.trailing, 930.0, 305.0),
        (.trailing, 570.0, 305.0),
    ])
    func oneSeam(edge: EdgeSlideGeometry.Edge, container: Double, panel: Double) {
        var last = container
        for progress in Self.steps {
            let slide = EdgeSlideGeometry(edge: edge, containerWidth: container, panelWidth: panel, progress: progress)
            switch edge {
            case .leading:
                #expect(slide.panelMinX + panel == slide.contentMinX)
                #expect(slide.contentMinX + slide.contentWidth == container)
            case .trailing:
                #expect(slide.contentMinX == 0)
                #expect(slide.contentWidth == slide.panelMinX)
            }
            #expect(slide.contentWidth <= last, "the content only narrows while the panel comes in")
            #expect(last - slide.contentWidth <= panel * 0.01 + 1, "and never jumps")
            last = slide.contentWidth
        }
        #expect(last == container - panel)
    }

    @Test("Settled ends are exact; progress outside them is clamped")
    func ends() {
        func width(_ progress: Double) -> Double {
            EdgeSlideGeometry(edge: .leading, containerWidth: 1000, panelWidth: 220.5, progress: progress).contentWidth
        }
        #expect(width(0) == 1000)
        #expect(width(1) == 779.5, "a dragged sidebar keeps its exact width")
        #expect(width(-0.2) == 1000)
        #expect(width(1.2) == 779.5)
        #expect(width(0.5) == 1000 - 110, "steps in between are whole points")
    }

    @Test("Both sidebars together: the workspace is what the two seams leave, at every step")
    func bothTogether() {
        for progress in Self.steps {
            let left = EdgeSlideGeometry(edge: .leading, containerWidth: 1180, panelWidth: 250, progress: progress)
            let right = EdgeSlideGeometry(edge: .trailing, containerWidth: left.contentWidth, panelWidth: 305, progress: progress)
            let feedEnd = left.contentMinX + right.contentWidth
            #expect(feedEnd == left.contentMinX + right.panelMinX)
            #expect(left.contentMinX + right.panelMinX + 305 >= 1180, "the rail reaches the window edge")
        }
    }

    @Test("A panel wider than the lane it takes covers the content instead of squeezing it")
    func coveringPanel() {
        // Full Width preview: the pane is as wide as the container, the Feed keeps its split width.
        let open = EdgeSlideGeometry(edge: .trailing, containerWidth: 1000, panelWidth: 1000, laneWidth: 480, progress: 1)
        #expect(open.panelMinX == 0)
        #expect(open.contentWidth == 520)
        for progress in Self.steps {
            let slide = EdgeSlideGeometry(edge: .trailing, containerWidth: 1000, panelWidth: 1000, laneWidth: 480, progress: progress)
            #expect(slide.panelMinX <= slide.contentWidth, "no empty strip while it leaves")
        }
    }

    @Test("A container with no room never gives a negative width")
    func noRoom() {
        let slide = EdgeSlideGeometry(edge: .trailing, containerWidth: 200, panelWidth: 305, progress: 1)
        #expect(slide.contentWidth == 0)
        #expect(EdgeSlideGeometry(edge: .leading, containerWidth: -5, panelWidth: 10, progress: 0).contentWidth == 0)
    }

    @Test("Reduce Motion: no slide at all")
    func reduceMotion() {
        #expect(SidebarSlidePolicy.duration(reduceMotion: true) == nil)
        #expect(SidebarSlidePolicy.duration(reduceMotion: false) == SidebarSlidePolicy.duration)
        #expect(!SidebarSlidePolicy.isSliding(progress: 0))
        #expect(!SidebarSlidePolicy.isSliding(progress: 1))
        #expect(SidebarSlidePolicy.isSliding(progress: 0.001))
        #expect(SidebarSlidePolicy.isSliding(progress: 0.999))
    }

    // MARK: - The Feed's width during a slide

    @Test("The visible Feed follows a slide; a drag, and a Feed nobody sees, hold")
    func holdRules() {
        #expect(!FeedWidthHold.holds(isDragging: false, isSliding: false, isVisible: true))
        #expect(!FeedWidthHold.holds(isDragging: false, isSliding: true, isVisible: true))
        #expect(FeedWidthHold.holds(isDragging: false, isSliding: true, isVisible: false))
        for (isSliding, isVisible) in [(false, true), (false, false), (true, true), (true, false)] {
            #expect(FeedWidthHold.holds(isDragging: true, isSliding: isSliding, isVisible: isVisible))
        }
    }

    @Test("Slide, then drag, then slide: the Feed is in step, holds, and is in step again")
    func slideAndDrag() {
        var hold = FeedWidthHold()
        func width(_ lane: Double, drag: Bool = false, slide: Bool = false) -> Double {
            hold.width(lane: lane, isResizing: FeedWidthHold.holds(isDragging: drag, isSliding: slide, isVisible: true), isVisible: true)
        }
        #expect(width(930) == 930)
        for lane in stride(from: 925.0, through: 625, by: -25) { #expect(width(lane, slide: true) == lane) }
        #expect(width(625) == 625)
        #expect(width(640, drag: true) == 625, "a widening drag keeps the text still")
        #expect(width(640) == 640)
        #expect(width(700, slide: true) == 700)
    }

    @Test("While sliding, the text column stays near its lane and uses few widths, which come back")
    func textColumnSteps() {
        #expect(FeedSlideColumn.trailingInset(columnWidth: 617, isSliding: false) == 0)
        var opening: Set<Double> = []
        for width in stride(from: 930.0, through: 625, by: -1) {
            let inset = FeedSlideColumn.trailingInset(columnWidth: width, isSliding: true)
            #expect(abs(inset) <= FeedSlideColumn.step / 2, "stays inside the Feed's side padding (14 pt or more)")
            opening.insert(width - inset)
        }
        #expect(opening.count <= Int(305 / FeedSlideColumn.step) + 2)
        #expect(opening.count + 2 <= FeedTextHeightCache.defaultCapacity / 2, "a slide's widths are still known at the next one")
    }

    // MARK: - Split preview

    @Test("The split gives the panes their old widths")
    func splitWidths() {
        let half = SplitPreviewWidths(containerWidth: 1180, fraction: 0.5, dividerWidth: 6)
        #expect(half.content == 587)
        #expect(half.preview == 587)
        let narrowFeed = SplitPreviewWidths(containerWidth: 1180, fraction: 0.1, dividerWidth: 6)
        #expect(narrowFeed.content == 340)
        let narrowPreview = SplitPreviewWidths(containerWidth: 1180, fraction: 0.9, dividerWidth: 6)
        #expect(narrowPreview.preview == 360)
    }

    @Test("A slide that changes the container's width never makes the split jump", arguments: [0.1, 0.4, 0.5, 0.6, 0.9])
    func splitIsContinuous(fraction: Double) {
        var last = SplitPreviewWidths(containerWidth: 400, fraction: fraction, dividerWidth: 6)
        for width in stride(from: 401.0, through: 1400, by: 1) {
            let next = SplitPreviewWidths(containerWidth: width, fraction: fraction, dividerWidth: 6)
            #expect(next.content + 6 + next.preview == width)
            #expect(next.content >= last.content && next.content - last.content <= 1.001, "at \(width) pt")
            #expect(next.preview >= last.preview - 0.001, "at \(width) pt")
            last = next
        }
    }

    // MARK: - Source guards

    @Test("The workspace slides all three panels with the one lockstep layout")
    func workspaceUsesEdgeSlides() throws {
        let workspace = try MacSourceGuard.structSource(named: "MacWorkspaceView", in: "DeskMacApp/Views/MacWorkspaceView.swift")
        #expect(workspace.components(separatedBy: "MacEdgeSlide(").count == 4)
        #expect(workspace.contains("isOpen: router.isSidebarExpanded"))
        #expect(workspace.contains("isOpen: router.isAgendaRailExpanded"))
        // A conditional sidebar would lose its scroll position and jump instead of sliding.
        #expect(!workspace.contains("if router.isSidebarExpanded"))
        #expect(!workspace.contains("if router.isAgendaRailExpanded"))
    }

    @Test("A preview that is sliding away leaves at once when private content locks")
    func lockDropsTheLeavingPreview() throws {
        let workspace = try MacSourceGuard.structSource(named: "MacWorkspaceView", in: "DeskMacApp/Views/MacWorkspaceView.swift")
        #expect(workspace.contains("last.privateContentRevision == store.privateContentRevision"))
    }

    @Test("Slides respect Reduce Motion and animate the layout, not a picture of it")
    func slideSource() throws {
        let source = try MacSourceGuard.strippedSource("DeskMacApp/Views/MacEdgeSlide.swift")
        #expect(source.contains("accessibilityReduceMotion"))
        #expect(source.contains("SidebarSlidePolicy.duration(reduceMotion: reduceMotion)"))
        #expect(source.contains("var animatableData"))
        #expect(!source.contains(".offset("))
    }
}
