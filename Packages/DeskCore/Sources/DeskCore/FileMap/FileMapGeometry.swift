import CoreGraphics
import Foundation

/// A place on the map in grid cells, not points, so one arrangement works at any window size. Whole numbers
/// are on the grid.
public struct FileMapCell: Codable, Sendable, Hashable {
    public var x: Double
    public var y: Double

    public init(_ x: Double, _ y: Double) {
        self.x = x
        self.y = y
    }

    func mapped(_ change: (Double) -> Double) -> FileMapCell { FileMapCell(change(x), change(y)) }
}

/// One floor plan, the same for every project: a title block and its categories. Lengths are world units:
/// points at 100% zoom. Added categories go in extra rows under the first six.
public struct FileMapGeometry: Sendable, Equatable {
    public enum Kind: Sendable, Hashable { case wide, mid, slim }

    public let kind: Kind
    /// Projects side by side in the Grid layout while there are few of them.
    public let columns: Int
    public let bayWidth: Double
    public let bayHeight: Double
    public let width: Double
    public let hub: CGRect
    public let cellWidth: Double
    public let cellHeight: Double
    /// The least space between two rows of projects.
    public let rowGap: Double
    /// Where a project's row line runs, from its top.
    public let axis: Double

    /// Frame around a project.
    public static let padding = 20.0
    /// The least space between two frames.
    public static let clearance = 8.0
    /// The next column is always this many cells on.
    public static let columnStep = 15.0

    public static func forWidth(_ width: Double) -> FileMapGeometry {
        width < 900 ? .slim : (width < 1200 ? .mid : .wide)
    }

    public static let wide = desktop(.wide, columns: 3)
    public static let mid = desktop(.mid, columns: 2)
    public static let slim = FileMapGeometry(
        kind: .slim, columns: 2, bayWidth: 264, bayHeight: 200, width: 548,
        hub: CGRect(x: 0, y: 0, width: 548, height: 120),
        cellWidth: 140.0 / 3, cellHeight: 75, rowGap: 116, axis: 60
    )

    private static func desktop(_ kind: Kind, columns: Int) -> FileMapGeometry {
        FileMapGeometry(
            kind: kind, columns: columns, bayWidth: 264, bayHeight: 244, width: 832,
            hub: CGRect(x: 256, y: 272, width: 320, height: 96),
            cellWidth: 64, cellHeight: 64, rowGap: 128, axis: 320
        )
    }

    /// Top left of category `index` inside the project.
    public func bayOrigin(_ index: Int) -> CGPoint {
        if kind == .slim {
            return CGPoint(x: Double(index % 2) * 284, y: 144 + Double(index / 2) * 220)
        }
        return CGPoint(x: Double(index % 3) * 284, y: index < 3 ? 0 : 396 + Double(index / 3 - 1) * 264)
    }

    public func height(categories count: Int) -> Double {
        if kind == .slim { return 784 + Double(max(0, (count + 1) / 2 - 3)) * 220 }
        return 640 + Double(max(0, (count + 2) / 3 - 2)) * 264
    }

    /// The lines that join the title to its categories.
    public func leads(categories count: Int) -> [(from: CGPoint, to: CGPoint)] {
        func line(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double) -> (from: CGPoint, to: CGPoint) {
            (CGPoint(x: x1, y: y1), CGPoint(x: x2, y: y2))
        }
        if kind == .slim {
            let rows = max(3, (count + 1) / 2)
            return [line(274, 60, 274, 244 + Double(rows - 1) * 220)] + (0..<rows).map { row in
                let y = 244 + Double(row) * 220
                return line(264, y, row * 2 + 1 < count ? 284 : 274, y)
            }
        }
        var lines = [line(132, 320, 700, 320)] + [132.0, 416, 700].map { line($0, 244, $0, 396) }
        for index in 6..<max(6, count) {
            let x = 132 + Double(index % 3) * 284, y = bayOrigin(index).y
            lines.append(line(x, y - 20, x, y))
        }
        return lines
    }

