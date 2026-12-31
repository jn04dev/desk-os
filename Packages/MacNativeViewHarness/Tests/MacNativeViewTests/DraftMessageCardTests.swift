import DeskCore
import SwiftUI
import XCTest
#if os(macOS)
@testable import MacNativeViews
private typealias PlatformTextView = NSTextView
private typealias PlatformFont = NSFont
#else
@testable import IOSNativeViews
private typealias PlatformTextView = UITextView
private typealias PlatformFont = UIFont
#endif

/// Draft messages and quotes in a finished message (JND-225): the text wraps in the Feed's own type, stays
/// inside its card at every width, and Copy copies it without Markdown and with its privacy.
/// One file for both harnesses: the iOS one links to it.
@MainActor
final class DraftMessageCardTests: XCTestCase {
    private static let whatsapp = """
    ```whatsapp Caroline
    Hi **Caroline**, this is Athena, Jake's AI Chief of Staff. The new testimonials page is ready, and it needs one long look from you before it goes live on Friday.

    - Read the *three* new quotes
    - Check [the page](https://example.com/testimonials)
    ```
    """
    private static let whatsappText = """
    Hi Caroline, this is Athena, Jake's AI Chief of Staff. The new testimonials page is ready, and it needs one long look from you before it goes live on Friday.

    - Read the three new quotes
    - Check the page (https://example.com/testimonials)
    """
    private static let code = "```swift\nlet **a** = 1\n```"
    private static let quote = "> Hi **Caroline**,\n>\n> See you on Friday."
    private static let message = ["Here it is:", whatsapp, "```EMAIL Baja Legal Group\nDear team,\n```", code, quote, "Send them?"]
        .joined(separator: "\n\n")

    func testCardsWrapAndStayInTheMessageAtEveryWidth() throws {
        for width in [CGFloat(1200), 744, 390, 320] {
            let hosted = Self.host(Self.message, width: width)
            defer { hosted.close() }
            let views = hosted.textViews
            XCTAssertEqual(views.map(Self.string), [
                "Here it is:", Self.whatsappText, "Dear team,", "let **a** = 1", "Hi Caroline,\n\nSee you on Friday.", "Send them?",
            ], "[\(width)]")
            let frames = views.map { $0.convert($0.bounds, to: nil) }
            for (index, frame) in frames.enumerated() {
                XCTAssertGreaterThanOrEqual(frame.minX, 16, "[\(width)]")
                XCTAssertLessThanOrEqual(frame.maxX, width - 16 + 0.5, "[\(width)]")
                XCTAssertLessThanOrEqual(Self.neededHeight(of: views[index]), frame.height + 0.5, "[\(width)] text \(index) is clipped")
                for other in frames[(index + 1)...] {
                    let overlap = frame.intersection(other)
                    XCTAssertTrue(overlap.isNull || overlap.width < 0.5 || overlap.height < 0.5, "[\(width)] text \(index) is overlapped")
                }
            }
            XCTAssertFalse(try Self.isMonospaced(views[1]), "a draft is prose")
            XCTAssertTrue(try Self.isMonospaced(views[3]), "code stays code")
        }
    }

    func testCopyCopiesThePlainTextWithItsPrivacyAndShowsThePill() throws {
        for (source, expected) in [(Self.whatsapp, Self.whatsappText), (Self.quote, "Hi Caroline,\n\nSee you on Friday.")] {
            for isLocal in [true, false] {
                Clipboard.reset()
                var press: (@MainActor () -> Void)?
                let hosted = Self.host(source, width: 390, isLocal: isLocal) { press = $0 }
                defer { hosted.close() }
                try XCTUnwrap(press, "no Copy button")()
                XCTAssertEqual(Clipboard.copies, [Clipboard.Copy(text: expected, isLocal: isLocal)])
                XCTAssertTrue(Self.isPillShown)
                Self.removePill()
            }
        }
    }

    func testAMessageWithoutACardKeepsOneTextView() {
        for source in [Self.code, "> A short quote.", "Text\n\n> A short quote.\n\n```message.txt\nnot a draft\n```"] {
            let hosted = Self.host(source, width: 390)
            XCTAssertEqual(hosted.textViews.count, 1, source)
            hosted.close()
        }
    }

    /// No coloured bar at one side: a quote's frame is the same on the left as on the right.
    func testAQuoteHasNoAccentAtOneSide() throws {
        for palette in [DeskPalette.studioDark, .warmLight] {
            let renderer = ImageRenderer(
                content: QuoteCard(plainText: nil) { Color.clear.frame(width: 100, height: 40) }.environment(\.deskPalette, palette)
            )
            renderer.scale = 1
            let image = try XCTUnwrap(renderer.cgImage)
            var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
            let context = try XCTUnwrap(CGContext(
                data: &pixels, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            func pixel(_ x: Int) -> [Double] {
                let start = (image.height / 2 * image.width + x) * 4
                return pixels[start..<(start + 4)].map(Double.init)
            }
            XCTAssertGreaterThan(pixel(0)[3], 0, "the frame is drawn")
            for x in 0..<8 {
                for (left, right) in zip(pixel(x), pixel(image.width - 1 - x)) { XCTAssertEqual(left, right, accuracy: 2) }
            }
        }
    }

    // MARK: - Helpers

    #if os(macOS)
    private typealias Clipboard = DeskMacClipboard
    private typealias Hosted = HostedWindow<AnyView>
    private static var isPillShown: Bool { MacCopiedPill.shared.panel != nil }
    private static func removePill() { MacCopiedPill.shared.remove() }
    private static func string(_ view: NSTextView) -> String { view.string }
    private static func neededHeight(of view: NSTextView) -> CGFloat {
        guard let layout = view.layoutManager, let container = view.textContainer else { return .infinity }
        layout.ensureLayout(for: container)
        return layout.usedRect(for: container).height
    }
    #else
    private typealias Clipboard = DeskIOSClipboard
    private typealias Hosted = HostedController<AnyView>
    private static var isPillShown: Bool { IOSCopiedPill.shared.pill != nil }
    private static func removePill() { IOSCopiedPill.shared.remove() }
    private static func string(_ view: UITextView) -> String { view.text }
    private static func neededHeight(of view: UITextView) -> CGFloat {
        view.sizeThatFits(CGSize(width: view.bounds.width, height: .greatestFiniteMagnitude)).height
    }
    #endif

    private static func isMonospaced(_ view: PlatformTextView) throws -> Bool {
        #if os(macOS)
        let font = view.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? PlatformFont
        return try XCTUnwrap(font).fontDescriptor.symbolicTraits.contains(.monoSpace)
        #else
        let font = view.attributedText.attribute(.font, at: 0, effectiveRange: nil) as? PlatformFont
        return try XCTUnwrap(font).fontDescriptor.symbolicTraits.contains(.traitMonoSpace)
        #endif
    }

    private static func host(
        _ text: String,
        width: CGFloat,
        isLocal: Bool = false,
        onCopyButton: (@MainActor (@escaping @MainActor () -> Void) -> Void)? = nil
    ) -> Hosted {
        #if os(macOS)
        let message = MacFinishedMarkdownView(text: text, isLocal: isLocal)
        #else
        let message = IOSFinishedMarkdownView(text: text, isLocal: isLocal)
        #endif
        return Hosted(
            AnyView(
                message
                    .padding(16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .environment(\.agendaMarkReporter, onCopyButton.map { report in
                        AgendaMarkReporter(report: { _, _, _ in }, reportPress: { name, press in if name == "copy" { report(press) } })
                    })
            ),
            size: CGSize(width: width, height: 1400)
        )
    }
}
