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

/// The views that both apps share (JND-145, under the JND-135 reflow gate): the inbox rail, the calendar
/// month and the thread of a decision. This file is in both harness packages, through a symlink.
@MainActor
final class SharedViewsTests: XCTestCase {
    private static let width: CGFloat = 250
    private static let long = String(repeating: "a-very-long-name-without-spaces-", count: 10)

    /// What the view under test shows, and where its marked parts are.
    @MainActor @Observable
    final class Model<Value> {
        var value: Value
        @ObservationIgnored var frames: [String: CGRect] = [:]
        init(_ value: Value) { self.value = value }
    }

    private struct Stage<Value, Content: View>: View {
        let model: Model<Value>
        let width: CGFloat
        @ViewBuilder let content: (Value) -> Content

        var body: some View {
            VStack(alignment: .leading, spacing: 4) {
                content(model.value)
                    .modifier(Marked(name: "content", model: model))
                Spacer(minLength: 0)
            }
            .frame(width: width, height: 800, alignment: .topLeading)
            .coordinateSpace(.named("stage"))
        }
    }

    private struct Marked<Value>: ViewModifier {
        let name: String
        let model: Model<Value>
        func body(content: Content) -> some View {
            content.onGeometryChange(for: CGRect.self) { $0.frame(in: .named("stage")) } action: { model.frames[name] = $0 }
        }
    }

    /// Hosts the view, and gives `body` a function that waits until its frames are at rest.
    private func host<Value, Content: View>(
        _ model: Model<Value>,
        width: CGFloat = SharedViewsTests.width,
        @ViewBuilder content: @escaping (Value) -> Content,
        body: (() -> Void) -> Void
    ) {
        let stage = Stage(model: model, width: width, content: content)
        let size = CGSize(width: width, height: 800)
        #if os(macOS)
        MacHarness.bootstrap()
        let view = NSHostingView(rootView: stage)
        let window = HarnessWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.orderFrontRegardless()
        defer { window.close() }
        let layout = { view.layoutSubtreeIfNeeded() }
        #else
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.rootViewController = UIHostingController(rootView: stage.ignoresSafeArea())
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        let layout = { window.layoutIfNeeded() }
        #endif
        body {
            var previous: [String: CGRect] = [:]
            var calm = 0
            for _ in 0..<100 where calm < 4 {
                RunLoop.main.run(until: Date().addingTimeInterval(0.03))
                layout()
                calm = model.frames == previous && !previous.isEmpty ? calm + 1 : 0
                previous = model.frames
            }
            XCTAssertEqual(calm, 4, "the view must come to rest")
        }
    }

    // MARK: - Inbox rail

    private struct Rail {
        var sections: SpaceInboxSections
        var preferences = SpaceRailPreferences(isSettledCollapsed: false)
        var labels: [String: String] = [:]
    }

