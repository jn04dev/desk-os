import DeskCore
import UIKit
import UniformTypeIdentifiers

/// Draws a whole table as a PNG, off screen (JND-186). The picture never depends on the screen: it uses the
/// light palette, its own layout width and every row, also those a long table has not mounted.
@MainActor
enum IOSMarkdownTableImage {
    /// `screenScale` is the screen's pixels per point; the picture uses 2 or 3.
    static func png(of table: MarkdownTable, screenScale: CGFloat) throws -> Data {
        guard MarkdownTableCard.mayFit(rowCount: table.rows.count + 1) else { throw MarkdownTableImageError.tooLarge }
        let content = IOSMarkdownTableContent(table: table, palette: .warmLight, isBoldText: false, reusing: nil)
        let texts = content.rows.map { row in
            row.map { $0.key.text.isEmpty ? nil : PrintedText($0.finished.attributed) }
        }
        let card = try MarkdownTableCard(
            columns: content.columns,
            rowCount: content.rows.count,
            preferredScale: min(3, Double(screenScale))
        ) { row, column, width in
            texts[row][column]?.height(atWidth: width) ?? 0
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = CGFloat(card.scale)
        format.opaque = true
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: card.size, format: format).pngData { renderer in
            card.draw(in: renderer.cgContext) { row, column, frame in
                texts[row][column]?.draw(in: frame)
            }
        }
    }

    /// One cell's text, measured and drawn by the same layout.
    private final class PrintedText {
        private let storage: NSTextStorage
        private let layoutManager = NSLayoutManager()
        private let container = NSTextContainer(size: CGSize(width: 1, height: CGFloat.greatestFiniteMagnitude))

        init(_ text: NSAttributedString) {
            storage = NSTextStorage(attributedString: text)
            // A picture has nothing to tap, so its links read as plain text.
            storage.removeAttribute(.link, range: NSRange(location: 0, length: storage.length))
            container.lineFragmentPadding = 0
            layoutManager.addTextContainer(container)
            storage.addLayoutManager(layoutManager)
        }

        func height(atWidth width: Double) -> Double {
            container.size = CGSize(width: width, height: .greatestFiniteMagnitude)
            layoutManager.ensureLayout(for: container)
            return Double(layoutManager.usedRect(for: container).height)
        }

        /// Draws the text at the top of `frame`, wrapped at its width, into the current context.
        func draw(in frame: CGRect) {
            _ = height(atWidth: Double(frame.width))
            let glyphs = layoutManager.glyphRange(for: container)
            layoutManager.drawBackground(forGlyphRange: glyphs, at: frame.origin)
            layoutManager.drawGlyphs(forGlyphRange: glyphs, at: frame.origin)
        }
    }
}

/// How private content goes on the pasteboard: it stays on this device and expires after two minutes.
enum IOSPrivatePasteboard {
    static func options(isLocal: Bool, now: Date = Date()) -> [UIPasteboard.OptionsKey: Any] {
        isLocal ? [.localOnly: true, .expirationDate: now.addingTimeInterval(120)] : [:]
    }

    static func writePNG(_ png: Data, isLocal: Bool, to pasteboard: UIPasteboard) {
        pasteboard.setItems([[UTType.png.identifier: png]], options: options(isLocal: isLocal))
    }
}
