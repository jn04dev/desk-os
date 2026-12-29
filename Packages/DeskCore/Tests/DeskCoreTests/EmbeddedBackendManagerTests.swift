import Foundation
import Testing
@testable import DeskCore

private let local = URL(string: "http://127.0.0.1:8765/")!

@MainActor
private func until(_ what: String, _ condition: () -> Bool) async {
    for _ in 0..<2000 {
        if condition() { return }
        try? await Task.sleep(for: .milliseconds(2))
    }
    Issue.record("never happened: \(what)")
}

@MainActor
private func problem(_ manager: EmbeddedBackendManager, _ url: URL = local) async -> BackendProblem? {
    do {
        try await manager.prepareToConnect(to: url)
        return nil
    } catch {
        return error as? BackendProblem
    }
}

@Suite("Use the server that is there (JND-207)")
@MainActor
struct BackendAdoptionTests {
    @Test("A server that runs is used, never started again, and Desk does not own it", arguments: [true, false])
    func adoptsExternal(legacy: Bool) async throws {
        let mac = FakeBackendMac()
        mac.setting = .unset
        mac.startExternalServer(legacy: legacy)
        let manager = EmbeddedBackendManager(system: mac, host: .arm64)
        try await manager.prepareToConnect(to: local)
        guard case .running(let instance) = manager.status else { Issue.record("\(manager.status)"); return }
        #expect(!instance.isOwned && !manager.ownsRunningServer)
        #expect((instance.server.instanceId == nil) == legacy)
        #expect(mac.launches.isEmpty && mac.savedRecord == nil)
        // Quit and Stop All Agents leaves it alone.
        #expect(await manager.stopOwnedServer() == .nothingToStop)
        #expect(mac.signals.isEmpty && mac.servers.count == 1)
        #expect(mac.brokenPromises.isEmpty)
    }

    @Test("A second Desk Server is never started beside one that only uses the folder")
    func folderInUse() async {
        for setting in [BackendModeSetting.newMac, .unset, .set(.external), .set(.embedded)] {
            let mac = FakeBackendMac()
            mac.setting = setting
            mac.startExternalServer(port: 9999)
            #expect(await problem(EmbeddedBackendManager(system: mac, host: .arm64)) == .folderInUse)
            #expect(mac.launches.isEmpty && mac.brokenPromises.isEmpty)
        }
    }

    @Test("A silent server that has the port is not taken for a stopped one")
    func frozenServer() async {
        let mac = FakeBackendMac()
        mac.setting = .set(.embedded)
        let process = mac.startExternalServer(legacy: true)
        mac.update(process.pid) { $0.isFrozen = true }
        #expect(await problem(EmbeddedBackendManager(system: mac, host: .arm64)) == .notAnswering)
        #expect(mac.launches.isEmpty && mac.signals.isEmpty)
    }

    @Test("A server that is still starting is waited for")
    func startingServer() async throws {
        let mac = FakeBackendMac()
        mac.setting = .set(.embedded)
        mac.startExternalServer(bootSeconds: 20)
        let manager = EmbeddedBackendManager(system: mac, host: .arm64)
        try await manager.prepareToConnect(to: local)
        guard case .running(let instance) = manager.status else { Issue.record("\(manager.status)"); return }
        #expect(!instance.isOwned && mac.launches.isEmpty)
    }

    @Test("Another program on the port is left alone")
    func otherProgram() async {
        let mac = FakeBackendMac()
        mac.occupy(port: 8765)
        #expect(await problem(EmbeddedBackendManager(system: mac, host: .arm64)) == .portTaken)
        #expect(mac.launches.isEmpty && mac.setting == .newMac)
    }

    @Test("A server that comes up at the last moment wins")
    func lastMomentRace() async throws {
        let mac = FakeBackendMac()
        mac.duringNextHold { mac.startExternalServer() }
        let manager = EmbeddedBackendManager(system: mac, host: .arm64)
        try await manager.prepareToConnect(to: local)
        #expect(!manager.ownsRunningServer && mac.launches.isEmpty && mac.brokenPromises.isEmpty)
        #expect(mac.setting == .set(.external))
    }

