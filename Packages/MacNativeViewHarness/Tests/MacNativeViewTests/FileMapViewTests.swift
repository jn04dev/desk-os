import AppKit
import DeskCore
@testable import MacNativeViews
import SwiftUI
import XCTest

/// The File Map in Desk's real Files page (JND-188): the bars fit every window, a click opens Desk's preview,
/// and dragging, scrolling and keys reach the map.
@MainActor
final class FileMapViewTests: XCTestCase {
    private struct Page: View {
        let store: DeskStore
        let probe: FileMapProbe
        var palette = DeskPalette.studioDark

        var body: some View {
            MacMasterFilesView(store: store)
                .environment(\.deskPalette, palette)
                .environment(\.fileMapProbe, probe)
        }
    }

    /// The page in a window, with its files loaded and the camera at rest.
    @MainActor
    private final class Desk {
        let server: FileMapServer
        let store: DeskStore
        let probe = FileMapProbe()
        let hosted: HostedWindow<Page>
        var map: FileMapStore { store.masterFiles.map }
        var frames: [String: CGRect] { probe.frames }

        /// `isCalm` as with Reduce Motion: the camera jumps.
        init(_ size: NSSize, isCalm: Bool = false, server: FileMapServer = FileMapServer()) throws {
            MacHarness.bootstrap()
            self.server = server
            // The run loop turns while the store is made, so this works from a test that is not async.
            nonisolated(unsafe) var made: Result<DeskStore, Error>?
            Task { @MainActor in
                do { made = .success(try await FileMapFixture.store(server)) } catch { made = .failure(error) }
            }
            Self.wait { made != nil }
            store = try XCTUnwrap(made).get()
            hosted = HostedWindow(Page(store: store, probe: probe), size: size, settleTimeout: 0)
            let map = store.masterFiles.map
            Self.wait { !map.board.nodes.isEmpty }
            if isCalm { map.reducesMotion = true }
            rest()
        }

        static func wait(_ seconds: TimeInterval = 10, until isDone: () -> Bool) {
            let end = Date().addingTimeInterval(seconds)
            while !isDone(), Date() < end { turn(0.02) }
        }

        /// The app's own loop for a moment. With a bare run loop, bars that close can stay for good.
        static func turn(_ seconds: TimeInterval) {
            let timer = Timer(timeInterval: seconds, repeats: false) { _ in
                MainActor.assumeIsolated {
                    NSApp.stop(nil)
                    // The loop only looks whether it should stop after an event.
                    NSApp.postEvent(NSEvent.otherEvent(
                        with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                        subtype: 0, data1: 0, data2: 0
                    )!, atStart: false)
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            NSApp.run()
            timer.invalidate()
        }

        /// Until neither the camera nor a bar has moved for a fifth of a second.
        func rest() {
            var last: (FileMapCamera, [String: CGRect])?, still = 0
            Self.wait(6) {
                hosted.host.layoutSubtreeIfNeeded()
                let state = (map.camera, probe.frames)
                still = last.map { $0 == state } == true ? still + 1 : 0
                last = state
                return still >= 10
            }
        }

        func resize(_ size: NSSize) {
            hosted.window.setContentSize(size)
            rest()
            XCTAssertEqual(hosted.host.bounds.size, size, "the page lets its window have any size")
            XCTAssertEqual(map.viewport, size)
        }

        // Points are from the top left, as SwiftUI counts them. The events go straight to the hosting view, which
        // finds the SwiftUI view under them: a window does not pass made-up clicks on to SwiftUI gestures.
        func send(_ type: NSEvent.EventType, _ point: CGPoint) {
            let place = NSPoint(x: point.x, y: hosted.host.bounds.height - point.y)
            let event = MacHarness.mouseEvent(type, at: place, in: hosted.window)
            switch type {
            case .leftMouseDown: hosted.host.mouseDown(with: event)
            case .leftMouseDragged: hosted.host.mouseDragged(with: event)
            default: hosted.host.mouseUp(with: event)
            }
            Self.turn(0.03)
        }

        func click(_ point: CGPoint) {
            send(.leftMouseDown, point)
            send(.leftMouseUp, point)
            rest()
        }

        private func catcher(in view: NSView) -> FileMapScrollCatcher.CatcherView? {
            view as? FileMapScrollCatcher.CatcherView ?? view.subviews.lazy.compactMap(catcher(in:)).first
        }

        /// A scroll over `point`, in points as from a trackpad or in lines as from a mouse wheel. It is handed
        /// to the map's scroll catcher: a made-up event has no window, so the app would not deliver it.
        func scroll(
            _ point: CGPoint, vertical: Int32, horizontal: Int32 = 0, units: CGScrollEventUnit = .pixel, flags: CGEventFlags = []
        ) throws {
            let wheel = try XCTUnwrap(CGEvent(
                scrollWheelEvent2Source: nil, units: units, wheelCount: 2, wheel1: vertical, wheel2: horizontal, wheel3: 0
            ))
            // Without a window an event's place is the screen's, so this one is given as the place in the window.
            // A CGEvent counts from the top of the main screen.
            let place = NSPoint(x: point.x, y: hosted.host.bounds.height - point.y)
            wheel.location = CGPoint(x: place.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - place.y)
            wheel.flags = flags
            let event = try XCTUnwrap(NSEvent(cgEvent: wheel))
            XCTAssertEqual(event.locationInWindow, place)
            _ = try XCTUnwrap(catcher(in: hosted.host)).take(event, from: hosted.window)
            Self.turn(0.03)
            rest()
        }

        func drag(_ start: CGPoint, by distance: CGSize) {
            send(.leftMouseDown, start)
            for step in 1...8 {
                let part = Double(step) / 8
                send(.leftMouseDragged, CGPoint(x: start.x + distance.width * part, y: start.y + distance.height * part))
            }
            send(.leftMouseUp, CGPoint(x: start.x + distance.width, y: start.y + distance.height))
            rest()
        }

        func press(_ characters: String, code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                let event = NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: hosted.window.windowNumber, context: nil, characters: characters,
                    charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
                )!
                // As NSApplication does: shortcuts first, then the view with the keyboard.
                if type == .keyDown, !modifiers.isDisjoint(with: .command), hosted.window.performKeyEquivalent(with: event) { continue }
                hosted.window.sendEvent(event)
            }
            rest()
        }
    }

