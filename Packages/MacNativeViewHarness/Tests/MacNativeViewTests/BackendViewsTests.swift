import AppKit
import DeskCore
@testable import MacNativeViews
import SwiftUI
import XCTest

/// The Herdr section, the consent for agent hooks and the words about the terminal size, as the app shows them (JND-216).
@MainActor
final class BackendViewsTests: XCTestCase {
    /// Answers by "METHOD path" and counts what it was asked.
    private final class Server: HTTPTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var answers: [String: (String, Int)]
        private var asked: [String] = []

        init(_ answers: [String: (String, Int)]) { self.answers = answers }

        func set(_ route: String, _ body: String, _ status: Int = 200) { lock.withLock { answers[route] = (body, status) } }
        func count(_ route: String) -> Int { lock.withLock { asked.filter { $0 == route }.count } }

        func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let route = "\(request.httpMethod ?? "GET") \(request.url?.path ?? "")"
            let (body, status) = lock.withLock {
                asked.append(route)
                return answers[route] ?? (#"{"error":"Not Found"}"#, 404)
            }
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }

    private static let look = "GET /api/system/agent-hooks/claude", install = "POST /api/system/agent-hooks/claude/install"
    private static let local = "http://127.0.0.1:8765/"

    private static func preview(_ id: String, installed: Bool = false, lines: Int = 3) -> String {
        let diff = (0..<lines).map { #""+   \"command\": \"/Users/jo/.config/herdr/hooks/claude-session-start --socket \#($0) --with-a-long-argument\"""# }
        return #"{"ok":true,"agent":"claude","installed":\#(installed),"previewId":"\#(id)","files":["#
            + #"{"path":"/Users/jo/.claude/settings.json","change":"modify","added":\#(lines),"removed":1,"diff":["- \"hooks\": {}",\#(diff.joined(separator: ","))],"truncated":true},"#
            + #"{"path":"/Users/jo/.claude/hooks/herdr-agent-state.sh","change":"create","added":1,"removed":0,"diff":["+ #!/bin/sh"],"truncated":false},"#
            + #"{"path":"/Users/jo/.claude/CLAUDE.md","change":"unchanged","added":0,"removed":0,"diff":[],"truncated":false}]}"#
    }

    private func spin(_ seconds: TimeInterval = 0.15) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    /// The standard buttons, from the top and from the left. SwiftUI draws their titles itself, so only the place tells
    /// which is which. A made-up click does not reach them in a window that is not the active one; `performClick` does.
    private func buttons(in window: NSWindow) throws -> [NSButton] {
        func find(_ view: NSView) -> [NSButton] { (view as? NSButton).map { [$0] } ?? view.subviews.flatMap(find) }
        return find(try XCTUnwrap(window.contentView)).sorted {
            let one = MacHarness.windowFrame(of: $0), other = MacHarness.windowFrame(of: $1)
            return abs(one.midY - other.midY) > 5 ? one.midY > other.midY : one.minX < other.minX
        }
    }

    private func press(_ button: NSButton) async throws {
        XCTAssertTrue(button.isEnabled)
        button.performClick(nil)
        try await pause()
    }

    /// Lets the tasks of the views run. `spin` cannot: these tests are tasks of the main actor themselves.
    private func pause() async throws { try await Task.sleep(for: .milliseconds(200)) }

    /// Clicks along a line of the window, `y` points above its bottom. No button in these views is narrower than `step`.
    private func sweep(_ window: NSWindow, x: ClosedRange<CGFloat>, y: CGFloat, step: CGFloat = 30) {
        for x in stride(from: x.lowerBound, through: x.upperBound, by: step) {
            // The release waits in the queue first: AppKit takes it from there while selectable text or a scroll bar
            // has the mouse, and would wait for it for ever.
            let point = NSPoint(x: x, y: y)
            NSApp.postEvent(MacHarness.mouseEvent(.leftMouseUp, at: point, in: window), atStart: false)
            window.sendEvent(MacHarness.mouseEvent(.leftMouseDown, at: point, in: window))
            while let event = NSApp.nextEvent(matching: [.leftMouseUp], until: .distantPast, inMode: .default, dequeue: true) {
                window.sendEvent(event)
            }
            spin(0.01)
        }
        spin()
    }

    private func themed(_ view: some View, _ palette: DeskPalette = .warmLight) -> some View {
        view.environment(\.deskPalette, palette).environment(\.colorScheme, palette.isDark ? .dark : .light)
    }

    /// For a look at the result: SETUP_PICTURES=<folder> writes the views as PNG files.
    private func picture(_ name: String, _ view: some View, _ size: NSSize) {
        guard let folder = ProcessInfo.processInfo.environment["SETUP_PICTURES"] else { return }
        for palette in [DeskPalette.warmLight, .studioDark] {
            let hosted = HostedWindow(themed(view.background(palette.canvas), palette), size: size, settleTimeout: 0.3)
            defer { hosted.close() }
            guard let bitmap = hosted.host.bitmapImageRepForCachingDisplay(in: hosted.host.bounds) else { continue }
            hosted.host.cacheDisplay(in: hosted.host.bounds, to: bitmap)
            let file = URL(fileURLWithPath: "\(folder)/\(name)-\(palette.isDark ? "dark" : "light").png")
            try? bitmap.representation(using: .png, properties: [:])?.write(to: file)
        }
    }

    // MARK: - Hooks

    private func hookModel(_ server: Server) async throws -> AgentHookModel {
        let store = try await FileMapFixture.store(server, at: Self.local)
        return AgentHookModel(agent: .claude, api: store.api, readingPause: .zero)
    }

    func testOnlyTheInstallButtonAgrees() async throws {
        let server = Server([Self.look: (Self.preview("a"), 200), Self.install: (Self.preview("b", installed: true), 200)])
        let model = try await hookModel(server)
        await model.check()
        let hosted = HostedWindow(themed(MacAgentHookSheet(model: model)), size: NSSize(width: 620, height: 520), settleTimeout: 0.5)
        defer { hosted.close() }
        XCTAssertEqual(hosted.host.fittingSize, NSSize(width: 620, height: 520))

        // Return, Space, and clicks everywhere above the buttons.
        for (characters, code) in [("\r", UInt16(36)), (" ", 49)] {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                let event = NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: hosted.window.windowNumber, context: nil, characters: characters,
                    charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
                )!
                if type == .keyDown, hosted.window.performKeyEquivalent(with: event) { continue }
                hosted.window.sendEvent(event)
            }
        }
        for y in stride(from: CGFloat(80), to: 520, by: 60) { sweep(hosted.window, x: 20...600, y: y) }
        try await pause()
        XCTAssertEqual(server.count(Self.install), 0)

