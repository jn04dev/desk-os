import AppKit
import DeskCore
@testable import MacNativeViews
import SwiftUI
import XCTest

/// JND-229: the real Spaces sidebar, over a made-up fleet, at every text size and in every width it can be dragged to.
@MainActor
final class SpacesSidebarTests: XCTestCase {
    private static let range = SidebarWidthPolicy.range(.spaces)
    private static let widths = [CGFloat(range.lowerBound), 245, 330, CGFloat(range.upperBound)]
    private static let rows = SpacesSidebarFixture.keys.map { "space:\($0)" }

    @MainActor
    private final class Stage {
        let store: DeskStore
        private let marks = Marks()
        private let window: NSWindow
        private let host: NSView
        var frames: [String: CGRect] { marks.frames }

        @MainActor
        private final class Marks {
            var frames: [String: CGRect] = [:]
            /// Where the guided tour finds its controls.
            var tour: [TourRegion: [CGRect]] = [:]
        }

        var tour: [TourRegion: [CGRect]] { marks.tour }

        init(width: CGFloat) throws {
            MacHarness.bootstrap()
            // The run loop turns while the store is made, so this works from a test that is not async.
            nonisolated(unsafe) var made: Result<DeskStore, Error>?
            Task { @MainActor in
                do {
                    let store = try await FileMapFixture.store(SpacesSidebarServer())
                    await store.bootstrap()
                    await store.refreshNow()
                    made = .success(store)
                } catch {
                    made = .failure(error)
                }
            }
            Self.wait { made != nil }
            store = try XCTUnwrap(made).get()
            var preferences = store.railPreferences
            preferences.isWorkingCollapsed = false
            preferences.isSettledCollapsed = false
            store.setRailPreferences(preferences)

            let marks = marks
            let reporter = AgendaMarkReporter { name, _, frame in marks.frames[name] = frame } reportPress: { _, _ in }
            host = NSHostingView(
                rootView: MacSidebarView(store: store, router: DeskMacRouter())
                    .frame(width: width)
                    .environment(\.deskPalette, .studioDark)
                    .environment(\.agendaMarkReporter, reporter)
                    .environment(\.isTourOpen, true)
                    .overlayPreferenceValue(TourRegionKey.self) { regions in
                        GeometryReader { window in
                            let places = regions.mapValues { $0.map { window[$0] } }
                            Color.clear.onChange(of: places, initial: true) { marks.tour = places }
                        }
                        .allowsHitTesting(false)
                    }
            )
            window = HarnessWindow(
                contentRect: CGRect(x: 0, y: 0, width: width, height: 1400), styleMask: [.borderless], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.orderFrontRegardless()
            rest()
        }

        private static func wait(_ seconds: TimeInterval = 30, until isDone: () -> Bool) {
            let end = Date().addingTimeInterval(seconds)
            while !isDone(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        }

        /// Until nothing has moved for a fifth of a second.
        func rest() {
            var last: [String: CGRect] = [:], still = 0
            Self.wait {
                host.layoutSubtreeIfNeeded()
                still = last == frames ? still + 1 : 0
                last = frames
                return still >= 10
            }
        }

        func close() {
            window.orderOut(nil)
            window.close()
        }
    }

    private func check(_ frames: [String: CGRect], width: CGFloat, _ scale: SidebarFontScale) throws {
        let place = "\(scale) at \(Int(width)) pt"
        let header = try XCTUnwrap(frames["spaces-header"], place)
        let rows = try Self.rows.map { try XCTUnwrap(frames[$0], "\($0), \(place)") }.sorted { $0.minY < $1.minY }
        for (upper, lower) in zip([header] + rows, rows) {
            XCTAssertLessThanOrEqual(upper.maxY, lower.minY + 0.5, "\(place): rows under each other")
        }
        let margin = scale.spacing(8)
        for row in rows {
            XCTAssertEqual(row.minX, margin, accuracy: 0.5, "\(place): a row left of its place")
            XCTAssertEqual(row.width, width - 2 * margin, accuracy: 0.5, "\(place): a row as wide as the sidebar")
        }
        let footer = try XCTUnwrap(frames["spaces-footer"], place)
        XCTAssertEqual(footer.minX, 0, accuracy: 0.5, place)
        XCTAssertEqual(footer.width, width, accuracy: 0.5, "\(place): status and buttons inside the sidebar")
        XCTAssertGreaterThanOrEqual(header.minX, margin - 0.5, place)
        XCTAssertLessThanOrEqual(header.maxX, width - margin + 0.5, "\(place): title and buttons inside the sidebar")
    }

    func testRowsStayInPlaceAtEveryTextSizeAndWidth() throws {
        for width in Self.widths {
            let stage = try Stage(width: width)
            defer { stage.close() }
            let standard = stage.frames
            var last: [CGFloat] = Self.rows.map { _ in 0 }
            for scale in SidebarFontScale.allCases {
                stage.store.setSpacesSidebarFontScale(scale)
                stage.rest()
                try check(stage.frames, width: width, scale)
                // Each control once, where it is drawn: title and footer have a second layout for larger text.
                XCTAssertEqual(stage.tour.mapValues(\.count), [.newSpace: 2, .appearance: 1, .settings: 1], "\(scale) at \(width) pt")
                for place in stage.tour.values.joined() {
                    XCTAssertEqual(place.width, scale.size(place.minY > 700 ? 26 : 20), accuracy: 0.5, "\(scale) at \(width) pt")
                    XCTAssertTrue(place.minX >= 0 && place.maxX <= width, "\(scale) at \(width) pt: \(place) inside the sidebar")
                }
                let heights = Self.rows.map { stage.frames[$0]?.height ?? 0 }
                XCTAssertTrue(zip(last, heights).allSatisfy { $0 < $1 }, "\(scale) at \(width) pt: every row is taller, \(last) \(heights)")
                last = heights
            }
            stage.store.setSpacesSidebarFontScale(.standard)
            stage.store.setAgendaSidebarFontScale(.extraLarge)
            stage.rest()
            XCTAssertEqual(stage.frames, standard, "back as it was, and the Agenda's size changes nothing here")
        }
    }
}
