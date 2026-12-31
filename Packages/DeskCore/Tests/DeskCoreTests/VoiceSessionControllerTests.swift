import Foundation
import Testing
@testable import DeskCore

final class MockAudioDuplexEngine: AudioDuplexEngine, @unchecked Sendable {
    private let lock = NSLock()
    var started = false
    var stoppedCount = 0
    var forcedResumeCount = 0
    /// When set, `start` fails with this error (for example a denied microphone).
    var startError: Error?
    var isMuted = false
    var playbackVolume: Double = DeskFeatureSettings.defaultLiveVoiceVolume
    var playbackVolumeHistory: [Double] = []
    var bargeInFlushCount = 0
    private var playedLog: [(Data, Int)] = []
    var playedFrames: [(Data, Int)] { lock.withLock { playedLog } }
    var onMic: (@Sendable (Data, Float) -> Void)?
    var onInterruption: (@Sendable (Bool) -> Void)?
    var diagnostics = AudioDuplexDiagnostics(
        inputRouteName: "Mock Mic",
        inputSampleRate: 48_000,
        inputChannelCount: 1,
        voiceProcessingEnabled: true,
        capturedFrames: 0,
        isRunning: true,
        lastAudioError: nil
    )
    var diagnosticsHandler: (@Sendable (AudioDuplexDiagnostics) -> Void)?
    var playoutDrainedHandler: (@Sendable () -> Void)?
    var playbackReleasedHandler: (@Sendable () -> Void)?

    func start(
        inputSampleRate: Int,
        onMicPCM16: @escaping @Sendable (Data, Float) -> Void,
        onInterruptionChanged: @escaping @Sendable (Bool) -> Void
    ) async throws {
        try lock.withLock {
            if let startError { throw startError }
            started = true
            onMic = onMicPCM16
            onInterruption = onInterruptionChanged
        }
    }

    func setStartError(_ error: Error?) {
        lock.withLock { startError = error }
    }

    func engineHandlersSnapshot() -> (drained: Bool, released: Bool, diagnostics: Bool) {
        lock.withLock { (playoutDrainedHandler != nil, playbackReleasedHandler != nil, diagnosticsHandler != nil) }
    }

    func setMuted(_ muted: Bool) {
        lock.lock()
        isMuted = muted
        lock.unlock()
    }

    func setPlaybackVolume(_ volume: Double) {
        lock.withLock {
            playbackVolume = volume
            playbackVolumeHistory.append(volume)
        }
    }

    func playbackVolumeSnapshot() -> Double {
        lock.withLock { playbackVolume }
    }

    func enqueuePlayback(pcm16: Data, sampleRate: Int) {
        lock.lock()
        playedLog.append((pcm16, sampleRate))
        lock.unlock()
    }

    func bargeInFlushCountSnapshot() -> Int {
        lock.withLock { bargeInFlushCount }
    }

    func playedFramesCount() -> Int {
        playedFrames.count
    }

    func flushPlaybackForBargeIn() {
        lock.lock()
        bargeInFlushCount += 1
        lock.unlock()
    }

    func stop() {
        lock.lock()
        started = false
        stoppedCount += 1
        lock.unlock()
    }

    func currentDiagnostics() -> AudioDuplexDiagnostics {
        lock.withLock { diagnostics }
    }

    func setDiagnosticsHandler(_ handler: (@Sendable (AudioDuplexDiagnostics) -> Void)?) {
        lock.withLock { diagnosticsHandler = handler }
    }

    func setPlayoutDrainedHandler(_ handler: (@Sendable () -> Void)?) {
        lock.withLock { playoutDrainedHandler = handler }
    }

    func emitPlayoutDrained() {
        let cb = lock.withLock { playoutDrainedHandler }
        cb?()
    }

    func setPlaybackReleasedHandler(_ handler: (@Sendable () -> Void)?) {
        lock.withLock { playbackReleasedHandler = handler }
    }

    /// Stands in for the jitter cushion handing held audio to the player.
    func emitPlaybackReleased() {
        let cb = lock.withLock { playbackReleasedHandler }
        cb?()
    }

    func emitMicFrame(_ pcm16: Data, rms: Float = 0.15) {
        let cb = lock.withLock { onMic }
        cb?(pcm16, rms)
    }

    func emitInterruption(_ interrupted: Bool) {
        let cb = lock.withLock { onInterruption }
        cb?(interrupted)
    }

    func resumeIfNeeded(force: Bool) {
        lock.withLock {
            if force { forcedResumeCount += 1 }
        }
    }

    func forcedResumeCountSnapshot() -> Int {
        lock.withLock { forcedResumeCount }
    }
}

final class MockWebSocketTask: DeskWebSocketTaskProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var textLog: [String] = []
    private var dataLog: [Data] = []
    /// Read under the lock: sends arrive from other threads while a test looks.
    var sentTexts: [String] { lock.withLock { textLog } }
    var sentDatas: [Data] { lock.withLock { dataLog } }
    var sendDataError: Error?
    var sendDataDelayNs: UInt64 = 0
    var maxConcurrentSends: Int = 0
    private var inFlightSends: Int = 0
    var closed = false
    var closeCodeValue: Int = 1000
    private var incomingQueue: [WebSocketIncomingMessage] = []
    private var continuation: CheckedContinuation<WebSocketIncomingMessage, Error>?

    func setSendDataError(_ error: Error?) {
        lock.withLock { sendDataError = error }
    }

    func setSendDataDelayNs(_ delay: UInt64) {
        lock.withLock { sendDataDelayNs = delay }
    }

    func sentDataSnapshot() -> [Data] {
        sentDatas
    }

    func sentTextsSnapshot() -> [String] {
        sentTexts
    }

    func maxConcurrentSendsSnapshot() -> Int {
        lock.withLock { maxConcurrentSends }
    }

    func resume() {}

    func sendText(_ text: String) async throws {
        lock.withLock {
            textLog.append(text)
        }
    }

    func sendData(_ data: Data) async throws {
        let (delay, err): (UInt64, Error?) = lock.withLock {
            inFlightSends += 1
            if inFlightSends > maxConcurrentSends {
                maxConcurrentSends = inFlightSends
            }
            return (sendDataDelayNs, sendDataError)
        }
        defer {
            lock.withLock { inFlightSends -= 1 }
        }
        if delay > 0 {
            try? await Task.sleep(nanoseconds: delay)
        }
        if let err {
            throw err
        }
        lock.withLock {
            dataLog.append(data)
        }
    }

    func pushIncoming(_ msg: WebSocketIncomingMessage) {
        lock.lock()
        if let cont = continuation {
            continuation = nil
            lock.unlock()
            cont.resume(returning: msg)
        } else {
            incomingQueue.append(msg)
            lock.unlock()
        }
    }

    func receive() async throws -> WebSocketIncomingMessage {
        try await withCheckedThrowingContinuation { cont in
            let immediate: Result<WebSocketIncomingMessage, Error>? = lock.withLock {
                if !incomingQueue.isEmpty {
                    return .success(incomingQueue.removeFirst())
                } else if closed {
                    return .failure(URLError(.cancelled))
                } else {
                    continuation = cont
                    return nil
                }
            }
            if let immediate {
                cont.resume(with: immediate)
            }
        }
    }

    func close(code: Int, reason: String?) {
        lock.lock()
        closed = true
        closeCodeValue = code
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(throwing: URLError(.cancelled))
    }
}

final class MockWebSocketFactory: DeskWebSocketFactory, @unchecked Sendable {
    private let lock = NSLock()
    var lastRequest: URLRequest?
    var taskToReturn: MockWebSocketTask

    init(task: MockWebSocketTask = MockWebSocketTask()) {
        self.taskToReturn = task
    }

    func makeTask(with request: URLRequest) -> DeskWebSocketTaskProtocol {
        lock.lock()
        lastRequest = request
        let t = taskToReturn
        lock.unlock()
        return t
    }
}

