@testable import DeskCore
import Foundation
import Testing

/// The words of the Help Tour (JND-201).
@Suite("Help Tour content")
struct HelpWizardContentTests {
    @Test("Seven steps in the same order on both platforms", arguments: HelpWizardPlatform.allCases)
    func sevenSteps(platform: HelpWizardPlatform) {
        let steps = HelpWizardContent.steps(for: platform)
        #expect(steps.map(\.id) == [.spaces, .feed, .agenda, .stats, .roadmap, .files, .settings])
        #expect(Set(steps.map(\.id)).count == 7)
        #expect(Set(steps.map(\.title)).count == 7)
    }

    @Test("Every step has a picture, a title, a summary and at least four tips", arguments: HelpWizardPlatform.allCases)
    func nothingIsEmpty(platform: HelpWizardPlatform) {
        for step in HelpWizardContent.steps(for: platform) {
            #expect(!step.symbolName.isEmpty)
            #expect(step.controlSymbols.count == 4, "\(step.id)")
            #expect(step.tips.count >= 4, "\(step.id)")
            #expect(Set(step.tips.map(\.lead)).count == step.tips.count, "\(step.id)")
            for text in Self.words(of: step) {
                #expect(text == text.trimmingCharacters(in: .whitespacesAndNewlines) && !text.isEmpty, "\(step.id)")
            }
        }
        #expect(!HelpWizardContent.replayNote.isEmpty)
    }

    @Test("Texts stay short enough for the window, in plain characters", arguments: HelpWizardPlatform.allCases)
    func limits(platform: HelpWizardPlatform) {
        for step in HelpWizardContent.steps(for: platform) {
            #expect(step.title.count <= 34, "\(step.title)")
            #expect(step.summary.count <= 165, "\(step.summary)")
            for tip in step.tips {
                #expect(tip.lead.count <= 26, "\(tip.lead)")
                #expect(tip.text.count <= 135, "\(tip.text)")
            }
            for text in Self.words(of: step) {
                #expect(!text.contains("\u{2014}") && !text.contains("\u{2013}"), "\(text)")
                #expect(!text.unicodeScalars.contains { $0.properties.isEmojiPresentation }, "\(text)")
            }
        }
    }

    @Test("The iPhone tour names nothing that only the Mac has")
    func phoneHasNoMacControls() {
        let phone = HelpWizardContent.steps(for: .phone).flatMap(Self.words(of:)).joined(separator: "\n")
        for word in ["\u{2318}", "\u{2325}", "sidebar", "Drop files", "right-click"] {
            #expect(!phone.localizedCaseInsensitiveContains(word), "\(word)")
        }
        // The button, with its capital: "preview" is a word the iPhone tour may use.
        #expect(!phone.contains("Review"))
    }

    /// Names that the tour tells people to look for, each with the file that shows it.
    @Test("Named controls exist in the app under exactly that name", arguments: [
        ("New Group", "DeskShared/SpaceGroupViews.swift"),
        ("Move to Group", "DeskShared/SpaceGroupViews.swift"),
        ("Allow", "DeskMacApp/Views/MacPermissionPreview.swift"),
        ("Deny", "DeskMacApp/Views/MacPermissionPreview.swift"),
        ("Review", "DeskMacApp/Views/MacPermissionPreview.swift"),
        ("Allow", "DeskApp/Views/AgendaSheetView.swift"),
        ("Calendar", "DeskApp/Views/AgendaSheetView.swift"),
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
        ("Agent Memory", "DeskMacApp/Views/MacAgentMemoryView.swift"),
        ("Agent Memory", "DeskApp/Views/SettingsSheet.swift"),
        ("Full Changelog", "DeskApp/Views/SettingsSheet.swift"),
        ("Full Changelog...", "DeskMacApp/Views/MacSettingsSheet.swift"),
        ("Quick Jump", "DeskMacApp/Views/MacSettingsSheet.swift"),
        ("Settings & Pairing", "DeskApp/Views/NavigationShelfView.swift"),
    ])
    func namesAreReal(name: String, file: String) throws {
        #expect(try MacSourceGuard.strippedSource(file).contains("\"\(name)\""))
    }

    private static func words(of step: HelpWizardStep) -> [String] {
        [step.title, step.summary] + step.tips.flatMap { [$0.lead, $0.text] }
    }
}

