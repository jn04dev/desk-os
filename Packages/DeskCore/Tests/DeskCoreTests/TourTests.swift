@testable import DeskCore
import CoreGraphics
import Foundation
import Testing

/// Defaults of their own for one test, removed with it.
@MainActor
final class OnboardingFixture {
    let suite = "desk.tests.onboarding.\(UUID().uuidString)"
    let defaults: UserDefaults

    init() {
        defaults = UserDefaults(suiteName: suite)!
    }

    deinit {
        UserDefaults().removePersistentDomain(forName: suite)
    }

    /// As after a restart of the app: read again from the defaults.
    func store() -> OnboardingStore {
        OnboardingStore(defaults: defaults, domain: suite)
    }

    func tour(_ platform: TourPlatform = .mac) -> TourState {
        TourState(stops: TourContent.stops(for: platform), store: store())
    }

    /// The Mac's tour, open at one stop.
    func tour(at id: TourStop.ID) -> TourState {
        let tour = tour()
        tour.restart()
        while tour.stop.id != id, !tour.isLast { tour.stepForward() }
        return tour
    }
}

/// The words of the guided tour (JND-220). They are Fable's; these are the limits of the card they stand in.
@Suite("Guided tour content (JND-220)")
struct TourContentTests {
    @Test("The stops and their order")
    func order() {
        #expect(TourContent.stops(for: .mac).map(\.id) == TourStop.ID.allCases)
        #expect(TourContent.stops(for: .phone).map(\.id) == [.spaces, .feed, .voice, .agenda, .stats, .roadmap, .fileMap, .settings, .finish])
    }

