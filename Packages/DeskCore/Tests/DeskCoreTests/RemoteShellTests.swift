import Foundation
import Testing
@testable import DeskCore

@Suite("Plain terminals and the biometric check before them (JND-218)")
@MainActor
struct RemoteShellTests {
    private typealias F = DeskChromeStateTests
    private let settings = "/api/settings/security", create = "/api/spaces/create"

    private func body(_ request: URLRequest?) throws -> [String: Any] {
        let data = try #require(request?.httpBody)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func challenge(_ request: URLRequest?) -> String? { request?.value(forHTTPHeaderField: "X-Desk-Biometric-Challenge") }

    /// Paired, and with `spaces` on screen.
    private func store(
        _ server: RemoteShellServer, keys: InMemoryHardwareKeyStore = InMemoryHardwareKeyStore(), withKeys: Bool = true, spaces: [Space] = [],
        socket: MockWebSocketTask = MockWebSocketTask()
    ) async throws -> DeskStore {
        socket.pushIncoming(try HiddenModePrivacyTests.encodeWsSnapshot(F.snapshot(spaces)))
        let store = DeskStore(
            auth: try await server.pairedAuth(keys: keys, withKeys: withKeys),
            transport: server,
            wsFactory: MockWebSocketFactory(task: socket),
            audioEngine: MockAudioDuplexEngine(),
            defaults: UserDefaults(suiteName: "RemoteShell-\(UUID().uuidString)")!,
            startupSnapshotFallbackDelay: 0.5
        )
        await store.bootstrap()
        return store
    }

    // MARK: - Messages

    @Test("A plain terminal is asked for with its mode, and without a brief, a model or an agent")
    func createMessages() throws {
        let encode = { (request: SpaceCreateRequest) in
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: String]
        }
        #expect(try encode(SpaceCreateRequest(shellLabel: "TERMINAL", cwd: "/tmp")) == ["label": "TERMINAL", "cwd": "/tmp", "mode": "shell"])
        #expect(try encode(SpaceCreateRequest(shellLabel: "TERMINAL")) == ["label": "TERMINAL", "mode": "shell"])
        // As before there was a choice, so an older server takes it too.
        #expect(try encode(SpaceCreateRequest(label: "WORK", brief: "do it", model: "m")) == ["label": "WORK", "brief": "do it", "model": "m"])
    }

    @Test("The reason of a 403 says which check is missing, and any other 403 stays what it was")
    func refusals() async throws {
        let server = RemoteShellServer(gate: false)
        let api = DeskAPIClient(auth: try await server.pairedAuth(keys: InMemoryHardwareKeyStore()), transport: server)
        for refusal in [BiometricRefusal.invalid, .hardwareKeyRequired] {
            server.fail(status: 403, body: #"{"ok":false,"error":"no","reason":"\#(refusal.rawValue)"}"#)
            await #expect(throws: DeskAPIError.biometricRefused(refusal)) { try await api.createSpace(SpaceCreateRequest(shellLabel: "T")) }
        }
        for body in [#"{"ok":false,"error":"no"}"#, #"{"ok":false,"error":"no","reason":"something_new"}"#] {
            server.fail(status: 403, body: body)
            await #expect(throws: DeskAPIError.forbidden("no")) { try await api.createSpace(SpaceCreateRequest(shellLabel: "T")) }
        }
    }

    @Test("Which panes take input from a paired device")
    func paneKinds() {
        let kind = { (space: Space) in space.terminalKind(paneId: space.primaryPaneId ?? "") }
        #expect(kind(F.terminalSpace("a", agent: .shell)) == .plainShell)
        #expect(kind(F.terminalSpace("a", agent: .unknown)) == .plainShell)
        #expect(kind(F.terminalSpace("a", agent: .claude)) == .agent)
        #expect(kind(F.terminalSpace("a", agent: .claude, role: .retired)) == .retired)
        #expect(kind(F.terminalSpace("a", agent: .shell, role: .retired)) == .retired)
        #expect(kind(F.terminalSpace("a", label: " Desk ", agent: .claude)) == .deskServer)
        #expect(F.terminalSpace("a").terminalKind(paneId: "gone") == nil)
    }

    // MARK: - The proof

    @Test("The person is asked only when the server wants it, and the proof is for that one request")
    func proof() async throws {
        let server = RemoteShellServer(gate: false), keys = InMemoryHardwareKeyStore()
        let api = DeskAPIClient(auth: try await server.pairedAuth(keys: keys), transport: server)

        _ = try await api.createSpace(SpaceCreateRequest(shellLabel: "ONE"))
        #expect(keys.biometricPromptCount == 0)
        #expect(server.requests("POST", create).count == 1)

        server.set(gate: true)
        for count in 1...2 {
            let created = try await api.createSpace(SpaceCreateRequest(shellLabel: "TWO"))
            #expect(created.ok && created.mode == .shell && created.paneId == "w9:p1")
            #expect(keys.biometricPromptCount == count, "a proof counts once")
        }
        let sent = server.requests("POST", create).dropFirst()
        #expect(sent.map { challenge($0) != nil } == [false, true, false, true])
        #expect(Set(sent.compactMap(challenge)).count == 2)
        #expect(keys.lastBiometricPrompt == RemoteShellCopy.askOpen)

        // The path of a pane has a colon in it.
        _ = try await api.sendTerminalInput(paneId: "w1:p1", text: "ls", keys: nil)
        #expect(keys.biometricPromptCount == 3)
        #expect(keys.lastBiometricPrompt == RemoteShellCopy.askType)
    }

    @Test("A wrong proof is not tried again, and a closed check sends nothing more")
    func proofFails() async throws {
        let server = RemoteShellServer(), keys = InMemoryHardwareKeyStore()
        let api = DeskAPIClient(auth: try await server.pairedAuth(keys: keys), transport: server)
        keys.failBiometryWith = .userCancelled
        await #expect(throws: HardwareKeyError.userCancelled) { try await api.createSpace(SpaceCreateRequest(shellLabel: "T")) }
        #expect(server.requests("POST", create).count == 1)

        keys.failBiometryWith = nil
        server.refuseProofs(with: "biometric_required")
        await #expect(throws: DeskAPIError.biometricRefused(.required)) { try await api.createSpace(SpaceCreateRequest(shellLabel: "T")) }
        #expect(server.requests("POST", create).count == 3)
        #expect(keys.biometricPromptCount == 2)

        // Another face was added to the device, and the system dropped the key.
        server.refuseProofs(with: nil)
        keys.failBiometryWith = .keyNotFound(.biometric)
        await #expect(throws: DeskAPIError.biometricRefused(.hardwareKeyRequired)) {
            try await api.createSpace(SpaceCreateRequest(shellLabel: "T"))
        }
    }

