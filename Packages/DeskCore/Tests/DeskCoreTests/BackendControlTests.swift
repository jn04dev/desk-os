import Foundation
import Testing
@testable import DeskCore

/// A scripted Desk Server: one answer for each "METHOD path", changeable while a test runs.
final class ScriptedServer: @unchecked Sendable {
    struct Call: Equatable {
        let route: String
        let body: String
    }

    private let lock = NSLock()
    private var answers: [String: (String, Int)]
    private var calls: [Call] = []

    init(_ answers: [String: (String, Int)] = [:]) { self.answers = answers }

    subscript(route: String) -> (String, Int)? {
        get { lock.withLock { answers[route] } }
        set { lock.withLock { answers[route] = newValue } }
    }

    var routes: [String] { lock.withLock { calls.map(\.route) } }
    func bodies(_ route: String) -> [String] { lock.withLock { calls.filter { $0.route == route }.map(\.body) } }

    /// A route without an answer is a server that is not there.
    func answer(_ request: URLRequest) throws -> (Data, Int) {
        let route = "\(request.httpMethod ?? "GET") \(request.url?.path ?? "")"
        return try lock.withLock {
            calls.append(Call(route: route, body: request.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? ""))
            guard let (body, status) = answers[route] else { throw DeskAPIError.network("offline") }
            return (Data(body.utf8), status)
        }
    }

    @MainActor
    func api() async throws -> DeskAPIClient {
        let (store, _) = try await SetupFixture.store(pairedWith: "http://127.0.0.1:8765/") { try self.answer($0) }
        return store.api
    }
}

