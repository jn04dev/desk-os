@testable import DeskCore
import SwiftUI
import XCTest
#if os(macOS)
import AppKit
@testable import MacNativeViews
#else
@testable import IOSNativeViews
import UIKit
#endif

/// What stands around a plain terminal (JND-218, under the JND-135 reflow gate): the line that says why the person
/// cannot type, the choice in New Space, and the setting. This file is in both harness packages, through a symlink.
@MainActor
final class PlainTerminalViewTests: XCTestCase {
    private nonisolated static let size = CGSize(width: 250, height: 500)

    @MainActor @Observable
    fileprivate final class Stage {
        var mode = SpaceMode.agent
        @ObservationIgnored var frames: [String: CGRect] = [:]
    }

    private struct Marked: ViewModifier {
        let name: String
        let stage: Stage
        func body(content: Content) -> some View {
            content.onGeometryChange(for: CGRect.self) { $0.frame(in: .named("stage")) } action: { stage.frames[name] = $0 }
        }
    }

    private struct Channel: TerminalInputChannel {
        func deliver(text: String?, keys: [TerminalAllowedKey]) -> TerminalInputReply { .accepted }
        func unlockInput() {}
    }

    /// Only the setting.
    private final class Server: HTTPTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var gate: Bool?
        init(gate: Bool?) { self.gate = gate }
        func set(gate: Bool?) { lock.withLock { self.gate = gate } }