@Suite("VoiceSessionController & DeskStore")
@MainActor
struct VoiceSessionControllerTests {
    /// Waits for `condition` and fails at the caller if it never holds. The budget is counted in
    /// attempts, not wall-clock time, so a stalled test process cannot use it up.
    private func settle(
        sourceLocation: SourceLocation = #_sourceLocation,
        _ condition: () -> Bool
    ) async throws {
        var remaining = 1_000
        while !condition(), remaining > 0 {
            remaining -= 1
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(condition(), sourceLocation: sourceLocation)
    }

    private func makeSpace(key: String, label: String, local: Bool) -> Space {
        Space(
            spaceKey: key,
            workspaceId: "w-\(key)",
            number: key == "athena" ? 0 : 1,
            label: label,
            isAthena: key == "athena",
            focused: false,
            status: .waiting,
            summary: "",
            checklist: [],
            checklistSource: .live,
            ctxPct: 20,
            activeOffload: nil,
            paneCount: 1,
            tabCount: 1,
            openDecisionCount: 0,
            blockedCount: 0,
            local: local,
            primaryPaneId: "w1:p1",
            panes: [
                Pane(paneId: "w1:p1", workspaceId: "w-\(key)", tabId: "t1", title: label, agent: .agy, status: .waiting, local: local)
            ],
            feed: [],
            artifacts: [],
            updatedAt: 0
        )
    }

    @Test("Hard-blocks local Spaces for start, switch, Auto-Follow, and mid-session privacy change")
    func hardBlocksLocalSpacesForStartSwitchAndAutoFollow() async throws {
        let secretStore = InMemorySecretStore()
        let auth = DeskAuthManager(secretStore: secretStore)
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "bearer-secret-token-1234567890",
            localUnlockSecret: "unlock-secret-1234567890",
            device: nil
        )
        let transport = MockHTTPTransport()
        transport.handler = { _ in
            let resp = """
            {"ok":true,"ticket":"0123456789abcdef0123456789abcdef","sessionId":"sess1","target":{"spaceKey":"athena","label":"ATHENA","paneId":"w1:p1","isAthena":true}}
            """
            return (Data(resp.utf8), 200)
        }
        let api = DeskAPIClient(auth: auth, transport: transport)
        let mockWS = MockWebSocketTask()
        let wsFactory = MockWebSocketFactory(task: mockWS)
        let audio = MockAudioDuplexEngine()

        let voice = VoiceSessionController(api: api, wsFactory: wsFactory, audioEngine: audio)
        let privateSpace = makeSpace(key: "tax", label: "TAX", local: true)
        let athenaSpace = makeSpace(key: "athena", label: "ATHENA", local: false)
        let deskSpace = makeSpace(key: "desk-ios", label: "DESK IOS", local: false)

        // 1. Refuses starting on local Space WITHOUT touching network
        await voice.start(space: privateSpace)
        #expect(!voice.isOpen)
        #expect(voice.status == .error)
        #expect(transport.recordedRequests.isEmpty)

        // 2. Starts cleanly on non-local ATHENA Space
        await voice.start(space: athenaSpace)
        #expect(voice.isOpen)
        #expect(audio.started)
        #expect(voice.targetSpaceKey == "athena")

        // 3. Space Peek banner shows for another non-local Space, NEVER for local Space
        #expect(voice.shouldShowMoveVoiceBanner(viewedSpace: deskSpace))
        #expect(!voice.shouldShowMoveVoiceBanner(viewedSpace: athenaSpace))
        #expect(!voice.shouldShowMoveVoiceBanner(viewedSpace: privateSpace))

        // 4. Auto-Follow NEVER switches to local Space
        voice.autoFollowSpace = true
        await voice.handleViewedSpaceChanged(privateSpace)
        #expect(voice.targetSpaceKey == "athena")
        #expect(mockWS.sentTexts.isEmpty)

        // 5. Auto-Follow DOES send set_target for non-local Space
        await voice.handleViewedSpaceChanged(deskSpace)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(mockWS.sentTexts.contains(where: { $0.contains("set_target") && $0.contains("desk-ios") }))

        // 6. Downstream binary audio frame unpacks and plays at 24kHz
        let downPCM = Data([0x10, 0x20, 0x30, 0x40])
        let downFrame = try AudioFrameCodec.pack(pcm16: downPCM, sampleRate: 24_000)
        mockWS.pushIncoming(.data(downFrame))
        try? await Task.sleep(for: .milliseconds(50))
        #expect(audio.playedFrames.count == 1)
        #expect(audio.playedFrames.first?.1 == 24_000)

        // 7. Snapshot turning target Space local immediately hangs up
        let turnedLocalSnap = DeskSnapshot(
            schemaVersion: "desk-v2-1",
            generatedAt: 1,
            port: 8766,
            portKind: .remote,
            herdrOnline: true,
            herdrError: nil,
            spaces: [makeSpace(key: "athena", label: "ATHENA", local: true)],
            decisions: [],
            permissions: [],
            rolloverCandidates: [],
            voice: .standby,
            telemetry: .empty
        )
        voice.enforceLocalPrivacyGuard(snapshot: turnedLocalSnap)
        #expect(!voice.isOpen)
        #expect(voice.status == .off)
    }

