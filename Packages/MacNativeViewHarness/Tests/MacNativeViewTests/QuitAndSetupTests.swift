import AppKit
import DeskCore
@testable import MacNativeViews
import SwiftUI
import XCTest

/// The quit dialogs and the setup check as the app shows them (JND-203).
@MainActor
final class QuitAndSetupTests: XCTestCase {
    private struct Probe: MacSetupProbing {
        var programs: Set<String> = []
        func installedPrograms(_ names: [String]) async -> Set<String> { programs.intersection(names) }
        func hasServerFolder() async -> Bool { false }
    }

    func testTheReminderHasTheCheckboxAndQuitsByDefault() {
        MacHarness.bootstrap()
        let alert = MacQuitController.reminderAlert()
        XCTAssertEqual(alert.buttons.map(\.title), ["Quit Desk", "Cancel"])
        XCTAssertTrue(alert.showsSuppressionButton)
        XCTAssertEqual(alert.suppressionButton?.title, "Don't remind me again")
        XCTAssertEqual(alert.suppressionButton?.state, .off)
        XCTAssertTrue(alert.informativeText.contains("Quit and Stop All Agents"))
        XCTAssertFalse(alert.informativeText.contains("Desk Server"))
        XCTAssertEqual(MacQuitController.reminderAlert(hasOwnServer: true).informativeText, QuitCopy.Reminder.bodyBuiltInServer)
    }

    func testReturnNeverStopsTheAgents() {
        MacHarness.bootstrap()
        let alert = MacQuitController.stopAlert(hub: "office-mini")
        XCTAssertEqual(alert.buttons.map(\.title), ["Quit and Stop All Agents", "Cancel"])
        XCTAssertTrue(alert.buttons[0].hasDestructiveAction)
        XCTAssertEqual(alert.buttons[0].keyEquivalent, "")
        XCTAssertTrue(alert.informativeText.contains("office-mini"))
        let own = MacQuitController.stopAlert(hub: nil, stopsServer: true)
        XCTAssertEqual(own.informativeText, QuitCopy.Stop.body(hub: nil, stopsServer: true))
        XCTAssertEqual(own.buttons[0].keyEquivalent, "")
    }

    func testAFailureOffersToStayFirst() throws {
        MacHarness.bootstrap()
        let failure = try XCTUnwrap(QuitCopy.StopFailure(.serverTooOld))
        let alert = MacQuitController.failureAlert(failure)
        XCTAssertEqual(alert.buttons.map(\.title), ["Stay in Desk", "Quit Desk Only"])
        XCTAssertEqual(alert.messageText, failure.title)
    }

    func testAnUnpairedDeskQuitsWithoutADialog() async throws {
        let store = try await FileMapFixture.store(FileMapServer())
        await store.unpair()
        // Only made, never asked: an unpaired Desk does not look for a server here.
        let backend = EmbeddedBackendManager(system: MacBackendSystem.current())
        let controller = MacQuitController(store: store, updater: MacUpdateManager(store: store), backend: backend)
        XCTAssertEqual(controller.shouldTerminate(), .terminateNow)
    }

    func testTheCheckShowsItsStepsAtFullHeight() async throws {
        MacHarness.bootstrap()
        let store = try await FileMapFixture.store(FileMapServer())
        await store.unpair()
        func height(_ host: MacCPUArchitecture, programs: Set<String> = []) async -> CGFloat {
            let checker = MacSetupChecker(store: store, probe: Probe(programs: programs), host: host)
            let empty = Self.height(MacSetupCheckView(checker: checker))
            await checker.check()
            let full = Self.height(MacSetupCheckView(checker: checker))
            XCTAssertGreaterThan(full, empty + 40)
            // For a look at the result: SETUP_PICTURES=<folder> writes the cards as PNG files.
            if let folder = ProcessInfo.processInfo.environment["SETUP_PICTURES"] {
                for palette in [DeskPalette.warmLight, .studioDark] {
                    let name = "\(folder)/setup-\(host.rawValue)-\(programs.count)-\(palette.isDark ? "dark" : "light").png"
                    try? Self.picture(MacSetupCheckView(checker: checker), palette, height: full)?.write(to: URL(fileURLWithPath: name))
                }
            }
            return full
        }
        let missing = await height(.arm64)
        let installed = await height(.arm64, programs: ["herdr", "claude"])
        let intel = await height(.x86_64)
        XCTAssertGreaterThan(missing, installed + 150, "each missing part shows its steps and commands")
        XCTAssertGreaterThan(missing, intel)
    }

    private static func height(_ view: some View) -> CGFloat {
        let host = NSHostingView(rootView: view.environment(\.deskPalette, .warmLight).frame(width: 500))
        return host.fittingSize.height
    }

    private static func picture(_ view: some View, _ palette: DeskPalette, height: CGFloat) -> Data? {
        let host = NSHostingView(rootView: view
            .environment(\.deskPalette, palette)
            .environment(\.colorScheme, palette.isDark ? .dark : .light)
            .frame(width: 500))
        host.frame = CGRect(x: 0, y: 0, width: 500, height: height)
        host.layoutSubtreeIfNeeded()
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return bitmap.representation(using: .png, properties: [:])
    }

    /// The real search on this machine: it ends in time and finds a program that every Mac has.
    func testTheProbeFindsProgramsThroughTheShell() async throws {
        let found = await MacSetupProbe().installedPrograms(["ls", "no-such-program-here"])
        XCTAssertEqual(found, ["ls"])
    }
}