    // MARK: - Pairing

    private func pair(_ store: DeskStore) async throws {
        try await store.pair(rawInput: "AbCdEfGhIjKlMnOpQrStUvWx1234", serverURLText: "https://desk.example.ts.net/", deviceLabel: "Test iPhone")
    }

    private func unpairedStore(_ server: RemoteShellServer, _ keys: InMemoryHardwareKeyStore) -> DeskStore {
        DeskStore(
            auth: DeskAuthManager(secretStore: InMemorySecretStore(), hardwareKeyStore: keys),
            transport: server, wsFactory: MockWebSocketFactory(), audioEngine: MockAudioDuplexEngine(),
            defaults: UserDefaults(suiteName: "RemoteShellPair-\(UUID().uuidString)")!, startupSnapshotFallbackDelay: 0.05
        )
    }

    @Test("A new pairing gives the server both keys without a question, and the check then works")
    func pairing() async throws {
        let server = RemoteShellServer(), keys = InMemoryHardwareKeyStore()
        let store = unpairedStore(server, keys)
        try await pair(store)
        #expect(keys.hasKey(for: .device) && keys.hasKey(for: .biometric) && keys.stagedCount == 0)
        #expect(keys.biometricPromptCount == 0)
        #expect(await store.createTerminal())
        #expect(keys.biometricPromptCount == 1)
    }

    @Test("Keys that the server did not take are thrown away", arguments: [true, false])
    func pairingWithoutKeys(hasBiometry: Bool) async throws {
        let server = RemoteShellServer(gate: false), keys = InMemoryHardwareKeyStore()
        server.set(takesKeys: false)
        keys.simulateNoBiometry = !hasBiometry
        let store = unpairedStore(server, keys)
        try await pair(store)
        #expect(store.isPaired)
        #expect(!keys.hasKey(for: .device) && !keys.hasKey(for: .biometric) && keys.stagedCount == 0)
        let claim = try body(server.requests("POST", "/api/claim").last)
        // Both or none: the server refuses a claim with one.
        #expect((claim["devicePublicKey"] != nil) == hasBiometry && (claim["biometricPublicKey"] != nil) == hasBiometry)
        await store.shellGate.load()
        #expect(!store.shellGate.deviceHasKey)
    }