    @Test("Every hands-on action has one stop on the Mac, and the iPhone has none")
    func tasks() {
        #expect(TourContent.stops(for: .mac).compactMap(\.task?.action) == [
            .resizedSidebar, .openedNewSpace, .openedStats, .openedFileMap, .changedAppearance, .openedSettings,
        ])
        #expect(TourContent.stops(for: .phone).allSatisfy { $0.task == nil })
    }

    @Test("Every stop but the closing card is about a real control", arguments: TourPlatform.allCases)
    func regions(platform: TourPlatform) {
        let stops = TourContent.stops(for: platform)
        #expect(stops.last?.region == nil)
        let regions = stops.dropLast().compactMap(\.region)
        #expect(regions.count == stops.count - 1)
        #expect(Set(regions).count == regions.count)
    }

    @Test("Texts fit the card and use plain characters", arguments: TourPlatform.allCases)
    func limits(platform: TourPlatform) {
        for stop in TourContent.stops(for: platform) {
            #expect(stop.title.count <= 34, "\(stop.title)")
            #expect(stop.body.count <= 170, "\(stop.body)")
            #expect((stop.task?.prompt.count ?? 0) <= 100, "\(stop.id)")
            #expect((stop.task?.done.count ?? 0) <= 80, "\(stop.id)")
            #expect(stop.tips.count <= 4 && Set(stop.tips.map(\.lead)).count == stop.tips.count, "\(stop.id)")
            for tip in stop.tips {
                #expect(tip.lead.count <= 26, "\(tip.lead)")
                #expect(tip.text.count <= 135, "\(tip.text)")
            }
            for text in Self.words(of: stop) { Self.expectPlain(text) }
        }
    }

    @Test("The words around the tour and of the setup are plain too")
    func chrome() {
        let words = [
            TourCopy.helpButton, TourCopy.skipStep, TourCopy.endTour, TourCopy.next, TourCopy.back, TourCopy.done,
            TourCopy.startOver, TourCopy.moreTips, TourCopy.fewerTips, TourCopy.showIt, TourCopy.hiddenNote,
            TourCopy.settingsTour, TourCopy.settingsTourNote, TourCopy.runSetup, TourCopy.runSetupNote, TourCopy.menuItem,
            TourCopy.progress(2, of: 11),
            SetupCopy.later, SetupCopy.skipStep, SetupCopy.next, SetupCopy.back, SetupCopy.checkAgain, SetupCopy.progress(1, of: 3),
            SetupCopy.System.title, SetupCopy.System.intro, SetupCopy.System.introRemote, SetupCopy.System.connectNote,
            SetupCopy.System.connect, SetupCopy.System.connecting, SetupCopy.System.connected, SetupCopy.System.otherMac,
            SetupCopy.System.otherMacNote, SetupCopy.System.ready,
            SetupCopy.Agents.title, SetupCopy.Agents.intro, SetupCopy.Agents.privacy, SetupCopy.Agents.checking,
            SetupCopy.Agents.notInstalled, SetupCopy.Agents.signedIn, SetupCopy.Agents.signedOut, SetupCopy.Agents.unknown,
            SetupCopy.Agents.installStep, SetupCopy.Agents.signInStep, SetupCopy.Agents.allReady,
            SetupCopy.Agents.remoteNote("mini"), SetupCopy.Agents.remoteNote(nil),
            SetupCopy.How.title, SetupCopy.How.intro, SetupCopy.How.startTour, SetupCopy.How.notConnected,
        ] + SetupCopy.How.points.flatMap { [$0.lead, $0.text] }
        for text in words { Self.expectPlain(text) }
        #expect(TourCopy.skipStep == "Skip this step" && TourCopy.endTour == "End tour")
        #expect(TourCopy.progress(2, of: 11) == "Step 2 of 11")
        #expect(SetupCopy.Agents.remoteNote("mini").contains("mini"))
        #expect(SetupCopy.How.points.count == 3)
    }

    @Test("The iPhone tour names nothing that only the Mac has")
    func phoneHasNoMacControls() {
        let phone = TourContent.stops(for: .phone).flatMap(Self.words(of:)).joined(separator: "\n")
        for word in ["\u{2318}", "\u{2325}", "\u{21E7}", "sidebar", "Drop files", "right-click", "click "] {
            #expect(!phone.localizedCaseInsensitiveContains(word), "\(word)")
        }
    }

    /// Names that the tour tells people to look for, each with the file that shows it.
    @Test("Named controls exist in the app under exactly that name", arguments: [
        ("New Group", "DeskShared/SpaceGroupViews.swift"),
        ("Move to Group", "DeskShared/SpaceGroupViews.swift"),
        ("Settle", "DeskShared/SpaceInboxViews.swift"),
        ("Pin", "DeskShared/SpaceInboxViews.swift"),
        ("Auto-Hide Sidebars on File Preview", "DeskMacApp/Views/MacSettingsSheet.swift"),
        ("Create Space", "DeskMacApp/Views/MacSpaceLifecycleSheets.swift"),
        ("Allow", "DeskMacApp/Views/MacPermissionPreview.swift"),
        ("Deny", "DeskMacApp/Views/MacPermissionPreview.swift"),
        ("Review", "DeskMacApp/Views/MacPermissionPreview.swift"),
        ("Allow", "DeskApp/Views/AgendaSheetView.swift"),
        ("Dismiss", "DeskMacApp/Views/MacApprovalsStack.swift"),
        ("Send to Agent", "DeskShared/DecisionThreadView.swift"),
        ("Answer with This", "DeskShared/DecisionThreadView.swift"),
        ("Roll Over Lead", "DeskMacApp/Views/MacWorkspaceView.swift"),
        ("Roll Over Lead", "DeskApp/Views/MainWorkspaceView.swift"),
        ("Fleet", "DeskApp/Views/NavigationShelfView.swift"),
        ("Roadmap", "DeskMacApp/Views/MacWorkspaceView.swift"),
        ("My Work", "DeskMacApp/Views/MacRoadmapView.swift"),
        ("All Linear", "DeskMacApp/Views/MacRoadmapView.swift"),
        ("Open in Linear", "DeskApp/Views/RoadmapView.swift"),
        ("Index", "DeskShared/FileMap/FileMapChrome.swift"),
        ("Search files", "DeskShared/FileMap/FileMapChrome.swift"),
        ("Point At", "DeskShared/PointAtViews.swift"),
        ("Add to Message", "DeskShared/PointAtViews.swift"),
        ("Quiet Standby", "DeskShared/QuietStandbyToggle.swift"),
        ("Keep Agent History", "DeskMacApp/Views/MacAgentMemoryView.swift"),
        ("Keep Agent History", "DeskApp/Views/AgentMemoryView.swift"),
        ("Search History & Storage", "DeskApp/Views/SettingsSheet.swift"),
        ("Full Changelog", "DeskApp/Views/SettingsSheet.swift"),
        ("Full Changelog...", "DeskMacApp/Views/MacSettingsSheet.swift"),
        ("Quick Jump", "DeskMacApp/Views/MacSettingsSheet.swift"),
        ("Settings & Pairing", "DeskApp/Views/NavigationShelfView.swift"),
    ])
    func namesAreReal(name: String, file: String) throws {
        #expect(try MacSourceGuard.strippedSource(file).contains("\"\(name)\""))
    }

    private static func expectPlain(_ text: String) {
        #expect(!text.isEmpty && text == text.trimmingCharacters(in: .whitespacesAndNewlines))
        #expect(!text.contains("\u{2014}") && !text.contains("\u{2013}"), "\(text)")
        #expect(!text.unicodeScalars.contains { $0.properties.isEmojiPresentation }, "\(text)")
    }

    private static func words(of stop: TourStop) -> [String] {
        [stop.title, stop.body] + [stop.task?.prompt, stop.task?.done].compactMap { $0 } + stop.tips.flatMap { [$0.lead, $0.text] }
    }
}

