import DeskCore
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// The canvas: drafting grid, projects, edge ruler, and every way to move around it.
struct FileMapStage: View {
    let map: FileMapStore
    let actions: FileMapActions
    let ink: FileMapInk
    /// A click or drag anywhere on the map: it takes the keyboard from the search field.
    let onTouch: () -> Void

    private enum DragMode { case pan(CGSize), move }

    @State private var dragMode: DragMode?
    /// The magnification so far, nil while there is no pinch.
    @State private var lastPinch: CGFloat?
    /// These end by themselves when the system takes a gesture away, which `onEnded` does not report.
    @GestureState private var isDragging = false
    @GestureState private var isPinching = false
    #if os(iOS)
    @GestureState private var isPressing = false
    /// The hold is long enough; `isHolding` once it has picked something up.
    @State private var isArmed = false
    @State private var isHolding = false
    #endif

    private static let space = "filemap.stage"

    var body: some View {
        let camera = map.camera, optics = map.optics, offset = optics.worldOffset(camera)
        // The paper takes the room it is given, whatever lies on it: a large project must not hold the window open.
        ink.paper
            .overlay(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    FileMapGrid(map: map, ink: ink)
                    FileMapWorld(map: map, actions: actions, ink: ink, metrics: map.metrics, visible: visible(optics, camera))
                        .equatable()
                        .offset(x: offset.x, y: offset.y)
                    if optics.isWide { FileMapRuler(map: map, ink: ink) }
                    if let drag = map.drag, case .file(let path) = drag.subject, let file = map.scene.file(path) {
                        FileMapGhost(map: map, ink: ink, file: file, drag: drag)
                    }
                }
            }
            .clipped()
            .contentShape(Rectangle())
            .coordinateSpace(.named(Self.space))
            .gesture(drag)
            .simultaneousGesture(pinch)
            .simultaneousGesture(TapGesture().onEnded(onTouch))
        #if os(iOS)
            .simultaneousGesture(hold)
            .onChange(of: isPressing) {
                guard !isPressing else { return }
                if isHolding { map.cancelDrag() }
                isHolding = false
                isArmed = false
            }
        #else
            .background { FileMapScrollCatcher(map: map) }
        #endif
            // Also when the system takes the pinch away, which is no end.
            .onChange(of: isPinching) { if !isPinching { lastPinch = nil } }
            .onChange(of: isDragging) {
                guard !isDragging else { return }
                if case .move = dragMode { map.cancelDrag() }
                dragMode = nil
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("File Map")
    }

    /// Only projects in or near the window are built.
    private func visible(_ optics: FileMapOptics, _ camera: FileMapCamera) -> [String] {
        let topLeft = optics.world(at: .zero, camera), bottomRight = optics.world(at: CGPoint(x: optics.width, y: optics.height), camera)
        let window = CGRect(x: topLeft.x, y: topLeft.y, width: bottomRight.x - topLeft.x, height: bottomRight.y - topLeft.y)
            .insetBy(dx: -200, dy: -200)
        let held: String? = if case .project(let id) = map.drag?.subject { id } else { nil }
        return map.board.nodes.filter { $0.id == held || map.board.frame(of: $0).intersects(window) }.map(\.id)
    }

    // MARK: - Gestures

    /// On a Mac a file's card or a project's title is dragged, anything else pans. A finger always pans,
    /// except on a title's handle; what it holds first is dragged by `hold`.
    private var drag: some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.space))
            .updating($isDragging) { _, state, _ in state = true }
            .onChanged { value in
                #if os(iOS)
                guard !isArmed else { return }
                #endif
                // The finger left on the glass after a pinch pans on from where it is.
                guard lastPinch == nil else {
                    dragMode = .pan(value.translation)
                    return
                }
                if dragMode == nil {
                    onTouch()
                    #if os(macOS)
                    let canMove = true
                    #else
                    let canMove = map.isOnHandle(value.startLocation)
                    #endif
                    if canMove, map.beginDrag(at: value.startLocation) {
                        actions.tick()
                        dragMode = .move
                    } else {
                        dragMode = .pan(.zero)
                    }
                }
                switch dragMode {
                case .pan(let last):
                    map.pan(by: CGSize(width: value.translation.width - last.width, height: value.translation.height - last.height))
                    dragMode = .pan(value.translation)
                case .move: map.updateDrag(to: value.location)
                case nil: break
                }
            }
            .onEnded { _ in
                if case .move = dragMode { map.endDrag() }
                dragMode = nil
            }
    }

    private var pinch: some Gesture {
        MagnifyGesture(minimumScaleDelta: 0)
            .updating($isPinching) { _, state, _ in state = true }
            .onChanged { value in
                if lastPinch == nil { map.cancelDrag() }
                map.zoom(by: value.magnification / (lastPinch ?? 1), at: value.startLocation)
                lastPinch = value.magnification
            }
            .onEnded { _ in lastPinch = nil }
    }

    #if os(iOS)
    /// Press and hold a card or a title, then move it. A quick swipe still pans.
    private var hold: some Gesture {
        LongPressGesture(minimumDuration: 0.38, maximumDistance: 8)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space)))
            .updating($isPressing) { value, state, _ in if case .second = value { state = true } }
            .onChanged { value in
                guard case .second(true, let drag) = value, lastPinch == nil, dragMode == nil else { return }
                isArmed = true
                guard let drag else { return }
                if !isHolding {
                    guard map.beginDrag(at: drag.startLocation) else {
                        isArmed = false // nothing to pick up here, so the finger pans
                        return
                    }
                    isHolding = true
                    actions.tick()
                }
                map.updateDrag(to: drag.location)
            }
            .onEnded { _ in
                if isHolding { map.endDrag() }
                isHolding = false
                isArmed = false
            }
    }
    #endif
}

