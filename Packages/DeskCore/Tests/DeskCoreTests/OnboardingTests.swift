@testable import DeskCore
import Foundation
import Testing

/// Who is new to Desk, and the setup that opens for them (JND-220).
@Suite("First run (JND-220)")
@MainActor
struct FirstRunTests {
    private let fixture = OnboardingFixture()

    @Test("A Mac without a pairing and without a saved setting is new, and stays new after pairing")
    func new() {
        let store = fixture.store()
        #expect(store.setup.isNewUser == nil)
        #expect(store.decideIsNewUser(isPaired: false))
        #expect(store.decideIsNewUser(isPaired: true), "the first answer is kept")
        fixture.defaults.set(true, forKey: "desk.appearance")
        #expect(fixture.store().decideIsNewUser(isPaired: true), "also after a restart, with settings saved")
    }

    @Test("Somebody who updates is not new: paired, or with any setting of Desk")
    func updated() {
        #expect(!fixture.store().decideIsNewUser(isPaired: true))
        #expect(!fixture.store().decideIsNewUser(isPaired: false), "unpairing later makes nobody new")

        let unpaired = OnboardingFixture()
        unpaired.defaults.set("warm", forKey: "desk.appearance")
        #expect(!unpaired.store().decideIsNewUser(isPaired: false))
    }

    @Test("Settings of macOS itself do not count as use of Desk")
    func systemKeys() {
        fixture.defaults.set("0 0 1200 800", forKey: "NSWindow Frame main")
        #expect(fixture.store().decideIsNewUser(isPaired: false))
    }

    /// The app saves settings during its launch, after the store has looked.
    @Test("What this launch saves does not count")
    func sameLaunch() {
        let store = fixture.store()
        fixture.defaults.set(true, forKey: "desk.features")
        #expect(store.decideIsNewUser(isPaired: false))
    }
}

@Suite("Setup of a new Mac (JND-220)")
@MainActor
struct SetupWizardStateTests {
    private let fixture = OnboardingFixture()

    private func make() -> (SetupWizardState, TourState) {
        let store = fixture.store()
        let tour = TourState(stops: TourContent.stops(for: .mac), store: store)
        return (SetupWizardState(store: store, tour: tour), tour)
    }

    @Test("It opens by itself for somebody new, on the first page, once")
    func opensOnce() {
        let (setup, _) = make()
        #expect(setup.openIfNew(isPaired: false, isVoiceCallActive: false))
        #expect(setup.isPresented && setup.page == .system && setup.isFirst)
        #expect(!setup.openIfNew(isPaired: false, isVoiceCallActive: false))
        setup.didAppear()
        #expect(!make().0.openIfNew(isPaired: false, isVoiceCallActive: false), "also when the app was quit in the middle")
    }

    @Test("A window that never came on screen does not use up the first time")
    func neverShown() {
        #expect(make().0.openIfNew(isPaired: false, isVoiceCallActive: false))
        #expect(make().0.openIfNew(isPaired: false, isVoiceCallActive: false))
    }

    @Test("Somebody who updates is not disturbed: no setup, no tour, today and on every later launch")
    func updated() {
        for isPaired in [true, false, true] {
            let (setup, tour) = make()
            #expect(!setup.openIfNew(isPaired: isPaired, isVoiceCallActive: false))
            #expect(!tour.openIfAwaited(isPaired: isPaired, isVoiceCallActive: false))
            #expect(!setup.isPresented && !tour.isPresented)
        }
    }

    @Test("They can open it at any time, from the menu or from Settings")
    func byHand() {
        let (setup, _) = make()
        setup.openIfNew(isPaired: true, isVoiceCallActive: false)
        setup.open()
        #expect(setup.isPresented)
        setup.later()
        setup.settingsDidClose()
        #expect(!setup.isPresented, "closing Settings alone opens nothing")
        setup.openAfterSettings()
        #expect(!setup.isPresented)
        setup.settingsDidClose()
        #expect(setup.isPresented)
    }

    @Test("Not over a call")
    func call() {
        #expect(!make().0.openIfNew(isPaired: false, isVoiceCallActive: true))
        #expect(make().0.openIfNew(isPaired: false, isVoiceCallActive: false))
    }