    @Test("Two calls at once start one server")
    func twoCalls() async {
        let mac = FakeBackendMac()
        mac.setting = .set(.embedded)
        let manager = EmbeddedBackendManager(system: mac, host: .arm64)
        async let first = manager.ensureRunning()
        async let second = manager.ensureRunning()
        async let third: Void = manager.macDidWake()
        _ = await (first, second, third)
        #expect(mac.launches.count == 1 && mac.servers.count == 1)
    }

    @Test("An Intel Mac and another Mac's address never touch this Mac")
    func notThisMac() async throws {
        let mac = FakeBackendMac()
        let intel = EmbeddedBackendManager(system: mac, host: .x86_64)
        try await intel.prepareToConnect(to: local)
        await intel.ensureRunning()
        await intel.macDidWake()
        let manager = EmbeddedBackendManager(system: mac, host: .arm64)
        try await manager.prepareToConnect(to: URL(string: "https://desk.example.ts.net/")!)
        await manager.macDidWake()
        #expect(manager.status == .idle && intel.status == .idle)
        #expect(mac.healthLooks == 0 && mac.launches.isEmpty && mac.savedModes.isEmpty)
    }

    @Test("At another port Desk uses a server but starts none and decides nothing")
    func otherPort() async throws {
        let mac = FakeBackendMac()
        let manager = EmbeddedBackendManager(system: mac, host: .arm64)
        let url = URL(string: "http://localhost:9999/")!
        try await manager.prepareToConnect(to: url)
        #expect(manager.status == .idle)
        mac.startExternalServer(port: 9999)
        try await manager.prepareToConnect(to: url)
        guard case .running = manager.status else { Issue.record("\(manager.status)"); return }
        #expect(mac.launches.isEmpty && mac.setting == .newMac)
    }
}

@Suite("Who runs the backend is decided once (JND-207)")
@MainActor
struct BackendModeDecisionTests {
    @Test("On a new Mac only the person's choice to connect makes Desk the one who runs it")
    func newMac() async throws {
        let mac = FakeBackendMac()
        let manager = EmbeddedBackendManager(system: mac, host: .arm64)
        #expect(await manager.ensureRunning() == .idle)
        #expect(mac.setting == .newMac && mac.launches.isEmpty)
        #expect(manager.startsServerItself)
        try await manager.prepareToConnect(to: local)
        #expect(manager.ownsRunningServer && mac.setting == .set(.embedded))
        #expect(mac.brokenPromises.isEmpty)
    }

    @Test("Settings or data without a mode mean that the person runs it")
    func unset() async {
        let mac = FakeBackendMac()
        mac.setting = .unset
        let manager = EmbeddedBackendManager(system: mac, host: .arm64)
        #expect(await problem(manager) == .externalStopped)
        #expect(!manager.startsServerItself && mac.launches.isEmpty)
    }

    @Test("External stays external across restarts of Desk, also while that server is stopped")
    func externalPersists() async throws {
        let mac = FakeBackendMac()
        let server = mac.startExternalServer(legacy: true)
        try await EmbeddedBackendManager(system: mac, host: .arm64).prepareToConnect(to: local)
        #expect(mac.setting == .set(.external))
        mac.crash(server)
        for _ in 0..<3 {
            #expect(await problem(EmbeddedBackendManager(system: mac, host: .arm64)) == .externalStopped)
        }
        #expect(mac.launches.isEmpty && mac.savedModes == [.external])
    }

    @Test("Embedded stays embedded, also after a while with a server the person started")
    func embeddedPersists() async throws {
        let mac = FakeBackendMac()
        mac.setting = .set(.embedded)
        let server = mac.startExternalServer(legacy: true)
        let manager = EmbeddedBackendManager(system: mac, host: .arm64)
        try await manager.prepareToConnect(to: local)
        #expect(!manager.ownsRunningServer && mac.setting == .set(.embedded))
        mac.crash(server)
        try await manager.prepareToConnect(to: local)
        #expect(manager.ownsRunningServer && mac.savedModes.isEmpty && mac.brokenPromises.isEmpty)
    }