    private static let sizes = [
        NSSize(width: 1600, height: 950), NSSize(width: 1300, height: 800), NSSize(width: 1180, height: 760), NSSize(width: 900, height: 640),
        NSSize(width: 720, height: 800), NSSize(width: 520, height: 760), NSSize(width: 390, height: 780),
    ]

    func testTheBarsFitEveryWindowInEveryState() throws {
        let desk = try Desk(Self.sizes[0], isCalm: true), map = desk.map
        defer { desk.hosted.close() }
        let first = try XCTUnwrap(map.board.nodes.first)
        for size in Self.sizes {
            func check(_ situation: String, isIndexOpen: Bool = false) {
                desk.rest()
                FileMapLayoutChecks.check(desk.frames, in: size, situation, isIndexOpen: isIndexOpen)
                FileMapLayoutChecks.checkProjects(map, situation)
            }
            desk.resize(size)
            check("Overview")
            map.setIndexOpen(true)
            check("Index", isIndexOpen: true)
            map.setIndexOpen(false)
            map.isEditing = true
            check("Edit mode")
            XCTAssertNotNil(desk.frames["dock"], "Edit mode has its bar")
            map.isEditing = false
            desk.store.masterFiles.searchText = "report"
            check("Search")
            map.setIndexOpen(true)
            check("Search with the Index", isIndexOpen: true)
            map.setIndexOpen(false)
            desk.store.masterFiles.clearFilters()
            map.select(file: FileMapFixture.path("specs/SPC - Investor Data Room With A Rather Long Name For A Card.md", in: "vitality-grove"))
            check("A selected file")
            XCTAssertNotNil(desk.frames["dock"], "A selected file has its bar")
            map.select(file: nil)
            map.frame(project: first.id)
            check("One project")
            map.nudge(first.id, .right)
            check("After a move")
            map.undo()
            map.fitAll()
            check("Fit all")
            map.showHome()
            check("Overview again")
        }
    }

