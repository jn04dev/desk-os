import CoreGraphics
import Foundation

/// What the window shows: the world point in the middle and the zoom.
public struct FileMapCamera: Sendable, Equatable {
    public var x: Double
    public var y: Double
    public var zoom: Double

    public init(x: Double = 0, y: Double = 0, zoom: Double = 1) {
        self.x = x
        self.y = y
        self.zoom = zoom
    }

    /// Part of the way to `target`, zooming evenly to the eye.
    func moved(towards target: FileMapCamera, by part: Double) -> FileMapCamera {
        guard part < 1 else { return target }
        return FileMapCamera(
            x: x + (target.x - x) * part,
            y: y + (target.y - y) * part,
            zoom: exp(log(zoom) + (log(target.zoom) - log(zoom)) * part)
        )
    }
}

/// The map's window onto a board: which camera shows what, and the least and most it can zoom.
public struct FileMapOptics: Sendable, Equatable {
    public struct Insets: Sendable, Equatable {
        public var left, right, top, bottom: Double
    }

    /// The zoom goes below this only when a long row or a big map needs it to fit.
    public static let softMinimumZoom = 0.12
    public static let hardMinimumZoom = 0.06
    /// The opening view does not shrink further than this to fit a big map: project names stop being readable.
    static let readableMinimumZoom = 0.2
    public static let maximumZoom = 2.2
    public static let indexWidth = 420.0

    public let board: FileMapBoard
    public let width: Double
    public let height: Double
    public var isIndexOpen: Bool
    /// The result bar needs room at the bottom of a phone.
    public var hasResultBar: Bool

    public init(board: FileMapBoard, width: Double, height: Double, isIndexOpen: Bool = false, hasResultBar: Bool = false) {
        self.board = board
        self.width = width
        self.height = height
        self.isIndexOpen = isIndexOpen
        self.hasResultBar = hasResultBar
    }

    public var isWide: Bool { width >= 900 }
    /// The bars at the bottom need two rows: on a phone, and beside the Index in a window of middling width.
    public var stacksBars: Bool { Self.stacks(width: width, isIndexOpen: isIndexOpen) }
    private static func stacks(width: Double, isIndexOpen: Bool) -> Bool {
        width - (width >= 900 && isIndexOpen ? 12 + indexWidth : 0) < 700
    }
    private var geometry: FileMapGeometry { board.geometry }
    private var world: CGRect { board.bounds.insetBy(dx: -FileMapGeometry.padding, dy: -FileMapGeometry.padding) }

    /// Space the controls cover. `ignoringIndex` for a view that must not depend on the Index being open.
    public func insets(whole: Bool = false, ignoringIndex: Bool = false) -> Insets {
        let stacks = Self.stacks(width: width, isIndexOpen: isIndexOpen && !ignoringIndex)
        let bottom = stacks && !(whole && !hasResultBar) ? 116.0 : 64
        guard isWide else { return Insets(left: 12, right: 12, top: 118, bottom: bottom) }
        return Insets(left: 28 + (isIndexOpen && !ignoringIndex ? Self.indexWidth : 0), right: 14, top: 80, bottom: bottom)
    }

    public var minimumZoom: Double {
        min(Self.softMinimumZoom, max(Self.hardMinimumZoom, min((width - 42) / world.width, (height - 182) / world.height)))
    }

    /// The camera that shows `box`. When it would be smaller than `readable.least`, it starts at the box's top
    /// left at `readable.use` instead and runs off below, or off to the right for one long row.
    private func camera(
        showing box: CGRect, maximum: Double, whole: Bool, readable: (least: Double, use: Double)?, ignoringIndex: Bool
    ) -> FileMapCamera {
        let inset = insets(whole: whole, ignoringIndex: ignoringIndex)
        let roomX = max(1, width - inset.left - inset.right), roomY = max(1, height - inset.top - inset.bottom)
        let fitX = roomX / box.width, fitY = roomY / box.height
        func bounded(_ zoom: Double) -> Double { min(maximum, max(Self.hardMinimumZoom, zoom)) }
        var zoom = bounded(min(fitX, fitY))
        if let readable, zoom < readable.least {
            let fitted = box.width > 4 * geometry.width ? max(fitX, fitY) : fitX
            // Many projects fit neither way without becoming specks (JND-210): then it starts readable at the
            // first one and runs off right and below.
            zoom = bounded(min(fitted < Self.readableMinimumZoom ? readable.use : fitted, readable.use))
        }
        return FileMapCamera(
            x: box.width * zoom > roomX + 1
                ? box.minX + (width / 2 - inset.left) / zoom
                : box.midX - (inset.left - inset.right) / 2 / zoom,
            y: box.height * zoom > roomY + 1
                ? box.minY + (height / 2 - inset.top) / zoom
                : box.midY - (inset.top - inset.bottom) / 2 / zoom,
            zoom: zoom
        )
    }

