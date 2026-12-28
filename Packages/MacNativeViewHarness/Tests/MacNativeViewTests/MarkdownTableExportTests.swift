import AppKit
import DeskCore
@testable import MacNativeViews
import SwiftUI
import XCTest

/// Copy PNG and Share PNG (JND-186): the picture holds the whole table whatever the window shows, and the
/// buttons sit clear of the cells and pass the table's privacy on.
@MainActor
final class MarkdownTableExportTests: XCTestCase {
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

    func testPictureIsAnOpaquePNGAtTwoPixelsPerPoint() throws {
        let png = try MacMarkdownTableImage.png(of: try Self.parse(Self.small))
        XCTAssertEqual(Array(png.prefix(8)), Self.signature)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: png))
        XCTAssertFalse(bitmap.hasAlpha, "a card without alpha looks the same on any background")
        XCTAssertEqual(CGFloat(bitmap.pixelsWide), bitmap.size.width * 2, accuracy: 1, "the file says it is @2x")
        for (x, y) in [(0, 0), (bitmap.pixelsWide - 1, 0), (0, bitmap.pixelsHigh - 1), (bitmap.pixelsWide / 2, bitmap.pixelsHigh / 2)] {
            let color = try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
            XCTAssertEqual(color.alphaComponent, 1)
        }
        let corner = try XCTUnwrap(bitmap.colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(corner.brightnessComponent, 0.9, "the card is light")
        XCTAssertGreaterThan(Self.darkPixels(in: bitmap), 200, "the text is drawn")
    }

    func testPictureHoldsTheFullWidthOfATableThatScrollsOnScreen() throws {
        let hosted = Self.host(Self.wide, width: 500)
        defer { hosted.close() }
        let scroll = try XCTUnwrap(hosted.textViews.first?.enclosingScrollView)
        XCTAssertLessThan(scroll.frame.width, 500)

        let document = try XCTUnwrap(scroll.documentView)
        let bitmap = try Self.picture(try Self.parse(Self.wide))
        XCTAssertGreaterThan(bitmap.size.width, document.frame.width)
        // The last column is really drawn, not only given room.
        XCTAssertGreaterThan(Self.darkPixels(in: bitmap, fromX: bitmap.pixelsWide * 11 / 12), 200)
    }

    func testPictureHoldsRowsThatAreNotMounted() throws {
        func table(rows: Int) throws -> MarkdownTable {
            try Self.parse("| a | b |\n|---|---|\n" + (1...rows).map { "| row \($0) | ok |" }.joined(separator: "\n"))
        }
        let few = try Self.picture(try table(rows: 10))
        let many = try Self.picture(try table(rows: 300))
        let margins: Double = 2 * MarkdownTableCard.margin
        let rowHeight: Double = (Double(few.size.height) - margins) / 11
        XCTAssertEqual(Double(many.size.height), margins + 301 * rowHeight, accuracy: 1)
        XCTAssertGreaterThan(Self.darkPixels(in: many, fromY: many.pixelsHigh * 9 / 10), 200, "the last rows are drawn")
    }

    func testPictureDoesNotFollowTheAppearance() throws {
        let table = try Self.parse(MarkdownTableTests.table)
        var pictures: [Data] = []
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            var result: Result<Data, Error> = .failure(MarkdownTableImageError.failed)
            NSAppearance(named: name)?.performAsCurrentDrawingAppearance {
                MainActor.assumeIsolated { result = Result { try MacMarkdownTableImage.png(of: table) } }
            }
            pictures.append(try result.get())
        }
        XCTAssertEqual(pictures[0], pictures[1])
    }

    func testAnOversizedTableIsRefusedAtOnce() {
        let table = MarkdownTable(
            alignments: [.leading, .leading, .leading],
            header: ["a", "b", "c"],
            rows: (1...1_300).map { ["row \($0)", "some text", "more"] }
        )
        let start = Date()
        XCTAssertThrows(MarkdownTableImageError.tooLarge) { try MacMarkdownTableImage.png(of: table) }
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.5)
    }

    // MARK: - Line breaks

    func testLineBreaksInACellShowAsLinesOnScreenAndInThePicture() throws {
        let one = "| a | b |\n|---|---|\n| first | x |"
        let three = "| a | b |\n|---|---|\n| first<br>second<br />third | x |"
        func height(_ source: String) throws -> CGFloat {
            let hosted = Self.host(source, width: 700)
            defer { hosted.close() }
            let cell = try XCTUnwrap(hosted.textViews.first { $0.string.hasPrefix("first") })
            XCTAssertFalse(cell.string.contains("<"))
            return cell.frame.height
        }
        XCTAssertGreaterThan(try height(three), try height(one) * 2.5)
        let short = try Self.picture(try Self.parse(one))
        let tall = try Self.picture(try Self.parse(three))
        XCTAssertGreaterThan(tall.size.height, short.size.height + 25)
    }

    // MARK: - Clipboard

    func testPrivateCopiesCarryThePrivacyFlags() throws {
        let png = try MacMarkdownTableImage.png(of: try Self.parse(Self.small))
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("desk-table-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        try XCTSkipUnless(pasteboard.setString("probe", forType: .string), "this login session has no pasteboard server (ssh)")
        let flags = [MacPrivatePasteboard.concealedType, MacPrivatePasteboard.transientType]
        for isLocal in [true, false] {
            MacPrivatePasteboard.writePNG(png, isLocal: isLocal, to: pasteboard)
            XCTAssertEqual(pasteboard.data(forType: .png), png)
            let types = pasteboard.types ?? []
            XCTAssertEqual(flags.filter(types.contains), isLocal ? flags : [])
        }
    }

    // MARK: - The buttons

    func testCopyButtonSitsAboveTheTableAndCopiesWithItsPrivacy() throws {
        for (source, width) in [(MarkdownTableTests.table, CGFloat(900)), (Self.wide, 500), (Self.small, 700)] {
            for isLocal in [true, false] {
                DeskMacClipboard.reset()
                let hosted = Self.host(source, width: width, isLocal: isLocal)
                defer { hosted.close() }
                let area = try XCTUnwrap(Self.pointerArea(in: hosted.host), "the table must follow the pointer")
                let frame = MacHarness.windowFrame(of: area)
                let cellTop = hosted.textViews.map { MacHarness.windowFrame(of: $0).maxY }.max() ?? 0
                XCTAssertLessThan(cellTop, frame.maxY - MacMarkdownTableActionBar.height, "the bar has a strip of its own")

                // Copy PNG is the left of the two buttons, which end at the table's right edge.
                let point = try Self.copyButton(in: hosted, frame: frame)
                Self.click(hosted.window, at: point)
                MacHarness.settle(hosted.host)
                XCTAssertEqual(DeskMacClipboard.imageCopies.count, 1, "\(width)")
                XCTAssertEqual(DeskMacClipboard.imageCopies.first?.isLocal, isLocal)
                XCTAssertEqual(DeskMacClipboard.imageCopies.first.map { Array($0.png.prefix(8)) }, Self.signature)
                XCTAssertEqual(DeskMacClipboard.copies, [], "copying the picture copies no text")
            }
        }
    }

    func testButtonsShowOnlyWhileThePointerIsOverTheTable() throws {
        let hosted = Self.host(MarkdownTableTests.table, width: 900)
        defer { hosted.close() }
        let area = try XCTUnwrap(Self.pointerArea(in: hosted.host))
        let strip = area.convert(area.bounds, to: hosted.host)
        let bar = NSRect(x: strip.maxX - 200, y: hosted.host.isFlipped ? strip.minY : strip.maxY - 22, width: 200, height: 22)
        func picture() throws -> Data {
            MacHarness.settle(hosted.host, minimum: 0.5)
            let bitmap = try XCTUnwrap(hosted.host.bitmapImageRepForCachingDisplay(in: bar))
            hosted.host.cacheDisplay(in: bar, to: bitmap)
            return try XCTUnwrap(bitmap.tiffRepresentation)
        }
        let event = MacHarness.mouseEvent(.leftMouseDown, at: .zero, in: hosted.window)
        let before = hosted.textViews.map(MacHarness.windowFrame)
        let hidden = try picture()
        area.mouseEntered(with: event)
        XCTAssertNotEqual(try picture(), hidden)
        XCTAssertEqual(hosted.textViews.map(MacHarness.windowFrame), before, "showing the bar moves nothing")
        area.mouseExited(with: event)
        XCTAssertEqual(try picture(), hidden)
    }

    // MARK: - Cards

    func testCardTextWithATableShowsItAndOtherTextIsLeftAlone() {
        func views(_ text: String) -> [String] {
            let hosted = HostedWindow(
                VStack {
                    MacTableAwareText(text: text, isLocal: true) { Text(text) }
                    MacSelectableRichTextView(text: "Below", isLocal: false, fontSize: 13, foregroundColor: .labelColor, isDark: false)
                }
                .frame(width: 520, height: 420),
                size: NSSize(width: 520, height: 420)
            )
            defer { hosted.close() }
            return hosted.textViews.map(\.string)
        }
        XCTAssertEqual(views("Choose:\n\n" + Self.small), ["Choose:", "Item", "Count", "Spaces", "12", "Tickets", "7", "Below"])
        XCTAssertEqual(views("Choose | now"), ["Below"])
    }

    // MARK: - Pictures to look at

    /// Writes what a table looks like to the folder in `DESK_TABLE_SHOTS`. Without it, this only checks
    /// that both appearances draw.
    func testTablesDrawInLightAndDark() throws {
        let folder = ProcessInfo.processInfo.environment["DESK_TABLE_SHOTS"].map { URL(fileURLWithPath: $0) }
        if let folder { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let message = "## Working Right Now\n\nWhat every Space is doing.\n\n" + MarkdownTableTests.table
            + "\n\nLine breaks and a small table:\n\n| Item | Count |\n|---|---:|\n| **Spaces**<br>all of them | 1,112 |\n| `Tickets` | 7 |\n| Reviews | 48 |\n\nNext: ship it."
        for (name, appearance, palette) in [("light", NSAppearance.Name.aqua, DeskPalette.warmLight), ("dark", .darkAqua, .studioDark)] {
            for width in [CGFloat(460), 900] {
                let hosted = HostedWindow(
                    AnyView(
                        MacFinishedMarkdownView(text: message, isLocal: false)
                            .padding(20)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .background(palette.canvas)
                            .environment(\.deskPalette, palette)
                    ),
                    size: NSSize(width: width, height: 760)
                )
                defer { hosted.close() }
                hosted.window.appearance = NSAppearance(named: appearance)
                Self.pointerArea(in: hosted.host)?.mouseEntered(with: MacHarness.mouseEvent(.leftMouseDown, at: .zero, in: hosted.window))
                MacHarness.settle(hosted.host, minimum: 0.5)
                let bitmap = try XCTUnwrap(hosted.host.bitmapImageRepForCachingDisplay(in: hosted.host.bounds))
                hosted.host.cacheDisplay(in: hosted.host.bounds, to: bitmap)
                let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                try folder.map { try png.write(to: $0.appendingPathComponent("screen-\(name)-\(Int(width)).png")) }
            }
        }
        for (name, source) in [("status", MarkdownTableTests.table), ("small", Self.small), ("wide", Self.wide)] {
            let png = try MacMarkdownTableImage.png(of: try Self.parse(source))
            try folder.map { try png.write(to: $0.appendingPathComponent("export-\(name).png")) }
        }
    }

    // MARK: - Helpers

    private static func host(_ text: String, width: CGFloat, isLocal: Bool = false) -> HostedWindow<AnyView> {
        HostedWindow(
            AnyView(
                MacFinishedMarkdownView(text: text, isLocal: isLocal)
                    .padding(20)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            ),
            size: NSSize(width: width, height: 900)
        )
    }

    private static func parse(_ source: String) throws -> MarkdownTable {
        guard case .table(let table)? = MarkdownBlockParser.parse(source).first else {
            throw MarkdownTableImageError.failed
        }
        return table
    }

    private static func picture(_ table: MarkdownTable) throws -> NSBitmapImageRep {
        let png = try MacMarkdownTableImage.png(of: table)
        return try XCTUnwrap(NSBitmapImageRep(data: png))
    }

    private static func pointerArea(in view: NSView) -> MacPointerArea.AreaView? {
        for sub in view.subviews {
            if let found = sub as? MacPointerArea.AreaView ?? pointerArea(in: sub) { return found }
        }
        return nil
    }

    /// The middle of Copy PNG: the bar is as wide as its two buttons, and Share PNG has the anchor view.
    private static func copyButton(in hosted: HostedWindow<AnyView>, frame: NSRect) throws -> NSPoint {
        let y = frame.maxY - MacMarkdownTableActionBar.height / 2
        func anchors(_ view: NSView) -> [NSView] {
            view.subviews.flatMap { [$0] + anchors($0) }
        }
        let share = try XCTUnwrap(anchors(hosted.host).first { view in
            let place = MacHarness.windowFrame(of: view)
            return type(of: view) == NSView.self && abs(place.midY - y) < 1 && abs(place.height - MacMarkdownTableActionBar.height) < 1
                && place.width < frame.width
        }, "Share PNG has no view to point the share menu at")
        return NSPoint(x: MacHarness.windowFrame(of: share).minX - 30, y: y)
    }

    private static func click(_ window: NSWindow, at point: NSPoint) {
        window.sendEvent(MacHarness.mouseEvent(.leftMouseDown, at: point, in: window))
        window.sendEvent(MacHarness.mouseEvent(.leftMouseUp, at: point, in: window))
    }

    /// Dark pixels from a column or row on, looking at every second one.
    private static func darkPixels(in bitmap: NSBitmapImageRep, fromX: Int = 0, fromY: Int = 0) -> Int {
        guard let bytes = bitmap.bitmapData else { return 0 }
        let step = bitmap.bitsPerPixel / 8
        var count = 0
        for y in stride(from: fromY, to: bitmap.pixelsHigh, by: 2) {
            for x in stride(from: fromX, to: bitmap.pixelsWide, by: 2) where bytes[y * bitmap.bytesPerRow + x * step] < 110 {
                count += 1
            }
        }
        return count
    }

    private func XCTAssertThrows(_ expected: MarkdownTableImageError, line: UInt = #line, _ body: () throws -> Data) {
        do {
            _ = try body()
            XCTFail("nothing was thrown", line: line)
        } catch {
            XCTAssertEqual(error as? MarkdownTableImageError, expected, line: line)
        }
    }
}