    /// 545 projects (JND-210): the page opens on readable projects, not on every project as a speck, and the
    /// whole map can still be shown.
    func testALargeIndexOpensOnReadableProjects() throws {
        var opened: Desk?
        let opening = try ContinuousClock().measure {
            opened = try Desk(Self.sizes[0], isCalm: true, server: FileMapServer(isLarge: true))
        }
        let desk = try XCTUnwrap(opened), map = desk.map
        defer { desk.hosted.close() }
        print("BENCH open \(opening) zoom \(map.camera.zoom) projects \(map.board.nodes.count)")
        XCTAssertFalse(map.metrics.isTiny, "zoom \(map.camera.zoom)")
        XCTAssertFalse(desk.frames.isEmpty, "the bars are there")
        let pan = ContinuousClock().measure {
            for _ in 0..<10 {
                map.pan(by: CGSize(width: -200, height: -120))
                Desk.turn(0.001)
            }
        }
        print("BENCH pan10 \(pan)")
        for (name, step) in [("fit-all", map.fitAll), ("home", map.showHome)] {
            let took = ContinuousClock().measure {
                step()
                desk.hosted.host.layoutSubtreeIfNeeded()
                Desk.turn(0.001)
            }
            print("BENCH \(name) \(took) zoom \(map.camera.zoom)")
            // Generous: a shared CI runner draws slowly.
            XCTAssertLessThan(took, .seconds(10), name)
        }
    }

    func testAClickOnAFileOpensDesksPreview() throws {
        for size in [Self.sizes[0], Self.sizes[4], Self.sizes[6]] {
            let desk = try Desk(size), map = desk.map
            defer { desk.hosted.close() }
            let path = FileMapFixture.path(FileMapFixture.reports[0])
            map.frame(project: try XCTUnwrap(map.scene.file(path)).spot.project)
            desk.rest()
            map.reveal(path)
            desk.rest()
            XCTAssertNil(desk.store.activeFilePreviewRequest)
            desk.click(try XCTUnwrap(FileMapLayoutChecks.point(of: path, map)))
            XCTAssertEqual(desk.store.activeFilePreviewRequest?.path, path, "at \(Int(size.width)) wide, \(map.metrics.detail)")
            XCTAssertEqual(map.selectedPath, path)
        }
    }

    func testAProjectMovesByItsTitleAndTheMapByItsPaper() throws {
        let desk = try Desk(Self.sizes[0]), map = desk.map
        defer { desk.hosted.close() }
        let title = try XCTUnwrap(FileMapLayoutChecks.point(ofTitle: "desk", map)), before = map.camera
        XCTAssertEqual(map.edits.placement.format, .grid)
        // B1 over B2: the two swap and the grid stays a grid.
        func cell(_ index: Int) -> CGPoint { map.board.frame(of: map.board.nodes[index]).origin }
        let below = map.board.nodes[4].id, step = CGSize(
            width: (cell(2).x - cell(1).x) * before.zoom, height: (cell(4).y - cell(1).y) * before.zoom
        )
        let place = try XCTUnwrap(map.board.nodes.first { map.scene.project($0.id)?.name == "desk" }), other = try XCTUnwrap(map.board.node(below))
        desk.drag(title, by: CGSize(width: 0, height: step.height))
        XCTAssertEqual(map.board.node(place.id)?.cell, other.cell)
        XCTAssertEqual(map.board.node(below)?.cell, place.cell)
        XCTAssertEqual(map.edits.placement.format, .grid)
        map.undo()
        desk.rest()
        // B1 to the open space at C2: a layout of one's own.
        desk.drag(title, by: step)
        XCTAssertEqual(map.camera, before, "dragging a project leaves the map where it is")
        XCTAssertEqual(map.edits.placement.format, .own)
        XCTAssertTrue(map.canUndo)
        XCTAssertNil(map.drag)
        FileMapLayoutChecks.checkProjects(map, "After the drop")
        desk.press("z", code: 6, .command)
        XCTAssertEqual(map.edits.placement.format, .grid, "Command Z takes the move back")
        desk.press("z", code: 6, [.command, .shift])
        XCTAssertEqual(map.edits.placement.format, .own, "Shift Command Z does it again")
        map.undo()
        desk.rest()

        let camera = map.camera
        desk.drag(CGPoint(x: 700, y: 900), by: CGSize(width: -90, height: -60))
        XCTAssertEqual(map.camera.x - camera.x, 90 / camera.zoom, accuracy: 6 / camera.zoom)
        XCTAssertEqual(map.camera.y - camera.y, 60 / camera.zoom, accuracy: 6 / camera.zoom)
        XCTAssertEqual(map.edits.placement.format, .grid, "dragging the paper moves no project")
    }

