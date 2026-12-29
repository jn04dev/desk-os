import DeskCore
import SwiftUI
import XCTest
#if os(macOS)
@testable import MacNativeViews
#else
@testable import IOSNativeViews
#endif

/// The changelog views that both apps share (JND-195). One file for both harnesses: the iOS one links to it.
@MainActor
final class ReleaseChangelogViewTests: XCTestCase {
    private static let long = String(repeating: "Every word of a long change has to stay readable. ", count: 8)
    private static let sections = [
        ReleaseChangelogSection(title: "New Features", items: ["File Map", "Sidebar groups"]),
        ReleaseChangelogSection(title: "Bug Fixes", items: ["The Feed stays still"]),
    ]

    func testEveryBulletAddsALineAndALongOneWraps() throws {
        let base = try height(ReleaseChangelogSectionsView(sections: Self.sections))
        var more = Self.sections
        more[1] = ReleaseChangelogSection(title: "Bug Fixes", items: ["The Feed stays still", "Links open again"])
        let oneMore = try height(ReleaseChangelogSectionsView(sections: more))
        XCTAssertGreaterThan(oneMore, base + 10)

        more[1] = ReleaseChangelogSection(title: "Bug Fixes", items: ["The Feed stays still", Self.long])
        let wrapped = try height(ReleaseChangelogSectionsView(sections: more))
        XCTAssertGreaterThan(wrapped, oneMore + 30, "a long change must wrap, not be cut off")
        XCTAssertGreaterThan(try height(ReleaseChangelogSectionsView(sections: more), width: 260), wrapped, "narrower needs more lines")
    }

    func testCategoriesLookDifferentAndNothingInTheNotesIsFormatted() throws {
        let symbols = ReleaseChangelogSection.Category.allCases.map(ReleaseChangelogSectionsView.symbol(for:))
        XCTAssertEqual(Set(symbols).count, symbols.count)
        // A link in notes from outside keeps its address on screen.
        func notes(_ text: String) throws -> Data {
            let sections = ReleaseChangelogParser.sections(from: text)
            return try XCTUnwrap(image(ReleaseChangelogSectionsView(sections: sections), width: 520).dataProvider?.data) as Data
        }
        XCTAssertNotEqual(try notes("- [the docs](https://example.com/safe)"), try notes("- [the docs](https://example.org/evil)"))
    }

    /// Areas inside a category (JND-200).
    func testAnAreaAddsALineOfItsOwnAboveItsBullets() throws {
        func height(_ notes: String) throws -> CGFloat {
            try self.height(ReleaseChangelogSectionsView(sections: ReleaseChangelogParser.sections(from: notes)))
        }
        let flat = try height("### New Features\n- One\n- Two")
        let oneArea = try height("### New Features\n**Files**\n- One\n- Two")
        let twoAreas = try height("### New Features\n**Files**\n- One\n\n**Alerts**\n- Two")
        XCTAssertGreaterThan(oneArea, flat + 12)
        XCTAssertGreaterThan(twoAreas, oneArea + 12)
        XCTAssertGreaterThan(try height("### New Features\n**Files**"), 30, "an area without bullets still shows its name")
        let long = try height("### New Features\n**\(Self.long)**\n- One\n- Two")
        XCTAssertGreaterThan(long, oneArea + 30, "a long area name must wrap, not be cut off")
    }

    func testAnAreaLooksDifferentFromABulletAndFromAnotherArea() throws {
        func picture(_ notes: String) throws -> Data {
            let view = ReleaseChangelogSectionsView(sections: ReleaseChangelogParser.sections(from: notes))
            return try XCTUnwrap(image(view, width: 520).dataProvider?.data) as Data
        }
        let area = try picture("### New Features\n**Files**\n- One")
        XCTAssertNotEqual(area, try picture("### New Features\n- Files\n- One"))
        XCTAssertNotEqual(area, try picture("### New Features\n**Alerts**\n- One"))
    }

