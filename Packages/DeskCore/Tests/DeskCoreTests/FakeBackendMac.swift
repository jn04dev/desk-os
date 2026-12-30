import Foundation
@testable import DeskCore

/// A Mac made of plain values: processes, one state folder, ports and a clock that only moves when somebody waits.
/// It behaves as Desk Server does (`startup/instanceHold.ts`): first the folder, then the port, then an answer.
///
/// It also keeps the list of broken promises, so each test can end with `#expect(mac.brokenPromises.isEmpty)`.
final class FakeBackendMac: BackendSystem, @unchecked Sendable {
    struct Server {
        var process: BackendProcessIdentity
        var port: Int
        var identity: BackendServerIdentity
        var startedByDesk = false
        var isFrozen = false
        var ignoresFinish = false
        /// Virtual time at which it answers.
        var readyAt: Double
        /// Set when the folder or the port was taken: it ends by itself then.
        var endsAt: Double?
    }

    private struct State {
        var now = 1000.0
        var servers: [Server] = []
        var otherProcesses: [Int32: BackendProcessIdentity] = [:]
        var otherProgramPorts: Set<Int> = []
        var setting: BackendModeSetting = .newMac
        var settingIsReadable = true
        var canSave = true
        var record: DeskBackendRecord?
        var build: String? = "b1"
        var nextPid: Int32 = 500
        var watchers: [(BackendProcessIdentity, @Sendable () -> Void)] = []
        var launches: [Double] = []
        var signals: [(BackendStopSignal, BackendProcessIdentity)] = []
        var savedModes: [DeskBackendMode] = []
        var brokenPromises: [String] = []
        var bootSeconds = 1.0
        /// How long each new server lives, first launch first. Empty: until stopped.
        var lifetimes: [Double] = []
        var launchFails = false
        var holdIsTaken = false
        var parksRetries = false
        var diesWhenAdopted = false
        var healthLooks = 0
        var duringNextHold: (@Sendable () -> Void)?
    }

    private let lock = NSRecursiveLock()
    private var state = State()

    private func with<T>(_ body: (inout State) -> T) -> T { lock.withLock { body(&state) } }

    // MARK: - For the tests

    var setting: BackendModeSetting { get { with { $0.setting } } set { with { $0.setting = newValue } } }
    var settingIsReadable: Bool { get { with { $0.settingIsReadable } } set { with { $0.settingIsReadable = newValue } } }
    var canSave: Bool { get { with { $0.canSave } } set { with { $0.canSave = newValue } } }
    var savedRecord: DeskBackendRecord? { get { with { $0.record } } set { with { $0.record = newValue } } }
    var build: String? { get { with { $0.build } } set { with { $0.build = newValue } } }
    var lifetimes: [Double] { get { with { $0.lifetimes } } set { with { $0.lifetimes = newValue } } }
    var bootSeconds: Double { get { with { $0.bootSeconds } } set { with { $0.bootSeconds = newValue } } }
    var launchFails: Bool { get { with { $0.launchFails } } set { with { $0.launchFails = newValue } } }
    var holdIsTaken: Bool { get { with { $0.holdIsTaken } } set { with { $0.holdIsTaken = newValue } } }
    /// Waits of a second or more last until this is false again or their task is cancelled.
    var parksRetries: Bool { get { with { $0.parksRetries } } set { with { $0.parksRetries = newValue } } }
    /// A server ends at the moment Desk writes down its first answer.
    var diesWhenAdopted: Bool { get { with { $0.diesWhenAdopted } } set { with { $0.diesWhenAdopted = newValue } } }
    var launches: [Double] { with { $0.launches } }
    var signals: [(BackendStopSignal, BackendProcessIdentity)] { with { $0.signals } }
    var savedModes: [DeskBackendMode] { with { $0.savedModes } }
    var brokenPromises: [String] { with { $0.brokenPromises } }
    var healthLooks: Int { with { $0.healthLooks } }
    var servers: [Server] { with { advance(&$0); return $0.servers } }

    /// Runs at the moment Desk has the hold, which is when another program could still be faster.
    func duringNextHold(_ body: @escaping @Sendable () -> Void) { with { $0.duringNextHold = body } }

    @discardableResult
    func startExternalServer(
        port: Int = EmbeddedBackendManager.defaultPort, legacy: Bool = false, mode: DeskBackendMode? = .external, bootSeconds: Double = 0
    ) -> BackendProcessIdentity {
        with { state in
            let process = Self.newProcess(&state)
            state.servers.append(Server(
                process: process, port: port,
                identity: legacy ? BackendServerIdentity() : BackendServerIdentity(instanceId: "external-\(process.pid)", version: "0.1.0", mode: mode),
                readyAt: state.now + bootSeconds
            ))
            return process
        }
    }

    func update(_ pid: Int32, _ change: (inout Server) -> Void) {
        with { state in
            if let index = state.servers.firstIndex(where: { $0.process.pid == pid }) { change(&state.servers[index]) }
        }
    }

    func crash(_ process: BackendProcessIdentity) { with { Self.end(process, &$0) } }

    func occupy(port: Int, _ isTaken: Bool = true) {
        with { if isTaken { $0.otherProgramPorts.insert(port) } else { $0.otherProgramPorts.remove(port) } }
    }

    /// A new, unrelated process that got the number of one that ended.
    func reuse(_ pid: Int32) { with { $0.otherProcesses[pid] = BackendProcessIdentity(pid: pid, startTime: Int64($0.now * 1_000_000) + 7) } }

    func pass(_ seconds: Double) { with { $0.now += seconds; advance(&$0) } }

    // MARK: - The world

