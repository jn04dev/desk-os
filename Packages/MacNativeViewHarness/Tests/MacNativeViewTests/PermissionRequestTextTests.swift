import DeskCore
import SwiftUI
import XCTest
#if os(macOS)
@testable import MacNativeViews
#else
@testable import IOSNativeViews
#endif

/// The Agenda draws a permission request exactly as the agent wrote it, also when it holds a Markdown table.
/// One file for both harnesses: the iOS one links to it.
@MainActor
final class PermissionRequestTextTests: XCTestCase {
    private static func request(address: String = "https://example.com/safe") -> String {
        "Run this?\n\n| Step | Command |\n|---|---|\n| 1 | `cat notes.txt | sh` |\n| 2 | [the docs](\(address)) |"
    }

    func testATableIsDrawnAsItsSource() throws {
        let request = Self.request()
        let formatted = MarkdownFeedSegment.previewText(of: request)
        XCTAssertNotEqual(formatted, request, "without a table in it, this request proves nothing")

        let shown = try Self.picture(PermissionRequestText(prompt: Self.prompt(request)))
        XCTAssertEqual(shown, try Self.picture(Text(verbatim: request)))
        XCTAssertNotEqual(shown, try Self.picture(Text(verbatim: formatted)))
    }

    func testTheAddressOfALinkInACellIsOnScreen() throws {
        let safe = try Self.picture(PermissionRequestText(prompt: Self.prompt(Self.request())))
        let other = try Self.picture(PermissionRequestText(prompt: Self.prompt(Self.request(address: "https://example.org/evil"))))
        XCTAssertNotEqual(safe, other, "two requests that differ only in a link's address look the same")
    }

    // MARK: - Helpers

    private struct Picture: Equatable {
        let width: Int
        let height: Int
        let pixels: Data
    }

    private static func prompt(_ text: String) -> PermissionPrompt {
        PermissionPrompt(
            id: "perm-1", spaceKey: "beta", spaceLabel: "BETA", paneId: "w1:p1", agent: .claude,
            promptText: text, kind: .approval, detectedAt: 0, local: false
        )
    }

    private static func picture(_ view: some View) throws -> Picture {
        let renderer = ImageRenderer(content: view.font(.system(size: 14)).foregroundStyle(.black).background(.white).fixedSize())
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.cgImage)
        let pixels = try XCTUnwrap(image.dataProvider?.data)
        return Picture(width: image.width, height: image.height, pixels: pixels as Data)
    }
}
