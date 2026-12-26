import AppKit
import DeskCore
@testable import MacNativeViews
import SwiftUI
import XCTest

/// The Approvals stack in the agenda rail (JND-167, under the JND-135 reflow gate): closed rows keep one
/// line and one height whatever they hold, the list never gets wider than the rail, and what stands above
/// it never moves.
@MainActor
final class ApprovalsStackTests: XCTestCase {
    private static let railWidth = CGFloat(SidebarSlidePolicy.agendaRailWidth)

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

    /// The rail as the app lays it out: a section above, the stack, a section below.
    private struct Rail: View {
        let model: Model

        var body: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    marker(\.above)
                    if !model.summary.items.isEmpty {
                        MacApprovalsList(
                            summary: model.summary,
                            openRowID: model.openRowID,
                            selection: model.selection,
                            onApprove: { _ in },
                            onDismiss: { _ in },
                            onApproveBatch: { _ in }
                        )
                        .id(model.identity)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("rail")) } action: { model.stack = $0 }
                    }
                    marker(\.below)
                }
                .padding(10)
            }
            .coordinateSpace(.named("rail"))
            .frame(width: ApprovalsStackTests.railWidth)
        }

        private func marker(_ path: ReferenceWritableKeyPath<Model, CGRect>) -> some View {
            Color.gray
                .frame(height: 60)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("rail")) } action: { model[keyPath: path] = $0 }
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

    private func host(_ model: Model) -> HostedWindow<Rail> {
        HostedWindow(Rail(model: model), size: NSSize(width: Self.railWidth, height: 900))
    }

    private func settle(_ hosted: HostedWindow<Rail>) {
        MacHarness.settle(hosted.host, timeout: 0.5)
    }

    func testAnEmptyQueueTakesNoSpaceAndRowsHaveOneFixedHeight() {
        let model = Model([])
        let hosted = host(model)
        defer { hosted.close() }
        settle(hosted)
        let above = model.above
        XCTAssertEqual(above.height, 60)
        XCTAssertEqual(model.below.minY - above.maxY, 10, accuracy: 0.5, "no gap for a queue that is empty")

        model.summary = ApprovalsSummary(items: [Self.item("a")])
        settle(hosted)
        let one = model.stack.height
        model.summary = ApprovalsSummary(items: [Self.item("a"), Self.item("b"), Self.item("c")])
        settle(hosted)
        XCTAssertEqual(model.stack.height - one, 2 * MacApprovalsList.rowHeight, accuracy: 0.5)
        XCTAssertEqual(model.above, above, "what stands above the stack must not move")
        XCTAssertEqual(model.below.minY - model.stack.maxY, 10, accuracy: 0.5, "the next section follows without overlap")

        model.summary = ApprovalsSummary(items: [])
        settle(hosted)
        XCTAssertEqual(model.below.minY - above.maxY, 10, accuracy: 0.5)
    }

    func testStateAndTextLengthNeverReflowTheRail() {
        let model = Model([Self.item("a"), Self.item("b")])
        let hosted = host(model)
        defer { hosted.close() }
        settle(hosted)
        let (above, stack, below) = (model.above, model.stack, model.below)
        XCTAssertEqual(stack.width, Self.railWidth - 20, accuracy: 0.5)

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
            settle(hosted)
            XCTAssertEqual(model.above, above, name)
            XCTAssertEqual(model.stack, stack, name)
            XCTAssertEqual(model.below, below, name)
        }
    }

    func testAnOpenRowGrowsDownwardsInsideTheRailAndShowsTheWholeCommand() {
        let model = Model([Self.item("a", command: "rm -rf \(Self.long)"), Self.item("b")])
        let hosted = host(model)
        defer { hosted.close() }
        settle(hosted)
        let (above, closed) = (model.above, model.stack)

        model.openRowID = "a"
        model.identity += 1
        settle(hosted)
        XCTAssertEqual(model.above, above, "opening a row must not move what stands above")
        XCTAssertEqual(model.stack.width, closed.width, accuracy: 0.5, "a long command wraps instead of widening the rail")
        XCTAssertEqual(model.below.minY - model.stack.maxY, 10, accuracy: 0.5, "the next section follows without overlap")
        // 12 repeats of a 31-character folder at 10.5 pt need well over five lines, so nothing was cut.
        XCTAssertGreaterThan(model.stack.height - closed.height, 200)

        model.openRowID = nil
        model.identity += 1
        settle(hosted)
        XCTAssertEqual(model.stack, closed)
    }

    func testSelectModeKeepsTheRowsAndAddsOnlyItsFooter() {
        let model = Model([Self.item("a"), Self.item("live", category: .production)])
        let hosted = host(model)
        defer { hosted.close() }
        settle(hosted)
        let (above, closed) = (model.above, model.stack)

        model.selection.begin()
        model.identity += 1
        settle(hosted)
        XCTAssertEqual(model.above, above)
        XCTAssertEqual(model.stack.width, closed.width, accuracy: 0.5)
        let footer = model.stack.height - closed.height
        XCTAssertGreaterThan(footer, 24)
        XCTAssertLessThan(footer, 60)
    }
}
