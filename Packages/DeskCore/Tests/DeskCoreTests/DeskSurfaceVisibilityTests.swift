import Foundation
import Testing
@testable import DeskCore

@Suite("JND-113 idle: app presentation, surface visibility, terminal mirror pause, preview sessions")
struct DeskSurfaceVisibilityTests {
    private static let seen = DeskWindowVisibilitySample(isOrderedIn: true, isMiniaturized: false, isOcclusionVisible: true)
    private static let occluded = DeskWindowVisibilitySample(isOrderedIn: true, isMiniaturized: false, isOcclusionVisible: false)
    private static let minimised = DeskWindowVisibilitySample(isOrderedIn: true, isMiniaturized: true, isOcclusionVisible: false)
    private static let closed = DeskWindowVisibilitySample(isOrderedIn: false, isMiniaturized: false, isOcclusionVisible: false)

    // MARK: - macOS presentation

    @Test("macOS: visible while at least one Desk window can be seen")
    func macVisibleWithOneSeenWindow() {
        #expect(DeskAppPresentation.mac(appIsHidden: false, windows: [Self.seen]) == .visible)
        #expect(DeskAppPresentation.mac(appIsHidden: false, windows: [Self.minimised, Self.occluded, Self.seen]) == .visible)
    }

    @Test("macOS: hidden when the app is hidden, even if a window still reports visible")
    func macHiddenWhenAppHidden() {
        #expect(DeskAppPresentation.mac(appIsHidden: true, windows: [Self.seen]) == .hidden)
    }

    @Test("macOS: hidden when every window is minimised, fully occluded or closed, and with no windows")
    func macHiddenWhenNoWindowIsSeen() {
        #expect(DeskAppPresentation.mac(appIsHidden: false, windows: [Self.minimised]) == .hidden)
        #expect(DeskAppPresentation.mac(appIsHidden: false, windows: [Self.occluded]) == .hidden)
        #expect(DeskAppPresentation.mac(appIsHidden: false, windows: [Self.closed]) == .hidden)
        #expect(DeskAppPresentation.mac(appIsHidden: false, windows: [Self.minimised, Self.occluded, Self.closed]) == .hidden)
        #expect(DeskAppPresentation.mac(appIsHidden: false, windows: []) == .hidden)
    }

    @Test("macOS: a minimised window never counts as seen, whatever its occlusion flag says")
    func macMinimisedWindowIsNotSeen() {
        let odd = DeskWindowVisibilitySample(isOrderedIn: true, isMiniaturized: true, isOcclusionVisible: true)
        #expect(!odd.isSeen)
        #expect(DeskAppPresentation.mac(appIsHidden: false, windows: [odd]) == .hidden)
    }

    // MARK: - iOS presentation

    @Test("iOS: only .background is hidden; .inactive stays visible")
    func iosScenePhaseMapping() {
        #expect(DeskAppPresentation.ios(scenePhase: .active) == .visible)
        #expect(DeskAppPresentation.ios(scenePhase: .inactive) == .visible)
        #expect(DeskAppPresentation.ios(scenePhase: .background) == .hidden)
    }

    // MARK: - Surface visibility

    @Test("Surface: on screen only when the app is visible and nothing covers it")
    func surfaceOnScreen() {
        #expect(DeskSurfaceVisibility.visible.isOnScreen)
        #expect(!DeskSurfaceVisibility(presentation: .hidden).isOnScreen)
        #expect(!DeskSurfaceVisibility.visible.covered(when: true).isOnScreen)
        #expect(DeskSurfaceVisibility.visible.covered(when: false).isOnScreen)
    }

    @Test("Surface: cover from an outer container is never undone by an inner one")
    func surfaceCoverIsSticky() {
        let behindQueue = DeskSurfaceVisibility.visible.covered(when: true)
        #expect(behindQueue.covered(when: false).isCovered)
        #expect(!behindQueue.covered(when: false).isOnScreen)
        // Presentation is carried through untouched.
        let hidden = DeskSurfaceVisibility(presentation: .hidden).covered(when: false)
        #expect(hidden.presentation == .hidden)
        #expect(!hidden.isCovered)
    }

    @Test("Surface: repeating animations need on screen and Reduce Motion off")
    func surfaceRepeatingAnimationGate() {
        #expect(DeskSurfaceVisibility.visible.allowsRepeatingAnimation(reduceMotion: false))
        #expect(!DeskSurfaceVisibility.visible.allowsRepeatingAnimation(reduceMotion: true))
        #expect(!DeskSurfaceVisibility(presentation: .hidden).allowsRepeatingAnimation(reduceMotion: false))
        #expect(!DeskSurfaceVisibility.visible.covered(when: true).allowsRepeatingAnimation(reduceMotion: false))
    }

    // MARK: - Terminal mirror