private func health(_ embeddedHerdr: String? = nil) -> (String, Int) {
    let herdr = embeddedHerdr.map { #","backendMode":"embedded","embeddedHerdr":\#($0)"# } ?? ""
    return (#"{"ok":true,"service":"desk-v2","portKind":"local"\#(herdr)}"#, 200)
}

@Suite("What the server says about the Herdr inside Desk (JND-216)")
struct EmbeddedHerdrStatusTests {
    private func decode(_ json: String) throws -> EmbeddedHerdrStatus? {
        try JSONDecoder().decode(HealthResponse.self, from: Data(health(json).0.utf8)).embeddedHerdr
    }

    @Test("Every state, and one that this Desk does not know")
    func states() throws {
        for state in EmbeddedHerdrStatus.State.allCases {
            #expect(try decode(#"{"state":"\#(state.rawValue)"}"#) == EmbeddedHerdrStatus(state: state))
        }
        #expect(EmbeddedHerdrStatus.State.backingOff.rawValue == "backing_off")
        #expect(try decode(#"{"state":"hibernating","restarts":2}"#) == EmbeddedHerdrStatus(state: .unknown, restarts: 2))
    }

    @Test("A strange or missing field never breaks the health answer")
    func strange() throws {
        #expect(try decode(#"{"restarts":1}"#) == nil)
        #expect(try decode("null") == nil)
        #expect(try JSONDecoder().decode(HealthResponse.self, from: Data(health().0.utf8)).embeddedHerdr == nil)
    }

    @Test("An update waits only while the old version runs and both versions are known")
    func update() throws {
        let waiting = try #require(try decode(#"{"state":"running","version":"0.9.5","bundledVersion":"0.9.6","restartNeeded":true}"#))
        #expect(waiting.waitingUpdate?.running == "0.9.5" && waiting.waitingUpdate?.bundled == "0.9.6")
        let note = try #require(HerdrCopy.note(waiting))
        #expect(note.contains("0.9.5") && note.contains("0.9.6"))
        let others = [
            EmbeddedHerdrStatus(state: .running, version: "0.9.5", bundledVersion: "0.9.6"),
            EmbeddedHerdrStatus(state: .running, bundledVersion: "0.9.6", restartNeeded: true),
            EmbeddedHerdrStatus(state: .starting, version: "0.9.5", bundledVersion: "0.9.6", restartNeeded: true),
        ]
        #expect(others.allSatisfy { $0.waitingUpdate == nil && HerdrCopy.note($0) == nil })
    }

    @Test("Each state that keeps agents from working says what it means")
    func notes() {
        let states: [EmbeddedHerdrStatus.State] = [.backingOff, .unresponsive, .failed]
        #expect(Set(states.compactMap { HerdrCopy.note(EmbeddedHerdrStatus(state: $0)) }).count == states.count)
    }
}

@Suite("Routes about Herdr and the agents (JND-216)")
@MainActor
struct BackendRouteTests {
    @Test("A look of the server says whether Herdr answers")
    func refresh() async throws {
        let server = ScriptedServer(["POST /api/system/refresh": (#"{"ok":true,"herdrOnline":true,"refreshedAt":1}"#, 200)])
        let api = try await server.api()
        #expect(try await api.refreshSystem())
        server["POST /api/system/refresh"] = (#"{"error":"Not Found"}"#, 404)
        await #expect(throws: DeskAPIError.self) { try await api.refreshSystem() }
    }

    @Test("The setting: saved, saved but not in use, and refused")
    func settings() async throws {
        let route = "PATCH /api/settings/backend"
        let server = ScriptedServer([route: (#"{"ok":true,"settings":{"detectionRuleUpdates":false}}"#, 200)])
        let api = try await server.api()
        let off = BackendSettings(detectionRuleUpdates: false)
        #expect(try await api.setBackendSettings(off) == .applied(off))
        #expect(server.bodies(route) == [#"{"detectionRuleUpdates":false}"#])
        server[route] = (#"{"ok":false,"error":"Herdr did not reload","settings":{"detectionRuleUpdates":false}}"#, 502)
        #expect(try await api.setBackendSettings(off) == .savedForNextStart(off))
        for status in [403, 409, 500, 502] {
            server[route] = (#"{"ok":false,"error":"no"}"#, status)
            await #expect(throws: DeskAPIError.self) { try await api.setBackendSettings(off) }
        }
    }

    @Test("Why there is no preview", arguments: [
        (#"{"ok":false,"error":"no folder"}"#, 404, AgentHookError.agentMissing),
        (#"{"error":"Not Found"}"#, 404, .serverTooOld), ("<html>", 404, .serverTooOld),
        (#"{"ok":false,"error":"changed"}"#, 409, .changed),
        (#"{"ok":false,"error":"disk full"}"#, 500, .failed("disk full")), ("{}", 200, .failed(nil)),
    ])
    func hookErrors(body: String, status: Int, error: AgentHookError) async throws {
        let server = ScriptedServer(["GET /api/system/agent-hooks/claude": (body, status)])
        let api = try await server.api()
        await #expect(throws: error) { try await api.agentHookPreview(.claude) }
    }
}

@Suite("The Herdr section of the settings (JND-216)")
@MainActor
struct HerdrSettingsModelTests {
    private let get = "GET /api/settings/backend", patch = "PATCH /api/settings/backend"

    private func running(rules: Bool = true) -> ScriptedServer {
        ScriptedServer([
            "GET /api/health": health(#"{"state":"running","version":"0.9.5"}"#),
            get: (#"{"ok":true,"settings":{"detectionRuleUpdates":\#(rules)}}"#, 200),
        ])
    }

    @Test("A Herdr of the person's own shows nothing and is asked nothing")
    func external() async throws {
        let server = ScriptedServer(["GET /api/health": health()])
        let model = HerdrSettingsModel(api: try await server.api())
        await model.load()
        #expect(model.herdr == nil && model.getsNewRules == nil)
        #expect(server.routes == ["GET /api/health"])
    }

    @Test("The setting is read once, and a silent server is not shown as running")
    func loads() async throws {
        let server = running()
        let model = HerdrSettingsModel(api: try await server.api())
        await model.load()
        await model.load()
        #expect(model.herdr?.state == .running && model.getsNewRules == true)
        #expect(server.routes.filter { $0 == get }.count == 1)
        server["GET /api/health"] = nil
        await model.load()
        #expect(model.herdr?.state == .unknown)
    }

    @Test("The switch follows what the server saved")
    func switches() async throws {
        let server = running()
        let model = HerdrSettingsModel(api: try await server.api())
        await model.setGetsNewRules(false)
        #expect(server.bodies(patch).isEmpty, "nothing to change before the value is known")
        await model.load()

        server[patch] = (#"{"ok":true,"settings":{"detectionRuleUpdates":false}}"#, 200)
        await model.setGetsNewRules(false)
        #expect(model.getsNewRules == false && model.rulesNote == nil)

        server[patch] = (#"{"ok":false,"settings":{"detectionRuleUpdates":true}}"#, 502)
        await model.setGetsNewRules(true)
        #expect(model.getsNewRules == true && model.rulesNote == .savedForNextStart)

        server[patch] = (#"{"ok":false,"error":"disk full"}"#, 500)
        await model.setGetsNewRules(false)
        #expect(model.getsNewRules == true && model.rulesNote == .notSaved)
        #expect(!model.isSavingRules)
    }

    @Test("Start asks the server to try again and shows what came of it")
    func start() async throws {
        let server = ScriptedServer([
            "GET /api/health": health(#"{"state":"failed","error":"exit 1"}"#),
            get: (#"{"settings":{"detectionRuleUpdates":true}}"#, 200),
        ])
        let model = HerdrSettingsModel(api: try await server.api())
        await model.load()
        #expect(model.herdr == EmbeddedHerdrStatus(state: .failed, error: "exit 1"))
        server["POST /api/system/refresh"] = (#"{"ok":true,"herdrOnline":false}"#, 200)
        server["GET /api/health"] = health(#"{"state":"starting"}"#)
        await model.start()
        #expect(server.routes.contains("POST /api/system/refresh"))
        #expect(model.herdr?.state == .starting && !model.isStarting)
    }
}

@Suite("Consent for the hook of an agent (JND-216)")
@MainActor
struct AgentHookModelTests {
    private let look = "GET /api/system/agent-hooks/claude", install = "POST /api/system/agent-hooks/claude/install"

    private func preview(_ id: String, installed: Bool = false) -> (String, Int) {
        (#"{"ok":true,"agent":"claude","installed":\#(installed),"previewId":"\#(id)","files":[{"path":"~/.claude/settings.json","change":"modify","added":1,"removed":0,"diff":["+ hook \#(id)"],"truncated":false}]}"#, 200)
    }

    private func model(_ server: ScriptedServer, pause: Duration = .zero) async throws -> AgentHookModel {
        AgentHookModel(agent: .claude, api: try await server.api(), readingPause: pause)
    }

    private func shown(_ model: AgentHookModel) throws -> AgentHookPreview {
        guard case .notInstalled(let preview) = model.state else { throw DeskAPIError.invalidResponse }
        return preview
    }

    @Test("Looking, however often, never installs anything")
    func looking() async throws {
        let server = ScriptedServer([look: preview("a")])
        let model = try await model(server)
        #expect(model.state == .checking)
        for _ in 0..<3 { await model.check() }
        #expect(try shown(model).files.first?.diff == ["+ hook a"])
        #expect(Set(server.routes) == [look])
    }

    @Test("A click installs exactly the change that was on the screen")
    func installs() async throws {
        let server = ScriptedServer([look: preview("a"), install: preview("b", installed: true)])
        let model = try await model(server)
        await model.check()
        await model.install(try shown(model))
        let body = try #require(server.bodies(install).first)
        #expect(try JSONSerialization.jsonObject(with: Data(body.utf8)) as? NSDictionary == ["consent": true, "previewId": "a"])
        #expect(model.state == .installed && model.outcome == .installed && !model.isInstalling)
    }

    @Test("After a change nothing is installed until the person agrees to the new preview")
    func changed() async throws {
        let server = ScriptedServer([look: preview("a"), install: (#"{"ok":false,"error":"changed"}"#, 409)])
        let model = try await model(server)
        await model.check()
        let old = try shown(model)
        server[look] = preview("b")
        await model.install(old)
        #expect(model.outcome == .changedMeanwhile)
        #expect(try shown(model).previewId == "b")
        #expect(server.bodies(install).count == 1, "no second try by itself")

        // A click that still belongs to the old change does nothing.
        await model.install(old)
        #expect(server.bodies(install).count == 1)

        server[install] = preview("c", installed: true)
        await model.install(try shown(model))
        #expect(server.bodies(install).last?.contains(#""previewId":"b""#) == true)
        #expect(model.state == .installed)
    }

    @Test("The second half of a double click does not agree to a change that nobody has read")
    func doubleClick() async throws {
        let server = ScriptedServer([look: preview("a"), install: (#"{"ok":false,"error":"changed"}"#, 409)])
        let model = try await model(server, pause: .milliseconds(300))
        await model.check()
        let old = try shown(model)
        server[look] = preview("b")
        let first = Task { await model.install(old) }
        #expect(await pollUntil { model.outcome == .changedMeanwhile })
        #expect(model.isInstalling)
        await model.install(try shown(model))
        #expect(server.bodies(install).count == 1)
        await first.value
        #expect(!model.isInstalling)
    }

    @Test("A failed install says so and shows what is there now")
    func failed() async throws {
        let server = ScriptedServer([look: preview("a"), install: (#"{"ok":false,"error":"disk full"}"#, 500)])
        let model = try await model(server)
        await model.check()
        await model.install(try shown(model))
        #expect(model.outcome == .failed("disk full"))
        #expect(try shown(model).previewId == "a")
    }

    @Test("No agent, an old server and a silent one", arguments: [
        ((#"{"ok":false}"#, 404), AgentHookModel.State.agentMissing), ((#"{"error":"Not Found"}"#, 404), .serverTooOld), (nil, .failed),
    ] as [((String, Int)?, AgentHookModel.State)])
    func noPreview(answer: (String, Int)?, state: AgentHookModel.State) async throws {
        let server = ScriptedServer()
        server[look] = answer
        let model = try await model(server)
        await model.check()
        #expect(model.state == state)
        server[look] = preview("z", installed: true)
        await model.check()
        #expect(model.state == .installed)
    }
}
