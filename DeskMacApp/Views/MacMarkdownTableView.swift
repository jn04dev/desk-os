import AppKit
import DeskCore
import SwiftUI

/// A Markdown table in a message, live or finished (JND-161).
///
/// Every cell is the Feed's own native text view, so links open in Desk, text selects and copies, and
/// reference codes work as they do in a message.
///
/// Heights never come from a second layout pass: `MacMarkdownTableContent` measures the cells, and one
/// `MarkdownTableGeometry` per width both reserves the table's space and places the cells in it. A row
/// that changes width (a sidebar sliding, say) can therefore never clip a cell or reach the next message.
struct MacMarkdownTableView: View {
    let table: MarkdownTable
    /// Rows shown so far (header included) while a live reply reveals them; nil shows all. Hidden rows
    /// keep their space.
    var visibleRows: Int? = nil
    @Environment(\.deskPalette) private var palette
    @Environment(\.markdownTableActions) private var actions
    @State private var holder = ContentHolder()
    @State private var isPointerOver = false

    private static let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)

    var body: some View {
        let content = holder.content(for: table, palette: palette)
        MacMarkdownTableStack {
            MacMarkdownTableActionBar(table: table, isLocal: actions.isLocal, isPointerOverTable: isPointerOver)
            MacMarkdownTableSizer(content: content)
                .overlay(alignment: .topLeading) {
                    GeometryReader { proxy in
                        let geometry = content.geometry(available: Double(proxy.size.width))
                        let visible = proxy.bounds(of: .scrollView(axis: .vertical))
                        surface(content, geometry, rows: geometry.mountedRows(
                            visible: visible.map { (top: Double($0.minY), bottom: Double($0.maxY)) }
                        ))
                    }
                }
        }
        .background(MacPointerArea(isPointerInside: $isPointerOver))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Table, \(table.columnCount) columns, \(table.rows.count) rows")
    }

    private func surface(_ content: MacMarkdownTableContent, _ geometry: MarkdownTableGeometry, rows: Range<Int>) -> some View {
        Group {
            if geometry.scrolls {
                ScrollView(.horizontal, showsIndicators: false) { grid(content, geometry, rows: rows) }
            } else {
                grid(content, geometry, rows: rows)
            }
        }
        .frame(width: geometry.visibleWidth, height: geometry.height, alignment: .topLeading)
        .background(palette.canvas.opacity(0.5), in: Self.shape)
        .clipShape(Self.shape)
        .overlay(Self.shape.strokeBorder(palette.hairlineStrong, lineWidth: 1))
    }

    private func grid(_ content: MacMarkdownTableContent, _ geometry: MarkdownTableGeometry, rows: Range<Int>) -> some View {
        let rowOrigins = geometry.rowOrigins
        let columnOrigins = geometry.columnOrigins
        let dividers = geometry.columnDividers
        return ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(palette.surfaceMuted)
                .frame(width: geometry.contentWidth, height: geometry.rowHeights[0] + 2 * geometry.insets.vertical)
            ForEach(rows.filter { MarkdownTableGeometry.isTinted(row: $0) && $0 < visibleRows ?? .max }, id: \.self) { row in
                Rectangle()
                    .fill(palette.surfaceMuted.opacity(0.32))
                    .frame(width: geometry.contentWidth, height: geometry.rowHeights[row] + 2 * geometry.insets.vertical)
                    .offset(y: rowOrigins[row])
            }
            ForEach(dividers.indices, id: \.self) { index in
                Rectangle()
                    .fill(palette.hairline)
                    .frame(width: 1, height: geometry.height)
                    .offset(x: dividers[index])
            }
            ForEach(rows, id: \.self) { row in
                ZStack(alignment: .topLeading) {
                    if row > 0 {
                        Rectangle()
                            .fill(row == 1 ? palette.hairlineStrong : palette.hairline)
                            .frame(width: geometry.contentWidth, height: 1)
                    }
                    // An empty cell, padding above all, needs no text view.
                    ForEach(content.rows[row].indices.filter { !content.rows[row][$0].key.text.isEmpty }, id: \.self) { column in
                        MacMarkdownTableCellView(
                            cell: content.rows[row][column],
                            palette: palette,
                            isLocal: actions.isLocal,
                            onReferenceCodeTapped: actions.onReferenceCodeTapped
                        )
                        .equatable()
                        .frame(width: geometry.columnWidths[column], height: geometry.rowHeights[row], alignment: .topLeading)
                        .offset(x: columnOrigins[column], y: geometry.insets.vertical)
                    }
                }
                .offset(y: rowOrigins[row])
                .opacity(row < visibleRows ?? .max ? 1 : 0)
                // A row still to be revealed keeps its space but takes no clicks.
                .allowsHitTesting(row < visibleRows ?? .max)
            }
        }
        .frame(width: geometry.contentWidth, height: geometry.height, alignment: .topLeading)
    }

    /// Keeps the styled cells between body runs. Never outlives the view, so a private table goes with it.
    @MainActor
    private final class ContentHolder {
        private var content: MacMarkdownTableContent?

        func content(for table: MarkdownTable, palette: DeskPalette) -> MacMarkdownTableContent {
            if let content, content.table == table, content.palette == palette { return content }
            let next = MacMarkdownTableContent(table: table, palette: palette, reusing: content)
            content = next
            return next
        }
    }
}

/// What the message around a table hands down to its cells.
struct MarkdownTableActions {
    /// Whether the text is private, which decides how a copy of it is handled. Private unless told
    /// otherwise, so a table nobody configured cannot leak a copy.
    var isLocal = true
    var onReferenceCodeTapped: ((String) -> Void)? = nil
}

