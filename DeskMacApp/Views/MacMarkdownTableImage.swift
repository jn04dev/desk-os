import AppKit
import DeskCore

/// Draws a whole table as a PNG, off screen (JND-186). The picture never depends on the window: it uses the
/// light palette, its own layout width and every row, also those a long table has not mounted.
@MainActor
enum MacMarkdownTableImage {
    static let scale = 2.0

    static func png(of table: MarkdownTable) throws -> Data {
        guard MarkdownTableCard.mayFit(rowCount: table.rows.count + 1) else { throw MarkdownTableImageError.tooLarge }
        let content = MacMarkdownTableContent(table: table, palette: .warmLight, reusing: nil)
        let texts = content.rows.map { row in
            row.map { $0.key.text.isEmpty ? nil : MacSelectableRichTextView.MeasuringTextLayout(printed($0.finished.attributed)) }
        }
        let card = try MarkdownTableCard(
            columns: content.columns,
            rowCount: content.rows.count,
            preferredScale: scale
        ) { row, column, width in
            texts[row][column]?.measure(width: width).height ?? 0
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let context = CGContext(
            data: nil,
            width: card.pixelWidth,
            height: card.pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: space,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { throw MarkdownTableImageError.failed }
        context.translateBy(x: 0, y: CGFloat(card.pixelHeight))
        context.scaleBy(x: card.scale, y: -card.scale)
        context.setShouldSmoothFonts(false)

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        card.draw(in: context) { row, column, frame in
            texts[row][column]?.draw(in: frame)
        }

        guard let image = context.makeImage() else { throw MarkdownTableImageError.failed }
        let bitmap = NSBitmapImageRep(cgImage: image)
        // The size in points goes into the file, so apps that read it show the picture at its real size.
        bitmap.size = card.size
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw MarkdownTableImageError.failed }
        return png
    }

    /// A picture has nothing to click, so its links read as plain text.
    private static func printed(_ text: NSAttributedString) -> NSAttributedString {
        let printed = NSMutableAttributedString(attributedString: text)
        printed.removeAttribute(.link, range: NSRange(location: 0, length: printed.length))
        return printed
    }
}

/// Writes to a pasteboard and marks private content the way clipboard managers respect: they neither show
/// nor keep it.
enum MacPrivatePasteboard {
    static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    static func writePNG(_ png: Data, isLocal: Bool, to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
        if isLocal { markPrivate(pasteboard) }
    }

    static func markPrivate(_ pasteboard: NSPasteboard) {
        pasteboard.setData(Data(), forType: concealedType)
        pasteboard.setData(Data(), forType: transientType)
    }
}
