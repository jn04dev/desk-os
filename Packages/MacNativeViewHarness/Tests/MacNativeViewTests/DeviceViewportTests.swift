import AppKit
import DeskCore
@testable import MacNativeViews
import SwiftUI
import WebKit
import XCTest

/// The HTML preview at the size of a device (JND-219), with the app's real web views and preview pane.
@MainActor
final class DeviceViewportTests: XCTestCase {
    private static let pane = NSSize(width: 760, height: 700)

    @Observable @MainActor
    final class Model {
        var viewport = PreviewViewport()
        var external: [URL] = []
        var files: [URL] = []
        var blocked: [String] = []
    }

    private struct ServerPage: View {
        let model: Model
        let load: MacServerFileWebLoad

        var body: some View {
            MacServerFileWebView(
                load: load, viewport: model.viewport,
                onOpenLocalFile: { model.files.append($0) },
                onOpenExternal: { model.external.append($0) },
                onBlockedNavigation: { model.blocked.append($0) }
            )
        }
    }

    // MARK: - Helpers

    private func viewport(_ device: ViewportDevice, rotated: Bool = false) -> PreviewViewport {
        var viewport = PreviewViewport()
        viewport.select(device)
        if rotated { viewport.rotate() }
        return viewport
    }

    private func find<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        (view as? T).map { [$0] } ?? view.subviews.flatMap { find(type, in: $0) }
    }

    /// Waits until `check` holds. The page is laid out by another process, so it is never ready at once.
    private func wait(_ what: String, line: UInt = #line, until check: () async throws -> Bool) async throws {
        for _ in 0..<200 {
            if try await check() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("timed out: \(what)", line: line)
    }

    private func value<T>(_ script: String, in web: WKWebView, as type: T.Type = T.self) async throws -> T? {
        try await web.evaluateJavaScript(script) as? T
    }

    private func waitForSize(_ size: CGSize, in web: WKWebView, line: UInt = #line) async throws {
        try await wait("the page sees \(size)", line: line) {
            try await self.value("innerWidth + ' x ' + innerHeight", in: web) == "\(Int(size.width)) x \(Int(size.height))"
        }
    }

    /// A scroll bar that takes room, as with a mouse, would make this 15 less than the device.
    private func waitForMediaWidth(_ width: Int, in web: WKWebView, line: UInt = #line) async throws {
        try await wait("media queries see \(width)", line: line) {
            try await self.value("matchMedia('(width: \(width)px)').matches && document.documentElement.clientWidth === \(width)", in: web) == true
        }
    }

    private func openServerPage(_ server: PreviewPageServer, _ model: Model) async throws -> (HostedWindow<ServerPage>, WKWebView) {
        let load = MacServerFileWebLoad(
            request: URLRequest(url: server.pageURL()), allowedOrigin: server.origin, allowedPathPrefix: server.pathPrefix,
            currentFilePath: "\(PreviewPageServer.folder)/index.html", reloadToken: 0, sessionID: UUID()
        )
        let hosted = HostedWindow(ServerPage(model: model, load: load), size: Self.pane, settleTimeout: 0.2)
        let web = try XCTUnwrap(find(WKWebView.self, in: hosted.host).first)
        try await wait("the page is loaded") {
            try await self.value("document.readyState + ' ' + (window.clicks ? 1 : 0)", in: web) == "complete 1"
        }
        return (hosted, web)
    }

    /// A window point over the middle of an element, through the scale of the device.
    private func windowPoint(of selector: String, in web: WKWebView) async throws -> NSPoint {
        let script = "(() => { const r = document.querySelector('\(selector)').getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2]; })()"
        let found = try await value(script, in: web, as: [Double].self)
        let centre = try XCTUnwrap(found)
        XCTAssertTrue(web.isFlipped)
        return web.convert(NSPoint(x: centre[0], y: centre[1]), to: nil)
    }

    private func click(_ selector: String, in web: WKWebView) async throws {
        let window = try XCTUnwrap(web.window), root = try XCTUnwrap(window.contentView)
        let point = try await windowPoint(of: selector, in: web)
        let target = try XCTUnwrap(root.hitTest(root.superview?.convert(point, from: nil) ?? point))
        XCTAssertTrue(target === web || target.isDescendant(of: web), "the mouse finds the page at \(point)")
        target.mouseDown(with: MacHarness.mouseEvent(.leftMouseDown, at: point, in: window))
        target.mouseUp(with: MacHarness.mouseEvent(.leftMouseUp, at: point, in: window))
    }

    // MARK: - The page sees the device

    func testThePageSeesTheExactSizeOfEachDevice() async throws {
        let server = try await PreviewPageServer.start(), model = Model()
        let (hosted, web) = try await openServerPage(server, model)
        defer { hosted.close(); server.stop() }
        try await waitForSize(Self.pane, in: web)
        _ = try await web.evaluateJavaScript("window.stillTheSamePage = true; 1")

        let cases: [(PreviewViewport, String, Int)] = [
            (viewport(.macBook), "desktop", 3), (viewport(.iPhone), "phone", 1), (viewport(.iPhoneProMax), "large phone", 1),
            (viewport(.tablet), "tablet", 2), (viewport(.iPhone, rotated: true), "tablet", 2), (viewport(.tablet, rotated: true), "tablet", 2),
        ]
        for (viewport, layout, columns) in cases {
            let size = try XCTUnwrap(viewport.pageSize), width = Int(size.width), height = Int(size.height)
            model.viewport = viewport
            try await waitForSize(size, in: web)
            let media = try await value("matchMedia('(width: \(width)px) and (height: \(height)px)').matches", in: web, as: Bool.self)
            XCTAssertEqual(media, true, "media queries: \(width) x \(height)")
            let name = try await value("getComputedStyle(document.querySelector('.which'), '::after').content", in: web, as: String.self)
            XCTAssertEqual(name, "\"\(layout)\"")
            let grid = try await value("getComputedStyle(document.querySelector('main')).gridTemplateColumns.split(' ').length", in: web, as: Int.self)
            XCTAssertEqual(grid, columns, "columns at \(width)")
            let units = try await value("""
                (() => { const d = document.createElement('div'); document.body.append(d);
                  const all = ['vh', 'svh', 'dvh', 'lvh'].map(u => { d.style.cssText = `position:fixed;width:100vw;height:100${u}`;
                    return d.offsetWidth + 'x' + d.offsetHeight; }); d.remove(); return [...new Set(all)].join(); })()
                """, in: web, as: String.self)
            XCTAssertEqual(units, "\(width)x\(height)", "vw, vh, svh, dvh and lvh")
        }

        model.viewport = PreviewViewport()
        try await waitForSize(Self.pane, in: web)
        let same = try await value("window.stillTheSamePage === true", in: web, as: Bool.self)
        XCTAssertEqual(same, true, "a change of device keeps the page")
        let sheets = try await value("document.adoptedStyleSheets.length", in: web, as: Int.self)
        try await Task.sleep(for: .milliseconds(200))
        try await waitForSize(Self.pane, in: web)
        XCTAssertEqual(web.frame.size, Self.pane)
        XCTAssertEqual(sheets, 0, "Full shows the page as it is, with its scroll bars")
        XCTAssertEqual(server.count("index.html"), 1, "and never loads it again")
        XCTAssertEqual(server.count("style.css"), 1, "its style sheet came from the folder of the page")
        XCTAssertEqual(model.blocked, [])
    }

    func testTheSandboxedPageSeesTheDeviceToo() async throws {
        struct Page: View {
            let model: Model
            var body: some View {
                MacSandboxedArtifactWebView(
                    rawHTML: "<body style='margin:0'><img src='https://example.com/a.png' onerror='window.imageBlocked = true'><p style='height:3000px'>Hello",
                    viewport: model.viewport, onBlockedNavigation: { model.blocked.append($0) }
                )
            }
        }
        let model = Model()
        model.viewport = viewport(.iPhone)
        let hosted = HostedWindow(Page(model: model), size: Self.pane, settleTimeout: 0.2)
        defer { hosted.close() }
        let web = try XCTUnwrap(find(WKWebView.self, in: hosted.host).first)
        try await waitForSize(CGSize(width: 390, height: 844), in: web)
        try await wait("the policy still blocks the network") { try await self.value("window.imageBlocked === true", in: web) == true }
        try await waitForMediaWidth(390, in: web)
        model.viewport = viewport(.macBook)
        try await waitForSize(CGSize(width: 1512, height: 982), in: web)
        try await waitForMediaWidth(1512, in: web)
    }

    // MARK: - The picture fits the pane

    func testADeviceIsScaledIntoThePaneAndDoesNotReflowWithIt() async throws {
        let server = try await PreviewPageServer.start(), model = Model()
        let (hosted, web) = try await openServerPage(server, model)
        defer { hosted.close(); server.stop() }

        for device in [PreviewViewport(), viewport(.macBook), viewport(.iPhone), viewport(.tablet)] {
            model.viewport = device
            for size in [Self.pane, NSSize(width: 420, height: 700), .zero, NSSize(width: 1700, height: 1100), Self.pane] {
                hosted.window.setContentSize(size)
                hosted.host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(60))
                hosted.host.layoutSubtreeIfNeeded()
                let container = try XCTUnwrap(find(MacDeviceViewportView.self, in: hosted.host).first)
                let fit = PreviewViewportFit(device, in: container.bounds.size)
                XCTAssertEqual(web.frame, CGRect(origin: .zero, size: fit.pageSize), "\(device.device) in \(size)")
                let drawn = web.convert(web.bounds, to: container)
                for (one, other) in [(drawn.minX, fit.frame.minX), (drawn.minY, fit.frame.minY), (drawn.width, fit.frame.width), (drawn.height, fit.frame.height)] {
                    XCTAssertEqual(one, other, accuracy: 0.01, "\(device.device) in \(size): \(drawn), not \(fit.frame)")
                }
            }
        }
        model.viewport = viewport(.macBook)
        try await waitForSize(CGSize(width: 1512, height: 982), in: web)
        hosted.window.setContentSize(NSSize(width: 500, height: 500))
        try await Task.sleep(for: .milliseconds(300))
        try await waitForSize(CGSize(width: 1512, height: 982), in: web)
    }

    // MARK: - The mouse, the trackpad and links

    func testClicksAndScrollingReachTheRightPlaceThroughTheScale() async throws {
        let server = try await PreviewPageServer.start(), model = Model()
        let (hosted, web) = try await openServerPage(server, model)
        defer { hosted.close(); server.stop() }

        for device in [PreviewViewport(), viewport(.macBook), viewport(.iPhone)] {
            model.viewport = device
            try await waitForSize(device.pageSize ?? Self.pane, in: web)
            _ = try await web.evaluateJavaScript("clicks.length = 0; wheels.length = 0; scrollTo(0, 0); 1")
            try await click("#book", in: web)
            try await wait("the button at \(device.device) is pressed") {
                try await self.value("clicks.length ? clicks[0][0] : ''", in: web) == "book"
            }

            // WebKit handles the wheel in step with the display, so a Mac without one cannot check it. CI has one.
            guard CGMainDisplayID() != 0, CGDisplayIsActive(CGMainDisplayID()) != 0 else {
                print("NOTE no display: the wheel is not checked")
                continue
            }
            let point = try await windowPoint(of: "#book", in: web)
            let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -120, wheel2: 0, wheel3: 0))
            event.location = CGPoint(x: point.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - point.y)
            let turn = try XCTUnwrap(NSEvent(cgEvent: event))
            // WebKit drops a turn that comes before it has heard of the page's listener, so it is sent again.
            try await wait("the wheel at \(device.device) turns over the button") {
                web.scrollWheel(with: turn)
                return try await self.value("wheels.length ? wheels[0] : ''", in: web) == "book"
            }
            try await wait("the page at \(device.device) scrolls") { try await self.value("scrollY > 0", in: web) == true }
        }
    }

    func testLinksInAScaledPageGoWhereTheyDidBefore() async throws {
        let server = try await PreviewPageServer.start(), model = Model()
        let (hosted, web) = try await openServerPage(server, model)
        defer { hosted.close(); server.stop() }
        model.viewport = viewport(.macBook)
        try await waitForSize(CGSize(width: 1512, height: 982), in: web)

        try await click("#external", in: web)
        try await wait("the outside link goes to the browser") { model.external == [URL(string: "https://example.com/")!] }
        try await click("#sibling", in: web)
        try await wait("the file beside it opens in the preview") {
            model.files.map(\.path) == ["\(PreviewPageServer.folder)/other.html"]
        }
        XCTAssertEqual(server.count("other.html"), 0, "the preview opens it, not the page itself")
    }

    // MARK: - The pane and its switcher

    private struct Pane: View {
        let store: DeskStore
        let palette: DeskPalette
        @State private var isFullWidth = false

        var body: some View {
            if let request = store.activeFilePreviewRequest {
                MacSplitFilePreviewPane(
                    store: store, request: request, sessionID: store.filePreviewSessionID, isFullWidth: $isFullWidth, onClose: {}
                )
                .environment(\.deskPalette, palette)
                .environment(\.colorScheme, palette.isDark ? .dark : .light)
            }
        }
    }

    private func openPane(
        _ server: PreviewPageServer, size: NSSize = pane, palette: DeskPalette = .warmLight
    ) async throws -> (HostedWindow<Pane>, DeskStore) {
        let store = try await FileMapFixture.store(server, at: "\(server.origin)/")
        _ = store.openFileLink(URL(fileURLWithPath: "\(PreviewPageServer.folder)/index.html"))
        let hosted = HostedWindow(Pane(store: store, palette: palette), size: size, settleTimeout: 0.2)
        hosted.window.appearance = NSAppearance(named: palette.isDark ? .darkAqua : .aqua)
        try await wait("the page is loaded") {
            guard let web = self.find(WKWebView.self, in: hosted.host).first else { return false }
            return try await self.value("window.clicks ? 1 : 0", in: web) == 1
        }
        return (hosted, store)
    }

    private func press(_ segment: Int, in hosted: HostedWindow<Pane>, line: UInt = #line) throws {
        let control = try XCTUnwrap(find(NSSegmentedControl.self, in: hosted.host).first, "the switcher", line: line)
        XCTAssertEqual(control.segmentCount, ViewportDevice.allCases.count, line: line)
        control.selectedSegment = segment
        XCTAssertTrue(control.sendAction(control.action, to: control.target), line: line)
    }

    func testTheSwitcherChangesTheDeviceForOnePreviewOnly() async throws {
        let server = try await PreviewPageServer.start()
        let (hosted, store) = try await openPane(server)
        defer { hosted.close(); server.stop() }
        let web = try XCTUnwrap(find(WKWebView.self, in: hosted.host).first)
        let container = try XCTUnwrap(find(MacDeviceViewportView.self, in: hosted.host).first)
        XCTAssertEqual(container.viewport, PreviewViewport(), "a preview opens in Full")
        try await waitForSize(container.bounds.size, in: web)

        for (segment, device) in ViewportDevice.allCases.enumerated().dropFirst() {
            try press(segment, in: hosted)
            try await waitForSize(try XCTUnwrap(device.size), in: web)
        }

        // Another file of the same preview keeps the device; a Markdown file has no switcher.
        _ = store.openFileLink(URL(fileURLWithPath: "\(PreviewPageServer.folder)/notes.md"))
        try await wait("no switcher over Markdown") { self.find(NSSegmentedControl.self, in: hosted.host).isEmpty }
        store.goBackInFilePreview()
        try await wait("the switcher is back") { !self.find(NSSegmentedControl.self, in: hosted.host).isEmpty }
        XCTAssertTrue(find(WKWebView.self, in: hosted.host).first === web, "still the web view of this preview")
        XCTAssertEqual(container.viewport, viewport(.tablet))
        try await wait("the page is back") { try await self.value("window.clicks ? 1 : 0", in: web) == 1 }
        try await waitForMediaWidth(768, in: web)

        // The next preview starts in Full, also when the pane never left the screen.
        store.closeFilePreview()
        _ = store.openFileLink(URL(fileURLWithPath: "\(PreviewPageServer.folder)/index.html"))
        try await wait("a new preview starts in Full") {
            guard let next = self.find(MacDeviceViewportView.self, in: hosted.host).first, next !== container else { return false }
            return next.viewport == PreviewViewport()
        }
    }

    func testANarrowPaneHasAMenuInsteadOfTheStrip() async throws {
        let server = try await PreviewPageServer.start()
        let (hosted, _) = try await openPane(server, size: NSSize(width: 360, height: 700))
        defer { hosted.close(); server.stop() }
        XCTAssertTrue(find(NSSegmentedControl.self, in: hosted.host).isEmpty)
        let menu = try XCTUnwrap(find(NSPopUpButton.self, in: hosted.host).first)
        XCTAssertLessThanOrEqual(MacHarness.windowFrame(of: menu).maxX, 360)
    }

    /// For a look at the result: SETUP_PICTURES=<folder> writes the pane at each device as PNG files. The picture
    /// is taken by the window server, because the page is drawn by another process.
    func testPictures() async throws {
        guard let folder = ProcessInfo.processInfo.environment["SETUP_PICTURES"] else { return }
        let server = try await PreviewPageServer.start()
        defer { server.stop() }
        for palette in [DeskPalette.warmLight, .studioDark] {
            let (hosted, _) = try await openPane(server, size: NSSize(width: 900, height: 760), palette: palette)
            let web = try XCTUnwrap(find(WKWebView.self, in: hosted.host).first)
            // Full comes twice: a preview as it opens, and Full after a device.
            for (index, device) in (ViewportDevice.allCases + [.full]).enumerated() {
                try press(try XCTUnwrap(ViewportDevice.allCases.firstIndex(of: device)), in: hosted)
                if let size = device.size { try await waitForSize(size, in: web) }
                try await Task.sleep(for: .milliseconds(900))
                let name = "\(folder)/device-\(index)-\(device.rawValue)-\(palette.isDark ? "dark" : "light").png"
                let tool = Process()
                tool.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                tool.arguments = ["-x", "-o", "-l\(hosted.window.windowNumber)", name]
                try tool.run()
                while tool.isRunning { try await Task.sleep(for: .milliseconds(50)) }
                print("PICTURE \(name) exit=\(tool.terminationStatus)")
            }
            hosted.close()
        }
    }
}