/// When the tour opens, and that it opens by itself only once (JND-201).
@Suite("Help Tour state")
@MainActor
struct HelpWizardStateTests {
    private final class MemoryStore: HelpWizardSeenStore {
        var hasSeenHelpWizard = false
    }

    private let store = MemoryStore()

    private func wizard() -> HelpWizardState {
        HelpWizardState(steps: HelpWizardContent.steps(for: .mac), store: store)
    }

    @discardableResult
    private func openOnFirstRun(_ wizard: HelpWizardState, isPaired: Bool = true, isInCall: Bool = false) -> Bool {
        wizard.openOnFirstRun(isPaired: isPaired, isVoiceCallActive: isInCall)
    }

    @Test("Opens by itself on the first run, at the first step")
    func firstRun() {
        let wizard = wizard()
        #expect(!wizard.isPresented)
        #expect(openOnFirstRun(wizard))
        #expect(wizard.isPresented)
        #expect(wizard.stepIndex == 0)
        #expect(wizard.isFirstStep && !wizard.isLastStep)
        #expect(wizard.step.id == .spaces)
    }

    @Test("Never before pairing, and never over a Live Voice call. It is not used up by that", arguments: [(false, false), (true, true), (false, true)])
    func heldBack(isPaired: Bool, isInCall: Bool) {
        let wizard = wizard()
        #expect(!openOnFirstRun(wizard, isPaired: isPaired, isInCall: isInCall))
        #expect(!wizard.isPresented)
        #expect(!store.hasSeenHelpWizard)
        #expect(openOnFirstRun(wizard))
    }

    @Test("Once on screen it never opens by itself again, even when the app is quit in the middle")
    func quitInTheMiddle() {
        let wizard = wizard()
        openOnFirstRun(wizard)
        #expect(!store.hasSeenHelpWizard, "a window that never came up does not count")
        wizard.didAppear()
        #expect(store.hasSeenHelpWizard)
        #expect(!openOnFirstRun(self.wizard()))
    }

    @Test("Done marks the tour as seen")
    func done() {
        let wizard = wizard()
        openOnFirstRun(wizard)
        for expected in 1...6 {
            wizard.next()
            #expect(wizard.stepIndex == expected)
            #expect(wizard.isPresented)
        }
        #expect(wizard.isLastStep)
        #expect(!store.hasSeenHelpWizard)
        wizard.next()
        #expect(!wizard.isPresented)
        #expect(store.hasSeenHelpWizard)
        #expect(!openOnFirstRun(wizard))
        #expect(!openOnFirstRun(self.wizard()), "nor after a restart")
    }

    @Test("Skip marks the tour as seen, from any step", arguments: 0...6)
    func skip(step: Int) {
        let wizard = wizard()
        openOnFirstRun(wizard)
        for _ in 0..<step { wizard.next() }
        wizard.close()
        #expect(!wizard.isPresented)
        #expect(store.hasSeenHelpWizard)
        #expect(!openOnFirstRun(self.wizard()))
    }

    @Test("Back and the arrow keys stop at both ends and never close the tour")
    func ends() {
        let wizard = wizard()
        wizard.open()
        wizard.back()
        #expect(wizard.stepIndex == 0)
        for _ in 0..<20 { wizard.stepForward() }
        #expect(wizard.isLastStep && wizard.isPresented)
        wizard.back()
        #expect(wizard.stepIndex == 5)
    }

    @Test("A key pressed while the window closes changes nothing")
    func closedIsStill() {
        let wizard = wizard()
        wizard.open()
        wizard.next()
        wizard.close()
        wizard.next()
        wizard.back()
        wizard.stepForward()
        #expect(wizard.stepIndex == 1, "the closing window keeps its text")
        #expect(!wizard.isPresented)
    }

    @Test("The ? button opens it at any time, from the first step")
    func openByHand() {
        store.hasSeenHelpWizard = true
        let wizard = wizard()
        wizard.open()
        wizard.next()
        wizard.next()
        wizard.close()
        wizard.open()
        #expect(wizard.isPresented)
        #expect(wizard.stepIndex == 0)
    }