    @Test("A failed claim leaves the keys of the current pairing alone")
    func failedClaim() async throws {
        let server = RemoteShellServer(gate: true), keys = InMemoryHardwareKeyStore()
        let store = try await store(server, keys: keys)
        server.fail(status: 400, body: #"{"ok":false,"error":"expired"}"#)
        await #expect(throws: (any Error).self) { try await pair(store) }
        server.recover()
        // This answer says that it has the keys, but pairs nothing.
        server.set(token: "")
        await #expect(throws: (any Error).self) { try await pair(store) }
        #expect(keys.stagedCount == 0)
        #expect(await store.createTerminal(), "the old keys still pass the check")
    }

    @Test("The preview of a file uses the session of a device with keys, as every other request does")
    func filePreview() async throws {
        let server = RemoteShellServer()
        let path = "/api/files/view/tok1/a.md"
        let withKeys = DeskAPIClient(auth: try await server.pairedAuth(keys: InMemoryHardwareKeyStore()), transport: server)
        #expect(try await withKeys.makeFileViewURLRequest(viewUrl: path).value(forHTTPHeaderField: "Authorization")?.hasPrefix("Bearer session-") == true)
        let without = DeskAPIClient(auth: try await server.pairedAuth(keys: InMemoryHardwareKeyStore(), withKeys: false), transport: server)
        #expect(try await without.makeFileViewURLRequest(viewUrl: path).value(forHTTPHeaderField: "Authorization") == "Bearer pairing-token")
    }

    @Test("A preview that is asked for while the pairing changes takes the credentials of neither server along")
    func filePreviewDuringNewPairing() async throws {
        let auth = try await RemoteShellServer().pairedAuth(keys: InMemoryHardwareKeyStore()), transport = HeldTransport()
        let api = DeskAPIClient(auth: auth, transport: transport)
        transport.holdNext("/api/auth/challenge")
        let request = Task { try await api.makeFileViewURLRequest(viewUrl: "/api/files/view/tok1/a.md") }
        #expect(await transport.waitForHeld("/api/auth/challenge"))
        try await auth.savePairing(serverURL: URL(string: "https://other.example.ts.net/")!, bearerToken: "other-token", localUnlockSecret: nil, device: nil)
        transport.release("/api/auth/challenge", json: #"{"ok":true,"challengeId":"ch-1","nonce":"n","expiresAt":9999999999999}"#)
        await #expect(throws: DeskAPIError.self) { _ = try await request.value }
    }

    @Test("Keys that could not be made end the pairing before the code is used, instead of pairing without them")
    func pairingWhileLockedOut() async throws {
        let server = RemoteShellServer(), keys = InMemoryHardwareKeyStore()
        keys.generateError = HardwareKeyError.keyGenerationFailed("locked out")
        let store = unpairedStore(server, keys)
        await #expect(throws: HardwareKeyError.keyGenerationFailed("locked out")) { try await pair(store) }
        #expect(!store.isPaired && server.requests("POST", "/api/claim").isEmpty)
        keys.generateError = nil
        try await pair(store)
        #expect(store.isPaired && keys.hasKey(for: .biometric))
    }

    // MARK: - The setting

    @Test("The setting is read, turned on without a question, and turned off with one")
    func setting() async throws {
        let server = RemoteShellServer(gate: false), keys = InMemoryHardwareKeyStore()
        let gate = try await store(server, keys: keys).shellGate
        #expect(gate.isOn == nil)
        await gate.load()
        #expect(gate.isOn == false && gate.deviceHasKey)

        await gate.set(true)
        #expect(gate.isOn == true && server.isOn == true && keys.biometricPromptCount == 0)
        let sent = try body(server.requests("PATCH", settings).last)
        #expect(sent.count == 1 && sent["requireBiometricForRemoteShell"] as? Bool == true, "nothing else of the settings goes along")

        await gate.set(false)
        #expect(gate.isOn == false && server.isOn == false && gate.problem == nil)
        #expect(keys.biometricPromptCount == 1 && keys.lastBiometricPrompt == RemoteShellCopy.askTurnOff)
    }

    @Test("A change that did not go through puts the switch back and says why")
    func settingRefused() async throws {
        let server = RemoteShellServer(gate: true), keys = InMemoryHardwareKeyStore()
        let gate = try await store(server, keys: keys).shellGate
        await gate.load()
        keys.failBiometryWith = .userCancelled
        await gate.set(false)
        #expect(gate.isOn == true && server.isOn == true && gate.problem == RemoteShellCopy.cancelled && !gate.isSaving)

        keys.failBiometryWith = nil
        server.fail(status: 500, body: #"{"ok":false,"error":"disk full"}"#)
        await gate.set(false)
        #expect(gate.isOn == true && gate.problem == RemoteShellCopy.notSaved)

        server.recover()
        await gate.set(false)
        #expect(gate.isOn == false && gate.problem == nil)
    }

    @Test("A device from before the keys is told to pair again")
    func settingWithoutKeys() async throws {
        let gate = try await store(RemoteShellServer(gate: true), withKeys: false).shellGate
        await gate.load()
        #expect(gate.isOn == true && !gate.deviceHasKey)
        await gate.set(false)
        #expect(gate.isOn == true && gate.problem == RemoteShellCopy.pairAgainNote)
    }

    @Test("An older server has no such setting, and a server out of reach is no older server")
    func settingUnknown() async throws {
        let server = RemoteShellServer(gate: nil)
        let gate = try await store(server).shellGate
        #expect(await gate.load() == .serverTooOld)
        #expect(gate.isOn == nil)
        await gate.set(true)
        #expect(server.requests("PATCH", settings).isEmpty)
        server.fail(status: 502, body: "")
        guard case .unreachable = await gate.load() else { return #expect(Bool(false), "unreachable") }
    }

    // MARK: - New Terminal

    @Test("New Terminal opens the next free name and shows its terminal as soon as the Space is there")
    func newTerminal() async throws {
        let server = RemoteShellServer(gate: false)
        let socket = MockWebSocketTask()
        let store = try await store(
            server, spaces: [F.terminalSpace("a", label: "Terminal"), F.terminalSpace("b", label: "TERMINAL 3")], socket: socket
        )
        #expect(await pollUntil { store.snapshot.spaces.count == 2 })
        store.selectedTab = .feed
        #expect(await store.createTerminal())
        #expect(try body(server.requests("POST", create).last)["label"] as? String == "TERMINAL 2")
        #expect(store.selectedTab == .feed, "the Space on screen does not change over first")
        #expect(store.newSpacesShown == 0)

        let both = [F.terminalSpace("a"), F.terminalSpace("terminal")]
        socket.pushIncoming(try HiddenModePrivacyTests.encodeWsSnapshot(F.snapshot(both, generatedAt: 2_000)))
        #expect(await pollUntil { store.newSpacesShown == 1 })
        #expect(store.selectedSpaceKey == "terminal" && store.selectedTab == .terminal)
        store.selectedTab = .feed
        socket.pushIncoming(try HiddenModePrivacyTests.encodeWsSnapshot(F.snapshot(both + [F.terminalSpace("c")], generatedAt: 3_000)))
        #expect(await pollUntil { store.snapshot.spaces.count == 3 })
        #expect(store.selectedTab == .feed && store.newSpacesShown == 1, "only once")
    }

    @Test("With a name and a folder of the person, and without spaces around them")
    func newTerminalWithDetails() async throws {
        let server = RemoteShellServer(gate: false)
        let store = try await store(server)
        #expect(await store.createTerminal(label: " BUILD ", cwd: " ~/Code "))
        #expect(try body(server.requests("POST", create).last) as? [String: String] == ["label": "BUILD", "cwd": "~/Code", "mode": "shell"])
        #expect(await store.createTerminal(label: "BUILD", cwd: "  "))
        #expect(try body(server.requests("POST", create).last)["cwd"] == nil)
    }

    @Test("An older server is not asked, because it would start an agent")
    func newTerminalOnOldServer() async throws {
        let server = RemoteShellServer(gate: nil)
        let store = try await store(server)
        #expect(await store.createTerminal() == false)
        #expect(server.requests("POST", create).isEmpty)
        #expect(store.toast?.message == PlainTerminalCopy.serverTooOld && store.toast?.isError == true)
        #expect(!store.isCreatingTerminal)
    }

    @Test("A check that fails opens nothing and says so")
    func newTerminalRefused() async throws {
        let keys = InMemoryHardwareKeyStore()
        let store = try await store(RemoteShellServer(), keys: keys)
        keys.failBiometryWith = .authFailed
        #expect(await store.createTerminal() == false)
        #expect(store.toast?.message == RemoteShellCopy.checkUnavailable)

        let old = try await self.store(RemoteShellServer(), withKeys: false)
        #expect(await old.createTerminal() == false)
        #expect(old.toast?.message == RemoteShellCopy.openNeedsPairing)
    }

    @Test("A plain terminal opens on its terminal, and an agent on its feed")
    func preferredTabs() async throws {
        let store = try await store(RemoteShellServer())
        #expect(store.preferredTab(for: F.terminalSpace("a")) == .terminal)
        #expect(store.preferredTab(for: F.terminalSpace("a", agent: .claude)) == .feed)
    }
}
