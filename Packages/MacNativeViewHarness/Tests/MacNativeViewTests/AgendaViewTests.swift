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

/// The whole Agenda of each app, the Mac rail or the iPhone sheet, over a made-up server (JND-215): three
/// sections in one order, nothing over anything else at any width, and sub-tasks that work in place. This
/// file is in both harness packages, through a symlink.
@MainActor
final class AgendaViewTests: XCTestCase {
    private static let sections = ["NEEDS YOU", "TODAY", "LIVE WORK"]
    #if os(macOS)
    /// The rail can be dragged from 260 to 520 pt.
    private static let widths: [CGFloat] = [260, 305, 390, 520]
    private static func margin(_ scale: SidebarFontScale) -> CGFloat { scale.spacing(10) }
    #else
    /// The smallest iPhone, with a zoomed display, is 320 pt wide.
    private static let widths: [CGFloat] = [320, 375, 440, 520]
    private static func margin(_: SidebarFontScale) -> CGFloat { 16 }
    #endif

    /// Where the marked parts are, and what the buttons among them do.
    @MainActor
    private final class Marks {
        private var views: [String: (id: UUID, frame: CGRect)] = [:]
        private(set) var presses: [String: @MainActor () -> Void] = [:]
        var frames: [String: CGRect] { views.mapValues(\.frame) }

        var reporter: AgendaMarkReporter {
            AgendaMarkReporter { name, view, frame in
                if let frame { self.views[name] = (view, frame) } else if self.views[name]?.id == view { self.views[name] = nil }
            } reportPress: { name, press in
                self.presses[name] = press
            }
        }
    }

    private struct Root<Content: View>: View {
        let marks: Marks
        let content: Content

        var body: some View {
            content
                .environment(\.deskPalette, .studioDark)
                .environment(\.agendaMarkReporter, marks.reporter)
        }
    }

    /// A view over a store that has the server's first snapshot, in a window.
    @MainActor
    private final class Stage {
        let server: AgendaServer
        let store: DeskStore
        let marks = Marks()
        private let window: PlatformWindow
        var frames: [String: CGRect] { marks.frames }

        /// The whole Agenda unless `content` builds something else.
        init(
            _ state: AgendaServer.State = .init(), width: CGFloat = 305, content: ((DeskStore) -> AnyView)? = nil
        ) throws {
            let server = AgendaServer(state)
            self.server = server
            #if os(macOS)
            MacHarness.bootstrap()
            #endif
            // The run loop turns while the store is made, so this works from a test that is not async.
            nonisolated(unsafe) var made: Result<DeskStore, Error>?
            Task { @MainActor in
                do {
                    let store = try await FileMapFixture.store(server)
                    await store.bootstrap()
                    await store.refreshNow()
                    made = .success(store)
                } catch {
                    made = .failure(error)
                }
            }
            Self.wait { made != nil }
            let store = try XCTUnwrap(made).get()
            self.store = store
            let root = Root(marks: marks, content: content?(store) ?? Self.agenda(store, width: width))
            window = PlatformWindow(root, size: CGSize(width: width, height: 1400))
            rest()
        }

        private static func agenda(_ store: DeskStore, width: CGFloat) -> AnyView {
            #if os(macOS)
            AnyView(MacAgendaRail(store: store, router: DeskMacRouter()).frame(width: width))
            #else
            AnyView(AgendaSheetView(store: store))
            #endif
        }

        /// CI machines can stall for many seconds, so the limit is generous; it is only reached on failure.
        static func wait(_ seconds: TimeInterval = 30, until isDone: () -> Bool) {
            let end = Date().addingTimeInterval(seconds)
            while !isDone(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        }

        /// Until nothing has moved for a fifth of a second.
        func rest() {
            var last: [String: CGRect] = [:], still = 0
            Self.wait {
                window.layout()
                still = last == frames ? still + 1 : 0
                last = frames
                return still >= 10
            }
        }

        /// Changes the server, and takes its next snapshot.
        func update(_ edit: (inout AgendaServer.State) -> Void) {
            server.change(edit)
            var isDone = false
            Task {
                await store.refreshNow()
                isDone = true
            }
            Self.wait { isDone }
            rest()
        }

        /// A click on the Mac. The iOS harness runs without an app, so it takes no touches, and SwiftUI offers it
        /// nothing inside a `NavigationStack`: there the button's own action runs, if the button is in its place.
        func press(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
            guard let frame = frames[name] else {
                return XCTFail("no \(name) among \(frames.keys.sorted())", file: file, line: line)
            }
            #if os(macOS)
            window.press(frame)
            #else
            XCTAssertFalse(frame.isEmpty, file: file, line: line)
            guard let press = marks.presses[name] else { return XCTFail("\(name) is no button", file: file, line: line) }
            press()
            #endif
            rest()
        }

        /// The Agenda's requests that change something.
        var edits: [AgendaServer.Request] { server.agendaRequests.filter { $0.method != "GET" } }

        func waitForEdit(_ count: Int = 1) {
            Self.wait(10) { edits.count >= count }
            rest()
        }

        #if os(macOS)
        func type(_ text: String) { window.type(text) }
        #endif

        /// Whether a text view holds `text`.
        func shows(_ text: String) -> Bool { window.texts.contains { $0.contains(text) } }

        func close() { window.close() }
    }

