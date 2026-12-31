import AppKit
import DeskCore
@testable import MacNativeViews
import SwiftUI
import XCTest

/// Allow never stands beside a permission request the Agenda rail row cuts off (JND-194): the row offers
/// Review, which opens the details, unless the layout shows every line.
@MainActor
final class PermissionPreviewTests: XCTestCase {
    /// The request's column in the 305 pt rail.
    private static let column: CGFloat = 242
    private static let shortRow: Set<String> = ["allow", "deny", "open"]
    private static let longRow: Set<String> = ["review", "deny", "open"]

    /// Four words that each need a line of their own, few enough characters that counting them says three.
    private static let wastefulWrap = Array(repeating: String(repeating: "m", count: 20), count: 4).joined(separator: " ")

    @MainActor @Observable
    final class Model {
        var text: String
        var width: CGFloat
        /// A line limit set above the row.
        var outerLineLimit: Int?
        var scale = SidebarFontScale.standard
        @ObservationIgnored var pressed: [String] = []
        @ObservationIgnored var buttons = CGRect.zero

        init(_ text: String, width: CGFloat) {
            self.text = text
            self.width = width
        }
    }

    private struct Row: View {
        let model: Model

        var body: some View {
            ScrollView {
                MacPermissionPreview(prompt: PermissionPreviewTests.prompt(model.text)) { needsReview in
                    MacPermissionAnswerButtons(
                        needsReview: needsReview,
                        isBusy: false,
                        onAllow: { model.pressed.append("allow") },
                        onReview: { model.pressed.append("review") },
                        onDeny: { model.pressed.append("deny") },
                        onOpen: { model.pressed.append("open") }
                    )
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.buttons = $0 }
                }
                .frame(width: model.width)
                .lineLimit(model.outerLineLimit)
                .environment(\.sidebarFontScale, model.scale)
            }
        }
    }

    private static func prompt(_ text: String) -> PermissionPrompt {
        PermissionPrompt(
            id: "perm-1", spaceKey: "beta", spaceLabel: "BETA", paneId: "w1:p1", agent: .claude,
            promptText: text, kind: .approval, detectedAt: 0, local: false
        )
    }

    private static let windowSize = NSSize(width: 320, height: 400)

    private func host(_ model: Model) -> HostedWindow<Row> {
        HostedWindow(Row(model: model), size: Self.windowSize, settleTimeout: 0.3)
    }

    private func spin(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }

    /// Clicks all the way along the button row and returns what answered: what the user can press.
    private func pressable(_ model: Model, in hosted: HostedWindow<Row>) -> Set<String> {
        MacHarness.settle(hosted.host, timeout: 0.3)
        model.pressed = []
        let row = model.buttons
        XCTAssertGreaterThan(row.height, 0, "the buttons are not on screen")
        for x in stride(from: row.minX + 3, to: row.maxX, by: 6) {
            let point = NSPoint(x: x, y: Self.windowSize.height - row.midY)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                hosted.window.sendEvent(MacHarness.mouseEvent(type, at: point, in: hosted.window))
            }
            spin(0.01)
        }
        spin(0.1)
        return Set(model.pressed)
    }

    private func pressable(_ text: String, width: CGFloat = PermissionPreviewTests.column) -> Set<String> {
        let model = Model(text, width: width)
        let hosted = host(model)
        defer { hosted.close() }
        return pressable(model, in: hosted)
    }

    func testAShortCommandOffersAllow() {
        XCTAssertEqual(pressable("Run `git status`?"), Self.shortRow)
    }

    func testThreeShortLinesOfferAllow() {
        XCTAssertEqual(pressable("Run these?\ngit fetch\ngit status"), Self.shortRow)
    }

    func testFourLinesOfferReviewInsteadOfAllow() {
        XCTAssertEqual(pressable("Run these?\ngit fetch\ngit status\nrm -rf build"), Self.longRow)
    }

    func testALongLineThatWrapsPastThreeOffersReview() {
        let command = "rsync -a --delete " + String(repeating: "packages/very-long-folder-name/", count: 6)
        XCTAssertEqual(pressable(command), Self.longRow)
    }

    func testWhatTheLayoutCutsOffOffersReviewEvenWhenCountingSaysItFits() {
        XCTAssertFalse(
            PermissionPreviewBudget.exceeds(Self.wastefulWrap, width: Double(Self.column)),
            "counting catches this one, so it proves nothing about the layout"
        )
        XCTAssertEqual(pressable(Self.wastefulWrap), Self.longRow)
    }

    func testANarrowColumnOffersReview() {
        let command = "git push --force-with-lease origin main:release-candidate"
        XCTAssertEqual(pressable(command), Self.shortRow)
        XCTAssertEqual(pressable(command, width: 100), Self.longRow)
    }

    /// Were the unseen full-length copy clipped too, a cut-off request would seem to fit.
    func testALineLimitAboveTheRowNeverMakesACutOffRequestFit() {
        let model = Model(Self.wastefulWrap, width: Self.column)
        model.outerLineLimit = 1
        let hosted = host(model)
        defer { hosted.close() }
        XCTAssertEqual(pressable(model, in: hosted), Self.longRow)
    }

    /// Words that fit at the standard size can be cut off at a larger one (JND-229).
    func testLargerTextThatNoLongerFitsOffersReview() {
        let model = Model("Copy packages/website/public/photographs to the staging server and then start the site again there?", width: 280)
        let hosted = host(model)
        defer { hosted.close() }
        XCTAssertEqual(pressable(model, in: hosted), Self.shortRow)
        model.scale = .extraLarge
        XCTAssertEqual(pressable(model, in: hosted), Self.longRow)
        model.scale = .standard
        XCTAssertEqual(pressable(model, in: hosted), Self.shortRow)
    }

    /// In the narrowest rail the largest titles do not fit beside each other, and none may be cut short (JND-229).
    func testLargerAnswersTakeTwoLinesInsteadOfBeingCutShort() {
        /// What the rail's margins, the row's padding and the row's symbol leave.
        func column(_ rail: CGFloat, _ scale: SidebarFontScale) -> CGFloat {
            rail - 21 - 2 * scale.spacing(8) - scale.spacing(7) - scale.size(14)
        }
        func width(of title: String, _ scale: SidebarFontScale) -> CGFloat {
            NSHostingView(
                rootView: MacRailActionButton(title: title, tint: .red, action: {}).fixedSize().environment(\.sidebarFontScale, scale)
            ).fittingSize.width
        }
        for scale in SidebarFontScale.allCases {
            for rail in [CGFloat(SidebarWidthPolicy.range(.agenda).lowerBound), 305, 520] {
                let room = column(rail, scale)
                let model = Model("Run `ls`?", width: room)
                model.scale = scale
                let hosted = host(model)
                defer { hosted.close() }
                MacHarness.settle(hosted.host, timeout: 0.3)
                let place = "\(scale) at \(rail) pt"
                XCTAssertLessThanOrEqual(model.buttons.width, room + 0.5, place)
                let second = width(of: "Deny", scale) + width(of: "Open", scale) + 2 * scale.spacing(8) + 4
                XCTAssertLessThanOrEqual(second, room, "\(place): Deny and Open in full")
                let first = width(of: "Allow", scale) + scale.spacing(8)
                let fits = first + second <= room
                let line = scale.size(24)
                XCTAssertTrue(fits || scale != .standard, "\(place): the standard size always fits")
                XCTAssertEqual(model.buttons.height, fits ? line : 2 * line + scale.spacing(6), accuracy: 1, place)
            }
        }
    }

    /// Approve names the answer it sends. Larger text gives it a second line, and only then (JND-229).
    func testApproveTakesASecondLineOnlyWithLargerText() {
        func height(_ scale: SidebarFontScale, width: CGFloat) -> CGFloat {
            var height: CGFloat = 0
            let host = NSHostingView(
                rootView: MacRailActionButton(
                    title: "Approve: Replace it tonight", tint: .orange, prominent: true, lines: scale.lines(1), action: {}
                )
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                // The height of one line, as in a row that is short of height.
                .frame(width: width, height: scale.size(24))
                .environment(\.sidebarFontScale, scale)
            )
            let window = HarnessWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.orderFrontRegardless()
            MacHarness.settle(host, timeout: 0.3)
            window.close()
            return height
        }
        XCTAssertEqual(height(.standard, width: 150), 24, accuracy: 0.5, "one line, as before")
        XCTAssertEqual(height(.extraLarge, width: 400), SidebarFontScale.extraLarge.size(24), accuracy: 0.5, "one line where it fits")
        XCTAssertGreaterThan(height(.extraLarge, width: 170), SidebarFontScale.extraLarge.size(24) + 5, "two lines where it does not")
    }

    /// The same prompt can come back with new words, and the old measurement must not speak for them.
    func testNewWordsUnderTheSameIDAreMeasuredAgain() {
        let model = Model("Run `ls`?", width: Self.column)
        let hosted = host(model)
        defer { hosted.close() }
        XCTAssertEqual(pressable(model, in: hosted), Self.shortRow)
        model.text = Self.wastefulWrap
        XCTAssertEqual(pressable(model, in: hosted), Self.longRow)
        model.text = "Run `ls`?"
        XCTAssertEqual(pressable(model, in: hosted), Self.shortRow)
    }
}