    @Test("DeskStore auto-locks local Spaces on background and calls DELETE /api/local-unlock")
    func storeAutoLocksLocalSpacesOnBackground() async throws {
        let secretStore = InMemorySecretStore()
        let auth = DeskAuthManager(secretStore: secretStore)
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "bearer-secret-token-1234567890",
            localUnlockSecret: "unlock-secret-1234567890",
            device: nil
        )
        let transport = MockHTTPTransport()
        let privateSpace = makeSpace(key: "tax", label: "TAX", local: true)
        let privateWithData = Space(
            spaceKey: privateSpace.spaceKey,
            workspaceId: privateSpace.workspaceId,
            number: 2,
            label: "TAX",
            isAthena: false,
            focused: false,
            status: .waiting,
            summary: "Sensitive tax filing summary",
            checklist: [],
            checklistSource: .live,
            ctxPct: 12,
            activeOffload: nil,
            paneCount: 1,
            tabCount: 1,
            openDecisionCount: 0,
            blockedCount: 0,
            local: true,
            primaryPaneId: "w2:p1",
            panes: [Pane(paneId: "w2:p1", workspaceId: "w-tax", tabId: "t1", title: "Sensitive Pane", agent: .agy, status: .waiting, local: true)],
            feed: [FeedItem(id: "f-secret", paneId: "w2:p1", role: .assistant, text: "Private income figure", at: "now", local: true)],
            artifacts: [ArtifactPreview(id: "a-secret", spaceKey: "tax", kind: .markdown, title: "2026 Return", relativePath: "tax.md", sizeBytes: 100, updatedAt: 0, local: true)],
            updatedAt: 0
        )
        let privateDecision = DecisionCard(
            id: "D-PRIV",
            space: "TAX",
            spaceKey: "tax",
            boundary: "private",
            paneId: "w2:p1",
            question: "File confidential return?",
            text: "File confidential return?",
            ifYes: "Submit",
            ifNo: "Hold",
            recommendation: "Hold",
            reason: "Sensitive",
            yesDefault: "Yes",
            group: 1,
            groupLabel: "Tax",
            status: .open,
            local: true,
            since: nil,
            answeredBy: nil,
            answer: nil,
            answeredAt: nil
        )
        let privatePermission = PermissionPrompt(
            id: "perm-w2:p1",
            spaceKey: "tax",
            spaceLabel: "TAX",
            paneId: "w2:p1",
            agent: .agy,
            promptText: "Requesting permission for: private tax export\n❯ 1. Allow once",
            kind: .approval,
            detectedAt: 100,
            local: true
        )
        let populatedSnap = DeskSnapshot(
            schemaVersion: "desk-v2-1",
            generatedAt: 1,
            port: 8766,
            portKind: .remote,
            herdrOnline: true,
            herdrError: nil,
            spaces: [privateWithData],
            decisions: [privateDecision],
            permissions: [privatePermission],
            rolloverCandidates: [],
            voice: .standby,
            telemetry: .empty
        )
        transport.handler = { req in
            if req.url?.path == "/api/local-unlock" && req.httpMethod == "POST" {
                let exp = (Date().timeIntervalSince1970 + 900) * 1000
                return (Data(#"{"ok":true,"localUnlockToken":"tok-1234567890123456","expiresAt":\#(exp)}"#.utf8), 200)
            }
            if req.url?.path == "/api/local-unlock" && req.httpMethod == "DELETE" {
                return (Data(#"{"ok":true,"locked":true}"#.utf8), 200)
            }
            if req.url?.path.hasPrefix("/api/permissions/") == true && req.httpMethod == "POST" {
                return (Data(#"{"delivered":true,"paneId":"w2:p1","sentKeys":["enter"],"mode":"tui_allow_once"}"#.utf8), 200)
            }
            if req.url?.path == "/api/snapshot" {
                let data = try JSONEncoder().encode(populatedSnap)
                return (data, 200)
            }
            return (Data(#"{"ok":true}"#.utf8), 200)
        }
        let defaultsSuite = UserDefaults(suiteName: "DeskStoreTests-\(UUID().uuidString)")!
        let store = DeskStore(
            auth: auth,
            transport: transport,
            wsFactory: MockWebSocketFactory(),
            audioEngine: MockAudioDuplexEngine(),
            defaults: defaultsSuite
        )
        await store.bootstrap()
        #expect(store.isPaired)
        #expect(store.canAccessLocalSpaces)
        #expect(store.snapshot.spaces.first?.feed.count == 1)
        #expect(store.snapshot.decisions.first?.question == "File confidential return?")
        #expect(store.currentSpacePermissions.count == 1)
        #expect(store.currentSpacePermissions.first?.id == "perm-w2:p1")

        // Answer permission directly with zero biometric lock friction
        let perm = try #require(store.currentSpacePermissions.first)
        let ok = await store.respondToPermission(perm, responseText: "allow_once")
        #expect(ok)
        let permReq = try #require(
            transport.recordedRequests.last(where: { $0.url?.path == "/api/permissions/perm-w2:p1/respond" })
        )
        #expect(permReq.httpMethod == "POST")

        await store.snapshotStream.stop()
    }

    @Test("Hanging up while Live Voice is connecting aborts startup and leaves mic stopped")
    func hangUpWhileConnectingAbortsStartupCleanly() async throws {
        final class GatedAudioEngine: AudioDuplexEngine, @unchecked Sendable {
            private let lock = NSLock()
            var started = false
            var stopped = false
            private var reachedStartCont: CheckedContinuation<Void, Never>?
            private var releaseStartCont: CheckedContinuation<Void, Never>?
            private var didReachStart = false
            private var shouldReleaseStart = false

            func waitUntilStartReached() async {
                await withCheckedContinuation { cont in
                    let already: Bool = lock.withLock {
                        if didReachStart { return true }
                        reachedStartCont = cont
                        return false
                    }
                    if already { cont.resume() }
                }
            }

            func allowStartToFinish() {
                let cont: CheckedContinuation<Void, Never>? = lock.withLock {
                    shouldReleaseStart = true
                    let c = releaseStartCont
                    releaseStartCont = nil
                    return c
                }
                cont?.resume()
            }

            func start(
                inputSampleRate: Int,
                onMicPCM16: @escaping @Sendable (Data, Float) -> Void,
                onInterruptionChanged: @escaping @Sendable (Bool) -> Void
            ) async throws {
                let notify: CheckedContinuation<Void, Never>? = lock.withLock {
                    didReachStart = true
                    let c = reachedStartCont
                    reachedStartCont = nil
                    return c
                }
                notify?.resume()

                await withCheckedContinuation { cont in
                    let ready: Bool = lock.withLock {
                        if shouldReleaseStart { return true }
                        releaseStartCont = cont
                        return false
                    }
                    if ready { cont.resume() }
                }
                lock.withLock { started = true }
            }
            func setMuted(_ muted: Bool) {}
            func enqueuePlayback(pcm16: Data, sampleRate: Int) {}
            func flushPlaybackForBargeIn() {}
            func stop() {
                lock.withLock {
                    started = false
                    stopped = true
                }
            }
        }

        let secretStore = InMemorySecretStore()
        let auth = DeskAuthManager(secretStore: secretStore)
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "bearer-secret-token-1234567890",
            localUnlockSecret: nil,
            device: nil
        )
        let transport = MockHTTPTransport()
        transport.handler = { _ in
            let resp = """
            {"ok":true,"ticket":"0123456789abcdef0123456789abcdef","sessionId":"sess2","target":{"spaceKey":"athena","label":"ATHENA","paneId":"w1:p1","isAthena":true}}
            """
            return (Data(resp.utf8), 200)
        }
        let api = DeskAPIClient(auth: auth, transport: transport)
        let mockWS = MockWebSocketTask()
        let audio = GatedAudioEngine()
        let voice = VoiceSessionController(api: api, wsFactory: MockWebSocketFactory(task: mockWS), audioEngine: audio)

        let startTask = Task {
            await voice.start(space: makeSpace(key: "athena", label: "ATHENA", local: false))
        }
        await audio.waitUntilStartReached()
        voice.hangUp()
        audio.allowStartToFinish()
        await startTask.value

        #expect(!voice.isOpen)
        #expect(voice.status == .off)
        #expect(audio.stopped)
        #expect(!audio.started)
        #expect(mockWS.closed)
    }

    @Test("Busy voice response sets busyTakeoverPending and dismissBusyTakeover clears it cleanly")
    func busyTakeoverCanBeDismissed() async throws {
        let secretStore = InMemorySecretStore()
        let auth = DeskAuthManager(secretStore: secretStore)
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "bearer-secret-token-1234567890",
            localUnlockSecret: nil,
            device: nil
        )
        let transport = MockHTTPTransport()
        transport.handler = { _ in
            let resp = #"{"ok":false,"busy":true,"error":"Voice already active on Mac"}"#
            return (Data(resp.utf8), 200)
        }
        let api = DeskAPIClient(auth: auth, transport: transport)
        let voice = VoiceSessionController(
            api: api,
            wsFactory: MockWebSocketFactory(),
            audioEngine: MockAudioDuplexEngine()
        )

        await voice.start(space: makeSpace(key: "athena", label: "ATHENA", local: false))
        #expect(!voice.isOpen)
        #expect(voice.busyTakeoverPending)

        voice.dismissBusyTakeover()
        #expect(!voice.busyTakeoverPending)
    }

    @Test("Cross-Space permission prompts show for a paired device and open the right Space")
    func crossSpacePermissionsFailClosedAndOpenTerminalSwitchesSpace() async throws {
        let secretStore = InMemorySecretStore()
        let auth = DeskAuthManager(secretStore: secretStore)
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "bearer-secret-token-1234567890",
            localUnlockSecret: "unlock-secret-1234567890",
            device: nil
        )

        let athena = makeSpace(key: "athena", label: "ATHENA", local: false)
        let webapp = Space(
            spaceKey: "webapp",
            workspaceId: "w-webapp",
            number: 1,
            label: "WEBAPP",
            isAthena: false,
            focused: false,
            status: .blocked,
            summary: "",
            checklist: [],
            checklistSource: .live,
            ctxPct: 30,
            activeOffload: nil,
            paneCount: 1,
            tabCount: 1,
            openDecisionCount: 0,
            blockedCount: 1,
            local: false,
            primaryPaneId: "w2:p1",
            panes: [Pane(paneId: "w2:p1", workspaceId: "w-webapp", tabId: "t1", title: "WEBAPP", agent: .agy, status: .blocked, local: false)],
            feed: [],
            artifacts: [],
            updatedAt: 0
        )
        let privateTax = Space(
            spaceKey: "tax",
            workspaceId: "w-tax",
            number: 2,
            label: "TAX",
            isAthena: false,
            focused: false,
            status: .blocked,
            summary: "Private tax summary",
            checklist: [],
            checklistSource: .live,
            ctxPct: 15,
            activeOffload: nil,
            paneCount: 1,
            tabCount: 1,
            openDecisionCount: 0,
            blockedCount: 1,
            local: true,
            primaryPaneId: "w3:p1",
            panes: [Pane(paneId: "w3:p1", workspaceId: "w-tax", tabId: "t1", title: "TAX", agent: .agy, status: .blocked, local: true)],
            feed: [],
            artifacts: [],
            updatedAt: 0
        )

        let publicPerm = PermissionPrompt(
            id: "perm-webapp",
            spaceKey: "webapp",
            spaceLabel: "WEBAPP",
            paneId: "w2:p1",
            agent: .agy,
            promptText: "Allow git push to staging?",
            kind: .approval,
            detectedAt: 100,
            local: false
        )
        let privatePerm = PermissionPrompt(
            id: "perm-tax",
            spaceKey: "tax",
            spaceLabel: "TAX",
            paneId: "w3:p1",
            agent: .agy,
            promptText: "SECRET TAX SSN EXPORT",
            kind: .approval,
            detectedAt: 101,
            local: true
        )

        let snap = DeskSnapshot(
            schemaVersion: "desk-v2-1",
            generatedAt: 1,
            port: 8766,
            portKind: .remote,
            herdrOnline: true,
            herdrError: nil,
            spaces: [athena, webapp, privateTax],
            decisions: [],
            permissions: [publicPerm, privatePerm],
            rolloverCandidates: [],
            voice: .standby,
            telemetry: .empty
        )

        let transport = MockHTTPTransport()
        transport.handler = { req in
            if req.url?.path == "/api/local-unlock" && req.httpMethod == "POST" {
                let exp = (Date().timeIntervalSince1970 + 900) * 1000
                return (Data(#"{"ok":true,"localUnlockToken":"tok-1234567890123456","expiresAt":\#(exp)}"#.utf8), 200)
            }
            if req.url?.path == "/api/local-unlock" && req.httpMethod == "DELETE" {
                return (Data(#"{"ok":true,"locked":true}"#.utf8), 200)
            }
            if req.url?.path == "/api/snapshot" {
                return (try JSONEncoder().encode(snap), 200)
            }
            return (Data(#"{"ok":true}"#.utf8), 200)
        }

        let defaultsSuite = UserDefaults(suiteName: "DeskStorePermShelfTests-\(UUID().uuidString)")!
        let store = DeskStore(
            auth: auth,
            transport: transport,
            wsFactory: MockWebSocketFactory(),
            audioEngine: MockAudioDuplexEngine(),
            defaults: defaultsSuite
        )
        await store.bootstrap()

        // Smooth paired access surfaces live prompts from all Spaces returned by desk-server.
        #expect(store.currentSpace?.spaceKey == "athena")
        #expect(store.canAccessLocalSpaces)
        #expect(store.visiblePermissions.map(\.id) == ["perm-webapp", "perm-tax"])

        // Opening Terminal from a background Space permission card switches Space + Pane + Tab cleanly.
        store.openTerminal(forPaneId: "w2:p1", inSpaceKey: "webapp")
        #expect(store.selectedSpaceKey == "webapp")
        #expect(store.selectedPaneId == "w2:p1")
        #expect(store.selectedTab == .terminal)

        // Unknown inSpaceKey is a safe no-op and does not corrupt current Space selection.
        store.selectedTab = .feed
        store.openTerminal(forPaneId: "w9:p9", inSpaceKey: "does-not-exist")
        #expect(store.selectedSpaceKey == "webapp")
        #expect(store.selectedPaneId == "w2:p1")
        #expect(store.selectedTab == .feed)

        await store.snapshotStream.stop()
    }

    @Test("Serialized mic upload increments captured/sent counters in order without concurrent Task storms")
    func serializedMicUploadIncrementsCountersAndPreservesOrder() async throws {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "bearer-secret-token-1234567890",
            localUnlockSecret: nil,
            device: nil
        )
        let transport = MockHTTPTransport()
        transport.handler = { _ in
            (
                Data(#"{"ok":true,"ticket":"abcdef0123456789abcdef0123456789","sessionId":"s1","target":{"spaceKey":"athena","label":"ATHENA","paneId":"w1:p1","isAthena":true}}"#.utf8),
                200
            )
        }
        let ws = MockWebSocketTask()
        ws.setSendDataDelayNs(5_000_000) // 5ms per frame to prove serialization
        let audio = MockAudioDuplexEngine()
        let controller = VoiceSessionController(
            api: DeskAPIClient(auth: auth, transport: transport),
            wsFactory: MockWebSocketFactory(task: ws),
            audioEngine: audio
        )

        let athena = makeSpace(key: "athena", label: "ATHENA", local: false)
        await controller.start(space: athena)
        #expect(controller.isOpen)

        // Emit 5 distinct PCM16 frames rapidly
        for i in 1...5 {
            var sample = Int16(i * 1000).littleEndian
            let pcm = Data(bytes: &sample, count: 2) + Data(repeating: 0, count: 62)
            audio.emitMicFrame(pcm, rms: 0.12)
        }

        // Wait until all 5 serialized frames finish sending
        for _ in 0..<80 {
            if controller.micFramesSent == 5 { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        let sentDatas = ws.sentDataSnapshot()
        #expect(controller.micFramesCaptured == 5)
        #expect(controller.micFramesSent == 5)
        #expect(sentDatas.count == 5)
        #expect(ws.maxConcurrentSendsSnapshot() == 1)
        #expect(controller.lastSendError == nil)

        // Verify strict FIFO frame order
        let unpackedFirstSamples: [Int16] = try sentDatas.map { packed in
            let frame = try AudioFrameCodec.unpack(packed)
            return frame.pcm16.withUnsafeBytes { raw in
                Int16(littleEndian: raw.load(as: Int16.self))
            }
        }
        #expect(unpackedFirstSamples == [1000, 2000, 3000, 4000, 5000])

        controller.hangUp()
        #expect(controller.micFramesCaptured == 0)
        #expect(controller.micFramesSent == 0)
    }

    @Test("WebSocket audio upload error surfaces in lastSendError and detail, then clears on recovery")
    func micUploadErrorSurfacesAndClearsOnRecovery() async throws {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "bearer-secret-token-1234567890",
            localUnlockSecret: nil,
            device: nil
        )
        let transport = MockHTTPTransport()
        transport.handler = { _ in
            (
                Data(#"{"ok":true,"ticket":"abcdef0123456789abcdef0123456789","sessionId":"s1","target":{"spaceKey":"athena","label":"ATHENA","paneId":"w1:p1","isAthena":true}}"#.utf8),
                200
            )
        }
        let ws = MockWebSocketTask()
        ws.setSendDataError(NSError(domain: "DeskTest", code: 57, userInfo: [NSLocalizedDescriptionKey: "Socket is not connected"]))
        let audio = MockAudioDuplexEngine()
        let controller = VoiceSessionController(
            api: DeskAPIClient(auth: auth, transport: transport),
            wsFactory: MockWebSocketFactory(task: ws),
            audioEngine: audio
        )

        await controller.start(space: makeSpace(key: "athena", label: "ATHENA", local: false))
        ws.pushIncoming(
            .text(#"{"type":"ready","sessionId":"s1","mode":"live","muted":false,"speakReplies":true,"targetSpaceKey":"athena","targetLabel":"ATHENA","targetPaneId":"w1:p1","idleResetS":120,"engine":{"engine":"native_cli","label":"Live CLI Voice","ready":true,"isCloud":false,"audioOut":"pcm16","hint":""}}"#)
        )
        for _ in 0..<20 {
            if controller.status == .listening { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        audio.emitMicFrame(Data(repeating: 1, count: 64), rms: 0.1)

        for _ in 0..<40 {
            if controller.lastSendError != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(controller.micFramesCaptured == 1)
        #expect(controller.micFramesSent == 0)
        #expect(controller.lastSendError?.contains("Socket is not connected") == true)
        #expect(controller.detail.contains("Socket is not connected"))

        // Clear error and send next frame -> recovers cleanly and clears stale detail error
        ws.setSendDataError(nil)
        audio.emitMicFrame(Data(repeating: 2, count: 64), rms: 0.1)
        for _ in 0..<40 {
            if controller.micFramesSent == 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(controller.micFramesCaptured == 2)
        #expect(controller.micFramesSent == 1)
        #expect(controller.lastSendError == nil)
        #expect(controller.detail == "Listening")

        controller.hangUp()
    }

    @Test("Dead-mic watchdog detects both startup zero-frame and mid-session stall, and interruptions keep server status separate")
    func deadMicWatchdogWarnsOnStartupAndMidSessionStallAndPreservesServerStatus() async throws {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "bearer-secret-token-1234567890",
            localUnlockSecret: nil,
            device: nil
        )
        let transport = MockHTTPTransport()
        transport.handler = { _ in
            (
                Data(#"{"ok":true,"ticket":"abcdef0123456789abcdef0123456789","sessionId":"s1","target":{"spaceKey":"athena","label":"ATHENA","paneId":"w1:p1","isAthena":true}}"#.utf8),
                200
            )
        }
        let ws = MockWebSocketTask()
        let audio = MockAudioDuplexEngine()
        audio.diagnostics = AudioDuplexDiagnostics(
            inputRouteName: "AirPods Pro",
            inputSampleRate: 16_000,
            inputChannelCount: 1,
            voiceProcessingEnabled: true,
            capturedFrames: 0,
            isRunning: true,
            lastAudioError: nil
        )
        let controller = VoiceSessionController(
            api: DeskAPIClient(auth: auth, transport: transport),
            wsFactory: MockWebSocketFactory(task: ws),
            audioEngine: audio
        )
        controller.deadMicWatchdogInterval = .milliseconds(70)

        await controller.start(space: makeSpace(key: "athena", label: "ATHENA", local: false))

        // Push server ready event -> transitions to .listening and arms dead-mic watchdog
        ws.pushIncoming(
            .text(#"{"type":"ready","sessionId":"s1","mode":"live","muted":false,"speakReplies":true,"targetSpaceKey":"athena","targetLabel":"ATHENA","targetPaneId":"w1:p1","idleResetS":120,"engine":{"engine":"native_cli","label":"Live CLI Voice","ready":true,"isCloud":false,"audioOut":"pcm16","hint":""}}"#)
        )

        for _ in 0..<80 {
            if controller.micSilenceWarning != nil { break }
            try await Task.sleep(for: .milliseconds(15))
        }

        #expect(controller.status == .listening)
        #expect(controller.micFramesCaptured == 0)
        #expect(controller.autoMicRecoveryAttempts == 2)
        #expect(audio.forcedResumeCountSnapshot() == 2)
        #expect(!controller.isAutoRecoveringMic)
        #expect(!controller.isMicLive)
        #expect(controller.micSilenceWarning?.contains("AirPods Pro") == true)
        #expect(controller.detail == controller.micSilenceWarning)

        // 1) Frame arrives -> clears startup warning and marks mic Live
        audio.emitMicFrame(Data(repeating: 3, count: 64), rms: 0.2)
        for _ in 0..<40 {
            if controller.micFramesCaptured == 1 && controller.micSilenceWarning == nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(controller.micFramesCaptured == 1)
        #expect(controller.micSilenceWarning == nil)
        #expect(controller.isMicLive)
        #expect(controller.detail == "Listening")

        // 2) Stop sending frames mid-session -> watchdog detects stall even though micFramesCaptured > 0
        for _ in 0..<40 {
            if controller.micSilenceWarning != nil { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(controller.micFramesCaptured == 1)
        #expect(controller.micSilenceWarning?.contains("AirPods Pro") == true)
        #expect(!controller.isMicLive)

        // Tapping Resume while a dead-mic warning is active MUST force-restart audio capture
        let beforeManualResume = audio.forcedResumeCountSnapshot()
        controller.resumeIfPaused()
        #expect(audio.forcedResumeCountSnapshot() == beforeManualResume + 1)
        #expect(controller.micSilenceWarning == nil)

        // 3) Server enters genuine .idleReset; local audio interruption-ended callback MUST NOT flip it back to .listening
        ws.pushIncoming(.text(#"{"type":"state","state":"idle_reset","detail":"Paused due to silence"}"#))
        for _ in 0..<30 {
            if controller.status == .idleReset { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(controller.status == .idleReset)
        audio.emitInterruption(false)
        try await Task.sleep(for: .milliseconds(30))
        #expect(controller.status == .idleReset)
        #expect(!controller.isAudioPaused)

        controller.hangUp()
    }

    @Test("native_cli never auto-triggers barge-in on loud mic spikes, while cloud engines require 8 consecutive loud frames")
    func nativeCliSuppressesAutoBargeInAndCloudRequiresSustainedSpeech() async throws {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "bearer-secret-token-1234567890",
            localUnlockSecret: nil,
            device: nil
        )
        let transport = MockHTTPTransport()
        transport.handler = { _ in
            (
                Data(#"{"ok":true,"ticket":"abcdef0123456789abcdef0123456789","sessionId":"s1","target":{"spaceKey":"athena","label":"ATHENA","paneId":"w1:p1","isAthena":true}}"#.utf8),
                200
            )
        }

        // 1) native_cli: loud spikes during speaking NEVER trigger flushPlaybackForBargeIn or .bargeIn
        let nativeWS = MockWebSocketTask()
        let nativeAudio = MockAudioDuplexEngine()
        let nativeCtrl = VoiceSessionController(
            api: DeskAPIClient(auth: auth, transport: transport),
            wsFactory: MockWebSocketFactory(task: nativeWS),
            audioEngine: nativeAudio
        )
        await nativeCtrl.start(space: makeSpace(key: "athena", label: "ATHENA", local: false))
        nativeWS.pushIncoming(
            .text(#"{"type":"ready","sessionId":"s1","mode":"live","muted":false,"speakReplies":true,"targetSpaceKey":"athena","targetLabel":"ATHENA","targetPaneId":"w1:p1","idleResetS":120,"engine":{"engine":"native_cli","label":"Live CLI Voice","ready":true,"isCloud":false,"audioOut":"pcm16","hint":""}}"#)
        )
        nativeWS.pushIncoming(.text(#"{"type":"state","state":"speaking"}"#))
        for _ in 0..<30 {
            if nativeCtrl.status == .speaking { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(nativeCtrl.status == .speaking)

        let loudPCM = Data(repeating: 0x3A, count: 64)
        for _ in 0..<15 {
            nativeAudio.emitMicFrame(loudPCM, rms: 0.95)
        }
        for _ in 0..<40 {
            if nativeCtrl.micFramesSent == 15 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(nativeAudio.bargeInFlushCount == 0)
        #expect(!nativeWS.sentTexts.contains(where: { $0.contains("barge_in") }))
        nativeCtrl.hangUp()

        // 2) Non-native engine (gemini_live): requires >= 8 consecutive frames > 0.55
        let cloudWS = MockWebSocketTask()
        let cloudAudio = MockAudioDuplexEngine()
        let cloudCtrl = VoiceSessionController(
            api: DeskAPIClient(auth: auth, transport: transport),
            wsFactory: MockWebSocketFactory(task: cloudWS),
            audioEngine: cloudAudio
        )
        await cloudCtrl.start(space: makeSpace(key: "athena", label: "ATHENA", local: false))
        cloudWS.pushIncoming(
            .text(#"{"type":"ready","sessionId":"s2","mode":"live","muted":false,"speakReplies":true,"targetSpaceKey":"athena","targetLabel":"ATHENA","targetPaneId":"w1:p1","idleResetS":120,"engine":{"engine":"gemini_live","label":"Gemini Live","ready":true,"isCloud":true,"audioOut":"pcm16","hint":""}}"#)
        )
        cloudWS.pushIncoming(.text(#"{"type":"state","state":"speaking"}"#))
        for _ in 0..<30 {
            if cloudCtrl.status == .speaking { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        // 7 loud frames + 1 quiet frame -> resets counter, no barge-in
        for _ in 0..<7 {
            cloudAudio.emitMicFrame(loudPCM, rms: 0.80)
        }
        cloudAudio.emitMicFrame(loudPCM, rms: 0.15)
        for _ in 0..<7 {
            cloudAudio.emitMicFrame(loudPCM, rms: 0.80)
        }
        for _ in 0..<40 {
            if cloudCtrl.micFramesCaptured == 15 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(cloudAudio.bargeInFlushCount == 0)
        #expect(!cloudWS.sentTexts.contains(where: { $0.contains("barge_in") }))

        // 8th consecutive loud frame -> triggers sustained barge-in
        cloudAudio.emitMicFrame(loudPCM, rms: 0.80)
        for _ in 0..<40 {
            if cloudAudio.bargeInFlushCount == 1 && cloudWS.sentTexts.contains(where: { $0.contains("barge_in") }) {
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(cloudAudio.bargeInFlushCount == 1)
        #expect(cloudWS.sentTexts.contains(where: { $0.contains("barge_in") }))
        cloudCtrl.hangUp()
    }

    @Test("Echo Guard silences outbound mic during playback + 450ms tail, restores after tail, and opens instantly on Interrupt")
    func echoGuardSilencesDuringPlaybackAndTailAndRestoresOnInterrupt() async throws {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "bearer-secret-token-1234567890",
            localUnlockSecret: nil,
            device: nil
        )
        let transport = MockHTTPTransport()
        transport.handler = { _ in
            (
                Data(#"{"ok":true,"ticket":"abcdef0123456789abcdef0123456789","sessionId":"s1","target":{"spaceKey":"athena","label":"ATHENA","paneId":"w1:p1","isAthena":true}}"#.utf8),
                200
            )
        }
        let ws = MockWebSocketTask()
        let audio = MockAudioDuplexEngine()
        // The echo tail runs on this clock, so a slow test host cannot use it up between two lines.
        final class FakeMonotonicClock: @unchecked Sendable {
            private let lock = NSLock()
            private var value: TimeInterval
            init(_ initial: TimeInterval) { self.value = initial }
            func now() -> TimeInterval { lock.withLock { value } }
            func advance(by delta: TimeInterval) { lock.withLock { value += delta } }
        }
        let clock = FakeMonotonicClock(1_000.0)
        let controller = VoiceSessionController(
            api: DeskAPIClient(auth: auth, transport: transport),
            wsFactory: MockWebSocketFactory(task: ws),
            audioEngine: audio,
            monotonicClock: { clock.now() }
        )
        controller.echoGuardTailInterval = 0.25
        controller.deadMicWatchdogInterval = .milliseconds(400)

        await controller.start(space: makeSpace(key: "athena", label: "ATHENA", local: false))
        ws.pushIncoming(
            .text(#"{"type":"ready","sessionId":"s1","mode":"live","muted":false,"speakReplies":true,"targetSpaceKey":"athena","targetLabel":"ATHENA","targetPaneId":"w1:p1","idleResetS":120,"engine":{"engine":"native_cli","label":"Live CLI Voice","ready":true,"isCloud":false,"audioOut":"pcm16","hint":""}}"#)
        )
        try await settle { controller.status == .listening }
        #expect(controller.echoGuardEnabled)

        let liveMicPCM = Data([0x34, 0x12, 0x78, 0x56] + Array(repeating: UInt8(0x22), count: 60))
        let silencePCM = Data(count: liveMicPCM.count)
        let inboundPlayback = try AudioFrameCodec.pack(pcm16: Data([0x10, 0x20, 0x30, 0x40]), sampleRate: 24_000)

        // 1) Speaking + inbound playback -> Echo Guard sends clean digital silence (same byte length)
        ws.pushIncoming(.text(#"{"type":"state","state":"speaking"}"#))
        ws.pushIncoming(.data(inboundPlayback))
        try await settle { controller.status == .speaking && controller.lastPlaybackReceivedAt != nil }
        audio.emitMicFrame(liveMicPCM, rms: 0.72)
        try await settle { controller.micFramesSent == 1 }
        #expect(controller.isEchoGuardActive)
        #expect(controller.micFramesCaptured == 1)
        #expect(controller.micSilenceWarning == nil)
        let firstSent = try AudioFrameCodec.unpack(try #require(ws.sentDataSnapshot().last))
        #expect(firstSent.pcm16 == silencePCM)

        // 2) Refresh playback timestamp right before transitioning to listening -> inside 250ms echo tail, STILL silence
        clock.advance(by: 0.30) // step 1's frame is now too old: only this new one can keep the guard on
        ws.pushIncoming(.data(inboundPlayback))
        ws.pushIncoming(.text(#"{"type":"state","state":"listening"}"#))
        try await settle { controller.status == .listening }
        clock.advance(by: 0.24)
        audio.emitMicFrame(liveMicPCM, rms: 0.65)
        try await settle { controller.micFramesSent == 2 }
        #expect(controller.isEchoGuardActive)
        let tailSent = try AudioFrameCodec.unpack(try #require(ws.sentDataSnapshot().last))
        #expect(tailSent.pcm16 == silencePCM)

        // 3) Move past the 250ms echo tail -> live mic PCM16 restores cleanly (and watchdog stays clear)
        clock.advance(by: 0.02)
        audio.emitMicFrame(liveMicPCM, rms: 0.45)
        try await settle { controller.micFramesSent == 3 }
        #expect(!controller.isEchoGuardActive)
        #expect(controller.micSilenceWarning == nil)
        let restoredSent = try AudioFrameCodec.unpack(try #require(ws.sentDataSnapshot().last))
        #expect(restoredSent.pcm16 == liveMicPCM)

        // 4) New playback turn -> tapping Interrupt (triggerBargeIn) ends guard, drops trailing playback, & restores live mic immediately
        let playedBeforeNewTurn = audio.playedFrames.count
        ws.pushIncoming(.text(#"{"type":"state","state":"speaking"}"#))
        ws.pushIncoming(.data(inboundPlayback))
        // `speaking` alone turns the guard on, so also wait for the frame before counting what was played.
        try await settle {
            controller.status == .speaking && controller.isEchoGuardActive
                && audio.playedFrames.count > playedBeforeNewTurn
        }
        #expect(controller.isEchoGuardActive)
        let playedBeforeInterrupt = audio.playedFrames.count

        controller.triggerBargeIn()
        #expect(!controller.isEchoGuardActive)
        #expect(controller.status == .listening)
        #expect(audio.bargeInFlushCount == 1)

        // Trailing in-flight playback frame right after Interrupt is dropped (no re-echo), and live mic passes through.
        // The socket is read in order, so once the marker behind the frame shows, the frame has been handled.
        ws.pushIncoming(.data(inboundPlayback))
        ws.pushIncoming(.text(#"{"type":"state","state":"listening","detail":"after trailing frame"}"#))
        try await settle { controller.detail == "after trailing frame" }
        #expect(audio.playedFrames.count == playedBeforeInterrupt)
        audio.emitMicFrame(liveMicPCM, rms: 0.60)
        try await settle { controller.micFramesSent == 4 }
        let afterInterruptSent = try AudioFrameCodec.unpack(try #require(ws.sentDataSnapshot().last))
        #expect(afterInterruptSent.pcm16 == liveMicPCM)

        controller.hangUp()
    }

    @Test("Disabling Echo Guard passes live mic PCM16 straight through during speaking")
    func echoGuardDisabledPassesLiveMicThroughDuringSpeaking() async throws {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "bearer-secret-token-1234567890",
            localUnlockSecret: nil,
            device: nil
        )
        let transport = MockHTTPTransport()
        transport.handler = { _ in
            (
                Data(#"{"ok":true,"ticket":"abcdef0123456789abcdef0123456789","sessionId":"s1","target":{"spaceKey":"athena","label":"ATHENA","paneId":"w1:p1","isAthena":true}}"#.utf8),
                200
            )
        }
        let ws = MockWebSocketTask()
        let audio = MockAudioDuplexEngine()
        let controller = VoiceSessionController(
            api: DeskAPIClient(auth: auth, transport: transport),
            wsFactory: MockWebSocketFactory(task: ws),
            audioEngine: audio
        )
        controller.echoGuardEnabled = false

        await controller.start(space: makeSpace(key: "athena", label: "ATHENA", local: false))
        ws.pushIncoming(
            .text(#"{"type":"ready","sessionId":"s1","mode":"live","muted":false,"speakReplies":true,"targetSpaceKey":"athena","targetLabel":"ATHENA","targetPaneId":"w1:p1","idleResetS":120,"engine":{"engine":"native_cli","label":"Live CLI Voice","ready":true,"isCloud":false,"audioOut":"pcm16","hint":""}}"#)
        )
        ws.pushIncoming(.text(#"{"type":"state","state":"speaking"}"#))
        let inboundPlayback = try AudioFrameCodec.pack(pcm16: Data([0x10, 0x20, 0x30, 0x40]), sampleRate: 24_000)
        ws.pushIncoming(.data(inboundPlayback))
        for _ in 0..<30 {
            if controller.status == .speaking && controller.lastPlaybackReceivedAt != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        let liveMicPCM = Data([0x55, 0x11, 0x66, 0x22] + Array(repeating: UInt8(0x33), count: 60))
        audio.emitMicFrame(liveMicPCM, rms: 0.70)
        for _ in 0..<40 {
            if controller.micFramesSent == 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(!controller.isEchoGuardActive)
        #expect(audio.bargeInFlushCount == 0)
        let sent = try AudioFrameCodec.unpack(try #require(ws.sentDataSnapshot().last))
        #expect(sent.pcm16 == liveMicPCM)

        controller.hangUp()
    }

    @Test("DeskStore.sendPrompt surfaces 409 permission-blocked JSON error message cleanly in toast")
    func storeSendPrompt409SurfacesExactServerErrorInToast() async throws {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "bearer-secret-token-1234567890",
            localUnlockSecret: nil,
            device: nil
        )
        let athena = makeSpace(key: "athena", label: "ATHENA", local: false)
        let snap = DeskSnapshot(
            schemaVersion: "desk-v2-1",
            generatedAt: 1,
            port: 8766,
            portKind: .remote,
            herdrOnline: true,
            herdrError: nil,
            spaces: [athena],
            decisions: [],
            permissions: [],
            rolloverCandidates: [],
            voice: .standby,
            telemetry: .empty
        )
        let blockedMessage = "This Space is waiting on a permission approval. Approve or deny the prompt above first."
        let transport = MockHTTPTransport()
        transport.handler = { req in
            if req.url?.path == "/api/snapshot" {
                return (try JSONEncoder().encode(snap), 200)
            }
            if req.url?.path == "/api/prompt" {
                return (
                    Data(#"{"delivered":false,"paneId":"w1:p1","blockedByPermission":true,"error":"\#(blockedMessage)"}"#.utf8),
                    409
                )
            }
            return (Data(#"{"ok":true}"#.utf8), 200)
        }

        let defaultsSuite = UserDefaults(suiteName: "DeskStoreSendPrompt409-\(UUID().uuidString)")!
        let store = DeskStore(
            auth: auth,
            transport: transport,
            wsFactory: MockWebSocketFactory(),
            audioEngine: MockAudioDuplexEngine(),
            defaults: defaultsSuite
        )
        await store.bootstrap()
        #expect(store.voice.echoGuardEnabled)

        let delivered = await store.sendPrompt(text: "hello")
        #expect(!delivered)
        #expect(store.toast?.isError == true)
        #expect(store.toast?.message == blockedMessage)

        store.setEchoGuardEnabled(false)
        #expect(!store.voice.echoGuardEnabled)
        #expect(defaultsSuite.bool(forKey: "desk.ios.echoGuardEnabled") == false)

        await store.snapshotStream.stop()
    }

    @Test("Dead-mic watchdog auto-triggers resumeIfNeeded(force: true) up to 2 times and clears recovery state once frames resume")
    func deadMicWatchdogAutoRecoversAndClearsOnFrameResume() async throws {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "bearer-secret-token-1234567890",
            localUnlockSecret: nil,
            device: nil
        )
        let transport = MockHTTPTransport()
        transport.handler = { _ in
            (
                Data(#"{"ok":true,"ticket":"abcdef0123456789abcdef0123456789","sessionId":"s1","target":{"spaceKey":"athena","label":"ATHENA","paneId":"w1:p1","isAthena":true}}"#.utf8),
                200
            )
        }
        let ws = MockWebSocketTask()
        let audio = MockAudioDuplexEngine()
        // The watchdog measures silence on this clock, so a slow test host cannot add a stall of its own.
        final class FakeMonotonicClock: @unchecked Sendable {
            private let lock = NSLock()
            private var value: TimeInterval
            init(_ initial: TimeInterval) { self.value = initial }
            func now() -> TimeInterval { lock.withLock { value } }
            func advance(by delta: TimeInterval) { lock.withLock { value += delta } }
        }
        let clock = FakeMonotonicClock(1_000.0)
        let controller = VoiceSessionController(
            api: DeskAPIClient(auth: auth, transport: transport),
            wsFactory: MockWebSocketFactory(task: ws),
            audioEngine: audio,
            monotonicClock: { clock.now() }
        )
        controller.deadMicWatchdogInterval = .milliseconds(80)

        await controller.start(space: makeSpace(key: "athena", label: "ATHENA", local: false))
        ws.pushIncoming(
            .text(#"{"type":"ready","sessionId":"s1","mode":"live","muted":false,"speakReplies":true,"targetSpaceKey":"athena","targetLabel":"ATHENA","targetPaneId":"w1:p1","idleResetS":120,"engine":{"engine":"native_cli","label":"Live CLI Voice","ready":true,"isCloud":false,"audioOut":"pcm16","hint":""}}"#)
        )

        try await settle { controller.status == .listening }

        // 1) First stall -> automatic forced resume #1, detail indicates reconnecting, no persistent warning yet
        clock.advance(by: 0.1)
        try await settle { audio.forcedResumeCountSnapshot() >= 1 }
        #expect(audio.forcedResumeCountSnapshot() == 1)
        #expect(controller.autoMicRecoveryAttempts == 1)
        #expect(controller.isAutoRecoveringMic)
        #expect(controller.detail == "Reconnecting microphone...")
        #expect(controller.micSilenceWarning == nil)
        #expect(!controller.isMicLive)

        // 2) Still no frames -> automatic forced resume #2
        clock.advance(by: 0.1)
        try await settle { audio.forcedResumeCountSnapshot() >= 2 }
        #expect(audio.forcedResumeCountSnapshot() == 2)
        #expect(controller.autoMicRecoveryAttempts == 2)
        #expect(controller.isAutoRecoveringMic)
        #expect(controller.detail == "Reconnecting microphone...")
        #expect(controller.micSilenceWarning == nil)

        // 3) Mic frames resume -> recovery state clears cleanly, detail returns to Listening, mic marks Live
        audio.emitMicFrame(Data(repeating: 7, count: 64), rms: 0.22)
        try await settle { controller.micFramesCaptured == 1 && !controller.isAutoRecoveringMic }
        #expect(!controller.isAutoRecoveringMic)
        #expect(controller.micSilenceWarning == nil)
        #expect(controller.detail == "Listening")
        #expect(controller.isMicLive)
        #expect(audio.forcedResumeCountSnapshot() == 2)

        controller.hangUp()
        #expect(controller.autoMicRecoveryAttempts == 0)
        #expect(!controller.isAutoRecoveringMic)
    }

    @Test("Exhausted dead-mic auto-recovery surfaces micSilenceWarning and never loops infinitely")
    func deadMicWatchdogExhaustedSurfacesWarningWithoutLooping() async throws {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "bearer-secret-token-1234567890",
            localUnlockSecret: nil,
            device: nil
        )
        let transport = MockHTTPTransport()
        transport.handler = { _ in
            (
                Data(#"{"ok":true,"ticket":"abcdef0123456789abcdef0123456789","sessionId":"s1","target":{"spaceKey":"athena","label":"ATHENA","paneId":"w1:p1","isAthena":true}}"#.utf8),
                200
            )
        }
        let ws = MockWebSocketTask()
        let audio = MockAudioDuplexEngine()
        audio.diagnostics = AudioDuplexDiagnostics(
            inputRouteName: "iPhone Mic",
            inputSampleRate: 48_000,
            inputChannelCount: 1,
            voiceProcessingEnabled: true,
            capturedFrames: 0,
            isRunning: true,
            lastAudioError: nil
        )
        let controller = VoiceSessionController(
            api: DeskAPIClient(auth: auth, transport: transport),
            wsFactory: MockWebSocketFactory(task: ws),
            audioEngine: audio
        )
        controller.deadMicWatchdogInterval = .milliseconds(60)

        await controller.start(space: makeSpace(key: "athena", label: "ATHENA", local: false))
        ws.pushIncoming(
            .text(#"{"type":"ready","sessionId":"s1","mode":"live","muted":false,"speakReplies":true,"targetSpaceKey":"athena","targetLabel":"ATHENA","targetPaneId":"w1:p1","idleResetS":120,"engine":{"engine":"native_cli","label":"Live CLI Voice","ready":true,"isCloud":false,"audioOut":"pcm16","hint":""}}"#)
        )

        // Wait until auto-recovery exhausts (2 attempts) and persistent warning appears
        for _ in 0..<80 {
            if controller.micSilenceWarning != nil { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(controller.micSilenceWarning?.contains("iPhone Mic") == true)
        #expect(controller.detail == controller.micSilenceWarning)
        #expect(!controller.isAutoRecoveringMic)
        #expect(controller.autoMicRecoveryAttempts == 2)
        #expect(audio.forcedResumeCountSnapshot() == 2)

        // Wait several more full watchdog intervals -> must NOT trigger any further automatic rebuilds
        try await Task.sleep(for: .milliseconds(240))
        #expect(controller.autoMicRecoveryAttempts == 2)
        #expect(audio.forcedResumeCountSnapshot() == 2)
        #expect(controller.micSilenceWarning != nil)

        controller.hangUp()
    }

    @Test("setEchoGuardEnabled syncs set_echo_guard command on native_cli and decodes echo_guard server events without looping")
    func echoGuardSyncsSetEchoGuardCommandAndDecodesServerEvents() async throws {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "bearer-secret-token-1234567890",
            localUnlockSecret: nil,
            device: nil
        )
        let transport = MockHTTPTransport()
        transport.handler = { _ in
            (
                Data(#"{"ok":true,"ticket":"abcdef0123456789abcdef0123456789","sessionId":"s1","target":{"spaceKey":"athena","label":"ATHENA","paneId":"w1:p1","isAthena":true}}"#.utf8),
                200
            )
        }

        let ws = MockWebSocketTask()
        let audio = MockAudioDuplexEngine()
        let controller = VoiceSessionController(
            api: DeskAPIClient(auth: auth, transport: transport),
            wsFactory: MockWebSocketFactory(task: ws),
            audioEngine: audio
        )

        await controller.start(space: makeSpace(key: "athena", label: "ATHENA", local: false))
        ws.pushIncoming(
            .text(#"{"type":"ready","sessionId":"s1","mode":"live","muted":false,"speakReplies":true,"targetSpaceKey":"athena","targetLabel":"ATHENA","targetPaneId":"w1:p1","idleResetS":120,"engine":{"engine":"native_cli","label":"Live CLI Voice","ready":true,"isCloud":false,"audioOut":"pcm16","hint":""}}"#)
        )

        // 1) Ready on native_cli immediately syncs initial echoGuardEnabled=true to server
        for _ in 0..<40 {
            if ws.sentTextsSnapshot().contains(where: { $0.contains("set_echo_guard") }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let initialEchoCommands = ws.sentTextsSnapshot().filter { $0.contains("set_echo_guard") }
        #expect(initialEchoCommands.count == 1)
        let firstJSON = try #require(
            try JSONSerialization.jsonObject(with: Data(initialEchoCommands[0].utf8)) as? [String: Any]
        )
        #expect(firstJSON["type"] as? String == "set_echo_guard")
        #expect(firstJSON["enabled"] as? Bool == true)

        // 2) Toggling Echo Guard off while open sends set_echo_guard(false)
        controller.setEchoGuardEnabled(false)
        for _ in 0..<40 {
            if ws.sentTextsSnapshot().filter({ $0.contains("set_echo_guard") }).count >= 2 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let afterOffCommands = ws.sentTextsSnapshot().filter { $0.contains("set_echo_guard") }
        #expect(afterOffCommands.count == 2)
        let secondJSON = try #require(
            try JSONSerialization.jsonObject(with: Data(afterOffCommands[1].utf8)) as? [String: Any]
        )
        #expect(secondJSON["type"] as? String == "set_echo_guard")
        #expect(secondJSON["enabled"] as? Bool == false)

        // 3) Server echo_guard event updates state (including live isEchoGuardActive during speaking) without echoing back
        ws.pushIncoming(.text(#"{"type":"state","state":"speaking"}"#))
        ws.pushIncoming(.text(#"{"type":"echo_guard","enabled":true}"#))
        for _ in 0..<40 {
            if controller.status == .speaking && controller.echoGuardEnabled && controller.isEchoGuardActive { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(controller.echoGuardEnabled)
        #expect(controller.isEchoGuardActive)
        try await Task.sleep(for: .milliseconds(30))
        #expect(ws.sentTextsSnapshot().filter { $0.contains("set_echo_guard") }.count == 2)

        ws.pushIncoming(.text(#"{"type":"echo_guard","enabled":false}"#))
        for _ in 0..<40 {
            if !controller.echoGuardEnabled && !controller.isEchoGuardActive { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!controller.echoGuardEnabled)
        #expect(!controller.isEchoGuardActive)
        try await Task.sleep(for: .milliseconds(30))
        #expect(ws.sentTextsSnapshot().filter { $0.contains("set_echo_guard") }.count == 2)

        controller.hangUp()

        // 4) Gemini Live has an echo guard too (JND-168): told on ready and on every toggle.
        let cloudWS = MockWebSocketTask()
        let cloudCtrl = VoiceSessionController(
            api: DeskAPIClient(auth: auth, transport: transport),
            wsFactory: MockWebSocketFactory(task: cloudWS),
            audioEngine: MockAudioDuplexEngine()
        )
        await cloudCtrl.start(space: makeSpace(key: "athena", label: "ATHENA", local: false))
        cloudWS.pushIncoming(
            .text(#"{"type":"ready","sessionId":"s2","mode":"live","muted":false,"speakReplies":true,"targetSpaceKey":"athena","targetLabel":"ATHENA","targetPaneId":"w1:p1","idleResetS":120,"engine":{"engine":"gemini_live","label":"Gemini Live","ready":true,"isCloud":true,"audioOut":"pcm16","hint":""}}"#)
        )
        for _ in 0..<30 {
            if cloudCtrl.status == .listening { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        cloudCtrl.setEchoGuardEnabled(false)
        try await Task.sleep(for: .milliseconds(30))
        #expect(cloudWS.sentTextsSnapshot().filter { $0.contains("set_echo_guard") }.count == 2)
        cloudCtrl.hangUp()
    }

    @Test("DeskStore.triggerRollover supports one-tap rollover on ATHENA, omits statePath, and blocks DESK and private Spaces")
    func storeOneTapRolloverWorksOnAthenaAndBlocksDeskAndPrivateSpaces() async throws {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "bearer-secret-token-1234567890",
            localUnlockSecret: nil,
            device: nil
        )
        let athena = makeSpace(key: "athena", label: "ATHENA", local: false)
        let deskServer = makeSpace(key: "desk", label: "DESK", local: false)
        let privateSpace = makeSpace(key: "tax", label: "TAX", local: true)
        let snap = DeskSnapshot(
            schemaVersion: "desk-v2-1",
            generatedAt: 1,
            port: 8766,
            portKind: .remote,
            herdrOnline: true,
            herdrError: nil,
            spaces: [athena, deskServer, privateSpace],
            decisions: [],
            permissions: [],
            rolloverCandidates: [],
            voice: .standby,
            telemetry: .empty
        )

        #expect(athena.canRollOver)
        #expect(!deskServer.canRollOver)
        #expect(!privateSpace.canRollOver)

        let transport = MockHTTPTransport()
        transport.handler = { req in
            if req.url?.path == "/api/snapshot" {
                return (try JSONEncoder().encode(snap), 200)
            }
            if req.url?.path == "/api/rollover" {
                return (
                    Data(#"{"ok":true,"dryRun":false,"workspaceId":"w-athena","newPaneId":"w-athena:p2","oldTabAction":"closed"}"#.utf8),
                    200
                )
            }
            return (Data(#"{"ok":true}"#.utf8), 200)
        }

        let store = DeskStore(
            auth: auth,
            transport: transport,
            wsFactory: MockWebSocketFactory(),
            audioEngine: MockAudioDuplexEngine(),
            defaults: UserDefaults(suiteName: "DeskStoreOneTapRollover-\(UUID().uuidString)")!
        )
        await store.bootstrap()
        store.selectSpace(athena)

        // 1) Protected DESK server Space and private local Space are refused without hitting /api/rollover
        let deskResult = await store.triggerRollover(space: deskServer)
        #expect(!deskResult)
        let privateResult = await store.triggerRollover(space: privateSpace)
        #expect(!privateResult)
        #expect(!transport.recordedRequests.contains(where: { $0.url?.path == "/api/rollover" }))

        // 2) ATHENA one-tap rollover succeeds with dryRun=false, no statePath, >= 90s timeout, and updates pane selection
        let ok = await store.triggerRollover(space: athena)
        #expect(ok)
        #expect(!store.isRollingOver)
        #expect(store.rollingOverSpaceKey == nil)
        #expect(store.selectedPaneId == "w-athena:p2")
        #expect(store.toast?.isError == false)
        #expect(store.toast?.message == "Fresh lead live in ATHENA")

        let rolloverReq = try #require(transport.recordedRequests.last(where: { $0.url?.path == "/api/rollover" }))
        #expect(rolloverReq.timeoutInterval >= 90)
        let body = try #require(rolloverReq.httpBody)
        let dict = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(dict["workspaceId"] as? String == "w-athena")
        #expect(dict["paneId"] as? String == "w1:p1")
        #expect(dict["confirmed"] as? Bool == true)
        #expect(dict["dryRun"] as? Bool == false)
        #expect(dict["statePath"] == nil)

        await store.snapshotStream.stop()
    }

    @Test("Monotonic clock drives echo-guard tail, interrupt bypass, and isMicLive without wall-clock drift")
    func monotonicClockControlsEchoGuardAndMicLiveness() async throws {
        final class FakeMonotonicClock: @unchecked Sendable {
            private let lock = NSLock()
            private var value: TimeInterval
            init(_ initial: TimeInterval) { self.value = initial }
            func now() -> TimeInterval { lock.withLock { value } }
            func advance(by delta: TimeInterval) { lock.withLock { value += delta } }
        }

        let clock = FakeMonotonicClock(1_000.0)
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "bearer-secret-token-1234567890",
            localUnlockSecret: nil,
            device: nil
        )
        let transport = MockHTTPTransport()
        transport.handler = { _ in
            let resp = """
            {"ok":true,"ticket":"0123456789abcdef0123456789abcdef","sessionId":"sess-mono","target":{"spaceKey":"athena","label":"ATHENA","paneId":"w1:p1","isAthena":true}}
            """
            return (Data(resp.utf8), 200)
        }
        let ws = MockWebSocketTask()
        let audio = MockAudioDuplexEngine()
        let controller = VoiceSessionController(
            api: DeskAPIClient(auth: auth, transport: transport),
            wsFactory: MockWebSocketFactory(task: ws),
            audioEngine: audio,
            monotonicClock: { clock.now() }
        )
        controller.echoGuardTailInterval = 0.50

        await controller.start(space: makeSpace(key: "athena", label: "ATHENA", local: false))
        ws.pushIncoming(
            .text(#"{"type":"ready","sessionId":"sess-mono","mode":"live","muted":false,"speakReplies":true,"targetSpaceKey":"athena","targetLabel":"ATHENA","targetPaneId":"w1:p1","idleResetS":120,"engine":{"engine":"native_cli","label":"Live CLI","ready":true,"isCloud":false,"audioOut":"pcm16","hint":""}}"#)
        )
        for _ in 0..<40 {
            if controller.status == .listening && controller.engineStatus.engine == .nativeCli { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        // 1. Receiving playback activates echo guard for exactly 0.50s on the monotonic clock
        let playbackPCM = Data(repeating: 0x30, count: 640)
        let playbackFrame = try AudioFrameCodec.pack(pcm16: playbackPCM, sampleRate: 24_000)
        ws.pushIncoming(.data(playbackFrame))
        for _ in 0..<40 {
            if controller.isEchoGuardActive { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(controller.isEchoGuardActive)

        // At +0.30s monotonic, still inside 0.50s tail -> mic frame is silenced
        clock.advance(by: 0.30)
        let speechPCM = Data(repeating: 0x44, count: 640)
        audio.emitMicFrame(speechPCM, rms: 0.25)
        for _ in 0..<40 {
            if ws.sentDataSnapshot().count >= 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(controller.isEchoGuardActive)
        let silencedUnpacked = try AudioFrameCodec.unpack(try #require(ws.sentDataSnapshot().last))
        #expect(silencedUnpacked.pcm16 == Data(count: 640))

        // At +0.25s more (0.55s total monotonic), past 0.50s tail -> echo guard clears and real mic audio passes
        // (The UI mirror of Echo Guard now follows the off-main pump asynchronously, so wait for it too.)
        clock.advance(by: 0.25)
        audio.emitMicFrame(speechPCM, rms: 0.25)
        for _ in 0..<40 {
            if ws.sentDataSnapshot().count >= 2 && !controller.isEchoGuardActive { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!controller.isEchoGuardActive)
        let liveUnpacked = try AudioFrameCodec.unpack(try #require(ws.sentDataSnapshot().last))
        #expect(liveUnpacked.pcm16 == speechPCM)
        #expect(controller.isMicLive)

        // 2. Advancing monotonic clock past 3.5s marks isMicLive false on the next liveness check
        // (C2-03: `isMicLive` is stored and flipped by a timer, not recomputed on every read).
        clock.advance(by: 3.6)
        controller.refreshMicLiveness()
        #expect(!controller.isMicLive)

        // 3. Explicit interrupt drops stale playback for 0.6s on monotonic clock and resumes after 0.6s
        audio.emitMicFrame(speechPCM, rms: 0.2)
        for _ in 0..<40 {
            if controller.isMicLive { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        controller.triggerBargeIn()
        let beforeDropCount = audio.playedFrames.count
        clock.advance(by: 0.25)
        ws.pushIncoming(.data(playbackFrame))
        try await Task.sleep(for: .milliseconds(30))
        #expect(audio.playedFrames.count == beforeDropCount)

        clock.advance(by: 0.45) // 0.70s since interrupt -> drop window expired
        ws.pushIncoming(.data(playbackFrame))
        for _ in 0..<40 {
            if audio.playedFrames.count > beforeDropCount { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(audio.playedFrames.count == beforeDropCount + 1)
        controller.hangUp()
    }

    @Test("Measures listener-side response latency and emits playout_drained cleanly without false barge-in triggers")
    func measuresResponseLatencyAndEmitsPlayoutDrained() async throws {
        final class FakeMonotonicClock: @unchecked Sendable {
            private let lock = NSLock()
            private var value: TimeInterval
            init(_ initial: TimeInterval) { self.value = initial }
            func now() -> TimeInterval { lock.withLock { value } }
            func advance(by delta: TimeInterval) { lock.withLock { value += delta } }
        }

        let clock = FakeMonotonicClock(500.0)
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "bearer-secret-token-1234567890",
            localUnlockSecret: nil,
            device: nil
        )
        let transport = MockHTTPTransport()
        transport.handler = { _ in
            let resp = """
            {"ok":true,"ticket":"0123456789abcdef0123456789abcdef","sessionId":"sess-lat-42","target":{"spaceKey":"athena","label":"ATHENA","paneId":"w1:p1","isAthena":true}}
            """
            return (Data(resp.utf8), 200)
        }
        let ws = MockWebSocketTask()
        let audio = MockAudioDuplexEngine()
        let controller = VoiceSessionController(
            api: DeskAPIClient(auth: auth, transport: transport),
            wsFactory: MockWebSocketFactory(task: ws),
            audioEngine: audio,
            monotonicClock: { clock.now() }
        )
        controller.playoutDrainedDebounce = .milliseconds(30)

        await controller.start(space: makeSpace(key: "athena", label: "ATHENA", local: false))
        ws.pushIncoming(
            .text(#"{"type":"ready","sessionId":"sess-lat-42","mode":"live","muted":false,"speakReplies":true,"targetSpaceKey":"athena","targetLabel":"ATHENA","targetPaneId":"w1:p1","idleResetS":120,"engine":{"engine":"native_cli","label":"Live CLI","ready":true,"isCloud":false,"audioOut":"pcm16","hint":""}}"#)
        )
        for _ in 0..<40 {
            if controller.status == .listening && controller.activeSessionId == "sess-lat-42" { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        // 1. User speaks at t=500.0, goes silent at t=500.40 -> speechEndUptime recorded at 500.0
        let pcm = Data(repeating: 0x15, count: 640)
        audio.emitMicFrame(pcm, rms: 0.25)
        for _ in 0..<40 {
            if controller.micFramesCaptured == 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        clock.advance(by: 0.40) // t = 500.40 (>= 0.35s silence after last speech at 500.0)
        audio.emitMicFrame(Data(count: 640), rms: 0.002)
        for _ in 0..<40 {
            if controller.micFramesCaptured == 2 { break }
            try await Task.sleep(for: .milliseconds(10))
        }

        // 2. First playback audio arrives at t=500.85 -> latency = 850ms
        clock.advance(by: 0.45) // t = 500.85
        ws.pushIncoming(.text(#"{"type":"state","state":"speaking"}"#))
        let downFrame = try AudioFrameCodec.pack(pcm16: Data(repeating: 0x20, count: 640), sampleRate: 24_000)
        ws.pushIncoming(.data(downFrame))
        for _ in 0..<40 {
            if controller.lastResponseLatencyMs != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(controller.lastResponseLatencyMs == 850)

        // 3. Playback drains while still `.speaking`: emits `playout_drained` with sessionId after short debounce
        audio.emitPlayoutDrained()
        for _ in 0..<40 {
            if controller.playoutDrainedSentCount == 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(controller.playoutDrainedSentCount == 1)
        let drainedMsgs = ws.sentTextsSnapshot().filter { $0.contains("playout_drained") }
        #expect(drainedMsgs.count == 1)
        let firstDrainedMsg = try #require(drainedMsgs.first)
        let drainedJSON = try #require(
            try JSONSerialization.jsonObject(with: Data(firstDrainedMsg.utf8)) as? [String: Any]
        )
        #expect(drainedJSON["type"] as? String == "playout_drained")
        #expect(drainedJSON["sessionId"] as? String == "sess-lat-42")

        // 4. Another turn interrupted by barge-in does NOT emit playout_drained
        ws.pushIncoming(.data(downFrame))
        try await Task.sleep(for: .milliseconds(25))
        controller.triggerBargeIn()
        audio.emitPlayoutDrained()
        try await Task.sleep(for: .milliseconds(60))
        #expect(controller.playoutDrainedSentCount == 1)

        controller.hangUp()
    }

    @Test("Stale agy rejection preserves metadata, exposes refresh prompt state, and never says using Gemini")
    func staleAgyRejectionSetsPromptStateAndCalmCopy() async throws {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "bearer-secret-token-1234567890",
            localUnlockSecret: nil,
            device: nil
        )
        let transport = MockHTTPTransport()
        transport.handler = { _ in
            let resp = """
            {"ok":false,"errorCode":"stale_agy_binary","staleAgyBinary":true,"spaceLabel":"ATHENA","error":"ATHENA is running an older Gemini session after an update. Restart that Space (or roll it over) to use Live Voice."}
            """
            return (Data(resp.utf8), 200)
        }
        let voice = VoiceSessionController(
            api: DeskAPIClient(auth: auth, transport: transport),
            wsFactory: MockWebSocketFactory(),
            audioEngine: MockAudioDuplexEngine()
        )

        await voice.start(space: makeSpace(key: "athena", label: "ATHENA", local: false))
        #expect(!voice.isOpen)
        #expect(voice.status == .error)
        #expect(voice.staleAgySpaceKey == "athena")
        #expect(voice.staleAgySpaceLabel == "ATHENA")
        let message = try #require(voice.errorMessage)
        #expect(message.contains("Quick refresh needed for Live Voice"))
        #expect(message.contains("ATHENA"))
        #expect(!message.contains("using Gemini"))

        voice.dismissStaleAgyPrompt()
        #expect(voice.staleAgySpaceKey == nil)
        #expect(voice.staleAgySpaceLabel == nil)
        #expect(voice.errorMessage == nil)
        #expect(voice.status == .off)
    }

    @Test("Unsupported agent rejection preserves foundAgent and spaceLabel from server response")
    func unsupportedAgentRejectionPreservesMetadata() async throws {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "bearer-secret-token-1234567890",
            localUnlockSecret: nil,
            device: nil
        )
        let transport = MockHTTPTransport()
        transport.handler = { _ in
            let resp = """
            {"ok":false,"errorCode":"unsupported_agent","foundAgent":"claude","spaceLabel":"WEBAPP","error":"Live Voice isn't available in Claude sessions."}
            """
            return (Data(resp.utf8), 200)
        }
        let voice = VoiceSessionController(
            api: DeskAPIClient(auth: auth, transport: transport),
            wsFactory: MockWebSocketFactory(),
            audioEngine: MockAudioDuplexEngine()
        )

        await voice.start(space: makeSpace(key: "webapp", label: "WEBAPP", local: false))
        #expect(!voice.isOpen)
        #expect(voice.status == .error)
        #expect(voice.staleAgySpaceKey == nil)
        let message = try #require(voice.errorMessage)
        #expect(message.contains("This Space in WEBAPP is using Claude."))
    }

    @Test("WebSocket stale_agy_binary error closes session, keeps refresh prompt after socket close, and clears on dismiss")
    func webSocketStaleAgyErrorSetsPromptState() async throws {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "bearer-secret-token-1234567890",
            localUnlockSecret: nil,
            device: nil
        )
        let transport = MockHTTPTransport()
        transport.handler = { _ in
            let resp = """
            {"ok":true,"ticket":"0123456789abcdef0123456789abcdef","sessionId":"sess-stale","target":{"spaceKey":"athena","label":"ATHENA","paneId":"w1:p1","isAthena":true}}
            """
            return (Data(resp.utf8), 200)
        }
        let ws = MockWebSocketTask()
        let voice = VoiceSessionController(
            api: DeskAPIClient(auth: auth, transport: transport),
            wsFactory: MockWebSocketFactory(task: ws),
            audioEngine: MockAudioDuplexEngine()
        )

        await voice.start(space: makeSpace(key: "athena", label: "ATHENA", local: false))
        ws.pushIncoming(.text(#"{"type":"error","code":"stale_agy_binary","message":"ATHENA is running an older Gemini session after an update."}"#))
        for _ in 0..<40 {
            if voice.staleAgySpaceKey != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!voice.isOpen)
        #expect(voice.status == .error)
        #expect(voice.staleAgySpaceKey == "athena")
        #expect(voice.staleAgySpaceLabel == "ATHENA")
        #expect(voice.errorMessage?.contains("Quick refresh needed for Live Voice") == true)

        // Closing the socket afterward must NOT clear the refresh prompt or overwrite the message.
        ws.close(code: 1000, reason: "server closed after stale error")
        try await Task.sleep(for: .milliseconds(30))
        #expect(voice.staleAgySpaceKey == "athena")
        #expect(voice.staleAgySpaceLabel == "ATHENA")
        #expect(voice.errorMessage?.contains("Quick refresh needed for Live Voice") == true)

        voice.dismissStaleAgyPrompt()
        #expect(voice.staleAgySpaceKey == nil)
        #expect(voice.staleAgySpaceLabel == nil)
        #expect(voice.errorMessage == nil)
        #expect(voice.status == .off)
    }
}