    @Test("Settings that cannot be read stop a start, not the use of a running server")
    func unreadable() async throws {
        let mac = FakeBackendMac()
        mac.settingIsReadable = false
        let manager = EmbeddedBackendManager(system: mac, host: .arm64)
        #expect(await problem(manager) == .configUnreadable)
        mac.startExternalServer()
        try await manager.prepareToConnect(to: local)
        #expect(mac.savedModes.isEmpty && mac.launches.isEmpty)
    }

    @Test("Without the mode or the record on disk nothing is started")
    func cannotSave() async {
        for setting in [BackendModeSetting.newMac, .set(.embedded)] {
            let mac = FakeBackendMac()
            mac.setting = setting
            mac.canSave = false
            #expect(await problem(EmbeddedBackendManager(system: mac, host: .arm64)) == .cannotSave)
            #expect(mac.launches.isEmpty && mac.servers.isEmpty)
        }
        let mac = FakeBackendMac()
        mac.holdIsTaken = true
        #expect(await problem(EmbeddedBackendManager(system: mac, host: .arm64)) == .cannotSave)
    }

    @Test("A Desk without a built-in server starts none")
    func notBundled() async throws {
        for setting in [BackendModeSetting.newMac, .set(.embedded)] {
            let mac = FakeBackendMac()
            mac.build = nil
            mac.setting = setting
            let manager = EmbeddedBackendManager(system: mac, host: .arm64)
            try await manager.prepareToConnect(to: local)
            #expect(manager.status == .idle && !manager.startsServerItself && mac.setting == setting)
        }
    }
}

@Suite("The mode while Desk waits for its turn (JND-207)")
@MainActor
struct BackendModeWhileWaitingTests {
    @Test("A mode that somebody saved in the meantime counts")
    func changed() async {
        for setting in [BackendModeSetting.set(.external), .unset] {
            let mac = FakeBackendMac()
            mac.duringNextHold { mac.setting = setting }
            let manager = EmbeddedBackendManager(system: mac, host: .arm64)
            #expect(await problem(manager) == .externalStopped)
            #expect(mac.launches.isEmpty && mac.savedModes.isEmpty && mac.setting == setting)
        }
    }
}

@Suite("Desk's own server (JND-207)")
@MainActor
struct BackendOwnershipTests {
    private func running(_ mac: FakeBackendMac) async throws -> (EmbeddedBackendManager, BackendProcessIdentity) {
        if mac.setting == .newMac { mac.setting = .set(.embedded) }
        let manager = EmbeddedBackendManager(system: mac, host: .arm64)
        await manager.ensureRunning()
        guard case .running(let instance) = manager.status else {
            throw BackendProblem.notAnswering
        }
        return (manager, try #require(instance.ownProcess))
    }

    @Test("The record names the process, its start, the port, the run, the mode and the socket")
    func record() async throws {
        let mac = FakeBackendMac()
        let (_, process) = try await running(mac)
        let record = try #require(mac.savedRecord)
        #expect(record.process == process && record.port == 8765 && record.mode == .embedded)
        #expect(record.instanceId == "own-\(process.pid)" && record.socket == "/fake/herdr.sock" && record.build == "b1")
        let keys = try JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any]
        #expect(Set(keys?.keys ?? [:].keys) == ["schema", "pid", "startTime", "port", "instanceId", "mode", "socket", "build"])
    }

    @Test("After Quit the server runs on, and the next Desk knows it as its own")
    func nextLaunch() async throws {
        let mac = FakeBackendMac()
        let (_, process) = try await running(mac)
        let next = EmbeddedBackendManager(system: mac, host: .arm64)
        await next.ensureRunning()
        #expect(next.ownsRunningServer && mac.launches.count == 1)
        #expect(await next.stopOwnedServer() == .stopped)
        #expect(mac.signals.map(\.1) == [process] && mac.savedRecord == nil && next.status == .stopped)
        #expect(mac.brokenPromises.isEmpty)
    }

    @Test("A process that got the number of an ended server is never stopped")
    func pidReuse() async throws {
        let mac = FakeBackendMac()
        let (_, process) = try await running(mac)
        mac.crash(process)
        mac.savedRecord = DeskBackendRecord(process: process, port: 8765, instanceId: "own-\(process.pid)", socket: "s", build: "b1")
        mac.reuse(process.pid)
        let next = EmbeddedBackendManager(system: mac, host: .arm64)
        #expect(await next.stopOwnedServer() == .nothingToStop)
        #expect(mac.signals.isEmpty && mac.savedRecord == nil)
    }