        func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let gate = lock.withLock { self.gate }.map { #","requireBiometricForRemoteShell":\#($0)"# } ?? ""
            let status = request.httpMethod == "PATCH" ? 500 : 200
            return (Data(#"{"ok":true\#(gate)}"#.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }

        func download(for request: URLRequest, to destinationURL: URL, progress: (@Sendable (Double) -> Void)?) async throws -> (Data?, HTTPURLResponse) {
            throw URLError(.unsupportedURL)
        }
    }

    /// Hosts `content`, and gives `body` a function that waits until its frames are at rest.
    private func host(_ stage: Stage, @ViewBuilder content: () -> some View, body: (_ settle: () -> Void) throws -> Void) rethrows {
        let root = VStack(alignment: .leading, spacing: 0, content: content)
            .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
            .coordinateSpace(.named("stage"))
        #if os(macOS)
        MacHarness.bootstrap()
        let view = NSHostingView(rootView: root)
        let window = HarnessWindow(contentRect: CGRect(origin: .zero, size: Self.size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.orderFrontRegardless()
        defer { window.close() }
        let layout = { view.layoutSubtreeIfNeeded() }
        #else
        let window = UIWindow(frame: CGRect(origin: .zero, size: Self.size))
        window.rootViewController = UIHostingController(rootView: root.ignoresSafeArea())
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        let layout = { window.layoutIfNeeded() }
        #endif
        try body {
            var previous: [String: CGRect] = [:], calm = 0
            for _ in 0..<100 where calm < 4 {
                RunLoop.main.run(until: Date().addingTimeInterval(0.03))
                layout()
                calm = stage.frames == previous ? calm + 1 : 0
                previous = stage.frames
            }
            XCTAssertEqual(calm, 4, "the view must come to rest")
        }
    }

    /// Runs async work to its end from a test that owns the run loop.
    private func run<T: Sendable>(_ work: @escaping @MainActor () async throws -> T) throws -> T {
        var result: Result<T, any Error>?
        Task { @MainActor in
            do { result = .success(try await work()) } catch { result = .failure(error) }
        }
        let end = Date().addingTimeInterval(20)
        while result == nil, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return try XCTUnwrap(result, "the work never ended").get()
    }

    // MARK: - The line above the terminal

    func testTheNoticeTakesItsPlaceAboveTheTerminalAndGivesItBack() throws {
        let store = try run { try await FileMapFixture.store(Server(gate: true)) }
        let gate = store.shellGate, input = TerminalInputModel(problemTime: .seconds(60)), channel = Channel(), stage = Stage()
        try run { await gate.refresh() }
        func show(_ kind: TerminalPaneKind) { input.start(channel: channel, gate: gate, remoteKind: { kind }) }
        show(.agent)

        host(stage) {
            TerminalNotices(input: input, size: TerminalSizeModel()).modifier(Marked(name: "notice", stage: stage))
            Color.clear.modifier(Marked(name: "terminal", stage: stage))
        } body: { settle in
            /// Nothing to say, and the terminal has everything.
            @MainActor func checkAlone(_ what: String) {
                settle()
                XCTAssertEqual(stage.frames["notice"]?.height ?? 0, 0, what)
                XCTAssertEqual(stage.frames["terminal"] ?? .zero, CGRect(origin: .zero, size: Self.size), what)
            }
            checkAlone("an agent")

            /// The two share the height, and neither is wider than the window.
            @MainActor func checkStacked(_ what: String) {
                settle()
                let notice = stage.frames["notice"] ?? .zero, terminal = stage.frames["terminal"] ?? .zero
                XCTAssertGreaterThan(notice.height, 20, what)
                XCTAssertLessThan(notice.height, Self.size.height / 2, "\(what): the terminal stays usable")
                XCTAssertEqual(notice.minY, 0, accuracy: 0.5, what)
                XCTAssertEqual(terminal.minY, notice.maxY, accuracy: 0.5, "\(what): nothing is covered")
                XCTAssertEqual(terminal.maxY, Self.size.height, accuracy: 0.5, what)
                XCTAssertEqual(notice.width, Self.size.width, accuracy: 0.5, what)
                XCTAssertEqual(terminal.width, Self.size.width, accuracy: 0.5, what)
            }
            for (now, text) in [
                (TerminalPaneKind.deskServer, PlainTerminalCopy.readOnlyDesk), (.retired, PlainTerminalCopy.readOnlyRetired),
                (.plainShell, RemoteShellCopy.needsPairing),
            ] {
                show(now)
                XCTAssertEqual(input.notice?.text, text)
                checkStacked("\(now)")
                show(.agent)
                checkAlone("after \(now)")
            }
        }
        input.stop()
    }

    // MARK: - New Space

    func testTheChoiceStaysInPlaceWhenItsExplanationComes() {
        let stage = Stage()
        struct Sheet: View {
            @Bindable var stage: Stage
            var body: some View {
                SpaceModePicker(mode: $stage.mode).modifier(Marked(name: stage.mode.rawValue, stage: stage))
                Color.clear.frame(height: 40).modifier(Marked(name: "below", stage: stage))
            }
        }
        host(stage) { Sheet(stage: stage) } body: { settle in
            settle()
            let below = stage.frames["below"] ?? .zero
            stage.mode = .shell
            settle()
            XCTAssertGreaterThan(stage.frames["below"]?.minY ?? 0, below.minY + 20, "the explanation pushes the fields down")
            XCTAssertLessThanOrEqual(stage.frames.values.map(\.maxX).max() ?? .infinity, Self.size.width + 0.5)
            stage.mode = .agent
            settle()
            XCTAssertEqual(stage.frames["below"] ?? .zero, below, "and they come back")
        }
    }

    // MARK: - The setting

    func testTheSettingShowsOnceTheServerHasItAndMakesRoomForAProblem() throws {
        let server = Server(gate: nil), stage = Stage()
        let store = try run { try await FileMapFixture.store(server) }
        try host(stage) {
            RemoteShellGateSection(store: store).modifier(Marked(name: "setting", stage: stage))
        } body: { settle in
            try run { await store.shellGate.refresh() }
            settle()
            XCTAssertEqual(stage.frames["setting"]?.height ?? 0, 0, "an older server does not have it")

            server.set(gate: false)
            try run { await store.shellGate.refresh() }
            settle()
            let quiet = try XCTUnwrap(stage.frames["setting"])
            XCTAssertGreaterThan(quiet.height, 40)
            XCTAssertLessThanOrEqual(quiet.maxX, Self.size.width + 0.5)

            try run { await store.shellGate.set(true) }
            settle()
            XCTAssertEqual(store.shellGate.isOn, false, "the server did not take it")
            XCTAssertEqual(store.shellGate.problem, RemoteShellCopy.notSaved)
            XCTAssertGreaterThan(stage.frames["setting"]?.height ?? 0, quiet.height + 10)
            XCTAssertEqual(stage.frames["setting"]?.width ?? 0, quiet.width, accuracy: 0.5)
        }
    }
}
