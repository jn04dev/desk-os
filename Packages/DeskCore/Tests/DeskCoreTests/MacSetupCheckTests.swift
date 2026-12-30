import Foundation
import Testing
@testable import DeskCore

@MainActor
enum SetupFixture {
    /// A store on a scripted server, paired with `server` unless it is nil. Pairing shows after `bootstrap()`.
    static func store(
        pairedWith server: String?,
        _ handler: @escaping @Sendable (URLRequest) throws -> (Data, Int)
    ) async throws -> (DeskStore, MockHTTPTransport) {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        if let server {
            try await auth.savePairing(
                serverURL: URL(string: server)!,
                bearerToken: server.hasPrefix("http:") ? DeskProtocolConstants.localLoopbackToken : "token",
                localUnlockSecret: nil,
                device: nil
            )
        }
        let transport = MockHTTPTransport()
        transport.handler = handler
        let store = DeskStore(
            auth: auth,
            transport: transport,
            wsFactory: MockWebSocketFactory(),
            audioEngine: MockAudioDuplexEngine(),
            defaults: UserDefaults(suiteName: "setup-\(UUID().uuidString)")!
        )
        return (store, transport)
    }
}

/// Counts every look at this Mac, so a test can prove that there was none.
private actor RecordingProbe: MacSetupProbing {
    private(set) var looks = 0
    private let programs: Set<String>

    init(programs: Set<String> = []) {
        self.programs = programs
    }

    func installedPrograms(_ names: [String]) -> Set<String> {
        looks += 1
        return programs.intersection(names)
    }

    func hasServerFolder() -> Bool {
        looks += 1
        return false
    }
}

@Suite("Health answer (JND-203)")
struct HealthResponseTests {
    private func decode(_ json: String) throws -> HealthResponse {
        try JSONDecoder().decode(HealthResponse.self, from: Data(json.utf8))
    }