    /// Fit all.
    public func whole() -> FileMapCamera {
        camera(showing: world, maximum: 1.2, whole: true, readable: nil, ignoringIndex: false)
    }

    /// One project, close up.
    public func closeUp(_ node: FileMapBoard.Node, ignoringIndex: Bool = false) -> FileMapCamera {
        camera(
            showing: board.frame(of: node).insetBy(dx: -FileMapGeometry.padding, dy: -FileMapGeometry.padding),
            maximum: 1.6, whole: false, readable: isWide ? (0.83, 0.83) : nil, ignoringIndex: ignoringIndex
        )
    }

    /// The opening view shows everything while names stay readable. With many projects, or a long row or
    /// column, it starts at the first project. It is always clearly further out than a close-up.
    public func home(ignoringIndex: Bool = false) -> FileMapCamera {
        let near = 0.86 * (board.nodes.map { closeUp($0, ignoringIndex: true).zoom }.min() ?? 1)
        let (least, use) = width < 640 ? (0.2, 0.62) : (isWide ? (110.0 / 264, 0.56) : (9, 0.66))
        return camera(showing: world, maximum: min(1.2, near), whole: true, readable: (least, min(use, near)), ignoringIndex: ignoringIndex)
    }

    /// The project in the middle of the window when the camera is close, nil in the overview.
    public func focused(_ camera: FileMapCamera, homeZoom: Double) -> FileMapBoard.Node? {
        guard camera.zoom >= homeZoom * 1.1 else { return nil }
        let inset = insets()
        let middle = CGPoint(
            x: camera.x + (inset.left - inset.right) / 2 / camera.zoom,
            y: camera.y + (inset.top - inset.bottom) / 2 / camera.zoom
        )
        return board.nodes.first {
            board.frame(of: $0).insetBy(dx: -FileMapGeometry.padding, dy: -FileMapGeometry.padding).contains(middle)
        }
    }

    /// Keeps some of the map in the window.
    public func held(_ camera: FileMapCamera) -> FileMapCamera {
        let slack = 200 / camera.zoom
        var camera = camera
        camera.x = min(board.bounds.maxX + slack, max(board.bounds.minX - slack, camera.x))
        camera.y = min(board.bounds.maxY + slack, max(board.bounds.minY - slack, camera.y))
        return camera
    }

    /// Zoomed by `factor` with the world under `point` staying where it is.
    public func zoomed(_ camera: FileMapCamera, by factor: Double, at point: CGPoint) -> FileMapCamera {
        let zoom = min(Self.maximumZoom, max(min(minimumZoom, camera.zoom), camera.zoom * factor))
        return FileMapCamera(
            x: camera.x + (point.x - width / 2) * (1 / camera.zoom - 1 / zoom),
            y: camera.y + (point.y - height / 2) * (1 / camera.zoom - 1 / zoom),
            zoom: zoom
        )
    }

    /// The middle of the part no panel covers.
    public var middle: CGPoint {
        let inset = insets()
        return CGPoint(x: (inset.left + width - inset.right) / 2, y: (inset.top + height - inset.bottom) / 2)
    }

    public func world(at point: CGPoint, _ camera: FileMapCamera) -> CGPoint {
        CGPoint(x: camera.x + (point.x - width / 2) / camera.zoom, y: camera.y + (point.y - height / 2) / camera.zoom)
    }

    /// Top left of the world's (0, 0) in the window, on a whole point so text stays sharp.
    public func worldOffset(_ camera: FileMapCamera) -> CGPoint {
        CGPoint(x: (width / 2 - camera.x * camera.zoom).rounded(), y: (height / 2 - camera.y * camera.zoom).rounded())
    }

    /// Slides only as far as needed for `rect` (world units) to clear the controls.
    public func revealing(_ rect: CGRect, _ camera: FileMapCamera) -> FileMapCamera {
        let inset = insets(), zoom = camera.zoom
        let minX = width / 2 + (rect.minX - camera.x) * zoom, maxX = width / 2 + (rect.maxX - camera.x) * zoom
        let minY = height / 2 + (rect.minY - camera.y) * zoom, maxY = height / 2 + (rect.maxY - camera.y) * zoom
        let right = width - inset.right - 12, bottom = height - inset.bottom
        var camera = camera
        if maxX > right, minX > inset.left { camera.x += min(maxX - right, minX - inset.left) / zoom }
        else if minX < inset.left { camera.x += (minX - inset.left) / zoom }
        if maxY > bottom, minY > inset.top { camera.y += min(maxY - bottom, minY - inset.top) / zoom }
        else if minY < inset.top { camera.y += (minY - inset.top) / zoom }
        return camera
    }
}