    private static let busy = AgendaServer.State(
        permissions: [AgendaFixture.permission], decisions: [AgendaFixture.decision], approvals: [AgendaFixture.approval], isWorking: true
    )

    private static func patch(_ id: String, _ body: String) -> AgendaServer.Request {
        .init(method: "PATCH", path: "/api/agenda/items/\(id)", body: body)
    }

    // MARK: - Layout

    /// The three sections under each other, and every part inside its section and clear of the others.
    private func check(
        _ frames: [String: CGRect], width: CGFloat, _ situation: String, scale: SidebarFontScale = .standard, line: UInt = #line
    ) {
        let place = "\(situation) at \(Int(width)) pt", margin = Self.margin(scale)
        let cards = Self.sections.compactMap { frames["section:\($0)"] }
        XCTAssertGreaterThanOrEqual(cards.count, 2, "\(place): \(frames.keys.sorted())", line: line)
        for (upper, lower) in zip(cards, cards.dropFirst()) {
            XCTAssertLessThanOrEqual(upper.maxY, lower.minY, "\(place): sections in order, without overlap", line: line)
        }
        for card in cards {
            XCTAssertEqual(card.minX, margin, accuracy: 0.5, "\(place): a section left of its place", line: line)
            XCTAssertEqual(card.width, width - 2 * margin,accuracy: 0.5, "\(place): a section as wide as the Agenda", line: line)
        }
        func apart(_ names: [String]) {
            for (index, one) in names.enumerated() {
                for other in names.dropFirst(index + 1) {
                    let (a, b) = (frames[one] ?? .zero, frames[other] ?? .zero)
                    XCTAssertFalse(a.insetBy(dx: 0.5, dy: 0.5).intersects(b), "\(place): \(one) \(a) lies over \(other) \(b)", line: line)
                }
            }
        }
        let rows = frames.keys.filter { $0.hasPrefix("row:") }.sorted()
        let parts = frames.keys.filter { !$0.hasPrefix("row:") && !$0.hasPrefix("section:") }.sorted()
        apart(rows)
        apart(parts)
        let today = frames["section:TODAY"] ?? .zero
        for name in rows + parts where !name.hasPrefix("header:") {
            let frame = frames[name] ?? .zero
            XCTAssertTrue(today.insetBy(dx: -0.5, dy: -0.5).contains(frame), "\(place): \(name) \(frame) leaves \(today)", line: line)
            XCTAssertTrue(frame.width > 4 && frame.height > 4, "\(place): \(name) has no room", line: line)
        }
    }

    func testThreeSectionsInOrderAndNothingOverlapsAtAnyWidth() throws {
        for width in Self.widths {
            let stage = try Stage(Self.busy, width: width)
            defer { stage.close() }
            XCTAssertEqual(stage.store.chrome.queue.needsYouCount, 3)
            XCTAssertEqual(Self.sections.filter { stage.frames["section:\($0)"] == nil }, [], "all three at \(width) pt")
            check(stage.frames, width: width, "At first")
            stage.press("chevron:ship")
            check(stage.frames, width: width, "With sub-tasks")
            XCTAssertNotNil(stage.frames["row:ship-3"])
            stage.press("drawer")
            stage.press("chevron:deck")
            check(stage.frames, width: width, "With everything open")
            for name in ["flag:ship", "flag:deck", "promote:deck", "promote:tax", "space:ship", "space:deck", "row:deck-1"] {
                XCTAssertNotNil(stage.frames[name], "\(name) at \(width) pt")
            }
        }
    }