    @Test("A 1.6.0 server sends none of the new fields")
    func older() throws {
        let health = try decode(#"{"ok":true,"service":"desk-v2","portKind":"local","port":8765,"herdrOnline":true,"spaces":3,"memory":{"rss":1}}"#)
        #expect(health.ok && health.portKind == .local && health.spaces == 3)
        #expect(health.instanceId == nil && health.version == nil && health.backendMode == nil)
    }

    @Test("A newer server names its run, version and mode")
    func newer() throws {
        let health = try decode(#"{"ok":true,"service":"desk-v2","portKind":"local","instanceId":"a1","version":"2.0.0","backendMode":"embedded"}"#)
        #expect(health.instanceId == "a1" && health.version == "2.0.0" && health.backendMode == .embedded)
    }

    @Test("An unknown form of a new field never breaks the answer")
    func unknown() throws {
        let health = try decode(#"{"ok":true,"service":"desk-v2","instanceId":7,"version":null,"backendMode":"cloud"}"#)
        #expect(health.ok)
        #expect(health.instanceId == nil && health.version == nil && health.backendMode == nil)
    }
}

@Suite("Setup check report (JND-203)")
struct MacSetupReportTests {
    private func hub(_ server: MacHubFacts.Server, folder: Bool = false, herdr: Bool = false, agents: Set<AgentCLI> = []) -> MacSetupReport {
        MacSetupReport(hub: MacHubFacts(server: server, hasServerFolder: folder, hasHerdr: herdr, agents: agents))
    }

    private func item(_ kind: MacSetupItem.Kind, _ report: MacSetupReport) throws -> MacSetupItem {
        try #require(report.items.first { $0.kind == kind })
    }

    @Test("A complete hub is ready and has no steps")
    func ready() {
        let report = hub(.answers(herdrOnline: true, backendMode: .external), folder: true, herdr: true, agents: [.codex, .claude])
        #expect(report.isReady)
        #expect(report.items.map(\.kind) == [.server, .herdr, .agents])
        #expect(report.items.allSatisfy { $0.steps.isEmpty })
        #expect(report.items.last?.detail == "Installed on this Mac: Claude Code and Codex.")
    }

    @Test("An empty Mac gets steps for all three, with the commands")
    func empty() throws {
        let report = hub(.silent)
        #expect(!report.isReady)
        #expect(report.items.allSatisfy { $0.status == .missing })
        #expect(try item(.server, report).steps.map { $0.command != nil } == [false, true, true])
        #expect(try item(.herdr, report).steps.map(\.command) == ["curl -fsSL https://herdr.dev/install.sh | sh", "herdr"])
        #expect(try item(.agents, report).steps.compactMap(\.command) == AgentCLI.allCases.map(\.installCommand))
    }

    @Test("Each step for an agent names the agent whose command it shows")
    func agentStepsMatch() throws {
        let steps = try item(.agents, hub(.silent)).steps
        #expect(steps.count == AgentCLI.allCases.count)
        for (step, agent) in zip(steps, AgentCLI.allCases) { #expect(step.text.contains(agent.displayName)) }
    }

    @Test("A step ends with a colon exactly when a command follows")
    func colons() {
        let servers: [MacHubFacts.Server] = [.silent, .otherProgram, .answers(herdrOnline: false, backendMode: .embedded), .answers(herdrOnline: false, backendMode: nil)]
        var reports = servers.flatMap { server in
            [true, false].flatMap { a in [true, false].map { b in hub(server, folder: a, herdr: b) } }
        }
        reports += [.init(remote: .notPaired), .init(remote: .silent(hub: "mini"))]
        for step in reports.flatMap(\.items).flatMap(\.steps) {
            #expect(step.text.hasSuffix(":") == (step.command != nil), "\(step.text)")
        }
    }

    @Test("A server that ran here before is to be started, not installed")
    func stoppedServer() throws {
        let server = try item(.server, hub(.silent, folder: true))
        #expect(server.status == .needsAttention)
        #expect(server.steps.map(\.command) == ["bin/desk-server --port 8765"])
        #expect(try item(.server, hub(.otherProgram)).status == .needsAttention)
    }

    @Test("Herdr follows what the server knows")
    func herdr() throws {
        // An older server may not say. The program is there, so nothing is wrong.
        #expect(try item(.herdr, hub(.answers(herdrOnline: nil, backendMode: nil), herdr: true)).status == .ready)
        #expect(try item(.herdr, hub(.silent, herdr: true)).status == .ready)
        // Online, though the search found nothing.
        #expect(try item(.herdr, hub(.answers(herdrOnline: true, backendMode: nil))).status == .ready)
        #expect(try item(.herdr, hub(.answers(herdrOnline: false, backendMode: .external), herdr: true)).steps.map(\.command) == ["herdr"])
        #expect(try item(.herdr, hub(.answers(herdrOnline: false, backendMode: .external))).status == .missing)
        // Built in: never ask to install it.
        let builtIn = try item(.herdr, hub(.answers(herdrOnline: false, backendMode: .embedded)))
        #expect(builtIn.status == .needsAttention)
        #expect(builtIn.steps.allSatisfy { $0.command == nil })
    }

    @Test("The Herdr inside Desk says how it is, and only the state that needs a click has a step (JND-216)")
    func builtInHerdr() throws {
        func row(_ state: EmbeddedHerdrStatus.State, online: Bool = false) throws -> MacSetupItem {
            try item(.herdr, hub(.answers(herdrOnline: online, backendMode: .embedded, embeddedHerdr: EmbeddedHerdrStatus(state: state))))
        }
        // The server may not have looked since it started its own.
        #expect(try row(.running).status == .ready)
        #expect(try row(.running, online: true).status == .ready)
        for state in [EmbeddedHerdrStatus.State.starting, .backingOff, .unresponsive, .unknown] {
            let waiting = try row(state)
            #expect(waiting.status == .needsAttention && waiting.steps.isEmpty, "\(state)")
        }
        let failed = try row(.failed)
        #expect(failed.status == .needsAttention)
        #expect(failed.steps == [MacSetupStep(HerdrCopy.checkFailedStep)])
        #expect(!failed.steps[0].text.hasSuffix(":"))
    }

    @Test("Before the server inside Desk runs, nobody is told to install Herdr (JND-216)")
    func builtInBeforeStart() throws {
        let facts = MacHubFacts(server: .silent, hasServerFolder: false, hasHerdr: false, agents: [], hasBuiltInServer: true)
        let row = try item(.herdr, MacSetupReport(hub: facts))
        #expect(row.status == .ready && row.steps.isEmpty)
    }

    @Test("An Intel Mac is never told to install a backend", arguments: [MacRemoteFacts.notPaired, .silent(hub: "mini"), .answers(hub: "mini")])
    func intel(facts: MacRemoteFacts) {
        let report = MacSetupReport(remote: facts)
        #expect(report.role == .remoteClient)
        #expect(report.items.map(\.kind) == [.hub])
        #expect(report.items.flatMap(\.steps).allSatisfy { $0.command == nil })
        #expect(report.isReady == (facts == .answers(hub: "mini")))
        let text = MacSetupCopy.intro(.remoteClient) + report.items.flatMap { [$0.detail] + $0.steps.map(\.text) }.joined()
        for word in ["Herdr", "Node", "pnpm", "curl"] { #expect(!text.contains(word)) }
    }

    @Test("DeskCore's part knows no user interface framework")
    func platformAgnostic() throws {
        for file in ["Models/MacSetupReport", "Models/QuitCopy", "Models/DeskBackendArchitecture", "State/MacSetupChecker", "State/QuitReminder"] {
            let source = try MacSourceGuard.strippedSource("Packages/DeskCore/Sources/DeskCore/\(file).swift")
            for framework in ["SwiftUI", "AppKit", "UIKit"] { #expect(!source.contains("import \(framework)")) }
        }
    }
}

@Suite("Setup check run (JND-203)")
@MainActor
struct MacSetupCheckerTests {
    private nonisolated static let localHealth = Data(#"{"ok":true,"service":"desk-v2","portKind":"local","herdrOnline":true}"#.utf8)

    @Test("On Apple silicon it asks this Mac, without any sign-in")
    func hub() async throws {
        let (store, transport) = try await SetupFixture.store(pairedWith: nil) { _ in (Self.localHealth, 200) }
        let checker = MacSetupChecker(store: store, probe: RecordingProbe(programs: ["herdr", "codex"]), host: .arm64)
        await checker.checkOnFirstRun()
        #expect(checker.report?.isReady == true)
        #expect(!checker.isChecking)
        let request = try #require(transport.recordedRequests.first)
        #expect(request.url?.absoluteString == "http://127.0.0.1:8765/api/health")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(!store.isPaired)
    }

    @Test("Silence, another program and the remote port are told apart")
    func serverStates() async throws {
        let answers: [(@Sendable (URLRequest) throws -> (Data, Int), MacSetupItem.Status)] = [
            ({ _ in throw DeskAPIError.network("refused") }, .missing),
            ({ _ in (Data("<html></html>".utf8), 200) }, .needsAttention),
            ({ _ in (Data("no".utf8), 404) }, .needsAttention),
            ({ _ in (Data(#"{"ok":true,"service":"desk-v2","portKind":"remote"}"#.utf8), 200) }, .needsAttention),
        ]
        for (handler, status) in answers {
            let (store, _) = try await SetupFixture.store(pairedWith: nil, handler)
            let checker = MacSetupChecker(store: store, probe: RecordingProbe(), host: .arm64)
            await checker.check()
            #expect(checker.report?.items.first?.status == status)
        }
    }

    @Test("On Intel it never looks for a backend on this Mac")
    func intel() async throws {
        let probe = RecordingProbe()
        let (store, transport) = try await SetupFixture.store(pairedWith: nil) { _ in (Self.localHealth, 200) }
        let checker = MacSetupChecker(store: store, probe: probe, host: .x86_64)
        await checker.checkOnFirstRun()
        #expect(checker.role == .remoteClient)
        #expect(checker.report == MacSetupReport(remote: .notPaired))
        #expect(await probe.looks == 0)
        #expect(transport.recordedRequests.isEmpty)
    }

    @Test("A paired Intel Mac asks its hub")
    func pairedIntel() async throws {
        let (store, transport) = try await SetupFixture.store(pairedWith: "https://office-mini.example.ts.net/") { request in
            guard request.url?.path == "/api/health" else { throw DeskAPIError.network("offline") }
            return (Data(#"{"ok":true,"service":"desk-v2","portKind":"remote"}"#.utf8), 200)
        }
        await store.bootstrap()
        let checker = MacSetupChecker(store: store, probe: RecordingProbe(), host: .x86_64)
        await checker.check()
        #expect(checker.report == MacSetupReport(remote: .answers(hub: "office-mini")))
        transport.handler = { _ in throw DeskAPIError.network("offline") }
        await checker.check()
        #expect(checker.report == MacSetupReport(remote: .silent(hub: "office-mini")))
        await store.unpair()
    }

    @Test("A check that is cancelled leaves the last result alone")
    func cancelled() async throws {
        let (store, transport) = try await SetupFixture.store(pairedWith: nil) { _ in (Self.localHealth, 200) }
        let checker = MacSetupChecker(store: store, probe: RecordingProbe(programs: ["herdr", "codex"]), host: .arm64)
        await checker.check()
        let before = checker.report
        #expect(before?.isReady == true)
        transport.handler = { _ in throw DeskAPIError.network("cancelled") }
        let task = Task { await checker.check() }
        task.cancel()
        await task.value
        #expect(checker.report == before)
        #expect(!checker.isChecking)
    }

    @Test("By itself it runs once, and never on a Mac that is paired")
    func firstRunOnly() async throws {
        let probe = RecordingProbe()
        let (paired, _) = try await SetupFixture.store(pairedWith: "https://office-mini.example.ts.net/") { _ in throw DeskAPIError.network("offline") }
        await paired.bootstrap()
        let checker = MacSetupChecker(store: paired, probe: probe, host: .arm64)
        await checker.checkOnFirstRun()
        #expect(checker.report == nil)
        #expect(await probe.looks == 0)
        await paired.unpair()
        await checker.checkOnFirstRun()
        let looks = await probe.looks
        #expect(checker.report != nil && looks > 0)
        await checker.checkOnFirstRun()
        #expect(await probe.looks == looks)
    }
}

@Suite("Program search (JND-203)")
struct ProgramSearchPathTests {
    @Test("The shell's path is found among what start-up files print")
    func parse() {
        let output = "Welcome!\nDESK_PATH=/old\nlast login\n\nDESK_PATH=/a/bin:/b c/bin:relative::/usr/bin\n"
        #expect(ProgramSearchPath.folders(inShellOutput: output) == ["/a/bin", "/b c/bin", "/usr/bin"])
        #expect(ProgramSearchPath.folders(inShellOutput: "no path here").isEmpty)
        #expect(ProgramSearchPath.folders(inShellOutput: "").isEmpty)
    }

    @Test("A program counts when one of the folders has it")
    func find() {
        let found = ProgramSearchPath.find(["claude", "codex"], in: ["/a", "/b"]) { $0 == "/b/codex" }
        #expect(found == ["codex"])
        #expect(ProgramSearchPath.usualFolders(home: "/Users/x").contains("/Users/x/.local/bin"))
    }
}
