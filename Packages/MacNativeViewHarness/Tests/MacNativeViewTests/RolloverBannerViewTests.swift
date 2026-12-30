import DeskCore
import SwiftUI
import XCTest
#if os(macOS)
import AppKit
@testable import MacNativeViews
#else
@testable import IOSNativeViews
import UIKit
#endif

/// The refresh banner of both apps (JND-213) is never cut mid-sentence. This file is in both harness
/// packages, through a symlink.
@MainActor
final class RolloverBannerViewTests: XCTestCase {
    #if os(macOS)
    private static let widths: [CGFloat] = [420, 600, 900]
    private static let narrowest: CGFloat = 340
    private static let actionTitle = "Refresh Session"
    #else
    private static let widths: [CGFloat] = [375, 393, 430]
    private static let narrowest: CGFloat = 375
    private static let actionTitle = "Refresh"
    #endif

    private func banner(_ content: RolloverBannerContent, maxLines: Int? = 2) -> RolloverBannerView {
        RolloverBannerView(content: content, isDisabled: false, maxLines: maxLines) {}
    }

    private func height(_ view: RolloverBannerView, width: CGFloat) -> CGFloat {
        #if os(macOS)
        MacHarness.bootstrap()
        return NSHostingView(rootView: view.frame(width: width)).fittingSize.height
        #else
        return UIHostingController(rootView: view).sizeThatFits(in: CGSize(width: width, height: 2_000)).height
        #endif
    }

    func testStaleBannerShowsItsWholeText() {
        XCTAssertEqual(RolloverBannerContent.staleAgy.title, "Refresh this session to enable Live Voice")
        for width in [Self.narrowest] + Self.widths {
            XCTAssertEqual(
                height(banner(.staleAgy), width: width),
                height(banner(.staleAgy, maxLines: nil), width: width),
                accuracy: 0.5,
                "cut at \(width) pt"
            )
        }
    }

    /// The old banner allowed one line. At the narrowest width the text needs more, so it wraps.
    func testStaleBannerWrapsWhereOneLineWouldCutIt() {
        XCTAssertGreaterThan(
            height(banner(.staleAgy), width: Self.narrowest),
            height(banner(.staleAgy, maxLines: 1), width: Self.narrowest) + 5
        )
    }

    func testActionTitleSaysWhatItDoes() {
        XCTAssertEqual(banner(.staleAgy).actionTitle, Self.actionTitle)
        XCTAssertEqual(banner(.leadReady(reason: "Context at 72%")).actionTitle, "Roll Over")
    }
}