@Suite("Guided tour state (JND-220)")
@MainActor
struct TourStateTests {
    private let fixture = OnboardingFixture()

    // MARK: Trying things

    @Test("Doing what a stop asks for completes it, and the tour waits there", arguments: [
        (TourStop.ID.resize, TourAction.resizedSidebar), (.newSpace, .openedNewSpace), (.stats, .openedStats),
        (.fileMap, .openedFileMap), (.appearance, .changedAppearance), (.settings, .openedSettings),
    ])
    func completes(id: TourStop.ID, action: TourAction) {
        let tour = fixture.tour(at: id)
        #expect(tour.isControlLive && !tour.isTaskDone)
        for other in TourAction.allCases where other != action { tour.record(other) }
        #expect(!tour.isTaskDone, "only its own action counts")
        tour.record(action)
        tour.record(action)
        #expect(tour.isTaskDone)
        #expect(tour.stop.id == id, "the person decides when to go on")
        tour.next()
        #expect(tour.completed == [id])
        #expect(!tour.skipped.contains(id))
    }

    @Test("Nothing counts while the tour is closed")
    func closedRecordsNothing() {
        let tour = fixture.tour(at: .settings)
        tour.end()
        tour.record(.openedSettings)
        #expect(tour.completed.isEmpty)
        let fresh = fixture.tour()
        fresh.record(.resizedSidebar)
        #expect(fresh.completed.isEmpty)
    }

    @Test("Stops that only show something block clicks and are never done or skipped by Next")
    func looking() {
        let tour = fixture.tour(at: .spaces)
        #expect(!tour.isControlLive && !tour.isTaskDone)
        tour.next()
        #expect(tour.skipped.isEmpty)
    }

    // MARK: Moving

    @Test("Every step can be skipped, and the last one closes the tour")
    func skipEveryStep() {
        let tour = fixture.tour()
        tour.open()
        for stop in tour.stops {
            #expect(tour.isPresented && tour.stop == stop)
            tour.skip()
        }
        #expect(!tour.isPresented)
        #expect(tour.completed.isEmpty)
        #expect(tour.skipped == Set(TourStop.ID.allCases))
    }