    /// JND-210: every scroll zooms at the pointer, a trackpad's as a wheel's; only dragging pans.
    func testEveryScrollZoomsAtThePointer() throws {
        let desk = try Desk(Self.sizes[0], isCalm: true), map = desk.map
        defer { desk.hosted.close() }
        let point = CGPoint(x: 620, y: 520)
        for (name, units, step, flags) in [
            ("trackpad", CGScrollEventUnit.pixel, Int32(40), CGEventFlags()),
            ("trackpad with Command", .pixel, 40, .maskCommand),
            ("mouse wheel", .line, 3, CGEventFlags()),
        ] {
            for direction in [Int32(1), -1] {
                let zoom = map.camera.zoom, under = map.optics.world(at: point, map.camera)
                try desk.scroll(point, vertical: step * direction, units: units, flags: flags)
                let after = map.optics.world(at: point, map.camera)
                if direction > 0 {
                    XCTAssertGreaterThan(map.camera.zoom, zoom * 1.05, "\(name) up zooms in")
                } else {
                    XCTAssertLessThan(map.camera.zoom, zoom / 1.05, "\(name) down zooms out")
                }
                XCTAssertEqual(after.x, under.x, accuracy: 1, "\(name): the point under the pointer stays")
                XCTAssertEqual(after.y, under.y, accuracy: 1, "\(name): the point under the pointer stays")
            }
        }
        let camera = map.camera
        try desk.scroll(point, vertical: 0, horizontal: 60)
        XCTAssertEqual(map.camera, camera, "scrolling sideways does not pan")

        // The Index scrolls its own list.
        map.setIndexOpen(true)
        desk.rest()
        let beside = map.camera
        try desk.scroll(CGPoint(x: 200, y: 520), vertical: -40)
        XCTAssertEqual(map.camera, beside, "a scroll over the Index leaves the map alone")
    }

    func testKeysReachTheMap() throws {
        let desk = try Desk(Self.sizes[0]), map = desk.map
        defer { desk.hosted.close() }
        desk.press("i", code: 34)
        XCTAssertTrue(map.isIndexOpen, "I opens the Index")
        desk.press("\u{1B}", code: 53)
        XCTAssertFalse(map.isIndexOpen, "Escape closes it")
        desk.press("e", code: 14)
        XCTAssertTrue(map.isEditing, "E turns Edit mode on")
        desk.press("\u{1B}", code: 53)
        XCTAssertFalse(map.isEditing)
        desk.press("1", code: 18)
        let first = try XCTUnwrap(map.board.nodes.first)
        XCTAssertEqual(map.selectedProject, first.id)
        XCTAssertEqual(map.focusedNode?.id, first.id, "1 zooms to the first project")
        let arrow = String(UnicodeScalar(NSRightArrowFunctionKey)!)
        desk.press(arrow, code: 124, [.numericPad, .function])
        XCTAssertNotEqual(map.board.node(first.id)?.cell, first.cell, "an arrow moves the selected project")
        let zoom = map.camera.zoom
        desk.press("-", code: 27)
        XCTAssertLessThan(map.camera.zoom, zoom)
        desk.press("0", code: 29)
        XCTAssertEqual(map.camera, map.optics.whole(), "0 fits everything")
        desk.press("m", code: 46)
        XCTAssertNil(map.dialog, "M needs a selected file")
        map.select(file: FileMapFixture.path("BURNDOWN.md"))
        desk.press("m", code: 46)
        XCTAssertEqual(map.dialog, .move(FileMapFixture.path("BURNDOWN.md")))
        map.dialog = nil
        desk.rest()
    }

    func testALockTakesEverythingOffTheScreen() throws {
        let desk = try Desk(Self.sizes[1]), map = desk.map
        defer { desk.hosted.close() }
        map.setIndexOpen(true)
        desk.store.masterFiles.searchText = "report"
        desk.rest()
        XCTAssertFalse(desk.frames.isEmpty)
        desk.server.lockFiles()
        desk.store.masterFiles.load()
        Desk.wait { desk.store.masterFiles.status == .locked }
        desk.rest()
        XCTAssertEqual(desk.store.masterFiles.status, .locked)
        XCTAssertTrue(desk.frames.isEmpty, "the map is gone: \(desk.frames.keys.sorted())")
        XCTAssertTrue(map.scene.projects.isEmpty && map.pinnedFiles.isEmpty && map.hits == nil && !map.isIndexOpen)
    }
}
