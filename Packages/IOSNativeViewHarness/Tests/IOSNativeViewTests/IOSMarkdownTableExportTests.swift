import DeskCore
@testable import IOSNativeViews
import SwiftUI
import UIKit
import XCTest

/// Copy PNG and Share PNG (JND-186): the picture holds the whole table whatever the screen shows, and the
/// buttons sit clear of the cells and pass the table's privacy on.
@MainActor
final class IOSMarkdownTableExportTests: XCTestCase {
    private static let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    private static let small = "| Item | Count |\n|---|---:|\n| **Spaces** | 12 |\n| `Tickets` | 7 |"
    private static let wide: String = {
        let columns: [String] = (1...12).map { "Column \($0)" }
        let header = columns.joined(separator: " | ")
        let row = columns.map { "\($0) holds a sentence that needs some room" }.joined(separator: " | ")
        let delimiter = String(repeating: "---|", count: 12)
        return "| \(header) |\n|\(delimiter)\n| \(row) |"
    }()

    // MARK: - The picture

    func testPictureIsAnOpaquePNGAtTheScreensScale() throws {
        let table = try Self.parse(Self.small)
        let double = try Self.picture(table, screenScale: 2)
        let triple = try Self.picture(table, screenScale: 3)
        XCTAssertEqual(Double(triple.width) / Double(double.width), 1.5, accuracy: 0.01)
        for picture in [double, triple] {
            XCTAssertTrue([.none, .noneSkipFirst, .noneSkipLast].contains(picture.alphaInfo), "a card without alpha looks the same on any background")
            let pixels = try Pixels(picture)
            XCTAssertGreaterThan(pixels.red(x: 0, y: 0), 230, "the card is light")
            XCTAssertGreaterThan(pixels.red(x: picture.width - 1, y: picture.height - 1), 230)
            XCTAssertGreaterThan(pixels.dark(), 200, "the text is drawn")
        }
    }

    func testPictureHoldsTheFullWidthOfATableThatScrollsOnScreen() throws {
        let hosted = Self.host(Self.wide, width: 390)
        defer { hosted.close() }
        let scroll = try XCTUnwrap(hosted.textViews.first?.superview.flatMap(Self.scroller))
        XCTAssertLessThan(scroll.bounds.width, 390)
        XCTAssertGreaterThan(scroll.contentSize.width, 390)

        let picture = try Self.picture(try Self.parse(Self.wide), screenScale: 2)
        XCTAssertGreaterThan(CGFloat(picture.width) / 2, scroll.contentSize.width)
        // The last column is really drawn, not only given room.
        XCTAssertGreaterThan(try Pixels(picture).dark(fromX: picture.width * 11 / 12), 200)
    }

    func testPictureHoldsRowsThatAreNotMounted() throws {
        func table(rows: Int) throws -> MarkdownTable {
            try Self.parse("| a | b |\n|---|---|\n" + (1...rows).map { "| row \($0) | ok |" }.joined(separator: "\n"))
        }
        let few = try Self.picture(try table(rows: 10), screenScale: 2)
        let many = try Self.picture(try table(rows: 300), screenScale: 2)
        let margins: Double = 4 * MarkdownTableCard.margin
        let rowHeight: Double = (Double(few.height) - margins) / 11
        XCTAssertEqual(Double(many.height), margins + 301 * rowHeight, accuracy: 2)
        XCTAssertGreaterThan(try Pixels(many).dark(fromY: many.height * 9 / 10), 200, "the last rows are drawn")
    }

    func testAnOversizedTableIsRefusedAtOnce() {
        let table = MarkdownTable(
            alignments: [.leading, .leading, .leading],
            header: ["a", "b", "c"],
            rows: (1...1_300).map { ["row \($0)", "some text", "more"] }
        )
        DeskIOSClipboard.reset()
        let start = Date()
        do {
            try IOSMarkdownTableActionBar.copyImage(of: table, isLocal: false, screenScale: 3)
            XCTFail("nothing was thrown")
        } catch {
            XCTAssertEqual(error as? MarkdownTableImageError, .tooLarge)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.5)
        XCTAssertEqual(DeskIOSClipboard.imageCopies, [], "a refusal leaves the clipboard alone")
    }

    // MARK: - Line breaks

    func testLineBreaksInACellShowAsLinesOnScreenAndInThePicture() throws {
        let one = "| a | b |\n|---|---|\n| first | x |"
        let three = "| a | b |\n|---|---|\n| first<br>second<br />third | x |"
        func height(_ source: String) throws -> CGFloat {
            let hosted = Self.host(source, width: 390)
            defer { hosted.close() }
            let cell = try XCTUnwrap(hosted.textViews.first { $0.text.hasPrefix("first") })
            XCTAssertFalse(cell.text.contains("<"))
            return cell.bounds.height
        }
        XCTAssertGreaterThan(try height(three), try height(one) * 2.5)
        let short = try Self.picture(try Self.parse(one), screenScale: 2)
        let tall = try Self.picture(try Self.parse(three), screenScale: 2)
        XCTAssertGreaterThan(tall.height, short.height + 50)
    }

    // MARK: - Clipboard