    @Test("A step skipped earlier can still be done on the way back")
    func skippedThenDone() {
        let tour = fixture.tour(at: .resize)
        tour.skip()
        #expect(tour.skipped.contains(.resize))
        tour.back()
        tour.record(.resizedSidebar)
        #expect(tour.completed == [.resize] && !tour.skipped.contains(.resize))
        tour.skip()
        #expect(tour.completed == [.resize] && !tour.skipped.contains(.resize), "what is done stays done")
    }

    @Test("Back and the arrow keys stop at both ends and never close the tour")
    func ends() {
        let tour = fixture.tour()
        tour.open()
        tour.back()
        #expect(tour.isFirst)
        for _ in 0..<40 { tour.stepForward() }
        #expect(tour.isLast && tour.isPresented)
        tour.next()
        #expect(!tour.isPresented, "Return on the last card is Done")
    }

    @Test("A key pressed while the card fades out changes nothing")
    func closedIsStill() {
        let tour = fixture.tour(at: .newSpace)
        tour.end()
        let index = tour.index
        tour.next()
        tour.back()
        tour.skip()
        tour.stepForward()
        #expect(tour.index == index && !tour.isPresented)
    }

    // MARK: Going on later

    @Test("End tour at any stop, and ? goes on there, also after a restart of the app", arguments: TourStop.ID.allCases)
    func resume(id: TourStop.ID) {
        let tour = fixture.tour(at: id)
        tour.end()
        for later in [tour, fixture.tour()] {
            #expect(!later.isPresented)
            later.open()
            // The first and the last card are no place to go on from.
            let isPlace = id != .spaces && id != .finish
            #expect(later.stop.id == (isPlace ? id : .spaces))
            #expect(later.isResumed == isPlace)
            later.end()
        }
    }

    @Test("Quitting in the middle loses neither the place nor what was done")
    func quitInTheMiddle() {
        let tour = fixture.tour(at: .resize)
        tour.record(.resizedSidebar)
        tour.next()
        tour.skip()
        let after = fixture.tour()
        #expect(!after.isPresented)
        #expect(after.completed == [.resize] && after.skipped.contains(.newSpace))
        after.open()
        #expect(after.stop.id == .feed)
    }

    @Test("Start over is offered until the first move, and clears the progress")
    func startOver() {
        fixture.tour(at: .voice).end()
        let tour = fixture.tour()
        tour.open()
        #expect(tour.isResumed)
        tour.stepForward()
        #expect(!tour.isResumed)
        tour.restart()
        #expect(tour.isFirst && !tour.isResumed && tour.completed.isEmpty && tour.skipped.isEmpty)
        #expect(fixture.store().tour.completed.isEmpty)
    }

    @Test("From Settings it starts at the first stop, once Settings has closed, and once")
    func settings() {
        let tour = fixture.tour(at: .voice)
        tour.end()
        tour.settingsDidClose()
        #expect(!tour.isPresented, "closing Settings alone opens nothing")
        tour.restartAfterSettings()
        #expect(!tour.isPresented)
        tour.settingsDidClose()
        #expect(tour.isPresented && tour.isFirst)
        tour.end()
        tour.settingsDidClose()
        #expect(!tour.isPresented)
    }

    @Test("The Settings task does not restart the tour when Settings closes")
    func settingsTask() {
        let tour = fixture.tour(at: .settings)
        tour.record(.openedSettings)
        tour.settingsDidClose()
        #expect(tour.stop.id == .settings && tour.isTaskDone)
    }

    @Test("Unpairing drops a tour that waits for Settings to close")
    func unpairDropsRestart() {
        let tour = fixture.tour()
        tour.restartAfterSettings()
        tour.end()
        tour.settingsDidClose()
        #expect(!tour.isPresented)
    }

