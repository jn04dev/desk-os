import DeskCore
@testable import IOSNativeViews
import SwiftUI
import UIKit
import XCTest

/// The Approvals section of the iPhone Agenda (JND-167, under the JND-135 reflow gate): closed rows keep
/// one line and one height whatever they hold, the section never gets wider than the sheet, and what
/// stands above it never moves.
@MainActor
final class ApprovalsStackTests: XCTestCase {
    private static func item(
        _ id: String,
        status: DeferredApprovalStatus = .pending,
        category: DeferredApprovalCategory = .cleanup,
        title: String = "rm prototype/node_modules",
        command: String = "rm -rf prototype/node_modules",
        drift: String? = nil
    ) -> DeferredApproval {
        DeferredApproval(
            id: id,
            status: status,
            category: category,
            bulkEligible: category != .production,
            title: title,
            plainSummary: "Deletes prototype/node_modules. It runs in ~/Code/garage.",
            reason: "Confirmation required: rm",
            command: command,
            cwd: "/Users/alice/Code/garage",
            driftWarning: drift,
            replayable: true,
            spaceLabel: "Garage",
            local: false
        )
    }

    private static let long = String(repeating: "packages/very-long-folder-name/", count: 12)

    /// The sheet as the app lays it out: a section above, the approvals, a section below.
    private struct Sheet: View {
        let model: Model

        var body: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    marker(\.above)
                    if !model.summary.items.isEmpty {
                        ApprovalsListView(
                            summary: model.summary,
                            openRowID: model.openRowID,
                            selection: model.selection,
                            onApprove: { _ in },
                            onDismiss: { _ in },
                            onApproveBatch: { _ in }
                        )
                        .id(model.identity)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("sheet")) } action: { model.stack = $0 }
                    }
                    marker(\.below)
                }
                .padding(16)
            }
            .coordinateSpace(.named("sheet"))
        }

        private func marker(_ path: ReferenceWritableKeyPath<Model, CGRect>) -> some View {
            Color.gray
                .frame(height: 60)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("sheet")) } action: { model[keyPath: path] = $0 }
        }
    }

    @MainActor @Observable
    final class Model {
        var summary: ApprovalsSummary
        var openRowID: String?
        var selection = ApprovalSelection()
        /// A new value rebuilds the list with the open row and selection above.
        var identity = 0
        @ObservationIgnored var above: CGRect = .zero
        @ObservationIgnored var stack: CGRect = .zero
        @ObservationIgnored var below: CGRect = .zero

        init(_ items: [DeferredApproval]) { summary = ApprovalsSummary(items: items) }
    }

    /// Lays the sheet out until its frames stay the same for three passes.
    private func settle(_ window: UIWindow, _ model: Model) {
        var previous: [CGRect] = []
        var calm = 0
        for _ in 0..<100 where calm < 3 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            window.layoutIfNeeded()
            let frames = [model.above, model.stack, model.below]
            calm = frames == previous && model.above != .zero ? calm + 1 : 0
            previous = frames
        }
        XCTAssertEqual(calm, 3, "the sheet must come to rest")
    }

    private func withSheet(_ items: [DeferredApproval], _ body: (Model, () -> Void) -> Void) {
        let model = Model(items)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = UIHostingController(rootView: Sheet(model: model))
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        settle(window, model)
        body(model) { self.settle(window, model) }
    }

    func testAnEmptyQueueTakesNoSpaceAndRowsHaveOneFixedHeight() {
        withSheet([]) { model, settle in
            let above = model.above
            XCTAssertEqual(model.below.minY - above.maxY, 16, accuracy: 0.5, "no gap for a queue that is empty")
            model.summary = ApprovalsSummary(items: [Self.item("a")])
            settle()
            let one = model.stack.height
            model.summary = ApprovalsSummary(items: [Self.item("a"), Self.item("b"), Self.item("c")])
            settle()
            XCTAssertEqual(model.stack.height - one, 2 * ApprovalsListView.rowHeight, accuracy: 0.5)
            XCTAssertEqual(model.above, above, "what stands above must not move")
            XCTAssertEqual(model.below.minY - model.stack.maxY, 16, accuracy: 0.5, "the next section follows without overlap")
        }
    }

    func testStateAndTextLengthNeverReflowTheSheet() {
        withSheet([Self.item("a"), Self.item("b")]) { model, settle in
            let (above, stack, below) = (model.above, model.stack, model.below)
            XCTAssertEqual(stack.width, 390 - 32, accuracy: 0.5)
            let changes: [(String, DeferredApproval)] = [
                ("running", Self.item("a", status: .running)),
                ("succeeded", Self.item("a", status: .succeeded)),
                ("failed", Self.item("a", status: .failed)),
                ("stale", Self.item("a", status: .stale, drift: "The folder is now on branch other.")),
                ("live", Self.item("a", category: .production)),
                ("long title", Self.item("a", title: "rm \(Self.long)", command: "rm -rf \(Self.long)")),
            ]
            for (name, changed) in changes {
                model.summary = ApprovalsSummary(items: [changed, Self.item("b")])
                settle()
                XCTAssertEqual(model.above, above, name)
                XCTAssertEqual(model.stack, stack, name)
                XCTAssertEqual(model.below, below, name)
            }
        }
    }

    func testAnOpenRowGrowsDownwardsInsideTheSheetAndShowsTheWholeCommand() {
        withSheet([Self.item("a", command: "rm -rf \(Self.long)"), Self.item("b")]) { model, settle in
            let (above, closed) = (model.above, model.stack)
            model.openRowID = "a"
            model.identity += 1
            settle()
            XCTAssertEqual(model.above, above, "opening a row must not move what stands above")
            XCTAssertEqual(model.stack.width, closed.width, accuracy: 0.5, "a long command wraps instead of widening the sheet")
            XCTAssertEqual(model.below.minY - model.stack.maxY, 16, accuracy: 0.5)
            XCTAssertGreaterThan(model.stack.height - closed.height, 240, "the command is not cut")
            model.openRowID = nil
            model.identity += 1
            settle()
            XCTAssertEqual(model.stack, closed)
        }
    }

    func testSelectModeKeepsTheRowsAndAddsOnlyItsFooter() {
        withSheet([Self.item("a"), Self.item("live", category: .production)]) { model, settle in
            let (above, closed) = (model.above, model.stack)
            model.selection.begin()
            model.identity += 1
            settle()
            XCTAssertEqual(model.above, above)
            XCTAssertEqual(model.stack.width, closed.width, accuracy: 0.5)
            let footer = model.stack.height - closed.height
            XCTAssertGreaterThan(footer, 30)
            XCTAssertLessThan(footer, 80)
        }
    }
}