    /// How many projects the Grid layout puts side by side. Up to three full rows it keeps the approved plan.
    /// Beyond that it widens towards the shape of the screen, or dozens of projects would make one long strip
    /// that no zoom can show.
    func gridColumns(projects count: Int) -> Int {
        guard count > columns * 3 else { return columns }
        let shape = kind == .wide ? 1.6 : (kind == .mid ? 1.2 : 0.6)
        let rowHeight = height(categories: 6) + rowGap, columnWidth = Self.columnStep * cellWidth
        return max(columns, Int((Double(count) * rowHeight / columnWidth * shape).squareRoot().rounded()))
    }

    // Room a project needs, in cells: its frame and a little clear space.
    var neededColumns: Double { (width + 2 * Self.padding + Self.clearance) / cellWidth }
    func neededRows(height: Double) -> Double { (height + 2 * Self.padding + Self.clearance) / cellHeight }
}

/// What a zoom level shows. Text and lines stay at their real size; zooming in adds detail.
public struct FileMapMetrics: Sendable, Equatable {
    public enum Detail: Sendable, Equatable { case counts, newest, files }

    public static let cardHeight = 52.0
    public static let cardGap = 5.0
    /// Space above the first card of an open category: its padding and heading.
    public static let listTop = 32.0
    public static let listInset = 7.0

    public let zoom: Double
    public let detail: Detail
    public let textScale: Double
    /// Cards that fit in one category.
    public let cardsPerBay: Int
    public let titleLines: Int
    /// So far out that a project shows as its name only.
    public let isTiny: Bool
    private let geometry: FileMapGeometry

    public init(zoom: Double, geometry: FileMapGeometry) {
        self.zoom = zoom
        self.geometry = geometry
        let bay = geometry.bayWidth * zoom, height = geometry.bayHeight * zoom
        detail = bay < 100 ? .counts : (bay < 218 ? .newest : .files)
        textScale = min(1.5, max(1, zoom / 1.1))
        cardsPerBay = max(1, Int((height - 34) / (Self.cardHeight * textScale + Self.cardGap)))
        titleLines = height >= 103 ? 3 : 2
        isTiny = zoom < FileMapOptics.softMinimumZoom - 0.002 || geometry.width * zoom < 108
    }

    public func bayRect(_ index: Int) -> CGRect {
        let origin = geometry.bayOrigin(index)
        return CGRect(
            x: (origin.x * zoom).rounded(), y: (origin.y * zoom).rounded(),
            width: (geometry.bayWidth * zoom).rounded(), height: (geometry.bayHeight * zoom).rounded()
        )
    }

    /// The title block, from the project's top left. A block, not a slab: close up it stops growing.
    public func hubRect(projectHeight: Double) -> CGRect {
        let area = isTiny ? CGRect(x: 0, y: 0, width: geometry.width, height: projectHeight) : geometry.hub
        let x = area.minX * zoom, y = area.minY * zoom, slotWidth = area.width * zoom, slotHeight = area.height * zoom
        var width = max(slotWidth, min((geometry.width + FileMapGeometry.padding) * zoom, 150))
        var height = max(slotHeight, 17)
        if detail == .files {
            width = min(width, 250 * textScale)
            height = min(height, 62 * textScale)
        }
        return CGRect(
            x: (x + (slotWidth - width) / 2).rounded(), y: (y + (slotHeight - height) / 2).rounded(),
            width: width.rounded(), height: height.rounded()
        )
    }

    /// Card `index` of an open category, from the category's top left.
    public func cardRect(_ index: Int) -> CGRect {
        let height = Self.cardHeight * textScale
        return CGRect(
            x: Self.listInset, y: Self.listTop + Double(index) * (height + Self.cardGap),
            width: (geometry.bayWidth * zoom).rounded() - 2 * Self.listInset, height: height
        )
    }
}

/// Letters for the map's columns, as in a spreadsheet: A to Z, then AA. The ruler and the zoom buttons both
/// use it, so they always agree.
public enum FileMapLabels {
    public static func column(_ index: Int) -> String {
        var letters = "", rest = max(0, index)
        repeat {
            letters = String(UnicodeScalar(UInt8(65 + rest % 26))) + letters
            rest = rest / 26 - 1
        } while rest >= 0
        return letters
    }

    public static func spot(column: Int, row: Int) -> String { "\(self.column(column))\(row + 1)" }
}