    /// Every text size in every width, changed while the Agenda is on screen (JND-229).
    func testNothingOverlapsAtAnyTextSize() throws {
        for width in Self.widths {
            let stage = try Stage(Self.busy, width: width)
            defer { stage.close() }
            stage.press("chevron:ship")
            stage.press("drawer")
            stage.press("chevron:deck")
            let standard = stage.frames
            var last: CGFloat = 0
            for scale in SidebarFontScale.allCases {
                stage.store.setAgendaSidebarFontScale(scale)
                stage.rest()
                check(stage.frames, width: width, "\(scale)", scale: scale)
                XCTAssertEqual(stage.frames.keys.sorted(), standard.keys.sorted(), "\(scale) at \(width) pt: the same parts")
                let target = scale.size(AgendaMetrics.target)
                for name in ["check:call", "check:ship-1", "chevron:ship"] {
                    let frame = try XCTUnwrap(stage.frames[name])
                    XCTAssertEqual(frame.width, target, accuracy: 0.5, "\(name), \(scale) at \(width) pt")
                    XCTAssertEqual(frame.height, target, accuracy: 0.5, "\(name), \(scale) at \(width) pt")
                }
                let today = try XCTUnwrap(stage.frames["section:TODAY"]).height
                XCTAssertGreaterThan(today, last, "\(scale) at \(width) pt is larger")
                last = today
            }
            stage.store.setAgendaSidebarFontScale(.standard)
            stage.store.setSpacesSidebarFontScale(.extraLarge)
            stage.rest()
            XCTAssertEqual(stage.frames, standard, "back as it was, and the other sidebar's size changes nothing here")
        }
    }

    // MARK: - What stands where

    func testNeedsYouIsQuietWhenOnlyTasksWait() throws {
        let stage = try Stage()
        defer { stage.close() }
        XCTAssertEqual(stage.store.chrome.queue.needsYouCount, 0, "a task flagged as important is no request")
        let quiet = try XCTUnwrap(stage.frames["section:NEEDS YOU"]), header = try XCTUnwrap(stage.frames["header:NEEDS YOU"])
        XCTAssertLessThan(quiet.height - header.height, 40, "one line at most")

        stage.update { $0.approvals = [AgendaFixture.approval] }
        XCTAssertEqual(stage.store.chrome.queue.needsYouCount, 1)
        let waiting = try XCTUnwrap(stage.frames["section:NEEDS YOU"])
        XCTAssertGreaterThan(waiting.height, header.height + 20, "the approval stands in Needs You")
        XCTAssertEqual(waiting.minY, quiet.minY)
    }

    func testLiveWorkIsOnlyThereWhileThereIsWork() throws {
        let stage = try Stage()
        defer { stage.close() }
        XCTAssertNil(stage.frames["section:LIVE WORK"])
        let today = stage.frames["section:TODAY"]
        stage.update { $0.isWorking = true }
        let live = try XCTUnwrap(stage.frames["section:LIVE WORK"])
        XCTAssertGreaterThanOrEqual(live.minY, try XCTUnwrap(today).maxY)
        XCTAssertEqual(stage.frames["section:TODAY"], today, "Live Work moves nothing above it")
    }

    func testTheDrawerIsClosedAtFirstAndGoneWhenEmpty() throws {
        let stage = try Stage()
        defer { stage.close() }
        let drawer = try XCTUnwrap(stage.frames["drawer"])
        XCTAssertNil(stage.frames["row:deck"])
        XCTAssertNil(stage.frames["row:tax"])
        stage.press("drawer")
        XCTAssertEqual(stage.frames["drawer"], drawer, "opening it moves nothing above it")
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(stage.frames["row:deck"]).minY, drawer.maxY)
        XCTAssertNotNil(stage.frames["row:tax"])