    // MARK: Opening by itself

    @Test("It opens by itself only when awaited, once, and never before pairing or over a call")
    func awaited() {
        let tour = fixture.tour()
        #expect(!tour.openIfAwaited(isPaired: true, isVoiceCallActive: false))
        tour.awaitWorkspace()
        #expect(!tour.openIfAwaited(isPaired: false, isVoiceCallActive: false))
        #expect(!tour.openIfAwaited(isPaired: true, isVoiceCallActive: true))
        let restarted = fixture.tour()
        #expect(restarted.openIfAwaited(isPaired: true, isVoiceCallActive: false))
        #expect(restarted.isPresented && restarted.isFirst)
        restarted.end()
        #expect(!restarted.openIfAwaited(isPaired: true, isVoiceCallActive: false))
        #expect(!fixture.tour().openIfAwaited(isPaired: true, isVoiceCallActive: false), "nor after a restart")
    }

    @Test("Opening it by hand uses up the first time")
    func openedByHand() {
        let tour = fixture.tour()
        tour.awaitWorkspace()
        tour.open()
        tour.end()
        #expect(!tour.openIfAwaited(isPaired: true, isVoiceCallActive: false))
    }

    @Test("On the iPhone somebody new gets the tour with the first workspace")
    func newPhone() {
        let tour = fixture.tour(.phone)
        tour.awaitWorkspaceIfNew(isPaired: false)
        #expect(!tour.openIfAwaited(isPaired: false, isVoiceCallActive: false))
        #expect(tour.openIfAwaited(isPaired: true, isVoiceCallActive: false))
        tour.end()
        // The next launch.
        let next = fixture.tour(.phone)
        next.awaitWorkspaceIfNew(isPaired: true)
        #expect(!next.openIfAwaited(isPaired: true, isVoiceCallActive: false))
    }

    @Test("On an iPhone that updates nothing opens")
    func updatedPhone() {
        let tour = fixture.tour(.phone)
        tour.awaitWorkspaceIfNew(isPaired: true)
        #expect(!tour.openIfAwaited(isPaired: true, isVoiceCallActive: false))
    }

    @Test("A stop that a later version drops is left out of the saved progress")
    func unknownStop() {
        fixture.defaults.set(["resumeAt": "gone", "completed": ["gone", "resize"], "skipped": 7], forKey: OnboardingStore.tourKey)
        let tour = fixture.tour()
        #expect(tour.completed == [.resize] && tour.skipped.isEmpty)
        tour.open()
        #expect(tour.isFirst)
    }
}

@Suite("Guided tour card placement (JND-220)")
struct TourPlacementTests {
    private let window = CGRect(x: 0, y: 0, width: 1280, height: 800)
    private var area: CGRect { window.insetBy(dx: 16, dy: 16) }
    private let card = CGSize(width: 348, height: 230)

    /// The real controls of a 1280 x 800 window, about where they are.
    private static let controls: [CGRect] = [
        CGRect(x: 0, y: 48, width: 260, height: 752), // Spaces sidebar
        CGRect(x: 257, y: 48, width: 6, height: 752), // its edge
        CGRect(x: 200, y: 56, width: 50, height: 22), // New Space
        CGRect(x: 600, y: 60, width: 150, height: 26), // Feed and Terminal
        CGRect(x: 900, y: 740, width: 34, height: 34), // Live Voice
        CGRect(x: 960, y: 48, width: 320, height: 752), // Agenda
        CGRect(x: 520, y: 10, width: 300, height: 28), // stats
        CGRect(x: 180, y: 764, width: 24, height: 24), // appearance
        CGRect(x: 220, y: 764, width: 24, height: 24), // Settings
    ]