        let both = try buttons(in: hosted.window)
        XCTAssertEqual(both.count, 2, "Cancel and Install Hook")
        try await press(try XCTUnwrap(both.first))
        XCTAssertEqual(server.count(Self.install), 0)
        try await press(try XCTUnwrap(both.last))
        XCTAssertEqual(server.count(Self.install), 1)
        XCTAssertEqual(model.state, .installed)
        XCTAssertEqual(model.outcome, .installed)
        picture("hook-installed", MacAgentHookSheet(model: model), NSSize(width: 620, height: 520))
    }

    func testAChangedPreviewNeedsAnotherClick() async throws {
        let server = Server([Self.look: (Self.preview("a"), 200), Self.install: (#"{"ok":false,"error":"changed"}"#, 409)])
        let model = try await hookModel(server)
        await model.check()
        guard case .notInstalled(let shown) = model.state else { return XCTFail("no preview") }
        server.set(Self.look, Self.preview("b", lines: 40))
        await model.install(shown)
        XCTAssertEqual(model.outcome, .changedMeanwhile)
        XCTAssertEqual(server.count(Self.install), 1)
        let sheet = MacAgentHookSheet(model: model)
        let hosted = HostedWindow(themed(sheet), size: NSSize(width: 620, height: 520), settleTimeout: 0.5)
        defer { hosted.close() }
        XCTAssertEqual(hosted.host.fittingSize, NSSize(width: 620, height: 520), "a long change scrolls and pushes no button out")
        try await pause()
        XCTAssertEqual(server.count(Self.install), 1, "nothing installs by itself")
        picture("hook-changed", sheet, NSSize(width: 620, height: 520))
    }

    func testLookingAtTheRowsInstallsNothing() async throws {
        let server = Server([Self.look: (Self.preview("a"), 200)])
        let store = try await FileMapFixture.store(server, at: Self.local)
        // The store knows its address after it read the pairing.
        await store.bootstrap()
        let models = MacAgentHooksView.models(for: store)
        XCTAssertEqual(models.map(\.agent), [.claude, .codex])
        let rows = VStack(alignment: .leading, spacing: 12) { MacAgentHooksView(models: models) }.padding(16)
        let hosted = HostedWindow(themed(rows), size: NSSize(width: 460, height: 200), settleTimeout: 0.5)
        defer { hosted.close() }
        for _ in 0..<50 where models.contains(where: { $0.state == .checking }) { try await Task.sleep(for: .milliseconds(20)) }
        guard case .notInstalled = models[0].state else { return XCTFail("\(models[0].state)") }
        XCTAssertEqual(models[1].state, .serverTooOld)
        XCTAssertEqual(server.count(Self.install), 0)
        picture("hook-rows", rows, NSSize(width: 460, height: 200))
        await store.unpair()

        let remote = try await FileMapFixture.store(server)
        await remote.bootstrap()
        XCTAssertTrue(MacAgentHooksView.models(for: remote).isEmpty, "another Mac's agents are not this Mac's to change")
        await remote.unpair()
    }

    // MARK: - Herdr

    func testTheHerdrSectionShowsWhatItsStateNeeds() async throws {
        let health = "GET /api/health"
        func answer(_ herdr: String) -> String { #"{"ok":true,"service":"desk-v2","portKind":"local","backendMode":"embedded","embeddedHerdr":\#(herdr)}"# }
        let server = Server([
            health: (#"{"ok":true,"service":"desk-v2","portKind":"local"}"#, 200),
            "GET /api/settings/backend": (#"{"settings":{"detectionRuleUpdates":true}}"#, 200),
            "POST /api/system/refresh": (#"{"ok":true,"herdrOnline":false}"#, 200),
        ])
        let store = try await FileMapFixture.store(server, at: Self.local)
        let model = HerdrSettingsModel(api: store.api)
        func height() -> CGFloat {
            let host = NSHostingView(rootView: themed(VStack(alignment: .leading) { MacHerdrSection(model: model) }.frame(width: 460)))
            return host.fittingSize.height
        }
        await model.load()
        XCTAssertEqual(height(), 0, "a Herdr of the person's own has no section")

        let form = Form { MacHerdrSection(model: model) }.formStyle(.grouped)
        let size = NSSize(width: 520, height: 400)
        var heights: [String: CGFloat] = [:]
        for (name, herdr) in [
            ("running", #"{"state":"running","version":"0.9.5"}"#),
            ("update", #"{"state":"running","version":"0.9.5","bundledVersion":"0.9.6","restartNeeded":true}"#),
            ("failed", #"{"state":"failed","version":"0.9.5","restarts":5,"error":"exit 1"}"#),
        ] {
            server.set(health, answer(herdr))
            await model.load()
            heights[name] = height()
            picture("herdr-\(name)", form, size)
        }
        let running = try XCTUnwrap(heights["running"])
        XCTAssertGreaterThan(running, 60)
        XCTAssertGreaterThan(try XCTUnwrap(heights["update"]), running + 25)
        XCTAssertGreaterThan(try XCTUnwrap(heights["failed"]), running + 40)

        // It failed: the one button asks the server to try again.
        let row = VStack(alignment: .leading) { MacHerdrSection(model: model) }.frame(width: 460, height: 300, alignment: .top)
        let hosted = HostedWindow(themed(row), size: NSSize(width: 460, height: 300), settleTimeout: 0.5)
        defer { hosted.close() }
        XCTAssertEqual(server.count("POST /api/system/refresh"), 0)
        try await press(try XCTUnwrap(try buttons(in: hosted.window).first))
        XCTAssertEqual(server.count("POST /api/system/refresh"), 1)
    }

    // MARK: - Terminal size

    func testTheSizeNoticeFitsNarrowAndWideViewsAndItsButtonWorks() async throws {
        let model = TerminalSizeModel()
        let requests = Requests()
        model.start { await requests.add($0) }
        defer { model.stop() }
        func height(_ width: CGFloat) -> CGFloat {
            NSHostingView(rootView: themed(TerminalSizeNotice(model: model).frame(width: width))).fittingSize.height
        }
        for status in [TerminalSizeStatus.watching, .controlling] {
            model.received(status)
            XCTAssertEqual(height(400), 0, "\(status) needs no words")
        }
        for status in [TerminalSizeStatus.waiting, .takenOver, .heldElsewhere, .notAllowed] {
            model.received(status)
            XCTAssertGreaterThan(height(1200), 20, "\(status)")
            XCTAssertGreaterThan(height(320), height(1200) + 10, "\(status): the words wrap and are not cut")
            picture("size-\(status)", VStack(spacing: 0) {
                HStack { Spacer(); TerminalSizeButton(model: model) }.padding(6)
                TerminalSizeNotice(model: model)
                Spacer(minLength: 0)
            }, NSSize(width: 420, height: 110))
        }

        model.received(.takenOver)
        let size = NSSize(width: 320, height: height(320))
        let hosted = HostedWindow(themed(TerminalSizeNotice(model: model).frame(width: 320)), size: size, settleTimeout: 0.3)
        defer { hosted.close() }
        sweep(hosted.window, x: 200...315, y: size.height / 2)
        try await pause()
        let sent = await requests.all
        XCTAssertFalse(sent.isEmpty)
        XCTAssertTrue(sent.allSatisfy { $0 == .switchOn(takeover: true) })
    }

    private actor Requests {
        private(set) var all: [TerminalSizeRequest] = []
        func add(_ request: TerminalSizeRequest) { all.append(request) }
    }
}