#if os(macOS)
/// Scrolling over the map zooms at the pointer, on a trackpad as with a mouse wheel; the map is panned by
/// dragging it (JND-210). SwiftUI has no scroll gesture, so this watches the window's scroll events.
/// Not private: the view tests hand it scrolls.
struct FileMapScrollCatcher: NSViewRepresentable {
    let map: FileMapStore
    /// Desk keeps a page that is covered in the window.
    @Environment(\.deskSurfaceVisibility) private var surfaceVisibility

    func makeNSView(context: Context) -> CatcherView { CatcherView() }
    func updateNSView(_ view: CatcherView, context: Context) { view.map = surfaceVisibility.isOnScreen ? map : nil }
    static func dismantleNSView(_ view: CatcherView, coordinator: ()) { view.stop() }

    final class CatcherView: NSView {
        var map: FileMapStore?
        private var monitor: Any?

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                MainActor.assumeIsolated { self?.take(event, from: event.window) ?? false } ? nil : event
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        /// False leaves the event to what is under the pointer: the Index, or anything lying over the map.
        /// `source` is the event's window, which a made-up event of the view tests does not carry.
        func take(_ event: NSEvent, from source: NSWindow?) -> Bool {
            guard let map, map.dialog == nil, let window, source === window, !isHiddenOrHasHiddenAncestor else { return false }
            let point = convert(event.locationInWindow, from: nil)
            guard bounds.contains(point) else { return false }
            if map.isIndexOpen, !map.optics.isWide || point.x < 12 + FileMapOptics.indexWidth { return false }
            if let content = window.contentView, let superview = content.superview,
               content.hitTest(superview.convert(event.locationInWindow, from: nil))?.enclosingScrollView != nil { return false }
            // A wheel counts in lines, a trackpad in points. Sideways scrolling is taken too and does nothing.
            let points = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 16
            map.zoom(by: exp(min(80, max(-80, points)) * 0.0032), at: point)
            return true
        }
    }
}
#endif

// MARK: - Projects

/// The projects at one zoom level. Panning only slides this view, so it is not built again for that.
private struct FileMapWorld: View, Equatable {
    let map: FileMapStore
    let actions: FileMapActions
    let ink: FileMapInk
    let metrics: FileMapMetrics
    let visible: [String]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    nonisolated static func == (a: FileMapWorld, b: FileMapWorld) -> Bool {
        a.map === b.map && a.ink == b.ink && a.metrics == b.metrics && a.visible == b.visible
    }