    @Test("A record whose run is not the one that answers gives no ownership")
    func otherInstance() async throws {
        let mac = FakeBackendMac()
        let (_, process) = try await running(mac)
        mac.update(process.pid) { $0.identity = BackendServerIdentity(instanceId: "somebody-else") }
        let next = EmbeddedBackendManager(system: mac, host: .arm64)
        await next.ensureRunning()
        #expect(!next.ownsRunningServer)
    }

    @Test("A server that Desk could not finish starting is found again by the next Desk")
    func quitWhileStarting() async throws {
        let mac = FakeBackendMac()
        mac.setting = .set(.embedded)
        mac.bootSeconds = 3
        try mac.launchServer(port: 8765) { try mac.saveRecord(DeskBackendRecord(process: $0, port: 8765, socket: "s", build: "b1")) }
        let manager = EmbeddedBackendManager(system: mac, host: .arm64)
        await manager.ensureRunning()
        #expect(manager.ownsRunningServer && mac.launches.count == 1)
        #expect(mac.savedRecord?.instanceId != nil && mac.brokenPromises.isEmpty)
    }

    @Test("A server that does not finish is ended, and nothing else is")
    func stubborn() async throws {
        let mac = FakeBackendMac()
        let (manager, process) = try await running(mac)
        mac.update(process.pid) { $0.ignoresFinish = true }
        let before = mac.now
        #expect(await manager.stopOwnedServer() == .stopped)
        #expect(mac.signals.map(\.0) == [.finish, .kill] && mac.signals.allSatisfy { $0.1 == process })
        #expect(mac.now - before >= 10)
    }

    @Test("After a stop nothing starts it again but the person")
    func staysStopped() async throws {
        let mac = FakeBackendMac()
        let (manager, _) = try await running(mac)
        #expect(await manager.stopOwnedServer() == .stopped)
        await manager.macDidWake()
        #expect(mac.launches.count == 1 && manager.status == .stopped)
        try await manager.prepareToConnect(to: local)
        #expect(mac.launches.count == 2 && manager.ownsRunningServer)
    }

    @Test("A stop during a start waits for it and leaves no server")
    func stopWhileStarting() async {
        let mac = FakeBackendMac()
        mac.setting = .set(.embedded)
        mac.bootSeconds = 25
        let manager = EmbeddedBackendManager(system: mac, host: .arm64)
        let start = Task { await manager.ensureRunning() }
        // Without a real wait, in which the start could finish.
        for _ in 0..<1000 where mac.launches.isEmpty { await Task.yield() }
        #expect(manager.status == .starting)
        #expect(await manager.stopOwnedServer() == .stopped)
        _ = await start.value
        #expect(mac.servers.isEmpty && mac.savedRecord == nil && mac.brokenPromises.isEmpty)
    }

    @Test("A stop while a start fails cancels the next try too")
    func stopWhileFailing() async throws {
        let mac = FakeBackendMac()
        mac.setting = .set(.embedded)
        mac.bootSeconds = 1000
        let manager = EmbeddedBackendManager(system: mac, host: .arm64)
        let start = Task { await manager.ensureRunning() }
        // Desk gave up waiting and ends the server.
        for _ in 0..<5000 where mac.signals.isEmpty { await Task.yield() }
        #expect(!mac.signals.isEmpty)
        _ = await manager.stopOwnedServer()
        _ = await start.value
        #expect(manager.status == .stopped)
        try await Task.sleep(for: .milliseconds(30))
        #expect(mac.launches.count == 1 && mac.servers.isEmpty)
        await manager.macDidWake()
        #expect(mac.launches.count == 1)
    }