    private static func newProcess(_ state: inout State) -> BackendProcessIdentity {
        state.nextPid += 1
        return BackendProcessIdentity(pid: state.nextPid, startTime: Int64(state.now * 1_000_000))
    }

    private static func end(_ process: BackendProcessIdentity, _ state: inout State) {
        guard state.servers.contains(where: { $0.process == process }) else { return }
        state.servers.removeAll { $0.process == process }
        let told = state.watchers.filter { $0.0 == process }.map(\.1)
        state.watchers.removeAll { $0.0 == process }
        for handler in told { handler() }
    }

    private func advance(_ state: inout State) {
        for server in state.servers where server.endsAt.map({ $0 <= state.now }) == true { Self.end(server.process, &state) }
    }

    private static func isServing(_ server: Server, _ state: State) -> Bool {
        server.endsAt == nil || server.readyAt < server.endsAt!
    }

    // MARK: - BackendSystem

    var bundledBuild: String? { build }
    var herdrSocket: String { "/fake/herdr.sock" }
    var now: Double { with { $0.now } }

    func sleep(_ seconds: Double) async {
        if seconds >= 1 {
            while parksRetries, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(2)) }
            guard !Task.isCancelled else { return }
        }
        pass(seconds)
        await Task.yield()
    }

    func health(port: Int) async -> BackendHealth {
        with { state in
            state.healthLooks += 1
            advance(&state)
            if state.otherProgramPorts.contains(port) { return .otherProgram }
            guard let server = state.servers.first(where: { $0.port == port && Self.isServing($0, state) }) else { return .silent }
            if server.isFrozen { return .silent }
            return server.readyAt <= state.now ? .desk(server.identity) : (server.startedByDesk ? .silent : .starting)
        }
    }

    func portState(_ port: Int) async -> BackendPortState {
        with { state in
            advance(&state)
            if state.otherProgramPorts.contains(port) { return .taken }
            return state.servers.contains { $0.port == port && Self.isServing($0, state) && ($0.readyAt <= state.now || !$0.startedByDesk) } ? .taken : .free
        }
    }

    func folderUse() -> BackendFolderUse {
        with { state in
            advance(&state)
            // The real one sees a server from before JND-204 too, by its open database.
            return state.servers.first { Self.isServing($0, state) }.map { .held(pid: $0.process.pid) } ?? .free
        }
    }

    func modeSetting() throws -> BackendModeSetting {
        guard settingIsReadable else { throw BackendModeConfigError.notAnObject }
        return setting
    }

    func saveMode(_ mode: DeskBackendMode) throws {
        guard canSave else { throw CocoaError(.fileWriteNoPermission) }
        with { state in
            if case .set(let old) = state.setting { state.brokenPromises.append("mode \(old) was overwritten with \(mode)") }
            state.setting = .set(mode)
            state.savedModes.append(mode)
        }
    }

    func record() -> DeskBackendRecord? { savedRecord }
    func saveRecord(_ record: DeskBackendRecord) throws {
        guard canSave else { throw CocoaError(.fileWriteNoPermission) }
        savedRecord = record
        if diesWhenAdopted, record.instanceId != nil { crash(record.process) }
    }
    func removeRecord() { savedRecord = nil }

    private final class Hold: BackendStartHold { func release() {} }

    func holdStart() async -> (any BackendStartHold)? {
        guard !holdIsTaken else { return nil }
        let action = with { state in
            defer { state.duringNextHold = nil }
            return state.duringNextHold
        }
        action?()
        return Hold()
    }

    func launchServer(port: Int, beforeItRuns: (BackendProcessIdentity) throws -> Void) throws {
        if launchFails { throw CocoaError(.fileNoSuchFile) }
        let process = with { Self.newProcess(&$0) }
        try beforeItRuns(process)
        with { state in
            advance(&state)
            if state.record?.process != process { state.brokenPromises.append("a server ran before it was written down") }
            if state.setting != .set(.embedded) { state.brokenPromises.append("a server was started in mode \(state.setting)") }
            let hasRival = state.servers.contains { Self.isServing($0, state) }
            if hasRival { state.brokenPromises.append("a server was started beside another one") }
            let clash = hasRival || state.otherProgramPorts.contains(port)
            state.launches.append(state.now)
            var server = Server(
                process: process, port: port,
                identity: BackendServerIdentity(instanceId: "own-\(process.pid)", version: "0.1.0", mode: .embedded),
                startedByDesk: true, readyAt: state.now + state.bootSeconds
            )
            if clash {
                server.readyAt = .infinity
                server.endsAt = state.now + 5
            } else if !state.lifetimes.isEmpty {
                server.endsAt = state.now + state.lifetimes.removeFirst()
            }
            state.servers.append(server)
        }
    }

    func process(_ pid: Int32) -> BackendProcessIdentity? {
        with { state in
            advance(&state)
            return state.servers.first { $0.process.pid == pid }?.process ?? state.otherProcesses[pid]
        }
    }

    func signal(_ signal: BackendStopSignal, to process: BackendProcessIdentity) {
        with { state in
            state.signals.append((signal, process))
            guard let server = state.servers.first(where: { $0.process == process }) else {
                state.brokenPromises.append("a signal went to process \(process.pid), which is no server")
                return
            }
            if !server.startedByDesk { state.brokenPromises.append("a server that Desk did not start got a signal") }
            if signal == .kill || !server.ignoresFinish { Self.end(process, &state) }
        }
    }

    func whenItEnds(_ process: BackendProcessIdentity, _ handler: @escaping @Sendable () -> Void) {
        let isThere = with { state in
            advance(&state)
            guard state.servers.contains(where: { $0.process == process }) else { return false }
            state.watchers.append((process, handler))
            return true
        }
        if !isThere { handler() }
    }
}