    var body: some View {
        let board = map.board, shown = Set(visible)
        let held: (id: String, cell: FileMapCell, landing: FileMapBoard.Landing)? = {
            guard let drag = map.drag, case .project(let id) = drag.subject, let cell = drag.cell, let landing = drag.landing else { return nil }
            return (id, cell, landing)
        }()
        ZStack(alignment: .topLeading) {
            ForEach(board.nodes.filter { shown.contains($0.id) }) { node in
                if let project = map.scene.project(node.id) {
                    let isHeld = held?.id == node.id
                    let origin = isHeld ? held.map { board.origin(of: $0.cell) } ?? .zero : board.frame(of: node).origin
                    FileMapProjectView(
                        map: map, actions: actions, ink: ink, node: node, project: project, metrics: metrics,
                        isHeld: isHeld, isSwapTarget: held?.landing.swap == node.id
                    )
                    .offset(x: (origin.x * metrics.zoom).rounded(), y: (origin.y * metrics.zoom).rounded())
                    // Projects slide to a new place. Zooming moves them too, and that must not lag.
                    .animation(reduceMotion || isHeld ? nil : FileMapMotion.settle, value: node.cell)
                    .zIndex(isHeld ? 3 : 0)
                }
            }
            if let held { slot(held.landing, id: held.id, board: board).zIndex(2) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// Where the dragged project will land or, for a swap, where the other one will go.
    @ViewBuilder
    private func slot(_ landing: FileMapBoard.Landing, id: String, board: FileMapBoard) -> some View {
        if let node = board.node(id) {
            let other: FileMapBoard.Node? = landing.swap.flatMap(board.node)
            let origin: CGPoint = board.origin(of: other == nil ? landing.cell : node.cell)
            let padding: Double = FileMapGeometry.padding, zoom: Double = metrics.zoom
            let width: Double = (board.geometry.width + 2 * padding) * zoom
            let height: Double = ((other ?? node).height + 2 * padding) * zoom
            let x: Double = (Double(origin.x) - padding) * zoom, y: Double = (Double(origin.y) - padding) * zoom
            Text(other.flatMap { map.scene.project($0.id) }?.name ?? "")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(ink.accentInk)
                .frame(width: width.rounded(), height: height.rounded())
                .background(ink.accent.opacity(0.09))
                .overlay(Rectangle().strokeBorder(ink.accent, style: StrokeStyle(lineWidth: 2, dash: [7, 5])))
                .offset(x: x.rounded(), y: y.rounded())
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// The file under the pointer while it is dragged.
private struct FileMapGhost: View {
    let map: FileMapStore
    let ink: FileMapInk
    let file: FileMapFile
    let drag: FileMapDrag

    private static let size = CGSize(width: 232, height: 52)

    var body: some View {
        #if os(macOS)
        let shift = CGPoint(x: 14, y: 16)
        #else
        let shift = CGPoint(x: -116, y: -84) // clear of the finger
        #endif
        let width = map.viewport.width, height = map.viewport.height
        VStack(alignment: .leading, spacing: 1) {
            Text(file.name(auto: map.usesAutoNames))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(ink.ink)
            Text(drag.target.map(map.scene.title) ?? (drag.isOverOwnPlace ? FileMapCopy.ghostSame : .ghostIdle).text)
                .font(.system(size: 11.5, weight: drag.target == nil ? .regular : .semibold))
                .foregroundStyle(drag.target == nil ? ink.ink2 : ink.accentInk)
        }
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(width: Self.size.width, height: Self.size.height, alignment: .leading)
        .background(ink.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(ink.accent, lineWidth: 2))
        .shadow(color: ink.shadow, radius: 18, y: 10)
        .offset(
            x: min(max(8, drag.point.x + shift.x), max(8, width - Self.size.width - 8)),
            y: min(max(8, drag.point.y + shift.y), max(8, height - Self.size.height - 8))
        )
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Paper

/// Grid lines, the axis of every row and column of projects, and while a project is dragged the points it
/// snaps to. Everything sits on whole points.
private struct FileMapGrid: View {
    let map: FileMapStore
    let ink: FileMapInk

    var body: some View {
        let camera = map.camera, board = map.board, zoom = camera.zoom
        let isMovingProject: Bool = if case .project = map.drag?.subject { true } else { false }
        let showsSnap = isMovingProject && map.edits.placement.snap
        Canvas { context, size in
            let offset = CGPoint(x: size.width / 2 - camera.x * zoom, y: size.height / 2 - camera.y * zoom)
            let step = Self.step(zoom)
            for isMajor in [false, true] {
                var path = Path()
                Self.lines(from: offset.x, step: step, to: size.width) { index, x in
                    guard index.isMultiple(of: 5) == isMajor else { return }
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: size.height))
                }
                Self.lines(from: offset.y, step: step, to: size.height) { index, y in
                    guard index.isMultiple(of: 5) == isMajor else { return }
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: size.width, y: y))
                }
                context.stroke(path, with: .color(isMajor ? ink.major : ink.minor), lineWidth: 1)
            }
            var axes = Path()
            for x in board.columnStarts.map({ (offset.x + ($0 + board.geometry.width / 2) * zoom).rounded() + 0.5 }) {
                axes.move(to: CGPoint(x: x, y: 0))
                axes.addLine(to: CGPoint(x: x, y: size.height))
            }
            for y in board.rowStarts.map({ (offset.y + ($0 + board.geometry.axis) * zoom).rounded() + 0.5 }) {
                axes.move(to: CGPoint(x: 0, y: y))
                axes.addLine(to: CGPoint(x: size.width, y: y))
            }
            context.stroke(axes, with: .color(ink.axis), style: StrokeStyle(lineWidth: 1, dash: [18, 5, 3, 5]))
            if showsSnap {
                var points = Path(), stepX = board.geometry.cellWidth * zoom, stepY = board.geometry.cellHeight * zoom
                while stepX < 14 { stepX *= 2 }
                while stepY < 14 { stepY *= 2 }
                Self.lines(from: offset.x, step: stepX, to: size.width) { _, x in
                    Self.lines(from: offset.y, step: stepY, to: size.height) { _, y in
                        points.addRect(CGRect(x: x - 1.5, y: y - 1.5, width: 3, height: 3))
                    }
                }
                context.fill(points, with: .color(ink.tick))
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    /// Between 15 and 34 points apart at any zoom.
    static func step(_ zoom: Double) -> Double {
        var unit = 32.0
        while unit * zoom < 15 { unit *= 2 }
        while unit * zoom > 34 { unit /= 2 }
        return unit * zoom
    }

    static func lines(from offset: Double, step: Double, to end: Double, _ draw: (Int, Double) -> Void) {
        let first = Int((-offset / step).rounded(.up)), last = Int(((end - offset) / step).rounded(.down))
        guard first <= last else { return }
        for index in first...last { draw(index, (offset + Double(index) * step).rounded() + 0.5) }
    }
}

/// The edge ruler sits above the map, so A1 to C2 stay readable at any zoom.
private struct FileMapRuler: View {
    let map: FileMapStore
    let ink: FileMapInk

    private static let band: CGFloat = 18

    var body: some View {
        let camera = map.camera, board = map.board, zoom = camera.zoom
        Canvas { context, size in
            let offset = CGPoint(x: size.width / 2 - camera.x * zoom, y: size.height / 2 - camera.y * zoom)
            let band = Self.band, step = FileMapGrid.step(zoom)
            context.fill(Path(CGRect(x: 0, y: 0, width: size.width, height: band)), with: .color(ink.paper))
            context.fill(Path(CGRect(x: 0, y: 0, width: band, height: size.height)), with: .color(ink.paper))
            var ticks = Path()
            ticks.move(to: CGPoint(x: size.width, y: band + 0.5))
            ticks.addLine(to: CGPoint(x: band + 0.5, y: band + 0.5))
            ticks.addLine(to: CGPoint(x: band + 0.5, y: size.height))
            FileMapGrid.lines(from: offset.x, step: step, to: size.width) { index, x in
                guard x > band else { return }
                ticks.move(to: CGPoint(x: x, y: band))
                ticks.addLine(to: CGPoint(x: x, y: band - (index.isMultiple(of: 5) ? 9 : 4)))
            }
            FileMapGrid.lines(from: offset.y, step: step, to: size.height) { index, y in
                guard y > band else { return }
                ticks.move(to: CGPoint(x: band, y: y))
                ticks.addLine(to: CGPoint(x: band - (index.isMultiple(of: 5) ? 9 : 4), y: y))
            }
            context.stroke(ticks, with: .color(ink.tick), lineWidth: 1)

            func label(_ text: String, at point: CGPoint) {
                let label = context.resolve(Text(text).font(.system(size: 11, weight: .semibold).monospacedDigit()).foregroundStyle(ink.ink2))
                let size = label.measure(in: CGSize(width: 60, height: 20))
                context.fill(
                    Path(CGRect(x: point.x - size.width / 2 - 3, y: point.y - 8, width: size.width + 6, height: 16)), with: .color(ink.paper)
                )
                context.draw(label, at: point)
            }
            // Far out the letters would run into each other, so only every second, fourth... is written.
            func every(_ starts: [Double], _ room: Double) -> Int {
                guard starts.count > 1 else { return 1 }
                let gap = zip(starts.dropFirst(), starts).map { $0 - $1 }.min()! * zoom
                return max(1, Int((room / max(gap, 0.1)).rounded(.up)))
            }
            let skipX = every(board.columnStarts, 26), skipY = every(board.rowStarts, 18)
            for (index, start) in board.columnStarts.enumerated() where index.isMultiple(of: skipX) {
                let x = offset.x + (start + board.geometry.width / 2) * zoom
                if x > 30 { label(FileMapLabels.column(index), at: CGPoint(x: x, y: 9)) }
            }
            for (index, start) in board.rowStarts.enumerated() where index.isMultiple(of: skipY) {
                let y = offset.y + (start + board.geometry.axis) * zoom
                if y > band + 12 { label("\(index + 1)", at: CGPoint(x: 9, y: y)) }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
