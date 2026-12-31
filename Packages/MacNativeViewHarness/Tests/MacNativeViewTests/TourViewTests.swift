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

/// The real spotlight and card of the guided tour (JND-220) over a small stand-in for the workspace. One file for
/// both harnesses: the iOS one links to it.
@MainActor
final class TourViewTests: XCTestCase {
    #if os(macOS)
    private static let platform = TourPlatform.mac
    #else
    private static let platform = TourPlatform.phone
    #endif

    /// What the stand-in workspace shows, and what was done to it.
    @MainActor @Observable
    final class Desk {
        var isSidebarOpen = true
        var settingsClicks = 0
        var newSpaceClicks = 0
    }

    /// A sidebar with two marked controls inside it, as in `MacWorkspaceView`: marks inside a mark must survive.
    private struct Workspace: View {
        let desk: Desk

        var body: some View {
            HStack(spacing: 0) {
                VStack {
                    Button { desk.newSpaceClicks += 1 } label: { Color.gray.frame(width: 40, height: 24) }
                        .buttonStyle(.plain)
                        .tourRegion(.newSpace, isVisible: desk.isSidebarOpen)
                    Spacer()
                    Button { desk.settingsClicks += 1 } label: { Color.gray.frame(width: 40, height: 24) }
                        .buttonStyle(.plain)
                        .tourRegion(.settings, isVisible: desk.isSidebarOpen)
                }
                .padding(20)
                .frame(width: 200)
                .frame(maxHeight: .infinity)
                .tourRegion(.spaces, isVisible: desk.isSidebarOpen)
                Color.clear
            }
        }
    }

    private func tour(at id: TourStop.ID = .spaces) throws -> TourState {
        let suite = "desk.tests.tour-view.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        let tour = TourState(stops: TourContent.stops(for: Self.platform), store: OnboardingStore(defaults: defaults, domain: suite))
        tour.open()
        while tour.stop.id != id, !tour.isLast { tour.stepForward() }
        return tour
    }

    func testEverySymbolExists() {
        for stop in TourContent.stops(for: Self.platform) {
            #if os(macOS)
            XCTAssertNotNil(NSImage(systemSymbolName: stop.symbolName, accessibilityDescription: nil), stop.symbolName)
            #else
            XCTAssertNotNil(UIImage(systemName: stop.symbolName), stop.symbolName)
            #endif
        }
    }

    #if os(macOS)
    private static let size = CGSize(width: 900, height: 600)

    func testReturnAndTheArrowsMoveAndEscEndsTheTour() async throws {
        let tour = try tour()
        let hosted = try await window(tour)
        defer { hosted.close() }
        press(36, "\r", in: hosted)
        XCTAssertEqual(tour.index, 1)
        press(124, "\u{F703}", [.numericPad, .function], in: hosted)
        XCTAssertEqual(tour.index, 2)
        press(123, "\u{F702}", [.numericPad, .function], in: hosted)
        XCTAssertEqual(tour.index, 1)
        press(53, "\u{1B}", in: hosted)
        XCTAssertFalse(tour.isPresented)
        tour.open()
        settle(hosted)
        XCTAssertEqual(tour.index, 1, "it goes on where it was ended")
    }

    func testAQuickJumpOverTheWorkspaceKeepsItsKeys() async throws {
        let tour = try tour()
        let hosted = try await window(tour, isCovered: true)
        defer { hosted.close() }
        press(36, "\r", in: hosted)
        press(53, "\u{1B}", in: hosted)
        XCTAssertTrue(tour.isPresented)
        XCTAssertEqual(tour.index, 0)
    }

    /// The dimmed layer is drawn everywhere but over the control, at every stop that has one here.
    func testTheSpotlightLeavesTheControlBright() async throws {
        for (id, control) in [(TourStop.ID.newSpace, CGPoint(x: 100, y: 32)), (.settings, CGPoint(x: 100, y: 568))] {
            let hosted = try await window(try tour(at: id), palette: .warmLight)
            defer { hosted.close() }
            let bitmap = try picture(hosted)
            let lit = try brightness(bitmap, at: control)
            let dimmed = try brightness(bitmap, at: CGPoint(x: 600, y: 300)) // clear of the card
            XCTAssertGreaterThan(lit, 0.45, "\(id)")
            XCTAssertLessThan(dimmed, 0.62, "\(id)")
        }
    }