    @Test("The card is whole, inside the window, and never over the control", arguments: controls, [CGFloat(180), 420])
    func neverOver(control: CGRect, height: CGFloat) throws {
        let spotlight = try #require(TourPlacement.spotlight(around: control, in: window))
        let spot = TourPlacement.place(card: CGSize(width: 348, height: height), beside: spotlight, in: area)
        #expect(spot.side != .alone)
        #expect(area.contains(spot.frame))
        #expect(!spot.frame.intersects(spotlight))
    }

    @Test("The small window of the stats has room under its pill", arguments: [CGFloat(80), 400, 640, 900, 1150])
    func besideThePanel(x: CGFloat) throws {
        let pill = try #require(TourPlacement.spotlight(around: CGRect(x: x, y: 10, width: 60, height: 28), in: window))
        let spot = TourPlacement.place(card: card, beside: pill, in: area, opensPanelBelow: true)
        let panel = CGRect(x: pill.midX - TourPlacement.panel.width / 2, y: pill.maxY, width: TourPlacement.panel.width, height: TourPlacement.panel.height)
        #expect(!spot.frame.intersects(panel) && !spot.frame.intersects(pill))
        #expect(area.contains(spot.frame))
    }

    @Test("Without a control the card stands in the middle, on the iPhone at the bottom")
    func alone() {
        let middle = TourPlacement.place(card: card, beside: nil, in: area)
        #expect(middle.side == .alone)
        #expect(abs(middle.frame.midX - area.midX) < 0.5 && abs(middle.frame.midY - area.midY) < 0.5)
        let low = TourPlacement.place(card: card, beside: nil, in: area, standsLow: true)
        #expect(low.side == .alone && low.frame.maxY == area.maxY)
    }

    @Test("A window with no free side keeps the card inside, at the end with more room")
    func tight() {
        let small = CGRect(x: 0, y: 0, width: 360, height: 400)
        let spotlight = CGRect(x: 100, y: 60, width: 160, height: 60)
        let spot = TourPlacement.place(card: CGSize(width: 340, height: 330), beside: spotlight, in: small.insetBy(dx: 8, dy: 8))
        #expect(spot.side == .alone)
        #expect(spot.frame.maxY == 392)
    }

    @Test("The spotlight leaves a margin around the control and stays inside the window")
    func spotlight() throws {
        let inner = CGRect(x: 100, y: 100, width: 40, height: 20)
        #expect(TourPlacement.spotlight(around: inner, in: window) == inner.insetBy(dx: -5, dy: -5))
        let sidebar = try #require(TourPlacement.spotlight(around: CGRect(x: 0, y: 48, width: 260, height: 752), in: window))
        #expect(window.contains(sidebar) && sidebar.minX == 2 && sidebar.maxY == 798)
        #expect(TourPlacement.spotlight(around: CGRect(x: 5000, y: 0, width: 5, height: 5), in: window) == nil)
    }
}

/// Where the apps mark their controls and open the tour. Read from the sources: the app shells cannot run here.
@Suite("Guided tour wiring (JND-220)")
struct TourWiringTests {
    private static let shells = ["DeskMacApp/Views/MacWorkspaceView.swift", "DeskApp/Views/MainWorkspaceView.swift"]

    private static func sources(_ folder: String) throws -> String {
        try MacSourceGuard.swiftFiles(under: folder).map(MacSourceGuard.strippedSource).joined(separator: "\n")
    }