    @Test("A stop at any moment is the end of it", arguments: 0..<200)
    func stopAtAnyMoment(seed: UInt64) async throws {
        var random = SeededGenerator(state: seed)
        let mac = FakeBackendMac()
        mac.setting = .set(.embedded)
        mac.bootSeconds = [0.1, 3, 29.9, 1000].randomElement(using: &random)!
        mac.lifetimes = (0..<4).map { _ in [0.2, 2, 31, 500].randomElement(using: &random)! }
        let manager = EmbeddedBackendManager(system: mac, host: .arm64)
        let start = Task { await manager.ensureRunning() }
        for _ in 0..<1000 where mac.launches.isEmpty { await Task.yield() }
        let woken = Bool.random(using: &random) ? Task { await manager.macDidWake() } : nil
        for _ in 0..<Int.random(in: 0..<400, using: &random) { await Task.yield() }
        _ = await manager.stopOwnedServer()
        let launches = mac.launches.count
        _ = await start.value
        await woken?.value
        try await Task.sleep(for: .milliseconds(5))
        #expect(mac.launches.count == launches && mac.servers.isEmpty && mac.savedRecord == nil, "seed \(seed)")
        #expect(manager.status == .stopped && mac.brokenPromises.isEmpty, "seed \(seed): \(manager.status)")
    }

    @Test("A stop while an old server makes way leaves none, and says so")
    func stopWhileUpdating() async throws {
        let mac = FakeBackendMac()
        let (_, old) = try await running(mac)
        mac.update(old.pid) { $0.ignoresFinish = true }
        mac.build = "b2"
        let next = EmbeddedBackendManager(system: mac, host: .arm64)
        let start = Task { await next.ensureRunning() }
        for _ in 0..<1000 where mac.signals.isEmpty { await Task.yield() }
        #expect(next.status == .starting)
        #expect(await next.stopOwnedServer() == .nothingToStop)
        _ = await start.value
        #expect(next.status == .stopped && mac.servers.isEmpty && mac.launches.count == 1 && mac.savedRecord == nil)
    }

    @Test("After an update the old server makes way for the new one, once")
    func updated() async throws {
        let mac = FakeBackendMac()
        let (_, old) = try await running(mac)
        mac.build = "b2"
        let next = EmbeddedBackendManager(system: mac, host: .arm64)
        await next.ensureRunning()
        #expect(next.ownsRunningServer && mac.savedRecord?.build == "b2" && mac.savedRecord?.process != old)
        #expect(mac.launches.count == 2 && mac.servers.count == 1)
        await next.ensureRunning()
        #expect(mac.launches.count == 2 && mac.brokenPromises.isEmpty)
    }

    @Test("An update never replaces a server that the person started")
    func updatedExternal() async {
        let mac = FakeBackendMac()
        mac.setting = .set(.embedded)
        mac.startExternalServer()
        mac.build = "b9"
        let manager = EmbeddedBackendManager(system: mac, host: .arm64)
        await manager.ensureRunning()
        #expect(mac.signals.isEmpty && mac.launches.isEmpty && !manager.ownsRunningServer)
    }
}

@Suite("Restart and wake (JND-207)")
@MainActor
struct BackendRestartTests {
    @Test("The waits double up to a limit, and end")
    func policy() {
        let policy = BackendRestartPolicy.standard
        #expect((1...7).map { policy.delay(afterFailures: $0) } == [1, 2, 4, 8, 16, 30, nil])
    }