    func testPrivateCopiesStayOnTheDeviceAndExpire() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let options = IOSPrivatePasteboard.options(isLocal: true, now: now)
        XCTAssertEqual(options[.localOnly] as? Bool, true)
        XCTAssertEqual(options[.expirationDate] as? Date, now.addingTimeInterval(120))
        XCTAssertTrue(IOSPrivatePasteboard.options(isLocal: false, now: now).isEmpty)

        let table = try Self.parse(Self.small)
        for isLocal in [true, false] {
            DeskIOSClipboard.reset()
            try IOSMarkdownTableActionBar.copyImage(of: table, isLocal: isLocal, screenScale: 2)
            XCTAssertEqual(DeskIOSClipboard.imageCopies.map(\.isLocal), [isLocal])
            XCTAssertEqual(DeskIOSClipboard.imageCopies.first.map { Array($0.png.prefix(8)) }, Self.signature)
            XCTAssertEqual(DeskIOSClipboard.copies, [], "copying the picture copies no text")
        }
    }

    // MARK: - The buttons

    func testButtonsHaveAStripOfTheirOwnAboveTheCells() throws {
        for (source, width) in [(Self.small, CGFloat(390)), (Self.wide, 390), (Self.wide, 744), (Self.small, 1024)] {
            let hosted = Self.host(source, width: width)
            defer { hosted.close() }
            let share = try XCTUnwrap(Self.shareAnchor(in: hosted.window), "Share PNG has no view to point the share sheet at")
            let frame = share.convert(share.bounds, to: nil)
            XCTAssertEqual(frame.height, IOSMarkdownTableActionBar.height, accuracy: 0.5)
            XCTAssertLessThanOrEqual(frame.maxX, width, "[\(width)] the buttons leave the screen")
            for cell in hosted.textViews {
                let place = cell.convert(cell.bounds, to: nil)
                XCTAssertGreaterThanOrEqual(place.minY, frame.maxY + IOSMarkdownTableStack.spacing, "[\(width)] a button covers a cell")
            }
        }
    }

    // MARK: - Cards

    func testCardTextWithATableShowsItAndOtherTextIsLeftAlone() {
        func views(_ text: String) -> [String] {
            let hosted = HostedController(
                VStack {
                    IOSTableAwareText(text: text, isLocal: true) { Text(text) }
                    IOSSelectableRichTextView(text: "Below", isLocal: false, fontSize: 15, foregroundColor: .label, isDark: false)
                }
            )
            defer { hosted.close() }
            return hosted.textViews.map(\.text)
        }
        XCTAssertEqual(
            Set(views("Choose:\n\n" + Self.small)),
            ["Choose:", "Item", "Count", "Spaces", "12", "Tickets", "7", "Below"]
        )
        XCTAssertEqual(views("Choose | now"), ["Below"])
    }

    // MARK: - Helpers

    private static func host(_ text: String, width: CGFloat) -> HostedController<AnyView> {
        HostedController(
            AnyView(
                IOSFinishedMarkdownView(text: text, isLocal: false)
                    .padding(16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            ),
            size: CGSize(width: width, height: 1000)
        )
    }

    private static func parse(_ source: String) throws -> MarkdownTable {
        guard case .table(let table)? = MarkdownBlockParser.parse(source).first else {
            throw MarkdownTableImageError.failed
        }
        return table
    }

    private static func picture(_ table: MarkdownTable, screenScale: CGFloat) throws -> CGImage {
        let png = try IOSMarkdownTableImage.png(of: table, screenScale: screenScale)
        XCTAssertEqual(Array(png.prefix(8)), signature)
        return try XCTUnwrap(UIImage(data: png)?.cgImage)
    }

    private static func scroller(around view: UIView) -> UIScrollView? {
        var next: UIView? = view
        while let current = next {
            if let scroll = current as? UIScrollView { return scroll }
            next = current.superview
        }
        return nil
    }

    /// The plain view behind Share PNG.
    private static func shareAnchor(in view: UIView) -> UIView? {
        for sub in view.subviews {
            if type(of: sub) == UIView.self, !sub.isUserInteractionEnabled,
               abs(sub.bounds.height - IOSMarkdownTableActionBar.height) < 0.5 { return sub }
            if let found = shareAnchor(in: sub) { return found }
        }
        return nil
    }

    /// The picture as plain RGBA bytes, whatever format the decoder chose.
    private struct Pixels {
        let width: Int
        let height: Int
        let bytes: [UInt8]

        init(_ image: CGImage) throws {
            width = image.width
            height = image.height
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            let isDrawn = bytes.withUnsafeMutableBytes { buffer in
                guard let context = CGContext(
                    data: buffer.baseAddress,
                    width: image.width,
                    height: image.height,
                    bitsPerComponent: 8,
                    bytesPerRow: image.width * 4,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ) else { return false }
                context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
                return true
            }
            guard isDrawn else { throw MarkdownTableImageError.failed }
            self.bytes = bytes
        }

        func red(x: Int, y: Int) -> UInt8 { bytes[(y * width + x) * 4] }

        /// Dark pixels from a column or row on, looking at every second one.
        func dark(fromX: Int = 0, fromY: Int = 0) -> Int {
            var count = 0
            for y in stride(from: fromY, to: height, by: 2) {
                for x in stride(from: fromX, to: width, by: 2) where red(x: x, y: y) < 110 { count += 1 }
            }
            return count
        }
    }
}