        stage.press("promote:tax")
        stage.waitForEdit()
        XCTAssertEqual(stage.edits, [Self.patch("tax", #"{"horizon":"today"}"#)])
        let (row, moved) = (try XCTUnwrap(stage.frames["row:tax"]), try XCTUnwrap(stage.frames["drawer"]))
        XCTAssertLessThanOrEqual(row.maxY, moved.minY, "it is one of today's now")

        stage.update { $0.items?.removeAll { $0.horizon != .today } }
        XCTAssertNil(stage.frames["drawer"])
    }

    func testAnOlderServerShowsItsTasksInTheSamePlace() throws {
        let stage = try Stage(.init(items: nil, reviewItems: [
            ReviewQueueItem(id: "r1", title: AgendaFixture.longTitle, priority: .high), ReviewQueueItem(id: "r2", title: "Call the bank"),
        ]))
        defer { stage.close() }
        XCTAssertEqual(stage.store.chrome.queue.needsYouCount, 0)
        check(stage.frames, width: 305, "Older server")
        XCTAssertNotNil(stage.frames["row:r1"])
        XCTAssertNotNil(stage.frames["row:r2"])
        XCTAssertNil(stage.frames["drawer"])
    }

    // MARK: - Working in place

    func testASubtaskIsCheckedOffInPlace() throws {
        let stage = try Stage()
        defer { stage.close() }
        XCTAssertNil(stage.frames["row:ship-1"], "sub-tasks are folded at first")
        stage.press("chevron:ship")
        let before = stage.frames
        stage.press("check:ship-1")
        stage.waitForEdit()
        XCTAssertEqual(stage.edits, [Self.patch("ship-1", #"{"status":"done"}"#)], "one change, and no details opened")
        XCTAssertEqual(stage.store.chrome.agenda.todayObjectives.first?.doneCount, 2)
        XCTAssertEqual(stage.frames.keys.sorted(), before.keys.sorted(), "a done sub-task stays where it is")
        for (name, frame) in before {
            XCTAssertEqual(try XCTUnwrap(stage.frames[name]).minY, frame.minY, accuracy: 0.5, "\(name) must not move")
        }

        stage.press("check:ship-1")
        stage.waitForEdit(2)
        XCTAssertEqual(stage.edits.last, Self.patch("ship-1", #"{"status":"open"}"#))
        stage.press("chevron:ship")
        XCTAssertNil(stage.frames["row:ship-1"])

        stage.press("check:call")
        stage.waitForEdit(3)
        XCTAssertNil(stage.frames["row:call"], "a done objective leaves")
    }

    #if os(macOS)
    func testAddingToToday() throws {
        let stage = try Stage()
        defer { stage.close() }
        stage.type("Water the garden")
        stage.waitForEdit()
        XCTAssertEqual(stage.edits.map(\.method), ["POST"])
        XCTAssertTrue(stage.edits.first?.body.contains("Water the garden") == true)
        XCTAssertEqual(stage.store.chrome.agenda.todayObjectives.last?.item.title, "Water the garden")
        XCTAssertEqual(stage.frames.keys.filter { $0.hasPrefix("row:new-") }.count, 1)
    }

    func testAClickOnTheTitleOpensTheDetails() throws {
        let stage = try Stage()
        defer { stage.close() }
        stage.press("row:call")
        let details = AgendaServer.Request(method: "GET", path: "/api/agenda/items/call", body: "")
        Stage.wait(10) { stage.server.agendaRequests.contains(details) }
        XCTAssertEqual(stage.server.agendaRequests, [details])
    }
    #endif

    // MARK: - Details

    func testTheDetailsLoadTheirLinksWorkAndTheyCloseWithTheItem() throws {
        var spaces: [String] = [], files: [String] = [], closed = 0
        let stage = try Stage(width: 560) { store in
            AnyView(AgendaItemSheet(
                store: store, itemID: "ship", onOpenSpace: { spaces.append($0) }, onOpenFile: { files.append($0) }, onClose: { closed += 1 }
            ))
        }
        defer { stage.close() }
        Stage.wait(10) { !stage.server.agendaRequests.isEmpty }
        stage.rest()
        XCTAssertEqual(stage.server.agendaRequests.map(\.path), ["/api/agenda/items/ship"])
        Stage.wait(10) { stage.shows("Read the notes first.") }
        XCTAssertTrue(stage.shows("Read the notes first."), "the details stand in the sheet")
        stage.rest()
        stage.press("link:plan")
        stage.press("link:space")
        XCTAssertEqual(files, ["/Users/demo/scratch/desk/plan.md"])
        XCTAssertEqual(spaces, ["garage"])
        XCTAssertNotNil(stage.frames["link:issue"])
        XCTAssertEqual(closed, 0)

        stage.update { $0.items?.removeAll { $0.id == "ship" || $0.parentId == "ship" } }
        XCTAssertEqual(closed, 1, "nothing stays on screen of an item that is gone")
        XCTAssertNil(stage.frames["link:plan"])
    }

    func testTryAgainLoadsTheDetails() throws {
        let stage = try Stage(.init(details: nil), width: 560) { store in
            AnyView(AgendaItemSheet(store: store, itemID: "call", onOpenSpace: { _ in }, onOpenFile: { _ in }, onClose: {}))
        }
        defer { stage.close() }
        Stage.wait(10) { stage.frames["retry"] != nil }
        stage.server.change { $0.details = "Here now." }
        stage.press("retry")
        Stage.wait(10) { stage.shows("Here now.") }
        XCTAssertTrue(stage.shows("Here now."))
        XCTAssertNil(stage.frames["retry"])
        XCTAssertEqual(stage.server.agendaRequests.count, 2)
    }

    func testDetailsFromBeforeALockLeaveTheScreen() throws {
        let stage = try Stage(.init(isLockable: true), width: 560) { store in
            AnyView(AgendaItemSheet(store: store, itemID: "call", onOpenSpace: { _ in }, onOpenFile: { _ in }, onClose: {}))
        }
        defer { stage.close() }
        Stage.wait(10) { stage.shows("Read the notes first.") }
        XCTAssertTrue(stage.shows("Read the notes first."))

        stage.server.change { $0.details = "Nothing to read." }
        var isLocked = false
        Task {
            await stage.store.lockLocalSpaces(notifyServer: false, showFeedback: false)
            isLocked = true
        }
        Stage.wait { isLocked }
        stage.rest()
        XCTAssertFalse(stage.shows("Read the notes first."), "a lock takes the old text away, for a public item too")
        Stage.wait(10) { stage.shows("Nothing to read.") }
        XCTAssertTrue(stage.shows("Nothing to read."), "what the server says after the lock is shown")
    }

    // MARK: - Isolation

    /// A message streaming into a Feed must not run the Agenda's views again (JND-114).
    func testAStreamingFeedNeverRunsTheAgenda() throws {
        let stage = try Stage(Self.busy)
        defer { stage.close() }
        let names: Set<String> = ["MacAgendaRail", "AgendaTodaySection"]
        /// The Agenda's views that ran during `change`. Nil when a stall cost the meter its one-second window.
        func runs(_ change: () -> Void) -> Set<String>? {
            let meter = DeskBodyRunCounter.meter
            for _ in 0..<5 {
                meter.reset()
                meter.record("window")
                change()
                let start = Date()
                Stage.wait(2) { Date().timeIntervalSince(start) > 1.05 }
                let rates = Set(meter.rates().map(\.name))
                if rates.contains("window") { return rates.intersection(names) }
            }
            return nil
        }
        var words = 0
        let streamed = runs {
            words += 1
            stage.update { $0.feedTail = "Hello " + String(repeating: "word ", count: words) }
        }
        XCTAssertGreaterThan(words, 0)
        XCTAssertEqual(streamed, [], "the Feed ran the Agenda")
        var number = 0
        let changed = runs {
            number += 1
            stage.update { $0.items?.append(AgendaFixture.item("more-\(number)", "One more")) }
        }
        XCTAssertEqual(changed?.contains("AgendaTodaySection"), true, "the counter counts")
    }
}

// MARK: - A window on either platform

@MainActor
private final class PlatformWindow {
    #if os(macOS)
    private let window: HarnessWindow
    private let host: NSView

    init(_ root: some View, size: CGSize) {
        host = NSHostingView(rootView: root)
        window = HarnessWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        window.makeKey()
    }

    func layout() { host.layoutSubtreeIfNeeded() }

    var texts: [String] { MacHarness.textViews(in: host).map(\.string) }

    /// The events go straight to the hosting view: a window does not pass made-up clicks on to SwiftUI.
    func press(_ frame: CGRect) {
        let place = NSPoint(x: frame.midX, y: host.bounds.height - frame.midY)
        // A button in the system's own style is an AppKit button, which takes no made-up events.
        if let button = systemButton(at: place, in: host) {
            return button.performClick(nil)
        }
        host.mouseDown(with: MacHarness.mouseEvent(.leftMouseDown, at: place, in: window))
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        host.mouseUp(with: MacHarness.mouseEvent(.leftMouseUp, at: place, in: window))
    }

    private func systemButton(at place: NSPoint, in view: NSView) -> NSButton? {
        if let button = view as? NSButton, button.convert(button.bounds, to: nil).contains(place) { return button }
        return view.subviews.lazy.compactMap { self.systemButton(at: place, in: $0) }.first
    }

    /// Types into the first text field, and presses Return.
    func type(_ text: String) {
        func field(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable { return field }
            return view.subviews.lazy.compactMap(field(in:)).first
        }
        guard let field = field(in: host), window.makeFirstResponder(field), let editor = window.fieldEditor(false, for: field) else {
            return XCTFail("no text field")
        }
        editor.insertText(text)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        editor.insertNewline(nil)
    }

    func close() {
        window.sheets.forEach(window.endSheet)
        window.orderOut(nil)
        window.close()
    }
    #else
    private let window: UIWindow

    init(_ root: some View, size: CGSize) {
        window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.rootViewController = UIHostingController(rootView: root)
        window.isHidden = false
    }

    func layout() { window.layoutIfNeeded() }

    var texts: [String] {
        func texts(in view: UIView) -> [String] {
            ((view as? UITextView)?.attributedText.map { [$0.string] } ?? []) + view.subviews.flatMap(texts(in:))
        }
        return texts(in: window)
    }

    func close() {
        window.isHidden = true
        window.rootViewController = nil
    }
    #endif
}
