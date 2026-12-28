import Foundation
import Testing
@testable import DeskCore

/// JND-137: opening a file preview hides the Mac sidebars; closing it brings back the ones it hid.
@Suite("Mac sidebars hide for a file preview and come back (JND-137)")
struct WorkspaceSidebarsTests {
    private static func sidebars(spaces: Bool, agenda: Bool) -> WorkspaceSidebars {
        var sidebars = WorkspaceSidebars()
        sidebars.setExpanded(spaces, .spaces)
        sidebars.setExpanded(agenda, .agenda)
        return sidebars
    }

    private static func expect(
        _ sidebars: WorkspaceSidebars, spaces: Bool, agenda: Bool, _ comment: Comment? = nil,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        #expect(sidebars.isExpanded(.spaces) == spaces, comment, sourceLocation: sourceLocation)
        #expect(sidebars.isExpanded(.agenda) == agenda, comment, sourceLocation: sourceLocation)
    }

    @Test("Both sidebars are open at launch")
    func launch() {
        Self.expect(WorkspaceSidebars(), spaces: true, agenda: true)
    }

    @Test("Every combination hides for the preview and comes back exactly", arguments: [true, false], [true, false])
    func hidesAndRestores(spaces: Bool, agenda: Bool) {
        var sidebars = Self.sidebars(spaces: spaces, agenda: agenda)
        let before = sidebars
        sidebars.filePreviewChanged(isOpen: true, autoHides: true)
        Self.expect(sidebars, spaces: false, agenda: false)
        sidebars.filePreviewChanged(isOpen: false, autoHides: true)
        Self.expect(sidebars, spaces: spaces, agenda: agenda)
        #expect(sidebars == before, "nothing of the preview is left behind")
    }

    @Test("Another file in the open preview keeps what is to be restored", arguments: [true, false], [true, false])
    func switchingFiles(spaces: Bool, agenda: Bool) {
        var sidebars = Self.sidebars(spaces: spaces, agenda: agenda)
        // File A, then links to B and C, Back, Split <-> Full Width: the preview is still open.
        for _ in 0..<5 {
            sidebars.filePreviewChanged(isOpen: true, autoHides: true)
            Self.expect(sidebars, spaces: false, agenda: false)
        }
        sidebars.filePreviewChanged(isOpen: false, autoHides: true)
        Self.expect(sidebars, spaces: spaces, agenda: agenda)
    }

    @Test("A sidebar the user reopens stays open; the other one is still restored", arguments: WorkspaceSidebars.Sidebar.allCases)
    func reopenedByHand(sidebar: WorkspaceSidebars.Sidebar) {
        var sidebars = WorkspaceSidebars()
        sidebars.filePreviewChanged(isOpen: true, autoHides: true)
        sidebars.setExpanded(true, sidebar)
        Self.expect(sidebars, spaces: sidebar == .spaces, agenda: sidebar == .agenda)
        // The next file does not hide it again.
        sidebars.filePreviewChanged(isOpen: true, autoHides: true)
        #expect(sidebars.isExpanded(sidebar))
        sidebars.filePreviewChanged(isOpen: false, autoHides: true)
        Self.expect(sidebars, spaces: true, agenda: true)
    }

    @Test("A sidebar the user reopens and hides again stays hidden", arguments: WorkspaceSidebars.Sidebar.allCases)
    func reopenedAndHiddenByHand(sidebar: WorkspaceSidebars.Sidebar) {
        var sidebars = WorkspaceSidebars()
        sidebars.filePreviewChanged(isOpen: true, autoHides: true)
        sidebars.setExpanded(true, sidebar)
        sidebars.setExpanded(false, sidebar)
        sidebars.filePreviewChanged(isOpen: false, autoHides: true)
        Self.expect(sidebars, spaces: sidebar != .spaces, agenda: sidebar != .agenda)
    }

    @Test("A sidebar that was closed before and is opened during the preview stays open")
    func openedByHand() {
        var sidebars = Self.sidebars(spaces: true, agenda: false)
        sidebars.filePreviewChanged(isOpen: true, autoHides: true)
        sidebars.setExpanded(true, .agenda)
        sidebars.filePreviewChanged(isOpen: false, autoHides: true)
        Self.expect(sidebars, spaces: true, agenda: true)
    }