private struct MarkdownTableActionsKey: EnvironmentKey {
    static var defaultValue: MarkdownTableActions { MarkdownTableActions() }
}

extension EnvironmentValues {
    var markdownTableActions: MarkdownTableActions {
        get { self[MarkdownTableActionsKey.self] }
        set { self[MarkdownTableActionsKey.self] = newValue }
    }
}

/// The styled and measured cells of one table in one palette.
@MainActor
final class MacMarkdownTableContent {
    /// Half a point under the message text, so a table reads as part of it but fits more.
    static let fontSize: CGFloat = 13
    static let insets = MarkdownTableInsets(horizontal: 12, vertical: 7)

    let table: MarkdownTable
    let palette: DeskPalette
    /// The header, then the body rows.
    let rows: [[Cell]]
    let columns: [MarkdownTableColumnMetrics]
    private var geometries: [(available: Double?, geometry: MarkdownTableGeometry)] = []

    /// Cells that look the same as one in `previous` are taken from it, so a table that grows while a
    /// reply streams styles and measures only its new text.
    init(table: MarkdownTable, palette: DeskPalette, reusing previous: MacMarkdownTableContent?) {
        self.table = table
        self.palette = palette
        var known: [Cell.Key: Cell] = [:]
        if let previous, previous.palette == palette {
            for cell in previous.rows.joined() { known[cell.key] = cell }
        }
        rows = ([table.header] + table.rows).enumerated().map { row, texts in
            zip(texts, table.alignments).map { text, alignment in
                let key = Cell.Key(text: text, isHeader: row == 0, alignment: alignment)
                if let cell = known[key] { return cell }
                let cell = Cell(key, palette: palette)
                known[key] = cell
                return cell
            }
        }
        columns = table.alignments.indices.map { [rows] column in
            MarkdownTableColumnMetrics(
                ideal: rows.map { $0[column].idealWidth }.max() ?? 1,
                longestWord: rows.map { $0[column].longestWordWidth }.max() ?? 1
            )
        }
    }

    func geometry(available: Double?) -> MarkdownTableGeometry {
        if let known = geometries.first(where: { $0.available == available }) { return known.geometry }
        let geometry = MarkdownTableGeometry(
            columns: columns,
            rowCount: rows.count,
            insets: Self.insets,
            available: available,
            cellHeight: { rows[$0][$1].height(atWidth: $2) }
        )
        // One layout pass asks about a handful of widths, over and over.
        if geometries.count == 4 { geometries.removeFirst() }
        geometries.append((available, geometry))
        return geometry
    }

    @MainActor
    final class Cell {
        struct Key: Hashable {
            let text: String
            let isHeader: Bool
            let alignment: MarkdownTableAlignment
        }

        let key: Key
        let finished: FeedFinishedText
        let idealWidth: Double
        let longestWordWidth: Double
        private lazy var measurer = MacSelectableRichTextView.MeasuringTextLayout(finished.attributed)

        init(_ key: Key, palette: DeskPalette) {
            self.key = key
            let styled = NSMutableAttributedString(attributedString: MacSelectableRichTextView(
                text: key.text,
                isLocal: true,
                fontSize: MacMarkdownTableContent.fontSize,
                foregroundColor: NSColor(palette.inkPrimary),
                isDark: palette.isDark
            ).makeTableCellText(isHeader: key.isHeader))
            // Room for the point `FeedSelectableTextSizing` takes off, and one for rounding inside TextKit.
            let slack = FeedSelectableTextSizing.pixelSnapMargin + 1
            idealWidth = Double(styled.size().width) + slack
            longestWordWidth = MarkdownTableWords.longest(in: styled.string)
                .map { Double(styled.attributedSubstring(from: $0).size().width) + slack }
                .max() ?? 0

            let paragraph = NSMutableParagraphStyle()
            switch key.alignment {
            case .leading: paragraph.alignment = .natural
            case .center: paragraph.alignment = .center
            case .trailing: paragraph.alignment = .right
            }
            styled.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: styled.length))
            finished = FeedFinishedText(styled)
        }

        /// The height the cell's text view reports for `width`: same engine, same measured width.
        func height(atWidth width: Double) -> Double {
            finished.size(width: FeedSelectableTextSizing.measurementWidth(forProposedWidth: width)) {
                measurer.measure(width: $0)
            }.height
        }
    }
}

/// Takes the table's space in the message. SwiftUI asks for the size on the main actor, where the cells
/// were measured, and the overlay then draws inside exactly that size.
private struct MacMarkdownTableSizer: NSViewRepresentable {
    let content: MacMarkdownTableContent

    @MainActor
    final class Coordinator {
        var content: MacMarkdownTableContent?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard context.coordinator.content !== content else { return }
        context.coordinator.content = content
        nsView.invalidateIntrinsicContentSize()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        let geometry = content.geometry(available: proposal.width.map { Double($0) })
        return CGSize(width: geometry.visibleWidth, height: geometry.height)
    }
}

private struct MacMarkdownTableCellView: View, Equatable {
    let cell: MacMarkdownTableContent.Cell
    let palette: DeskPalette
    let isLocal: Bool
    let onReferenceCodeTapped: ((String) -> Void)?

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.cell === rhs.cell && lhs.isLocal == rhs.isLocal && lhs.palette == rhs.palette
    }

    var body: some View {
        MacSelectableRichTextView(
            text: cell.key.text,
            isLocal: isLocal,
            fontSize: MacMarkdownTableContent.fontSize,
            foregroundColor: NSColor(palette.inkPrimary),
            isDark: palette.isDark,
            linkColor: NSColor(palette.accent),
            onReferenceCodeTapped: onReferenceCodeTapped,
            prebuilt: cell.finished
        )
    }
}