    func testThePanelStaysBetweenItsLimitsAndGivesWayInAShortWindow() throws {
        XCTAssertEqual(try hosted(ReleaseNotesPanel(notes: "## Bug Fixes\n- One")), 340, accuracy: 1)
        XCTAssertEqual(try hosted(ReleaseNotesPanel(notes: " \n")), 340, accuracy: 1, "an update without notes says so")
        let some = "## New Features\n" + (1...16).map { "- Change \($0)" }.joined(separator: "\n")
        let between = try hosted(ReleaseNotesPanel(notes: some))
        XCTAssertGreaterThan(between, 350)
        XCTAssertLessThan(between, 510)
        let full = "## New Features\n" + (1...60).map { "- Change \($0)" }.joined(separator: "\n")
        XCTAssertEqual(try hosted(ReleaseNotesPanel(notes: full)), 520, accuracy: 1)
        XCTAssertEqual(try hosted(ReleaseNotesPanel(notes: full).frame(height: 200)), 200, accuracy: 1)
    }

    #if os(macOS)
    func testTheInstalledVersionIsMarked() throws {
        let entries = [
            ReleaseChangelogEntry(version: "1.6.0", sections: Self.sections),
            ReleaseChangelogEntry(version: "1.5.7", date: "2026-12-27", sections: Self.sections),
        ]
        let size = CGSize(width: 520, height: 700)
        let pictures = try ["1.0", "1.6.0", "1.5.7"].map { installed in
            try Self.picture(of: ReleaseChangelogList(entries: entries, installedVersion: installed), size: size).tiffRepresentation
        }
        XCTAssertNotEqual(pictures[0], pictures[1])
        XCTAssertNotEqual(pictures[1], pictures[2])
    }

    /// The real update window, for every state that shows the notes (JND-195).
    func testTheUpdateWindowGrowsWithTheNotesAndKeepsItsWidth() async throws {
        let store = try await FileMapFixture.store(FileMapServer())
        let updater = MacUpdateManager(store: store)
        /// The size the window asks for on a screen with this much room, and the height its notes then get.
        func measure(_ state: MacUpdateState, screen: CGFloat) throws -> (size: CGSize, notes: CGFloat) {
            updater.state = state
            let view = MacUpdateSheet(updater: updater, screenHeight: screen).environment(\.deskPalette, .warmLight)
            let size = NSHostingView(rootView: view).fittingSize
            return (size, try Self.inWindow(view, size: size) { host in Self.scrollView(in: host)?.frame.height ?? 0 })
        }
        let notes = try XCTUnwrap(ReleaseChangelogCatalog.entries.first { $0.version == "1.6.0" }).sections.map { section in
            "### \(section.title)\n" + section.groups.map { group in
                (group.area.map { "**\($0)**\n" } ?? "") + group.items.map { "- \($0)" }.joined(separator: "\n")
            }.joined(separator: "\n\n")
        }.joined(separator: "\n\n")
        let available = MacUpdateState.available(Self.release(notes: notes))
        let downloading = MacUpdateState.downloading(Self.release(notes: notes), progress: 0.4)
        let short = try measure(.available(Self.release(notes: "- One")), screen: 1_000)
        let full = try measure(available, screen: 1_000)
        XCTAssertEqual(short.size.width, 680, accuracy: 0.5)
        XCTAssertEqual(short.notes, 340, accuracy: 1)
        XCTAssertEqual(full.notes, 520, accuracy: 1)
        for state in [MacUpdateState.idle, .upToDate, downloading, .verifying(Self.release(notes: notes)), .failed("No")] {
            XCTAssertEqual(try measure(state, screen: 1_000).size.width, 680, accuracy: 0.5)
        }

        // On a short laptop screen only the notes give way: everything else keeps its height, so the buttons stay in view.
        for (state, tall) in [(available, full), (downloading, try measure(downloading, screen: 1_000))] {
            let rest = tall.size.height - tall.notes
            for screen in [CGFloat(780), 640, 560] {
                let small = try measure(state, screen: screen)
                XCTAssertLessThan(small.size.height, screen, "the window must fit a screen of \(screen)")
                XCTAssertEqual(small.size.height - small.notes, rest, accuracy: 1, "screen \(screen)")
                XCTAssertGreaterThan(small.notes, 150, "screen \(screen)")
            }
        }

        // For a look at the result: CHANGELOG_PICTURES=<folder> writes the windows as PNG files.
        guard let folder = ProcessInfo.processInfo.environment["CHANGELOG_PICTURES"] else { return }
        try Self.write(Self.picture(of: MacUpdateSheet(updater: updater, screenHeight: 640), size: measure(downloading, screen: 640).size), to: "\(folder)/update-short.png")
        updater.state = available
        for (name, palette) in [("light", DeskPalette.warmLight), ("dark", .studioDark)] {
            let scheme: ColorScheme = palette.isDark ? .dark : .light
            let update = MacUpdateSheet(updater: updater, screenHeight: 1_000).environment(\.deskPalette, palette).environment(\.colorScheme, scheme)
            let changelog = MacChangelogSheet(installedVersion: "1.5.7").environment(\.deskPalette, palette).environment(\.colorScheme, scheme)
            try Self.write(Self.picture(of: update, size: full.size), to: "\(folder)/update-\(name).png")
            try Self.write(Self.picture(of: changelog, size: CGSize(width: 580, height: 660)), to: "\(folder)/changelog-\(name).png")
        }
    }