    @Test("Three pages, forward and back, and neither end closes it")
    func pages() {
        let (setup, _) = make()
        setup.next()
        #expect(setup.page == .system, "closed, it does not move")
        setup.open()
        setup.back()
        #expect(setup.page == .system)
        setup.next()
        #expect(setup.page == .agents && !setup.isFirst && !setup.isLast)
        for _ in 0..<5 { setup.next() }
        #expect(setup.page == .how && setup.isLast && setup.isPresented)
        setup.back()
        #expect(setup.page == .agents)
    }

    @Test("The last button hands over to the tour when the window has closed")
    func handsOver() {
        let (setup, tour) = make()
        setup.open()
        setup.startTour()
        #expect(!setup.isPresented && !tour.isPresented)
        #expect(tour.openIfAwaited(isPaired: true, isVoiceCallActive: false))
        #expect(tour.isFirst)
    }

    @Test("Not connected yet: the tour waits for the first workspace, also after a restart of the app")
    func tourWaits() {
        let (setup, tour) = make()
        setup.open()
        setup.startTour()
        #expect(!tour.openIfAwaited(isPaired: false, isVoiceCallActive: false))
        #expect(make().1.openIfAwaited(isPaired: true, isVoiceCallActive: false))
    }

    @Test("Finish later opens nothing afterwards")
    func later() {
        let (setup, tour) = make()
        setup.openIfNew(isPaired: false, isVoiceCallActive: false)
        setup.didAppear()
        setup.later()
        setup.didPair()
        #expect(!setup.isPresented)
        #expect(!tour.openIfAwaited(isPaired: true, isVoiceCallActive: false))
    }

    @Test("It makes room for the pairing form and goes on with the agents, also after a restart")
    func otherMac() {
        let (setup, _) = make()
        setup.open()
        setup.stepAsideForPairing()
        #expect(!setup.isPresented)
        let (after, _) = make()
        after.didPair()
        #expect(after.isPresented && after.page == .agents)
        after.later()
        after.didPair()
        #expect(!after.isPresented, "once")
    }

    @Test("Connecting inside the setup does not move it")
    func pairsWhileOpen() {
        let (setup, _) = make()
        setup.open()
        setup.didPair()
        #expect(setup.isPresented && setup.page == .system)
    }

    @Test("Opening it closes a tour that is on screen, and unpairing drops what waits for Settings")
    func others() {
        let (setup, tour) = make()
        tour.open()
        setup.open()
        #expect(!tour.isPresented)
        setup.later()
        setup.openAfterSettings()
        setup.didUnpair()
        setup.settingsDidClose()
        #expect(!setup.isPresented)
    }
}