    func testCollapsingASectionMovesNothingAboveItAndRowsNeverWidenTheRail() {
        let model = Model(Rail(sections: SpaceInboxSections(
            pinned: ["pin"],
            needsYou: ["ask"],
            working: ["one", "two"],
            settled: [.init(spaceKey: "old", outcome: .paused)]
        )))
        host(model) { rail in
            VStack(alignment: .leading, spacing: 3) {
                SpaceInboxSectionsView(sections: rail.sections, preferences: rail.preferences, onChangePreferences: { _ in }) { key in
                    Text(rail.labels[key] ?? key)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: 24)
                        .modifier(Marked(name: key, model: model))
                }
            }
        } body: { settle in
            settle()
            let open = model.frames
            let order = ["pin", "ask", "one", "two", "old"].map { open[$0]?.minY ?? -1 }
            XCTAssertEqual(order, order.sorted(), "pinned, needs you, working, settled")
            XCTAssertFalse(order.contains(-1), "every Space has a row")

            model.frames = [:]
            model.value.preferences.isWorkingCollapsed = true
            settle()
            XCTAssertNil(model.frames["one"], "a collapsed section draws no rows")
            let settled = model.frames["old"]
            XCTAssertLessThan(settled?.minY ?? .infinity, open["old"]?.minY ?? 0)
            XCTAssertNil(model.frames["ask"], "what stands above did not move")

            model.value.preferences.isWorkingCollapsed = false
            model.value.labels = ["ask": Self.long, "one": Self.long]
            settle()
            for key in ["ask", "one"] {
                XCTAssertLessThanOrEqual(model.frames[key]?.maxX ?? 0, Self.width + 0.5, key)
            }
            XCTAssertEqual(model.frames["content"]?.width ?? 0, Self.width, accuracy: 0.5)
        }
    }

    private func rail(_ model: Model<Rail>, actions: SpaceGroupActions?) -> (Rail) -> AnyView {
        { rail in
            AnyView(VStack(alignment: .leading, spacing: SharedMetrics.rowSpacing) {
                SpaceInboxSectionsView(
                    sections: rail.sections,
                    preferences: rail.preferences,
                    onChangePreferences: { model.value.preferences = $0 },
                    groupActions: actions
                ) { key in
                    Text(key)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: 24)
                        .modifier(Marked(name: key, model: model))
                }
            })
        }
    }

    private static let noGroupActions = SpaceGroupActions(drop: { _, _ in false }, move: { _, _ in }, ask: { _ in })

    func testGroupsStandBetweenNeedsYouAndWorkingAndFoldOneByOne() {
        let model = Model(Rail(sections: SpaceInboxSections(
            pinned: [],
            needsYou: ["ask"],
            groups: [
                .init(id: "g1", name: Self.long, spaceKeys: ["one", "two"], unreadCount: 1),
                .init(id: "g2", name: "Empty", spaceKeys: [], unreadCount: 0),
                .init(id: "g3", name: "Last", spaceKeys: ["three"], unreadCount: 0),
            ],
            working: ["loose"],
            settled: []
        )))
        host(model, content: rail(model, actions: Self.noGroupActions)) { settle in
            settle()
            let open = model.frames
            let order = ["ask", "one", "two", "three", "loose"].map { open[$0]?.minY ?? -1 }
            XCTAssertEqual(order, order.sorted(), "needs you, the groups in their order, working")
            XCTAssertFalse(order.contains(-1), "every Space has a row")
            XCTAssertEqual(open["content"]?.width ?? 0, Self.width, accuracy: 0.5, "a long name does not widen the rail")
            XCTAssertGreaterThan(
                (open["three"]?.minY ?? 0) - (open["two"]?.maxY ?? 0),
                2 * SharedMetrics.touchHeight,
                "an empty group keeps its header and a place to drop on"
            )

            model.frames = [:]
            model.value.preferences = model.value.preferences.togglingGroup("g1")
            settle()
            XCTAssertNil(model.frames["one"], "a folded group draws no rows")
            XCTAssertNil(model.frames["ask"], "what stands above did not move")
            XCTAssertLessThan(model.frames["three"]?.minY ?? .infinity, open["three"]?.minY ?? 0)
        }
    }

    /// An older server sends no groups. The areas that take a drop must not move anything either.
    func testDropAreasDoNotChangeTheLayoutOfTheRail() {
        let sections = SpaceInboxSections(pinned: ["pin"], needsYou: ["ask", "done"], working: ["one", "two"], settled: [])
        var frames: [[String: CGRect]] = []
        for actions in [nil, Self.noGroupActions] {
            let model = Model(Rail(sections: sections))
            host(model, content: rail(model, actions: actions)) { settle in settle() }
            frames.append(model.frames)
        }
        XCTAssertEqual(frames[0].count, 6)
        XCTAssertEqual(frames[0], frames[1])
    }

    func testTheThreeOutcomesFitIntoOneLineOfTheRail() {
        let model = Model(false)
        host(model) { isCompact in
            SpaceOutcomeChips(isCompact: isCompact, isBusy: false, onChoose: { _ in })
        } body: { settle in
            settle()
            let wide = model.frames["content"] ?? .zero
            // On a phone the shelf is wider than the 250 pt of a Mac sidebar.
            XCTAssertLessThan(wide.width, 300)
            model.value = true
            settle()
            let compact = model.frames["content"] ?? .zero
            XCTAssertLessThan(compact.width, 70)
            XCTAssertLessThan(compact.height, 17, "a row must not grow when the pointer is over it")
        }
    }

    /// The shelf of the smallest iPhone leaves 220 pt for them (JND-229).
    func testTheOutcomesStayInOneLineAtEveryTextSize() {
        let model = Model(SidebarFontScale.medium)
        host(model, width: 220) { scale in
            SpaceOutcomeChips(isBusy: false, onChoose: { _ in }).environment(\.sidebarFontScale, scale)
        } body: { settle in
            for scale in SidebarFontScale.allCases.dropFirst() {
                model.value = scale
                settle()
                let chips = model.frames["content"] ?? .zero
                XCTAssertLessThanOrEqual(chips.width, 220.5, "\(scale)")
                XCTAssertEqual(chips.height, scale.size(SharedMetrics.touchHeight - 4), accuracy: 1, "\(scale): one line")
            }
        }
    }

    // MARK: - Calendar

    private static func entry(_ id: String, _ from: Int, _ to: Int, label: String? = nil) -> CalendarEntry {
        func iso(_ day: Int) -> String { "2026-12-\(day < 10 ? "0" : "")\(day)T12:00:00Z" }
        return CalendarEntry(
            id: id, workspaceId: id, spaceKey: id, label: label ?? id, outcome: .finished,
            startAt: iso(from), endAt: iso(to), local: false
        )
    }

    private static func month(_ entries: [CalendarEntry]) -> CalendarMonthLayout {
        .make(month: CalendarMonth(year: 2026, month: 12), entries: entries, maxLanes: 3)
    }

    func testEntriesNeverChangeTheSizeOfTheMonth() {
        let model = Model(Self.month([]))
        host(model, width: 390) { layout in
            CalendarMonthGrid(layout: layout, selection: nil, onSelect: { _ in }).frame(height: 460)
        } body: { settle in
            settle()
            let empty = model.frames["content"]
            XCTAssertEqual(empty?.width ?? 0, 390, accuracy: 0.5)
            model.value = Self.month((1...12).map { Self.entry("e\($0)", $0, $0 + 9, label: Self.long) })
            settle()
            XCTAssertEqual(model.frames["content"], empty)
        }
    }

    // MARK: - Decision thread

    /// Beside its label a fact has no room left in a narrow card with larger text, so it goes below it (JND-229).
    func testAFactIsNeverSqueezedByItsLabel() {
        let facts = [DecisionFact(key: "pr", label: "Pull request", value: "14 checks passed", tone: .good)]
        let thread = DecisionThread(decisionId: "d", facts: facts, factsCheckedAt: 1)
        let model = Model(SidebarFontScale.standard)
        host(model, width: 190) { scale in
            DecisionThreadContent(thread: thread, changes: []).environment(\.sidebarFontScale, scale)
        } body: { settle in
            for scale in SidebarFontScale.allCases.dropFirst() {
                model.value = scale
                settle()
                let content = model.frames["content"] ?? .zero
                XCTAssertEqual(content.width, 190, accuracy: 0.5, "\(scale)")
                XCTAssertLessThan(content.height, 7 * 1.3 * scale.size(SharedMetrics.body), "\(scale): the value has whole words in a line")
            }
        }
    }

    func testAThreadGrowsDownwardsAndNeverWidensItsCard() {
        let fact = DecisionFact(key: "ci", label: "CI", value: "14 checks passed", tone: .good)
        let first = DecisionThread(decisionId: "d", facts: [fact], factsCheckedAt: 1)
        let model = Model(first)
        host(model) { thread in
            DecisionThreadContent(thread: thread, changes: DecisionChange.since(DecisionLook(first), in: thread))
        } body: { settle in
            settle()
            let small = model.frames["content"] ?? .zero
            XCTAssertEqual(small.width, Self.width, accuracy: 0.5)
            model.value = DecisionThread(
                decisionId: "d",
                facts: [DecisionFact(key: "ci", label: "CI", value: Self.long)],
                factsCheckedAt: 1,
                messages: [DecisionMessage(id: "m", from: .agent, text: "\(Self.long) \(Self.long)", at: "", local: false)],
                awaitingReply: true
            )
            settle()
            let large = model.frames["content"] ?? .zero
            XCTAssertEqual(large.width, Self.width, accuracy: 0.5)
            XCTAssertEqual(large.minY, small.minY, accuracy: 0.5)
            XCTAssertGreaterThan(large.height, small.height + 100, "long text wraps and is not cut")
        }
    }
}