    @Test("Replay waits until Settings has closed, then starts at the first step, once")
    func replay() {
        store.hasSeenHelpWizard = true
        let wizard = wizard()
        wizard.open()
        wizard.next()
        wizard.close()
        wizard.settingsDidClose()
        #expect(!wizard.isPresented, "closing Settings alone opens nothing")

        wizard.replayAfterSettings()
        #expect(!wizard.isPresented)
        wizard.settingsDidClose()
        #expect(wizard.isPresented)
        #expect(wizard.stepIndex == 0)
        wizard.close()
        wizard.settingsDidClose()
        #expect(!wizard.isPresented)
    }

    @Test("Unpairing while Settings closes drops the waiting replay")
    func replayDroppedByUnpair() {
        let wizard = wizard()
        wizard.replayAfterSettings()
        wizard.close()
        wizard.settingsDidClose()
        #expect(!wizard.isPresented)
        #expect(!store.hasSeenHelpWizard)
    }

    @Test("Kept on this device under a key of its own; a replay leaves every other preference alone")
    func userDefaults() throws {
        let suite = "desk.tests.help-wizard.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        DeskFeatureSettings(showTurnReceipts: false, liveVoiceVolume: 1.5).save(to: defaults)
        let before = try #require(defaults.persistentDomain(forName: suite))

        let seen = UserDefaultsHelpWizardStore(defaults: defaults)
        #expect(!seen.hasSeenHelpWizard, "someone who updates has no mark either, so the tour shows once")
        let wizard = HelpWizardState(steps: HelpWizardContent.steps(for: .phone), store: seen)
        #expect(openOnFirstRun(wizard))
        wizard.close()
        #expect(UserDefaultsHelpWizardStore(defaults: defaults).hasSeenHelpWizard)

        wizard.replayAfterSettings()
        wizard.settingsDidClose()
        #expect(wizard.isPresented && wizard.stepIndex == 0)
        #expect(seen.hasSeenHelpWizard, "a replay does not bring the first run back")

        var after = try #require(defaults.persistentDomain(forName: suite))
        #expect(after.removeValue(forKey: UserDefaultsHelpWizardStore.key) as? Bool == true)
        #expect(after as NSDictionary == before as NSDictionary)
    }
}

/// Where the apps open the tour (JND-201). Read from the sources, because the app shells cannot run here.
@Suite("Help Tour wiring")
struct HelpWizardWiringTests {
    private static let shells = ["DeskMacApp/Views/MacWorkspaceView.swift", "DeskApp/Views/MainWorkspaceView.swift"]

    @Test("The window hangs on the paired workspace, never on pairing", arguments: shells)
    func sheet(shell: String) throws {
        let source = try MacSourceGuard.strippedSource(shell)
        #expect(source.components(separatedBy: ".modifier(HelpWizardSheet(").count == 2)
        #expect(source.contains("questionmark.circle"))
        #expect(source.contains("\"Help Tour\""))
        #expect(source.contains(".settingsDidClose()"))
        for other in ["DeskMacApp/Views/MacPairingView.swift", "DeskApp/Views/PairingView.swift"] {
            #expect(!(try MacSourceGuard.strippedSource(other)).contains("HelpWizard"))
        }
    }

    @Test("Settings can replay it", arguments: ["DeskMacApp/Views/MacSettingsSheet.swift", "DeskApp/Views/SettingsSheet.swift"])
    func settings(sheet: String) throws {
        let source = try MacSourceGuard.strippedSource(sheet)
        #expect(source.contains("\"Replay Help Tour\""))
        #expect(source.contains("HelpWizardContent.replayNote"))
    }

    @Test("Unpairing the Mac closes it, so it does not come back with the next pairing")
    func unpair() throws {
        let root = try MacSourceGuard.structSource(named: "MacRootView", in: "DeskMacApp/App/MacRootView.swift")
        #expect(root.contains("router.helpWizard.close()"))
    }

    @Test("DeskCore's part knows no user interface framework", arguments: ["Models/HelpWizardContent.swift", "State/HelpWizardState.swift"])
    func platformAgnostic(file: String) throws {
        let source = try MacSourceGuard.strippedSource("Packages/DeskCore/Sources/DeskCore/\(file)")
        for framework in ["SwiftUI", "AppKit", "UIKit"] {
            #expect(!source.contains("import \(framework)"))
        }
    }
}