    @Test("Terminal mirror: connects when on screen and not streaming the wanted pane")
    func terminalMirrorConnects() {
        #expect(DeskTerminalMirrorPolicy.action(isOnScreen: true, paneId: "w1:p1", streamingPaneId: nil) == .connect)
        #expect(DeskTerminalMirrorPolicy.action(isOnScreen: true, paneId: "w1:p2", streamingPaneId: "w1:p1") == .connect)
        #expect(DeskTerminalMirrorPolicy.action(isOnScreen: true, paneId: nil, streamingPaneId: nil) == .connect)
    }

    @Test("Terminal mirror: back on screen within the grace keeps the live stream (no reconnect)")
    func terminalMirrorKeepsStreamWithinGrace() {
        #expect(DeskTerminalMirrorPolicy.action(isOnScreen: true, paneId: "w1:p1", streamingPaneId: "w1:p1") == .keepStreaming)
    }

    @Test("Terminal mirror: off screen pauses after the grace, and does nothing when already paused")
    func terminalMirrorPausesOffScreen() {
        #expect(DeskTerminalMirrorPolicy.action(isOnScreen: false, paneId: "w1:p1", streamingPaneId: "w1:p1") == .pauseAfterGrace)
        #expect(DeskTerminalMirrorPolicy.action(isOnScreen: false, paneId: "w1:p2", streamingPaneId: "w1:p1") == .pauseAfterGrace)
        #expect(DeskTerminalMirrorPolicy.action(isOnScreen: false, paneId: "w1:p1", streamingPaneId: nil) == .stayPaused)
        #expect(DeskTerminalMirrorPolicy.pauseGrace > .zero)
    }

    // MARK: - File preview sessions (C1-19)

    private static func request(_ path: String, fragment: String? = nil) -> FilePreviewSheetRequest {
        FilePreviewSheetRequest(path: path, fragment: fragment, originalURL: URL(fileURLWithPath: path))
    }

    @Test("Preview session: opening with none open starts one; links, Back and Forward keep it; clear ends it")
    func previewSessionBoundaries() throws {
        var stack = FilePreviewHistoryStack()
        #expect(stack.sessionID == nil)

        stack.push(Self.request("/Users/demo/a.html"))
        let first = try #require(stack.sessionID)

        stack.push(Self.request("/Users/demo/b.html"))      // in-pane link
        stack.push(Self.request("/Users/demo/b.html"))      // duplicate, suppressed
        stack.push(Self.request("/Users/demo/b.html", fragment: "s2"))
        #expect(stack.sessionID == first)
        _ = stack.goBack()
        _ = stack.goBack()
        #expect(stack.sessionID == first)
        _ = stack.goForward()
        #expect(stack.sessionID == first)
        stack.push(Self.request("/Users/demo/c.md"))         // branch from mid-stack
        #expect(stack.sessionID == first)

        stack.clear()
        #expect(stack.sessionID == nil)

        stack.push(Self.request("/Users/demo/a.html"))
        let second = try #require(stack.sessionID)
        #expect(second != first)
    }

    @Test("Preview session: the cap dropping old entries does not start a new session")
    func previewSessionSurvivesCap() throws {
        var stack = FilePreviewHistoryStack(maxEntries: 2)
        stack.push(Self.request("/Users/demo/1.html"))
        let id = try #require(stack.sessionID)
        stack.push(Self.request("/Users/demo/2.html"))
        stack.push(Self.request("/Users/demo/3.html"))
        stack.push(Self.request("/Users/demo/4.html"))
        #expect(stack.entries.count == 2)
        #expect(stack.sessionID == id)
    }

    @Test("DeskStore: close then reopen in the same turn still starts a new preview session")
    @MainActor
    func storePreviewSessionAcrossCloseAndReopen() async throws {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore(), hardwareKeyStore: InMemoryHardwareKeyStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "tok-session",
            localUnlockSecret: nil,
            device: nil
        )
        let store = DeskStore(
            auth: auth,
            transport: MockHTTPTransport(),
            wsFactory: MockWebSocketFactory(),
            audioEngine: MockAudioDuplexEngine(),
            defaults: UserDefaults(suiteName: "desk.test.preview.session.\(UUID().uuidString)")!
        )
        #expect(store.filePreviewSessionID == nil)

        store.openFileLink(URL(string: "file:///Users/demo/scratch/a/index.html")!)
        let first = try #require(store.filePreviewSessionID)
        store.openFileLink(URL(string: "file:///Users/demo/scratch/b/index.html")!)
        store.goBackInFilePreview()
        store.goForwardInFilePreview()
        #expect(store.filePreviewSessionID == first)

        // Same main-actor turn: the view never sees `activeFilePreviewRequest == nil`, so only the
        // session id tells it the old web view must not be reused.
        store.closeFilePreview()
        #expect(store.filePreviewSessionID == nil)
        store.openFileLink(URL(string: "file:///Users/demo/scratch/b/index.html")!)
        let second = try #require(store.filePreviewSessionID)
        #expect(second != first)

        #expect(store.openReviewQueueLink("/Users/demo/scratch/c/index.html"))
        #expect(store.filePreviewSessionID == second)

        await store.unpair()
        #expect(store.filePreviewSessionID == nil)
    }
}