    @Test("A server that keeps ending is started with growing waits, then no more")
    func bounded() async {
        let mac = FakeBackendMac()
        mac.setting = .set(.embedded)
        mac.lifetimes = Array(repeating: 0.5, count: 50)
        let manager = EmbeddedBackendManager(system: mac, host: .arm64)
        await manager.ensureRunning()
        await until("giving up") { manager.status == .unavailable(.gaveUp) }
        #expect(mac.launches.count == 7)
        let waits = zip(mac.launches.dropFirst(), mac.launches).map { $0 - $1 }
        for (wait, planned) in zip(waits, BackendRestartPolicy.standard.delays) { #expect(wait >= planned && wait < planned + 2) }
        #expect(mac.brokenPromises.isEmpty && mac.savedRecord == nil)
    }

    @Test("A crash brings a new server, and Desk hears of it")
    func crash() async throws {
        let mac = FakeBackendMac()
        mac.setting = .set(.embedded)
        let manager = EmbeddedBackendManager(system: mac, host: .arm64)
        var ready = 0
        manager.onServerReady = { ready += 1 }
        await manager.ensureRunning()
        let first = try #require(mac.savedRecord?.process)
        mac.crash(first)
        await until("a new server") { mac.launches.count == 2 && manager.ownsRunningServer }
        #expect(mac.savedRecord?.process != first && ready == 2)
        // Asking again changes nothing and tells nobody.
        await manager.ensureRunning()
        #expect(ready == 2 && mac.launches.count == 2)
    }

    @Test("A server that ran well for a while starts the count anew")
    func countStartsAnew() async throws {
        let mac = FakeBackendMac()
        mac.setting = .set(.embedded)
        let manager = EmbeddedBackendManager(system: mac, host: .arm64)
        await manager.ensureRunning()
        for round in 1...12 {
            mac.pass(120)
            mac.crash(try #require(mac.savedRecord?.process))
            await until("start \(round)") { mac.launches.count == round + 1 && manager.ownsRunningServer }
        }
        #expect(mac.brokenPromises.isEmpty)
    }

    @Test("A server that cannot be started counts as a failure")
    func launchFails() async {
        let mac = FakeBackendMac()
        mac.setting = .set(.embedded)
        mac.launchFails = true
        mac.parksRetries = true
        let manager = EmbeddedBackendManager(system: mac, host: .arm64)
        #expect(await problem(manager) == .startingAgain)
        #expect(manager.status == .waitingToRestart(failures: 1))
        mac.launchFails = false
        mac.parksRetries = false
        await until("the retry") { manager.ownsRunningServer }
    }

    @Test("A server that never answers is ended before the next try")
    func neverAnswers() async throws {
        let mac = FakeBackendMac()
        mac.setting = .set(.embedded)
        mac.bootSeconds = 1000
        mac.parksRetries = true
        let manager = EmbeddedBackendManager(system: mac, host: .arm64)
        await manager.ensureRunning()
        #expect(manager.status == .waitingToRestart(failures: 1))
        #expect(mac.servers.isEmpty && mac.savedRecord == nil && mac.signals.count == 1)
        _ = await manager.stopOwnedServer()
        mac.parksRetries = false
    }

    @Test("Waking up does not wait for the retry")
    func wake() async {
        let mac = FakeBackendMac()
        mac.setting = .set(.embedded)
        mac.launchFails = true
        mac.parksRetries = true
        let manager = EmbeddedBackendManager(system: mac, host: .arm64)
        await manager.ensureRunning()
        mac.launchFails = false
        // The retry is still parked, so only the wake can bring the server.
        await manager.macDidWake()
        #expect(manager.ownsRunningServer && mac.launches.count == 1)
        mac.parksRetries = false
    }

    @Test("A server that ends as soon as it answers counts as a failure each time")
    func diesWhenAdopted() async {
        let mac = FakeBackendMac()
        mac.setting = .set(.embedded)
        mac.diesWhenAdopted = true
        let manager = EmbeddedBackendManager(system: mac, host: .arm64)
        await manager.ensureRunning()
        #expect(manager.status == .waitingToRestart(failures: 1))
        await until("giving up") { manager.status == .unavailable(.gaveUp) || mac.launches.count > 20 }
        #expect(manager.status == .unavailable(.gaveUp) && mac.launches.count == 7)
        mac.canSave = false // ends the tries if they still go on
    }

    @Test("Waking up asks a running server at once, and tries again after giving up")
    func wakeAsks() async {
        let mac = FakeBackendMac()
        mac.setting = .set(.embedded)
        let manager = EmbeddedBackendManager(system: mac, host: .arm64)
        await manager.ensureRunning()
        let looks = mac.healthLooks
        await manager.macDidWake()
        #expect(mac.healthLooks == looks + 1 && mac.launches.count == 1)

        let failing = FakeBackendMac()
        failing.setting = .set(.embedded)
        failing.launchFails = true
        let other = EmbeddedBackendManager(system: failing, host: .arm64)
        await other.ensureRunning()
        await until("giving up") { other.status == .unavailable(.gaveUp) }
        failing.launchFails = false
        await other.macDidWake()
        #expect(other.ownsRunningServer)
    }

    @Test("Desk does not restart a server that the person started")
    func externalEnds() async {
        let mac = FakeBackendMac()
        mac.setting = .set(.external)
        let server = mac.startExternalServer()
        let manager = EmbeddedBackendManager(system: mac, host: .arm64)
        await manager.ensureRunning()
        mac.crash(server)
        await manager.macDidWake()
        #expect(manager.status == .unavailable(.externalStopped) && mac.launches.isEmpty)
    }
}

/// Splitmix64, so that a failing run can be repeated from its seed.
private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

@Suite("The rules hold whatever happens (JND-207)")
@MainActor
struct BackendInvariantTests {
    @Test("Random events never lead to a second server, a wrong signal or a changed mode", arguments: 0..<60)
    func randomEvents(seed: UInt64) async {
        var random = SeededGenerator(state: seed)
        let mac = FakeBackendMac()
        mac.setting = [.newMac, .unset, .set(.external), .set(.embedded)].randomElement(using: &random)!
        var manager = EmbeddedBackendManager(system: mac, host: .arm64)
        var steps: [String] = []
        for _ in 0..<40 {
            let step = Int.random(in: 0..<11, using: &random)
            switch step {
            case 0: await manager.ensureRunning()
            case 1: _ = await problem(manager)
            case 2: await manager.macDidWake()
            case 3: _ = await manager.stopOwnedServer()
            case 4: manager = EmbeddedBackendManager(system: mac, host: .arm64)
            case 5: if let server = mac.servers.randomElement(using: &random) { mac.crash(server.process); mac.reuse(server.process.pid) }
            case 6: if mac.servers.isEmpty { mac.startExternalServer(legacy: .random(using: &random)) }
            case 7: mac.occupy(port: 8765, mac.servers.isEmpty && .random(using: &random))
            case 8: mac.build = ["b1", "b2", nil].randomElement(using: &random)!
            case 9: mac.duringNextHold { if mac.servers.isEmpty { mac.startExternalServer() } }
            default:
                let current = manager
                let work = [
                    Task { _ = await current.ensureRunning() },
                    Task { await current.macDidWake() },
                    Task { _ = await current.stopOwnedServer() },
                ]
                for task in work { await task.value }
            }
            steps.append(String(step))
            #expect(mac.servers.count <= 1, "seed \(seed), steps \(steps.joined(separator: " "))")
            #expect(mac.brokenPromises.isEmpty, "seed \(seed), steps \(steps.joined(separator: " "))")
            if !mac.brokenPromises.isEmpty { return }
        }
        #expect(mac.savedModes.count <= 1)
        _ = await manager.stopOwnedServer()
    }
}

@Suite("What Desk says about it (JND-207)")
struct BackendCopyTests {
    private let all: [BackendProblem] = [
        .portTaken, .notAnswering, .folderInUse, .externalStopped, .configUnreadable, .cannotSave, .startingAgain, .gaveUp,
    ]

    @Test("Every problem has its own words")
    func words() {
        let texts = all.map(\.localizedDescription)
        #expect(Set(texts).count == all.count)
        for text in texts { #expect(text.hasSuffix(".") && !text.contains("BackendProblem")) }
    }

    @Test("Stopping Desk's own server is named before it happens, and only then")
    func stop() {
        #expect(QuitCopy.Stop.body(hub: nil, stopsServer: true).contains("Desk Server stops too"))
        #expect(!QuitCopy.Stop.body(hub: nil).contains("Desk Server stops too"))
        #expect(!QuitCopy.Stop.body(hub: "mini", stopsServer: true).contains("Desk Server stops too"))
        #expect(QuitCopy.Reminder.bodyBuiltInServer.contains("Desk Server keeps running"))
        #expect(QuitCopy.StopFailure.serverStillRunning.body.contains("Your agents stopped."))
    }

    @Test("The setup check never asks to install a server that is built in")
    func setupCheck() throws {
        for folder in [true, false] {
            let report = MacSetupReport(hub: MacHubFacts(server: .silent, hasServerFolder: folder, hasHerdr: false, agents: [], hasBuiltInServer: true))
            let server = try #require(report.items.first { $0.kind == .server })
            #expect(server.status == .needsAttention && server.steps.count == 1 && server.steps.allSatisfy { $0.command == nil })
        }
    }
}