@Suite("Agent sign-in (JND-220)")
struct AgentSignInTests {
    @Test("Claude Code answers in JSON, whatever stands around it", arguments: [
        (#"{"loggedIn": true, "email": "a@b.c"}"#, AgentSignIn.signedIn),
        ("Update available\n{\n  \"loggedIn\": false\n}\n", .signedOut),
        ("not json", .unknown), ("", .unknown), ("}{", .unknown), (#"{"other":1}"#, .unknown),
    ])
    func claude(output: String, expected: AgentSignIn) {
        // Signed out it ends with 1, so the exit code decides nothing.
        for code: Int32 in [0, 1] { #expect(AgentCLI.claude.signIn(exitCode: code, output: output) == expected) }
    }

    @Test("Codex answers in words", arguments: [
        ("Logged in using ChatGPT", Int32(0), AgentSignIn.signedIn), ("Not logged in", 1, .signedOut),
        ("Not logged in", 0, .signedOut), ("Logged in using ChatGPT", 1, .unknown), ("", 0, .unknown), ("error: x", 2, .unknown),
    ])
    func codex(output: String, code: Int32, expected: AgentSignIn) {
        #expect(AgentCLI.codex.signIn(exitCode: code, output: output) == expected)
    }

    @Test("Antigravity answers with its exit code, and an old version with its usage", arguments: [
        ("", Int32(0), AgentSignIn.signedIn), ("", 1, .signedOut), ("", 2, .unknown),
        ("Usage: agy [options]", 0, .unknown), ("unknown flag: --status", 1, .unknown),
    ])
    func antigravity(output: String, code: Int32, expected: AgentSignIn) {
        #expect(AgentCLI.antigravity.signIn(exitCode: code, output: output) == expected)
    }

    @Test("A program that does not end is not taken for signed out", arguments: AgentCLI.allCases)
    func timeout(agent: AgentCLI) {
        #expect(agent.signIn(exitCode: nil, output: #"{"loggedIn": true} Logged in"#) == .unknown)
    }

    @Test("The question never signs in or out, and every agent has a command and a maker", arguments: AgentCLI.allCases)
    func commands(agent: AgentCLI) {
        #expect(agent.statusArguments.contains { $0.hasSuffix("status") })
        #expect(!agent.statusArguments.contains("logout"))
        #expect(agent.signInCommand.hasPrefix(agent.executableName + " "))
        #expect(!agent.maker.isEmpty)
    }

    @Test("Desk opens no file of an agent")
    func readsNoFiles() throws {
        for file in ["DeskMacApp/Services/MacAgentSignInProbe.swift", "DeskMacApp/Services/MacCommandRunner.swift", "Packages/DeskCore/Sources/DeskCore/Models/AgentSignIn.swift"] {
            let source = try MacSourceGuard.strippedSource(file)
            for word in ["auth.json", "credentials", ".claude", ".codex/", "Keychain", "SecItem"] {
                #expect(!source.replacingOccurrences(of: "case .claude", with: "").contains(word), "\(file) \(word)")
            }
        }
    }
}

private struct FixedSignIn: AgentSignInProbing {
    let answers: [AgentCLI: AgentSignIn]
    func signIn(of agent: AgentCLI) async -> AgentSignIn { answers[agent] ?? .notInstalled }
}

@Suite("Agent sign-in check (JND-220)")
@MainActor
struct AgentSignInCheckerTests {
    @Test("Every agent gets an answer, and one that is signed in is enough")
    func check() async {
        let checker = AgentSignInChecker(probe: FixedSignIn(answers: [.codex: .signedIn, .claude: .signedOut]))
        #expect(checker.results.isEmpty && !checker.hasSignedInAgent)
        await checker.check()
        #expect(checker.results == [.claude: .signedOut, .codex: .signedIn, .antigravity: .notInstalled])
        #expect(checker.hasSignedInAgent && !checker.isChecking)
    }

    @Test("No agent is signed in")
    func none() async {
        let checker = AgentSignInChecker(probe: FixedSignIn(answers: [.codex: .unknown, .claude: .signedOut]))
        await checker.check()
        #expect(!checker.hasSignedInAgent)
    }

    @Test("A check that is cancelled leaves the last answers alone")
    func cancelled() async {
        let checker = AgentSignInChecker(probe: FixedSignIn(answers: [.codex: .signedIn]))
        let task = Task { await checker.check() }
        task.cancel()
        await task.value
        #expect(checker.results.isEmpty && !checker.isChecking)
    }
}

@Suite("Setup connects this Mac (JND-220)")
@MainActor
struct SetupConnectTests {
    private struct NoPrograms: MacSetupProbing {
        func installedPrograms(_ names: [String]) async -> Set<String> { [] }
        func hasServerFolder() async -> Bool { false }
    }

    private nonisolated static func answer(_ request: URLRequest) throws -> (Data, Int) {
        guard request.url?.path == "/api/health" else { throw DeskAPIError.network("offline") }
        return (Data(#"{"ok":true,"service":"desk-v2","portKind":"local","herdrOnline":true}"#.utf8), 200)
    }

    @Test("Connecting is offered when a server answers or is built in, and not over another program")
    func canConnect() {
        func hub(_ server: MacHubFacts.Server, builtIn: Bool = false) -> Bool {
            MacSetupReport(hub: MacHubFacts(server: server, hasServerFolder: false, hasHerdr: false, agents: [], hasBuiltInServer: builtIn)).canConnectHere
        }
        #expect(hub(.answers(herdrOnline: true, backendMode: nil)))
        #expect(hub(.silent, builtIn: true))
        #expect(!hub(.silent))
        #expect(!hub(.otherProgram, builtIn: true))
        #expect(!MacSetupReport(remote: .notPaired).canConnectHere)
    }

    @Test("The button starts the server first, then pairs with this Mac")
    func connects() async throws {
        let (store, _) = try await SetupFixture.store(pairedWith: nil, Self.answer)
        let checker = MacSetupChecker(store: store, probe: NoPrograms(), host: .arm64, hasBuiltInServer: { true })
        var prepared: [String] = []
        await checker.connectThisMac(label: "Mac") { prepared.append($0.absoluteString) }
        #expect(prepared == ["http://127.0.0.1:8765/"])
        #expect(store.isPaired && store.remoteHubName == nil)
        #expect(checker.connectProblem == nil && !checker.isConnecting && checker.report != nil)
        #expect(checker.otherMacReport == nil)
        await checker.connectThisMac(label: "Mac") { _ in prepared.append("again") }
        #expect(prepared.count == 1, "a paired Mac is left alone")
        await store.unpair()
    }

    @Test("A server that does not start leaves this Mac unpaired and says why; the next try clears that")
    func fails() async throws {
        struct Refused: LocalizedError { var errorDescription: String? { "It did not start." } }
        let (store, _) = try await SetupFixture.store(pairedWith: nil, Self.answer)
        let checker = MacSetupChecker(store: store, probe: NoPrograms(), host: .arm64, hasBuiltInServer: { true })
        await checker.connectThisMac(label: "Mac") { _ in throw Refused() }
        #expect(!store.isPaired && !checker.isConnecting)
        #expect(checker.connectProblem == "It did not start.")
        await checker.connectThisMac(label: "Mac") { _ in }
        #expect(checker.connectProblem == nil && store.isPaired)
        await store.unpair()
    }

    @Test("A look that began before the connection never replaces the one after it")
    func lookUnderWay() async throws {
        /// Holds the first look until the second one is done.
        actor Gate: MacSetupProbing {
            private var looks = 0
            private var isOpen = false
            private(set) var hasBegun = false
            func open() { isOpen = true }
            func installedPrograms(_ names: [String]) async -> Set<String> {
                looks += 1
                guard looks == 1 else { return ["herdr", "claude"] }
                hasBegun = true
                while !isOpen { try? await Task.sleep(for: .milliseconds(2)) }
                return []
            }
            func hasServerFolder() async -> Bool { false }
        }
        let gate = Gate()
        let (store, _) = try await SetupFixture.store(pairedWith: nil, Self.answer)
        let checker = MacSetupChecker(store: store, probe: gate, host: .arm64)
        let first = Task { await checker.check() }
        while !(await gate.hasBegun) { try await Task.sleep(for: .milliseconds(2)) }
        await checker.connectThisMac(label: "Mac") { _ in }
        #expect(checker.report?.isReady == true && !checker.isChecking)
        await gate.open()
        await first.value
        #expect(checker.report?.isReady == true && !checker.isChecking)
        await store.unpair()
    }

    @Test("A try that is stopped is not shown as a problem")
    func stopped() async throws {
        let (store, _) = try await SetupFixture.store(pairedWith: nil, Self.answer)
        let checker = MacSetupChecker(store: store, probe: NoPrograms(), host: .arm64)
        await checker.connectThisMac(label: "Mac") { _ in throw CancellationError() }
        #expect(checker.connectProblem == nil && !checker.isConnecting && !store.isPaired)
    }

    @Test("A Mac that could run the agents, but uses another one, shows how that one is")
    func otherMac() async throws {
        let (store, _) = try await SetupFixture.store(pairedWith: "https://office-mini.example.ts.net/", Self.answer)
        await store.bootstrap()
        let checker = MacSetupChecker(store: store, probe: NoPrograms(), host: .arm64)
        await checker.check()
        #expect(checker.otherMacReport == MacSetupReport(remote: .answers(hub: "office-mini")))
        await store.unpair()
        await checker.check()
        #expect(checker.otherMacReport == nil)
    }
}