    @Test("Asking for the state a sidebar already has is not a choice")
    func unchangedIsNoOverride() {
        var sidebars = WorkspaceSidebars()
        sidebars.filePreviewChanged(isOpen: true, autoHides: true)
        sidebars.setExpanded(false, .spaces)
        sidebars.filePreviewChanged(isOpen: false, autoHides: true)
        Self.expect(sidebars, spaces: true, agenda: true)
    }

    @Test("Setting off: neither sidebar is touched", arguments: [true, false], [true, false])
    func settingOff(spaces: Bool, agenda: Bool) {
        var sidebars = Self.sidebars(spaces: spaces, agenda: agenda)
        sidebars.filePreviewChanged(isOpen: true, autoHides: false)
        Self.expect(sidebars, spaces: spaces, agenda: agenda)
        sidebars.setExpanded(!spaces, .spaces)
        sidebars.filePreviewChanged(isOpen: false, autoHides: false)
        Self.expect(sidebars, spaces: !spaces, agenda: agenda)
    }

    @Test("Setting turned off during a preview: closing still restores what was hidden")
    func settingTurnedOffDuringPreview() {
        var sidebars = WorkspaceSidebars()
        sidebars.filePreviewChanged(isOpen: true, autoHides: true)
        sidebars.filePreviewChanged(isOpen: true, autoHides: false)
        sidebars.filePreviewChanged(isOpen: false, autoHides: false)
        Self.expect(sidebars, spaces: true, agenda: true)

        sidebars.filePreviewChanged(isOpen: true, autoHides: true)
        sidebars.setExpanded(true, .agenda)
        sidebars.setExpanded(false, .agenda)
        sidebars.filePreviewChanged(isOpen: false, autoHides: false)
        Self.expect(sidebars, spaces: true, agenda: false, "unless the user chose otherwise")
    }

    @Test("Setting turned on during a preview takes effect at the next one")
    func settingTurnedOnDuringPreview() {
        var sidebars = WorkspaceSidebars()
        sidebars.filePreviewChanged(isOpen: true, autoHides: false)
        sidebars.filePreviewChanged(isOpen: true, autoHides: true)
        Self.expect(sidebars, spaces: true, agenda: true)
        sidebars.filePreviewChanged(isOpen: false, autoHides: true)
        sidebars.filePreviewChanged(isOpen: true, autoHides: true)
        Self.expect(sidebars, spaces: false, agenda: false)
    }

    @Test("An earlier preview leaves nothing behind for the next")
    func previewsAreIndependent() {
        var sidebars = WorkspaceSidebars()
        sidebars.filePreviewChanged(isOpen: true, autoHides: true)
        sidebars.setExpanded(true, .spaces)
        sidebars.filePreviewChanged(isOpen: false, autoHides: true)
        sidebars.setExpanded(false, .agenda)
        sidebars.filePreviewChanged(isOpen: true, autoHides: true)
        Self.expect(sidebars, spaces: false, agenda: false)
        sidebars.filePreviewChanged(isOpen: false, autoHides: true)
        Self.expect(sidebars, spaces: true, agenda: false)
        // A close with nothing open changes nothing.
        sidebars.filePreviewChanged(isOpen: false, autoHides: true)
        Self.expect(sidebars, spaces: true, agenda: false)
    }

    @Test("What a preview hid is told apart from what the user hid")
    func hiddenByWhom() {
        var sidebars = Self.sidebars(spaces: false, agenda: true)
        #expect(!sidebars.isHiddenForPreview(.agenda))
        sidebars.filePreviewChanged(isOpen: true, autoHides: true)
        #expect(sidebars.isHiddenForPreview(.agenda))
        #expect(!sidebars.isHiddenForPreview(.spaces))
        sidebars.setExpanded(true, .agenda)
        sidebars.setExpanded(false, .agenda)
        #expect(!sidebars.isHiddenForPreview(.agenda))
        sidebars.filePreviewChanged(isOpen: false, autoHides: true)
        #expect(!sidebars.isHiddenForPreview(.agenda))
    }

    @Test("Opening a file never cuts short the undo window of an Allow or Deny")
    func autoHideKeepsTheUndoWindow() throws {
        let rail = try MacSourceGuard.strippedSource("DeskMacApp/Views/MacAgendaRail.swift")
        #expect(rail.contains("if !expanded, !router.sidebars.isHiddenForPreview(.agenda) { undoQueue.commitNow() }"))
        #expect(rail.contains("router.isAgendaRailExpanded || router.sidebars.isHiddenForPreview(.agenda),"), "Esc still undoes")
    }

