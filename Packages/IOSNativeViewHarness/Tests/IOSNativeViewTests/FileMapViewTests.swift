import DeskCore
@testable import IOSNativeViews
import SwiftUI
import UIKit
import XCTest

/// The File Map in the Files page of the iPhone and iPad shelf (JND-188): the bars fit every width, a tap opens
/// Desk's preview, and a lock takes everything off the screen. The map's own files are also run by the Mac
/// harness, with real clicks and drags.
@MainActor
final class FileMapViewTests: XCTestCase {
    private struct Page: View {
        let store: DeskStore
        let probe: FileMapProbe

        var body: some View {
            MasterFilesContentView(store: store)
                .environment(\.deskPalette, .studioDark)
                .environment(\.fileMapProbe, probe)
                .ignoresSafeArea()
        }
    }

    /// The page in a window, with its files loaded and the camera at rest.
    @MainActor
    private final class Desk {
        let server: FileMapServer
        let store: DeskStore
        let probe = FileMapProbe()
        let window: UIWindow
        var map: FileMapStore { store.masterFiles.map }

        init(_ size: CGSize) throws {
            let server = FileMapServer()
            self.server = server
            // The run loop turns while the store is made, so this works from a test that is not async.
            nonisolated(unsafe) var made: Result<DeskStore, Error>?
            Task { @MainActor in
                do { made = .success(try await FileMapFixture.store(server)) } catch { made = .failure(error) }
            }
            Self.wait { made != nil }
            store = try XCTUnwrap(made).get()
            window = UIWindow(frame: CGRect(origin: .zero, size: size))
            window.rootViewController = UIHostingController(rootView: Page(store: store, probe: probe))
            window.isHidden = false
            let map = store.masterFiles.map
            Self.wait { !map.board.nodes.isEmpty && map.viewport.width > 0 }
            rest()
        }

        /// CI machines can stall for many seconds, so the limit is generous; it is only reached on failure.
        static func wait(_ seconds: TimeInterval = 40, until isDone: () -> Bool) {
            let end = Date().addingTimeInterval(seconds)
            while !isDone(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        }

        /// Until neither the camera nor a bar has moved for a fifth of a second.
        func rest() {
            var last: (FileMapCamera, [String: CGRect])?, still = 0
            Self.wait {
                window.layoutIfNeeded()
                let state = (map.camera, probe.frames)
                still = last.map { $0 == state } == true ? still + 1 : 0
                last = state
                return still >= 10
            }
        }

        func close() {
            window.isHidden = true
            window.rootViewController = nil
        }
    }

    /// The shelf's Files page on a small iPhone, a large one, in a narrow and a wide iPad window.
    private static let sizes = [
        CGSize(width: 335, height: 540), CGSize(width: 390, height: 700), CGSize(width: 580, height: 820), CGSize(width: 794, height: 1000),
        CGSize(width: 1100, height: 780),
    ]

    func testTheBarsFitEveryWidthInEveryState() throws {
        for size in Self.sizes {
            let desk = try Desk(size), map = desk.map
            defer { desk.close() }
            func check(_ situation: String, isIndexOpen: Bool = false) {
                desk.rest()
                FileMapLayoutChecks.check(desk.probe.frames, in: size, situation, isIndexOpen: isIndexOpen)
                FileMapLayoutChecks.checkProjects(map, situation)
            }
            let first = try XCTUnwrap(map.board.nodes.first)
            check("Overview")
            map.setIndexOpen(true)
            check("Index", isIndexOpen: true)
            map.setIndexOpen(false)
            map.isEditing = true
            check("Edit mode")
            map.isEditing = false
            desk.store.masterFiles.searchText = "report"
            check("Search")
            desk.store.masterFiles.clearFilters()
            map.select(file: FileMapFixture.path("specs/SPC - Investor Data Room With A Rather Long Name For A Card.md", in: "vitality-grove"))
            check("A selected file")
            map.select(file: nil)
            map.frame(project: first.id)
            check("One project")
            map.nudge(first.id, .down)
            check("After a move")
            map.undo()
            map.fitAll()
            check("Fit all")
        }
    }

    func testATapOnAFileOpensDesksPreview() throws {
        let desk = try Desk(Self.sizes[1]), map = desk.map
        defer { desk.close() }
        let path = FileMapFixture.path(FileMapFixture.reports[0])
        map.frame(project: try XCTUnwrap(map.scene.file(path)).spot.project)
        desk.rest()
        map.reveal(path)
        desk.rest()
        XCTAssertNil(desk.store.activeFilePreviewRequest)
        Accessibility.turnOn()
        let name = "filemap.file.\((path as NSString).lastPathComponent)"
        var card: NSObject?
        Desk.wait(10) {
            card = Accessibility.find(name, in: desk.window)
            return card != nil
        }
        XCTAssertTrue(try XCTUnwrap(card, "no \(name) on the map").accessibilityActivate())
        desk.rest()
        XCTAssertEqual(desk.store.activeFilePreviewRequest?.path, path)
        XCTAssertEqual(map.selectedPath, path)
    }

    func testALockTakesEverythingOffTheScreen() throws {
        let desk = try Desk(Self.sizes[1]), map = desk.map
        defer { desk.close() }
        map.setIndexOpen(true)
        desk.rest()
        XCTAssertFalse(desk.probe.frames.isEmpty)
        desk.server.lockFiles()
        desk.store.masterFiles.load()
        Desk.wait { desk.store.masterFiles.status == .locked }
        desk.rest()
        XCTAssertEqual(desk.store.masterFiles.status, .locked)
        XCTAssertTrue(desk.probe.frames.isEmpty, "the map is gone: \(desk.probe.frames.keys.sorted())")
        XCTAssertTrue(map.scene.projects.isEmpty && map.pinnedFiles.isEmpty && !map.isIndexOpen)
    }
}

/// What VoiceOver would use. SwiftUI only builds its elements while something asks for them.
@MainActor
private enum Accessibility {
    static func turnOn() {
        let root = ProcessInfo.processInfo.environment["IPHONE_SIMULATOR_ROOT"] ?? ""
        guard let library = dlopen(root + "/usr/lib/libAccessibility.dylib", RTLD_NOW),
              let symbol = dlsym(library, "_AXSSetAutomationEnabled") else { return }
        unsafeBitCast(symbol, to: (@convention(c) (Int32) -> Void).self)(1)
    }

    static func find(_ identifier: String, in object: NSObject, depth: Int = 0) -> NSObject? {
        guard depth < 60 else { return nil }
        if (object as? UIAccessibilityIdentification)?.accessibilityIdentifier == identifier { return object }
        var children = (object.accessibilityElements ?? []).compactMap { $0 as? NSObject }
        let count = object.accessibilityElementCount()
        if children.isEmpty, count != NSNotFound, count > 0 {
            children = (0..<count).compactMap { object.accessibilityElement(at: $0) as? NSObject }
        }
        children += (object as? UIView)?.subviews ?? []
        for child in children { if let found = find(identifier, in: child, depth: depth + 1) { return found } }
        return nil
    }
}