    private static func release(notes: String) -> MacReleaseInfo {
        MacReleaseInfo(
            version: "1.6.0", build: 48, bundleId: MacReleaseInfo.expectedBundleId, minOsVersion: "15.0", arch: ["arm64", "x86_64"],
            filename: "Desk-macOS-universal.zip", sha256: String(repeating: "a", count: 64), sizeBytes: 24_000_000, publishedAt: "",
            notes: notes, downloadPath: "/api/releases/mac/download"
        )
    }

    private static func write(_ picture: NSBitmapImageRep, to path: String) throws {
        try XCTUnwrap(picture.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path))
    }

    /// Drawn in a window, because `ImageRenderer` leaves the inside of a scroll view empty.
    private static func picture(of view: some View, size: CGSize) throws -> NSBitmapImageRep {
        try inWindow(view, size: size) { host in
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            return bitmap
        }
    }

    private static func scrollView(in view: NSView) -> NSScrollView? {
        view as? NSScrollView ?? view.subviews.lazy.compactMap(scrollView(in:)).first
    }

    private static func inWindow<Result>(_ view: some View, size: CGSize, _ body: (NSView) throws -> Result) throws -> Result {
        MacHarness.bootstrap()
        let host = NSHostingView(rootView: view.environment(\.deskPalette, .warmLight).frame(width: size.width, height: size.height))
        let window = HarnessWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        for _ in 0..<10 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            host.layoutSubtreeIfNeeded()
        }
        return try body(host)
    }
    #endif

    // MARK: - Helpers

    private func image(_ view: some View, width: CGFloat) throws -> CGImage {
        let renderer = ImageRenderer(content: view.environment(\.deskPalette, .warmLight).frame(width: width).background(.white))
        renderer.scale = 1
        return try XCTUnwrap(renderer.cgImage)
    }

    private func height(_ view: some View, width: CGFloat = 520) throws -> CGFloat {
        CGFloat(try image(view, width: width).height)
    }

    /// The height a view takes when it may be as tall as it wants, as in a sheet.
    private func hosted(_ view: some View, width: CGFloat = 520) throws -> CGFloat {
        let root = view.environment(\.deskPalette, .warmLight).frame(width: width)
        #if os(macOS)
        MacHarness.bootstrap()
        return NSHostingView(rootView: root).fittingSize.height
        #else
        return UIHostingController(rootView: root).sizeThatFits(in: CGSize(width: width, height: 2_000)).height
        #endif
    }

}