    @Test("Every control that the Mac tour shows is marked")
    func macMarks() throws {
        let source = try Self.sources("DeskMacApp")
        for region in TourRegion.allCases { #expect(source.contains(".tourRegion(.\(region.rawValue)"), "\(region)") }
    }

    @Test("On the iPhone the controls outside the menu are marked")
    func phoneMarks() throws {
        let source = try Self.sources("DeskApp")
        for region in [TourRegion.spaces, .feedSwitch, .voice, .agenda] {
            #expect(source.contains(".tourRegion(.\(region.rawValue)"), "\(region)")
        }
    }

    @Test("The Mac tells the tour about every action")
    func actions() throws {
        let source = try Self.sources("DeskMacApp")
        for action in TourAction.allCases { #expect(source.contains(".record(.\(action.rawValue))"), "\(action)") }
    }

    @Test("The tour hangs on the paired workspace, with a ? button, never on pairing", arguments: shells)
    func host(shell: String) throws {
        let source = try MacSourceGuard.strippedSource(shell)
        #expect(source.components(separatedBy: ".modifier(TourHost(").count == 2)
        #expect(source.contains("questionmark.circle") && source.contains("TourCopy.helpButton"))
        #expect(source.contains("tour.settingsDidClose()"))
        for other in ["DeskMacApp/Views/MacPairingView.swift", "DeskApp/Views/PairingView.swift"] {
            #expect(!(try MacSourceGuard.strippedSource(other)).contains("TourHost"))
        }
    }

    @Test("Settings starts the tour on both platforms, and the setup on the Mac")
    func settings() throws {
        for sheet in ["DeskMacApp/Views/MacSettingsSheet.swift", "DeskApp/Views/SettingsSheet.swift"] {
            #expect(try MacSourceGuard.strippedSource(sheet).contains("Button(TourCopy.settingsTour)"))
        }
        #expect(try MacSourceGuard.strippedSource("DeskMacApp/Views/MacSettingsSheet.swift").contains("Button(TourCopy.runSetup)"))
        #expect(try MacSourceGuard.strippedSource("DeskMacApp/App/DeskMacApp.swift").contains("Button(TourCopy.menuItem)"))
    }

    /// Made later, it would take what the new version saved at launch for an earlier use of Desk.
    @Test("Whether Desk was used before is read first of all at launch", arguments: ["DeskMacApp/App/DeskMacApp.swift", "DeskApp/App/DeskApp.swift"])
    func readFirst(app: String) throws {
        let source = try MacSourceGuard.strippedSource(app)
        let start = try #require(source.range(of: "    init() {"))
        let first = source[start.upperBound...].split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        #expect(first == "let onboarding = OnboardingStore.forThisApp()")
    }

    @Test("Unpairing closes the tour, so it does not come back with the next pairing")
    func unpair() throws {
        #expect(try MacSourceGuard.structSource(named: "MacRootView", in: "DeskMacApp/App/MacRootView.swift").contains("router.tour.end()"))
        #expect(try MacSourceGuard.strippedSource("DeskApp/App/RootView.swift").contains("tour.end()"))
    }

    /// Jake, 2026-12-30: no coloured bar down the left side of a card, a tip or a step.
    @Test("No card has an accent bar at its side")
    func noSideBars() throws {
        for file in try MacSourceGuard.swiftFiles(under: "DeskShared/Tour") + ["DeskMacApp/Views/MacSetupWizardView.swift", "DeskMacApp/Views/MacSetupCheckView.swift"] {
            let source = try MacSourceGuard.strippedSource(file)
            #expect(!source.contains("overlay(alignment: .leading)"), "\(file)")
            #expect(!source.contains("background(alignment: .leading)"), "\(file)")
            #expect(source.range(of: #"(Rectangle|Capsule)\(\)[^\n]*\.frame\(width: [1-6](\.\d+)?\)"#, options: .regularExpression) == nil, "\(file)")
        }
    }

    @Test("DeskCore's part knows no user interface framework", arguments: [
        "Models/TourStop", "Models/TourContent", "Models/TourPlacement", "Models/AgentSignIn",
        "State/TourState", "State/OnboardingStore", "State/SetupWizardState", "State/AgentSignInChecker",
    ])
    func platformAgnostic(file: String) throws {
        let source = try MacSourceGuard.strippedSource("Packages/DeskCore/Sources/DeskCore/\(file).swift")
        for framework in ["SwiftUI", "AppKit", "UIKit"] { #expect(!source.contains("import \(framework)")) }
    }
}