    func testAHiddenControlGetsNoSpotlight() async throws {
        let desk = Desk()
        desk.isSidebarOpen = false
        let hosted = try await window(try tour(at: .settings), desk: desk, palette: .warmLight)
        defer { hosted.close() }
        XCTAssertLessThan(try brightness(picture(hosted), at: CGPoint(x: 100, y: 568)), 0.4, "dimmed like the rest")
    }

    func testTheClosedTourLeavesNothingBehind() async throws {
        let tour = try tour()
        let hosted = try await window(tour, palette: .warmLight)
        defer { hosted.close() }
        XCTAssertLessThan(try brightness(picture(hosted), at: CGPoint(x: 600, y: 580)), 0.62)
        tour.end()
        for _ in 0..<10 { settle(hosted) }
        XCTAssertGreaterThan(try brightness(picture(hosted), at: CGPoint(x: 600, y: 580)), 0.9)
    }

    /// The setup's pages in both themes. TOUR_PICTURES=<folder> also writes them as PNG files.
    func testTheSetupDrawsEveryPage() async throws {
        struct Setup: MacSetupProbing {
            func installedPrograms(_ names: [String]) async -> Set<String> { ["herdr", "claude", "codex"] }
            func hasServerFolder() async -> Bool { false }
        }
        struct SignIn: AgentSignInProbing {
            func signIn(of agent: AgentCLI) async -> AgentSignIn {
                switch agent {
                case .claude: .signedIn
                case .codex: .signedOut
                case .antigravity: .notInstalled
                }
            }
        }
        /// A new Mac: nothing answers yet.
        struct NoServer: HTTPTransport {
            func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) { throw DeskAPIError.network("refused") }
        }
        MacHarness.bootstrap()
        let store = try await FileMapFixture.store(NoServer())
        await store.unpair()
        let checker = MacSetupChecker(store: store, probe: Setup(), host: .arm64, hasBuiltInServer: { true })
        let agents = AgentSignInChecker(probe: SignIn())
        await checker.check()
        await agents.check()
        XCTAssertEqual(checker.report?.canConnectHere, true)
        for palette in [DeskPalette.warmLight, .studioDark] {
            for page in SetupWizardState.Page.allCases {
                let suite = "desk.tests.setup-view.\(UUID().uuidString)"
                let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
                defer { UserDefaults().removePersistentDomain(forName: suite) }
                let onboarding = OnboardingStore(defaults: defaults, domain: suite)
                let wizard = SetupWizardState(
                    store: onboarding, tour: TourState(stops: TourContent.stops(for: .mac), store: onboarding)
                )
                wizard.open()
                while wizard.page != page { wizard.next() }
                let view = MacSetupWizardView(
                    wizard: wizard, store: store, checker: checker, agents: agents,
                    // Only made, never asked: nothing here clicks Start and connect.
                    backend: EmbeddedBackendManager(system: MacBackendSystem.current())
                )
                .environment(\.deskPalette, palette)
                .environment(\.colorScheme, palette.isDark ? .dark : .light)
                let hosted = HostedWindow(view, size: MacSetupWizardView.size, settleTimeout: 0)
                defer { hosted.close() }
                settle(hosted)
                XCTAssertTrue(onboarding.setup.wasShown, "it never opens by itself again")
                try write(picture(hosted), "setup-\(page)-\(palette.isDark ? "dark" : "light")")
            }
        }
    }

    // MARK: - Helpers

    private func window(
        _ tour: TourState, desk: Desk = Desk(), palette: DeskPalette = .warmLight, isCovered: Bool = false
    ) async throws -> HostedWindow<some View> {
        let store = try await FileMapFixture.store(FileMapServer())
        let root = Workspace(desk: desk)
            .background(palette.canvas)
            .modifier(TourHost(store: store, tour: tour, isCovered: isCovered, reveal: { _ in desk.isSidebarOpen = true }))
            .environment(\.deskPalette, palette)
            .environment(\.colorScheme, palette.isDark ? .dark : .light)
        let hosted = HostedWindow(root, size: Self.size, settleTimeout: 0)
        settle(hosted)
        return hosted
    }

    private func settle(_ hosted: HostedWindow<some View>) {
        for _ in 0..<12 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            hosted.host.layoutSubtreeIfNeeded()
        }
    }

    private func press(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = [], in hosted: HostedWindow<some View>) {
        guard let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: hosted.window.windowNumber, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
        ) else { return XCTFail("no key event") }
        // As the application does: first the shortcuts, then whatever has the focus.
        if !hosted.window.performKeyEquivalent(with: event) { hosted.window.sendEvent(event) }
        settle(hosted)
    }

    private func picture(_ hosted: HostedWindow<some View>) throws -> NSBitmapImageRep {
        let bitmap = try XCTUnwrap(hosted.host.bitmapImageRepForCachingDisplay(in: hosted.host.bounds))
        hosted.host.cacheDisplay(in: hosted.host.bounds, to: bitmap)
        return bitmap
    }

    /// 0 is black. The point is in window points from the top left, as the pixels are.
    private func brightness(_ bitmap: NSBitmapImageRep, at point: CGPoint) throws -> CGFloat {
        let scale = CGFloat(bitmap.pixelsWide) / bitmap.size.width
        let color = try XCTUnwrap(bitmap.colorAt(x: Int(point.x * scale), y: Int(point.y * scale))?.usingColorSpace(.deviceRGB))
        return (color.redComponent + color.greenComponent + color.blueComponent) / 3
    }

    private func write(_ bitmap: NSBitmapImageRep, _ name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["TOUR_PICTURES"] else { return }
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: "\(folder)/\(name).png"))
    }
    #else
    /// Small and large iPhone: the card with its tips closed is never wider or taller than the screen.
    func testEveryCardFitsAnIPhone() throws {
        for size in [CGSize(width: 320, height: 568), CGSize(width: 430, height: 932)] {
            for stop in TourContent.stops(for: .phone) {
                let card = TourCard(tour: try tour(at: stop.id), isHidden: false, reveal: nil, maxHeight: size.height - 24)
                    .environment(\.deskPalette, .warmLight)
                    .frame(width: size.width - 24)
                let fitting = UIHostingController(rootView: card).sizeThatFits(in: CGSize(width: size.width - 24, height: 5000))
                XCTAssertLessThanOrEqual(fitting.width, size.width - 23.5, "\(stop.id)")
                XCTAssertGreaterThan(fitting.height, 120, "\(stop.id)")
                XCTAssertLessThanOrEqual(fitting.height, size.height - 60, "\(stop.id)")
            }
        }
    }

    /// The dimmed layer goes to the edges of the screen, but the card stays clear of the notch and the home indicator.
    func testTheCardKeepsToTheSafeArea() throws {
        let size = CGSize(width: 393, height: 852)
        nonisolated(unsafe) var made: DeskStore?
        Task { @MainActor in made = try? await FileMapFixture.store(FileMapServer()) }
        for _ in 0..<100 where made == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
        let store = try XCTUnwrap(made)
        // About a place in the menu, so the card stands alone at the bottom.
        let root = Color.white.ignoresSafeArea()
            .modifier(TourHost(store: store, tour: try tour(at: .stats)))
            .environment(\.deskPalette, .warmLight)
        let controller = UIHostingController(rootView: root)
        controller.additionalSafeAreaInsets = UIEdgeInsets(top: 59, left: 0, bottom: 34, right: 0)
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.rootViewController = controller
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        for _ in 0..<30 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            controller.view.setNeedsLayout()
            window.layoutIfNeeded()
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { window.layer.render(in: $0.cgContext) }
        // Down the left part of the card, where there is no button: white is the card, grey is dimmed.
        let bottom = size.height - controller.view.safeAreaInsets.bottom - TourMetrics.margin
        XCTAssertGreaterThanOrEqual(controller.view.safeAreaInsets.bottom, 34)
        XCTAssertGreaterThan(try brightness(image, at: CGPoint(x: 20, y: bottom - 30)), 0.9, "the card stands low")
        XCTAssertLessThan(try brightness(image, at: CGPoint(x: 20, y: bottom + 4)), 0.7, "and not under the home indicator")
        XCTAssertLessThan(try brightness(image, at: CGPoint(x: 200, y: 4)), 0.7, "dimmed to the top edge")
        XCTAssertLessThan(try brightness(image, at: CGPoint(x: 200, y: size.height - 4)), 0.7, "and to the bottom edge")
    }

    private func brightness(_ image: UIImage, at point: CGPoint) throws -> CGFloat {
        let pixel = try XCTUnwrap(image.cgImage?.cropping(to: CGRect(x: point.x.rounded(), y: point.y.rounded(), width: 1, height: 1)))
        var bytes = [UInt8](repeating: 0, count: 4)
        let context = try XCTUnwrap(CGContext(
            data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return CGFloat(Int(bytes[0]) + Int(bytes[1]) + Int(bytes[2])) / 765
    }
    #endif
}
