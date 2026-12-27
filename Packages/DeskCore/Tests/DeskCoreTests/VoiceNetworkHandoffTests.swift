import Foundation
import Testing
@testable import DeskCore

/// A running call whose network changes under it, on a clock the test moves (JND-168).
@Suite("Live Voice moves to a new network", .timeLimit(.minutes(1)))
@MainActor
struct VoiceNetworkHandoffTests {
    @Test("A connection that survived the change keeps the call, and sends what was said meanwhile")
    func survivingConnection() async throws {
        let call = try await Call.start()
        let ws = call.network.socket(0)
        call.voice.networkPathDidChange(isUsable: true)
        #expect(await pollUntil { ws.pingIds.count == 1 })
        call.speak(3)
        try await dwell()
        #expect(ws.sentDataSnapshot().isEmpty, "held until the connection is known to work")

        ws.push(#"{"type":"pong","id":999}"#)
        try await dwell()
        #expect(ws.sentDataSnapshot().isEmpty, "a pong to some other ping proves nothing")

        ws.push(#"{"type":"pong","id":\#(ws.pingIds[0])}"#)
        #expect(await pollUntil { ws.sentDataSnapshot().count == 3 })
        #expect(call.voice.status == .listening)
        #expect(call.network.socketCount == 1)
        #expect(call.audio.bargeInFlushCountSnapshot() == 0)
    }

    @Test("A dead connection is replaced without touching the audio engine")
    func deadConnection() async throws {
        let call = try await Call.start()
        let old = call.network.socket(0)
        call.voice.setEchoGuardEnabled(false)
        call.voice.setSpeakReplies(false)
        call.voice.networkPathDidChange(isUsable: true)
        call.speak(2) // before the gap: never sent anywhere
        await call.clock.advanceToNextTimer()

        #expect(await pollUntil { call.network.socketCount == 2 })
        #expect(call.voice.isOpen)
        #expect(call.voice.isReconnecting)
        #expect(call.voice.status == .connecting)
        #expect(call.audio.bargeInFlushCountSnapshot() == 1, "audio of the old connection is discarded")
        let request = call.server.request(1)
        #expect(request["resumeSessionId"] as? String == "s1")
        #expect(request["spaceKey"] as? String == "athena")
        #expect(request["takeover"] == nil)

        old.pushIncoming(.data(try AudioFrameCodec.pack(pcm16: Data(count: 640), sampleRate: 24_000)))
        let new = call.network.socket(1)
        call.speak(2) // no session yet: never sent
        new.push(#"{"type":"state","state":"error","detail":"still starting"}"#)
        new.push(Call.ready("s2"))
        #expect(await pollUntil { call.voice.status == .listening })
        #expect(!call.voice.isReconnecting)
        #expect(call.voice.activeSessionId == "s2")
        #expect(await pollUntil {
            new.commands("set_mute") == [false] && new.commands("set_echo_guard") == [false]
                && new.commands("set_speak_replies") == [false]
        })
        #expect(!call.voice.speakReplies)

        call.speak(1)
        #expect(await pollUntil { new.sentDataSnapshot().count == 1 })
        try await dwell()
        #expect(new.sentDataSnapshot().count == 1)
        #expect(old.sentDataSnapshot().isEmpty)
        #expect(call.audio.playedFramesCount() == 0)
        #expect(call.audio.started)
        #expect(call.audio.stoppedCount == 0)
    }

    @Test("Muting while the call is away holds: no frame leaves, and the new session is told")
    func muteWhileAway() async throws {
        let call = try await Call.start()
        call.dropConnection()
        #expect(await pollUntil { call.network.socketCount == 2 })
        call.voice.setMuted(true)
        let new = call.network.socket(1)
        new.push(Call.ready("s2"))
        #expect(await pollUntil { call.voice.status == .muted })
        #expect(await pollUntil { new.commands("set_mute") == [true] })
        call.speak(3)
        try await dwell()
        #expect(new.sentDataSnapshot().isEmpty)
        #expect(call.audio.isMuted)
    }

    @Test("Muting before the connection was lost holds too")
    func muteBeforeLoss() async throws {
        let call = try await Call.start()
        call.voice.setMuted(true)
        call.dropConnection()
        #expect(await pollUntil { call.network.socketCount == 2 })
        call.network.socket(1).push(Call.ready("s2"))
        #expect(await pollUntil { call.voice.status == .muted })
    }

    @Test("A Space that became private while the call was away ends it")
    func spaceBecamePrivate() async throws {
        // Seen before the new connection was asked for.
        let early = try await Call.start()
        early.voice.networkPathDidChange(isUsable: false)
        await early.clock.advanceToNextTimer()
        #expect(await pollUntil { early.voice.isReconnecting })
        early.voice.enforceLocalPrivacyGuard(snapshot: Call.snapshot(privateKeys: ["athena"]))
        early.voice.networkPathDidChange(isUsable: true)
        try await dwell()
        #expect(!early.voice.isOpen)
        #expect(early.server.requestCount == 1)
        #expect(early.audio.stoppedCount == 1)

        // The server put the call on another Space than the one asked for, and that one is private.
        let late = try await Call.start()
        late.voice.enforceLocalPrivacyGuard(snapshot: Call.snapshot(privateKeys: ["tax"]))
        late.dropConnection()
        #expect(await pollUntil { late.network.socketCount == 2 })
        late.network.socket(1).push(Call.ready("s2", spaceKey: "tax"))
        #expect(await pollUntil { !late.voice.isOpen })
        #expect(late.voice.errorMessage == VoiceControllerError.localSpaceBlocked.localizedDescription)
    }

    @Test("Hang-up, revoked device, locked Spaces and engine failure end the call", arguments: [1000, 1011, 4401, 4403])
    func fatalCloseCodes(code: Int) async throws {
        let call = try await Call.start()
        call.dropConnection(code: code)
        #expect(await pollUntil { !call.voice.isOpen })
        try await dwell()
        #expect(call.server.requestCount == 1)
        #expect(call.audio.stoppedCount == 1)
        #expect(call.voice.errorMessage?.isEmpty == false)
    }

    @Test("A refusal ends the call with its reason; a busy Mac is asked again")
    func refusals() async throws {
        let refused = try await Call.start()
        refused.server.answers[1] = .json(#"{"ok":false,"error":"no","errorCode":"private_space"}"#)
        refused.dropConnection()
        #expect(await pollUntil { !refused.voice.isOpen })
        #expect(refused.voice.errorMessage?.isEmpty == false)
        #expect(refused.server.requestCount == 2)

        let busy = try await Call.start()
        busy.server.answers[1] = .json(#"{"ok":false,"busy":true,"error":"busy","errorCode":"mac_voice_active"}"#)
        busy.dropConnection()
        #expect(await pollUntil { busy.clock.nextWait == 0.5 })
        await busy.clock.advanceToNextTimer()
        #expect(await pollUntil { busy.network.socketCount == 2 })
        busy.network.socket(1).push(Call.ready("s3"))
        #expect(await pollUntil { busy.voice.status == .listening })
        #expect(busy.voice.errorMessage == nil)
    }

    @Test("When nothing works the call ends once, inside its time, and says why")
    func exhaustion() async throws {
        let call = try await Call.start()
        for index in 1..<40 { call.server.answers[index] = .failure }
        let lostAt = call.clock.now()
        call.dropConnection()
        for _ in 0..<40 where call.voice.isOpen {
            // Let each attempt fail by itself: its own timer is the longest there is.
            _ = await pollUntil {
                !call.voice.isOpen || call.clock.nextWait.map { $0 < VoiceHandoff.Timing().attemptTimeout } == true
            }
            if call.voice.isOpen { await call.clock.advanceToNextTimer() }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(!call.voice.isOpen)
        #expect(call.clock.now() - lostAt <= VoiceHandoff.Timing().budget + 0.01)
        #expect(call.voice.errorMessage?.contains("could not be reached") == true)
        #expect(call.audio.stoppedCount == 1)
        #expect(call.server.requestCount > 3)
    }

    @Test("A reply that arrives after its attempt was given up opens nothing")
    func lateReply() async throws {
        let call = try await Call.start()
        call.server.answers[1] = .held
        call.dropConnection()
        #expect(await pollUntil { call.server.requestCount == 2 })
        await call.clock.advanceToNextTimer() // the attempt's own deadline
        await call.clock.advanceToNextTimer() // backoff
        #expect(await pollUntil { call.network.socketCount == 2 })
        call.server.releaseHeld()
        try await dwell()
        #expect(call.network.socketCount == 2)
        #expect(call.server.request(2)["resumeSessionId"] as? String == "s1")
        call.network.socket(1).push(Call.ready("s3"))
        #expect(await pollUntil { call.voice.status == .listening })
        #expect(call.voice.activeSessionId == "s3")
    }

    @Test("If the new connection fails as well, the next try names the newest session")
    func namesNewestSession() async throws {
        let call = try await Call.start()
        call.dropConnection()
        #expect(await pollUntil { call.network.socketCount == 2 })
        call.network.socket(1).close(code: 1006, reason: nil)
        #expect(await pollUntil { call.clock.nextWait == 0.5 })
        await call.clock.advanceToNextTimer()
        #expect(await pollUntil { call.server.requestCount == 3 })
        #expect(call.server.request(2)["resumeSessionId"] as? String == "s2")
    }

    @Test("Hanging up while reconnecting stops everything")
    func hangUpWhileAway() async throws {
        let call = try await Call.start()
        call.server.answers[1] = .held
        call.dropConnection()
        #expect(await pollUntil { call.server.requestCount == 2 })
        call.voice.hangUp()
        call.server.releaseHeld()
        try await dwell()
        #expect(call.network.socketCount == 1)
        #expect(!call.voice.isOpen)
        #expect(call.voice.errorMessage == nil)
        #expect(call.audio.stoppedCount == 1)
        #expect(!call.clock.hasTimer)
    }

    @Test("Moving to another Space while away is not lost")
    func switchSpaceWhileAway() async throws {
        let call = try await Call.start()
        call.dropConnection()
        #expect(await pollUntil { call.network.socketCount == 2 })
        await call.voice.switchTarget(to: Call.space("bridge"))
        let new = call.network.socket(1)
        new.push(Call.ready("s2")) // this connection had already been asked for on ATHENA
        #expect(await pollUntil { new.sentTextsSnapshot().contains { $0.contains("set_target") && $0.contains("bridge") } })
    }

    @Test("A paused call is left alone by a network change")
    func pausedCall() async throws {
        let call = try await Call.start()
        let ws = call.network.socket(0)
        ws.push(#"{"type":"state","state":"idle_reset","detail":"Paused"}"#)
        #expect(await pollUntil { call.voice.status == .idleReset })
        call.voice.networkPathDidChange(isUsable: true)
        try await dwell()
        #expect(ws.pingIds.isEmpty)
        call.dropConnection()
        #expect(await pollUntil { !call.voice.isOpen })
        #expect(call.server.requestCount == 1)
    }

    @Test("A call asks for the picked voice only if the server offers it, and keeps it when it moves")
    func pickedVoice() async throws {
        let call = try await Call.start { voice in
            voice.offeredVoiceNames = ["Aoede", "Puck"]
            voice.preferredVoiceName = "Puck"
            voice.offeredSpeakingRates = ["relaxed", "normal", "brisk", "fast"]
            voice.preferredSpeakingRate = "brisk"
        }
        #expect(call.server.request(0)["voiceName"] as? String == "Puck")
        #expect(call.server.request(0)["speakingRate"] as? String == "brisk")
        call.voice.preferredVoiceName = "Aoede"
        call.voice.preferredSpeakingRate = "fast"
        call.dropConnection()
        #expect(await pollUntil { call.server.requestCount == 2 })
        #expect(call.server.request(1)["voiceName"] as? String == "Puck")
        #expect(call.server.request(1)["speakingRate"] as? String == "brisk")

        let older = try await Call.start {
            $0.preferredVoiceName = "Puck"
            $0.preferredSpeakingRate = "brisk"
        }
        #expect(older.server.request(0)["voiceName"] == nil)
        #expect(older.server.request(0)["speakingRate"] == nil)
    }

    @Test("Handed-over and finished work reaches the progress pill, and is no error in the call")
    func workEvents() async throws {
        var events: [SpaceProgressTracker.VoiceEvent] = []
        let call = try await Call.start { $0.workHandler = { events.append($0) } }
        let ws = call.network.socket(0)
        ws.push(#"{"type":"action_result","action":"dispatch_work","delivered":false,"label":"WEB","error":"no live agent"}"#)
        ws.push(#"{"type":"action_result","action":"send_chat","delivered":true,"label":"WEB"}"#)
        ws.push(#"{"type":"action_result","action":"dispatch_work","delivered":true,"label":"WEB"}"#)
        #expect(await pollUntil { events.count == 1 })
        let lines = call.voice.transcriptLines.count
        call.voice.errorMessage = nil
        ws.push(
            #"{"type":"agent_completion","id":"done-1","spaceKey":"web","label":"WEB","paneId":"w2:p1","agent":"claude","finishedAt":"2026-12-27T10:00:00.000Z","durationMs":90000,"snippet":null}"#
        )
        #expect(await pollUntil { events.count == 2 })
        #expect(events == [.dispatched(label: "WEB"), .finished(AgentCompletion(id: "done-1", spaceKey: "web", label: "WEB"))])
        #expect(call.voice.errorMessage == nil)
        #expect(call.voice.transcriptLines.count == lines)
    }

    @Test("An old private message does not end a call in a public Space. A private pane does")
    func privateRowIsNoPrivateSpace() async throws {
        let call = try await Call.start()
        func snapshot(_ space: Space) -> DeskSnapshot { DeskChromeStateTests.snapshot([space]) }
        let old = DeskChromeStateTests.item("old", "[Private local message hidden on remote view]", local: true)
        call.voice.enforceLocalPrivacyGuard(snapshot: snapshot(DeskChromeStateTests.space("athena", number: 0, feed: [old])))
        #expect(call.voice.isOpen)
        call.voice.enforceLocalPrivacyGuard(snapshot: snapshot(Call.space("athena", isPrivate: true)))
        #expect(!call.voice.isOpen)
        #expect(call.voice.errorMessage?.contains("private local") == true)
    }

    /// Long enough for queued work to run, so that "nothing happened" means something.
    private func dwell() async throws {
        try await Task.sleep(for: .milliseconds(80))
    }
}

// MARK: - Harness

/// A live Gemini call with a scripted server, a new fake socket per connection and a manual clock.
@MainActor
private struct Call {
    let voice: VoiceSessionController
    let audio: MockAudioDuplexEngine
    let network: FakeNetwork
    let server: FakeServer
    let clock: ManualClock

    static func start(configure: (VoiceSessionController) -> Void = { _ in }) async throws -> Call {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "bearer-secret-token-1234567890",
            localUnlockSecret: nil,
            device: nil
        )
        let clock = ManualClock()
        let server = FakeServer()
        let network = FakeNetwork()
        let audio = MockAudioDuplexEngine()
        let voice = VoiceSessionController(
            api: DeskAPIClient(auth: auth, transport: server),
            wsFactory: network,
            audioEngine: audio,
            monotonicClock: { clock.now() },
            handoffTiming: VoiceHandoff.Timing(),
            handoffSleep: { try await clock.sleep($0) }
        )
        voice.deadMicWatchdogInterval = .seconds(30)
        configure(voice)
        await voice.start(space: space("athena"))
        network.socket(0).push(ready("s1"))
        #expect(await pollUntil { voice.status == .listening })
        return Call(voice: voice, audio: audio, network: network, server: server, clock: clock)
    }

    func speak(_ frames: Int) {
        for _ in 0..<frames { audio.emitMicFrame(Data(repeating: 0x11, count: 640), rms: 0.2) }
    }

    func dropConnection(code: Int = 1006) {
        network.newest.close(code: code, reason: nil)
    }

    static func ready(_ sessionId: String, spaceKey: String = "athena") -> String {
        #"{"type":"ready","sessionId":"\#(sessionId)","mode":"live","muted":false,"speakReplies":true,"targetSpaceKey":"\#(spaceKey)","targetLabel":"\#(spaceKey.uppercased())","targetPaneId":"w1:p1","idleResetS":120,"engine":{"engine":"gemini_live","label":"Gemini Live","ready":true,"isCloud":true,"audioOut":"pcm16","hint":""}}"#
    }

    static func space(_ key: String, isPrivate: Bool = false) -> Space {
        Space(
            spaceKey: key, workspaceId: "w-\(key)", number: 0, label: key.uppercased(),
            isAthena: key == "athena", focused: false, status: .waiting, summary: "", checklist: [],
            checklistSource: .live, ctxPct: 20, activeOffload: nil, paneCount: 1, tabCount: 1,
            openDecisionCount: 0, blockedCount: 0, local: isPrivate, primaryPaneId: "w1:\(key)",
            panes: [Pane(paneId: "w1:\(key)", workspaceId: "w-\(key)", tabId: "t1", title: key, agent: .agy, status: .waiting, local: isPrivate)],
            feed: [], artifacts: [], updatedAt: 0
        )
    }

    static func snapshot(privateKeys: Set<String>) -> DeskSnapshot {
        DeskSnapshot(
            schemaVersion: "desk-v2-2", generatedAt: 1, port: 8766, portKind: .remote,
            herdrOnline: true, herdrError: nil,
            spaces: ["athena", "tax"].map { space($0, isPrivate: privateKeys.contains($0)) },
            decisions: [], permissions: [], rolloverCandidates: [], voice: .standby, telemetry: .empty
        )
    }
}

/// Time that only moves when the test says so. One sleeper at a time is all the handoff uses.
private final class ManualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var time: TimeInterval = 1_000
    private var nextId = 0
    private var sleepers: [Int: (due: TimeInterval, continuation: CheckedContinuation<Void, Error>)] = [:]
    private var cancelled: Set<Int> = []

    func now() -> TimeInterval { lock.withLock { time } }
    var hasTimer: Bool { lock.withLock { !sleepers.isEmpty } }
    var nextWait: TimeInterval? { lock.withLock { sleepers.values.map { $0.due - time }.min() } }

    func sleep(_ seconds: TimeInterval) async throws {
        let id = lock.withLock {
            nextId += 1
            return nextId
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let isCancelled = lock.withLock {
                    if cancelled.contains(id) { return true }
                    sleepers[id] = (time + seconds, continuation)
                    return false
                }
                if isCancelled { continuation.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let sleeper = lock.withLock {
                cancelled.insert(id)
                return sleepers.removeValue(forKey: id)
            }
            sleeper?.continuation.resume(throwing: CancellationError())
        }
    }

    /// Waits until a timer runs, then moves the time to it.
    func advanceToNextTimer() async {
        // Taken in one step: a timer seen running may be stopped before a second look.
        guard await pollUntil({ self.fireNextTimer() }) else {
            Issue.record("no timer to wait for")
            return
        }
    }

    private func fireNextTimer() -> Bool {
        let continuation: CheckedContinuation<Void, Error>? = lock.withLock {
            guard let next = sleepers.min(by: { $0.value.due < $1.value.due }) else { return nil }
            sleepers[next.key] = nil
            time = max(time, next.value.due)
            return next.value.continuation
        }
        continuation?.resume()
        return continuation != nil
    }
}

private final class FakeNetwork: DeskWebSocketFactory, @unchecked Sendable {
    private let lock = NSLock()
    private var sockets: [MockWebSocketTask] = []

    var socketCount: Int { lock.withLock { sockets.count } }
    var newest: MockWebSocketTask { lock.withLock { sockets.last! } }
    func socket(_ index: Int) -> MockWebSocketTask {
        lock.withLock {
            precondition(index < sockets.count, "socket \(index) of \(sockets.count)")
            return sockets[index]
        }
    }

    func makeTask(with request: URLRequest) -> DeskWebSocketTaskProtocol {
        let socket = MockWebSocketTask()
        lock.withLock { sockets.append(socket) }
        return socket
    }
}

/// Answers the n-th `/api/voice` request with session `s<n+1>`, unless told otherwise.
private final class FakeServer: HTTPTransport, @unchecked Sendable {
    enum Answer {
        case json(String)
        case failure
        /// Answers as usual, but only after `releaseHeld`, and even if the caller gave up.
        case held
    }

    private let lock = NSLock()
    private var bodies: [Data] = []
    private var scripted: [Int: Answer] = [:]
    private var held: [CheckedContinuation<Void, Never>] = []

    var answers: [Int: Answer] {
        get { lock.withLock { scripted } }
        set { lock.withLock { scripted = newValue } }
    }
    var requestCount: Int { lock.withLock { bodies.count } }
    func request(_ index: Int) -> [String: Any] {
        let body = lock.withLock {
            precondition(index < bodies.count, "request \(index) of \(bodies.count)")
            return bodies[index]
        }
        return (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
    }
    func releaseHeld() {
        let waiting = lock.withLock {
            defer { held = [] }
            return held
        }
        waiting.forEach { $0.resume() }
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (index, answer): (Int, Answer?) = lock.withLock {
            bodies.append(request.httpBody ?? Data())
            return (bodies.count - 1, scripted[bodies.count - 1])
        }
        var json = #"{"ok":true,"ticket":"0123456789abcdef0123456789abcdef","sessionId":"s\#(index + 1)"}"#
        switch answer {
        case .json(let text): json = text
        case .failure: throw URLError(.networkConnectionLost)
        case .held: await withCheckedContinuation { continuation in lock.withLock { held.append(continuation) } }
        case nil: break
        }
        return (Data(json.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

private extension MockWebSocketTask {
    func push(_ json: String) { pushIncoming(.text(json)) }

    private var sentObjects: [[String: Any]] {
        sentTextsSnapshot().compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
    }
    var pingIds: [Int] {
        sentObjects.compactMap { $0["type"] as? String == "ping" ? $0["id"] as? Int : nil }
    }
    /// The on/off value of each command of this type, in the order sent.
    func commands(_ type: String) -> [Bool] {
        sentObjects.filter { $0["type"] as? String == type }.compactMap { ($0["enabled"] ?? $0["muted"]) as? Bool }
    }
}
