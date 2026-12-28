import CoreGraphics
import Foundation

/// Why a table could not become a PNG. The texts are shown to the user.
public enum MarkdownTableImageError: Error, LocalizedError, Equatable, Sendable {
    case tooLarge
    case failed

    public var errorDescription: String? {
        switch self {
        case .tooLarge: return "This table is too large for one PNG. You can still select and copy the message text."
        case .failed: return "The PNG could not be created. Try again."
        }
    }
}

/// A whole table as a picture that stands on its own (JND-186): dark ink on an opaque light card, whatever
/// palette or window width the app has, so it reads the same in every chat and mail app.
///
/// This holds the layout, the size limits and everything but the text, which each platform draws with its
/// own TextKit through `drawCell`.
public struct MarkdownTableCard: Equatable, Sendable {
    /// Space around the table.
    public static let margin = 28.0
    public static let insets = MarkdownTableInsets(horizontal: 14, vertical: 9)
    /// Text widths tried in turn. A table that is still wider keeps its full width.
    static let layoutWidths = [760.0, 1_100]
    /// Never drawn at less: a picture of text needs two pixels per point.
    static let minimumScale = 2.0
    /// 40 million pixels take 160 MB while the picture is drawn.
    static let maxPixels = 40_000_000.0
    static let maxPixelsPerSide = 30_000.0
    private static let cornerRadius = 10.0
    /// Shorter than one line of any cell font.
    private static let shortestLine = 12.0

    public let geometry: MarkdownTableGeometry
    /// Pixels per point.
    public let scale: Double

    /// Lays out the whole table, or throws `tooLarge`. `cellHeight` measures a cell (row, column) at a width.
    public init(
        columns: [MarkdownTableColumnMetrics],
        rowCount: Int,
        preferredScale: Double,
        cellHeight: (_ row: Int, _ column: Int, _ width: Double) -> Double
    ) throws {
        guard Self.mayFit(rowCount: rowCount) else { throw MarkdownTableImageError.tooLarge }
        func layout(_ width: Double) -> MarkdownTableGeometry {
            MarkdownTableGeometry(columns: columns, rowCount: rowCount, insets: Self.insets, available: width, cellHeight: cellHeight)
        }
        var geometry = layout(Self.layoutWidths[0])
        for width in Self.layoutWidths.dropFirst() where geometry.scrolls { geometry = layout(width) }
        self.geometry = geometry

        let size = Self.size(of: geometry)
        let largest = min(
            Self.maxPixelsPerSide / max(size.width, size.height),
            (Self.maxPixels / (size.width * size.height)).squareRoot()
        )
        guard largest >= Self.minimumScale else { throw MarkdownTableImageError.tooLarge }
        // Whole scales keep every line on a pixel edge.
        scale = max(Self.minimumScale, min(preferredScale, largest).rounded(.down))
    }

    /// False when even one line per row would be too tall. Asked before thousands of cells are styled.
    public static func mayFit(rowCount: Int) -> Bool {
        Double(rowCount) * (shortestLine + 2 * insets.vertical) * minimumScale <= maxPixelsPerSide
    }

    /// Size in points: the full table, never the part a window would show.
    public var size: CGSize { Self.size(of: geometry) }
    public var pixelWidth: Int { Int(size.width * scale) }
    public var pixelHeight: Int { Int(size.height * scale) }

    private static func size(of geometry: MarkdownTableGeometry) -> CGSize {
        CGSize(width: geometry.contentWidth + 2 * margin, height: geometry.height + 2 * margin)
    }

    /// Draws the card in points from the top left corner; `context` must already be flipped and scaled so.
    public func draw(in context: CGContext, drawCell: (_ row: Int, _ column: Int, _ frame: CGRect) -> Void) {
        let table = CGRect(x: Self.margin, y: Self.margin, width: geometry.contentWidth, height: geometry.height)
        let frame = table.insetBy(dx: 0.5, dy: 0.5)
        // Core Graphics stops the app when the corners do not fit, as in a table that is one empty row.
        let radius = min(Self.cornerRadius, frame.width / 2, frame.height / 2)
        let outline = CGPath(
            roundedRect: frame,
            cornerWidth: radius,
            cornerHeight: radius,
            transform: nil
        )
        func fill(_ ink: Ink, _ rect: CGRect) {
            context.setFillColor(ink.color)
            context.fill(rect)
        }
        func row(_ index: Int, _ origins: [Double]) -> CGRect {
            let height = geometry.rowHeights[index] + 2 * geometry.insets.vertical
            return CGRect(x: table.minX, y: table.minY + origins[index], width: table.width, height: height)
        }

        fill(.page, CGRect(origin: .zero, size: size))
        let rowOrigins = geometry.rowOrigins
        let columnOrigins = geometry.columnOrigins

        context.saveGState()
        context.addPath(outline)
        context.clip()
        fill(.table, table)
        fill(.header, row(0, rowOrigins))
        for index in geometry.rowHeights.indices where MarkdownTableGeometry.isTinted(row: index) {
            fill(.tint, row(index, rowOrigins))
        }
        for x in geometry.columnDividers {
            fill(.hairline, CGRect(x: table.minX + x, y: table.minY, width: 1, height: table.height))
        }
        for index in geometry.rowHeights.indices.dropFirst() {
            let line = CGRect(x: table.minX, y: table.minY + rowOrigins[index], width: table.width, height: 1)
            fill(index == 1 ? .border : .hairline, line)
        }
        context.restoreGState()

        for (index, height) in geometry.rowHeights.enumerated() {
            for (column, width) in geometry.columnWidths.enumerated() {
                drawCell(index, column, CGRect(
                    x: table.minX + columnOrigins[column],
                    y: table.minY + rowOrigins[index] + geometry.insets.vertical,
                    width: width,
                    height: height
                ))
            }
        }

        context.addPath(outline)
        context.setStrokeColor(Ink.border.color)
        context.setLineWidth(1)
        context.strokePath()
    }

    /// The card's own paper colours, the same in both apps.
    private enum Ink {
        case page, table, header, tint, hairline, border

        var color: CGColor {
            switch self {
            case .page: return CGColor(srgbRed: 0.969, green: 0.961, blue: 0.941, alpha: 1)
            case .table: return CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
            case .header: return CGColor(srgbRed: 0.933, green: 0.922, blue: 0.898, alpha: 1)
            case .tint: return CGColor(srgbRed: 0.980, green: 0.976, blue: 0.965, alpha: 1)
            case .hairline: return CGColor(srgbRed: 0.902, green: 0.890, blue: 0.863, alpha: 1)
            case .border: return CGColor(srgbRed: 0.800, green: 0.780, blue: 0.741, alpha: 1)
            }
        }
    }
}
