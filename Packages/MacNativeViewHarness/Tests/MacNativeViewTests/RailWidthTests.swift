import AppKit
import DeskCore
@testable import MacNativeViews
import SwiftUI
import XCTest

/// JND-202: what the Agenda rail holds adapts to every width the rail can be dragged to.
@MainActor
final class RailWidthTests: XCTestCase {
    /// The rail's margins, the card's padding and the row's symbol, beside the buttons of a decision.
    private static let besideButtons: CGFloat = 63

    @MainActor
    private final class Measured {
        var buttons = CGSize.zero
        var approvals = CGSize.zero
    }

    private struct Rail: View {
        let approveTitle: String
        let measured: Measured
        let width: CGFloat

        var body: some View {
            VStack(alignment: .leading, spacing: 10) {
                MacDecisionAnswerButtons(
                    approveTitle: approveTitle, canApprove: true, canDeny: true, onApprove: {}, onDeny: {}, onOpen: {}
                )
                .onGeometryChange(for: CGSize.self) { $0.size } action: { measured.buttons = $0 }
                .frame(width: width - RailWidthTests.besideButtons, alignment: .leading)
                MacApprovalsList(summary: RailWidthTests.approvals, openRowID: "a", onApprove: { _ in }, onDismiss: { _ in })
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { measured.approvals = $0 }
                    .frame(width: width - 21)
                Spacer(minLength: 0)
            }
        }
    }

    private static let long = String(repeating: "packages/very-long-folder-name/", count: 6)
    private static let approvals = ApprovalsSummary(items: [
        DeferredApproval(
            id: "a", status: .pending, category: .other, title: "rm \(long)", plainSummary: "Deletes a folder.",
            reason: "Confirmation required: rm", command: "rm -rf \(long)", cwd: "/Users/alice/Code/garage",
            driftWarning: nil, replayable: true, spaceLabel: "Garage", local: false
        ),
    ])

    private func measure(_ approveTitle: String, rail width: CGFloat) -> Measured {
        let measured = Measured()
        let hosted = HostedWindow(
            Rail(approveTitle: approveTitle, measured: measured, width: width),
            size: NSSize(width: width, height: 700), settleTimeout: 0.3
        )
        hosted.close()
        return measured
    }

    func testNothingIsWiderThanTheRail() {
        let range = SidebarWidthPolicy.range(.agenda)
        // 256 pt: the smallest window holds the rail a little below its minimum.
        for width in [256, CGFloat(range.lowerBound), 305, 400, CGFloat(range.upperBound)] {
            for title in ["Approve: Yes", "Approve: Merge it and deploy to production tonight"] {
                let measured = measure(title, rail: width)
                XCTAssertGreaterThan(measured.buttons.height, 0)
                XCTAssertLessThanOrEqual(measured.buttons.width, width - Self.besideButtons + 0.5, "\(title) at \(width) pt")
                XCTAssertEqual(measured.approvals.width, width - 21, accuracy: 0.5, "approvals at \(width) pt")
            }
        }
    }

    func testApproveGetsItsOwnLineWhereItWouldBeCutShort() {
        let oneRow = measure("Approve: Yes", rail: 520).buttons.height
        let twoRows = measure("Approve: Yes", rail: 260).buttons.height
        XCTAssertEqual(oneRow, 24, accuracy: 1)
        XCTAssertEqual(twoRows, 54, accuracy: 2)
        XCTAssertEqual(measure("Approve: Yes", rail: 305).buttons.height, oneRow, "the default rail is as it was")
        XCTAssertEqual(measure("Approve: Merge the branch now", rail: 305).buttons.height, twoRows)
        XCTAssertEqual(measure("Approve: Merge the branch now", rail: 520).buttons.height, oneRow)
    }
}