    @Test("The setting is on until it is turned off, and is kept on this device")
    func settingPersists() throws {
        let suite = "desk.tests.auto-hide-sidebars.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(AutoHideSidebarsSetting.defaultValue)
        #expect(AutoHideSidebarsSetting.isOn(in: defaults))
        defaults.set(false, forKey: AutoHideSidebarsSetting.key)
        #expect(!AutoHideSidebarsSetting.isOn(in: try #require(UserDefaults(suiteName: suite))))
        defaults.set(true, forKey: AutoHideSidebarsSetting.key)
        #expect(AutoHideSidebarsSetting.isOn(in: defaults))
    }

    // MARK: - Wiring in the Mac app

    @Test("The preview is watched where it is never unmounted, and the setting is read when it opens")
    func routerFollowsThePreview() throws {
        // `MacWorkspaceView` goes away on unpair, which also closes the preview: watched there, the
        // sidebars would stay hidden after pairing again.
        let root = try MacSourceGuard.structSource(named: "MacRootView", in: "DeskMacApp/App/MacRootView.swift")
        #expect(root.contains("onChange(of: store.activeFilePreviewRequest != nil"))
        let router = try MacSourceGuard.strippedSource("DeskMacApp/App/DeskMacRouter.swift")
        #expect(router.contains("AutoHideSidebarsSetting.isOn(in: .standard)"))
        #expect(router.contains("private(set) var sidebars"))
    }

    @Test("Every way to open a file goes through the store's preview request")
    func everyFileLinkOpensThePreview() throws {
        let workspace = try MacSourceGuard.strippedSource("DeskMacApp/Views/MacWorkspaceView.swift")
        // Feed links and links in an opened artifact share one action, which calls `openFileLink`.
        #expect(workspace.components(separatedBy: ".environment(\\.openURL, resolvedFeedOpenURLAction())").count == 3)
        #expect(workspace.contains("deskStore.openFileLink(url)"))
    }

    @Test("The toggle is in Feed & Workspace, stored on this Mac only")
    func settingsToggle() throws {
        let sheet = try MacSourceGuard.strippedSource("DeskMacApp/Views/MacSettingsSheet.swift")
        let start = try #require(sheet.range(of: "Section(\"Feed & Workspace\")"))
        let end = try #require(sheet.range(of: "Section(\"Live Voice\")"))
        let section = sheet[start.upperBound..<end.lowerBound]
        #expect(section.contains("Auto-Hide Sidebars on File Preview"))
        #expect(section.contains("Temporarily hides open sidebars when opening a linked HTML, Markdown, or file preview, and restores them when you close it."))
        #expect(sheet.contains("@AppStorage(AutoHideSidebarsSetting.key)"))
        for file in try MacSourceGuard.swiftFiles(under: "DeskApp") {
            #expect(!(try MacSourceGuard.strippedSource(file)).contains("AutoHideSidebarsSetting"), "\(file)")
        }
    }
}

/// The links the brief names open the preview request the sidebars follow.
@Suite("Links that open the file preview (JND-137)")
@MainActor
struct FilePreviewLinkTests {
    @Test("HTML, Markdown and vault links with spaces open one preview; closing ends it", arguments: [
        "file:///Users/demo/scratch/review.html",
        "file:///Users/demo/scratch/plan.md",
        "file:///Users/demo/01%20JN%20VAULT/Plan%20Notes/plan.md",
    ])
    func linksOpenThePreview(link: String) throws {
        let suite = "desk.tests.preview-links.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = DeskStore(
            auth: DeskAuthManager(secretStore: InMemorySecretStore(), hardwareKeyStore: InMemoryHardwareKeyStore()),
            transport: MockHTTPTransport(),
            wsFactory: MockWebSocketFactory(),
            audioEngine: MockAudioDuplexEngine(),
            defaults: defaults
        )
        var sidebars = WorkspaceSidebars()
        _ = store.openFileLink(try #require(URL(string: link)))
        sidebars.filePreviewChanged(isOpen: store.activeFilePreviewRequest != nil, autoHides: true)
        #expect(!sidebars.isExpanded(.spaces) && !sidebars.isExpanded(.agenda))
        store.closeFilePreview()
        sidebars.filePreviewChanged(isOpen: store.activeFilePreviewRequest != nil, autoHides: true)
        #expect(sidebars.isExpanded(.spaces) && sidebars.isExpanded(.agenda))
    }
}
