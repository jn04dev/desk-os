import Foundation
import Observation

/// Finds, starts, watches and stops the Desk Server on this Mac (JND-207).
///
/// Three rules decide everything here:
/// - A server that runs is used as it is, whoever started it. Desk starts one only when nobody has the port and
///   nobody uses the state folder.
/// - Desk stops or restarts only the exact process it wrote down when it started it.
/// - Who runs the backend is decided once, saved in `config.json`, and never changed here.
@MainActor
@Observable
public final class EmbeddedBackendManager {
    /// Desk starts its own server only at this port. A server elsewhere can be used, not started.
    public nonisolated static let defaultPort = 8765

    public private(set) var status: BackendStatus = .idle

    /// Called when a server answers that was not in use before, for example after a restart.
    @ObservationIgnored public var onServerReady: (@MainActor () -> Void)?
    /// Called once when Desk runs into a problem that the person has to know about.
    @ObservationIgnored public var onProblem: (@MainActor (BackendProblem) -> Void)?

    @ObservationIgnored private let system: any BackendSystem
    @ObservationIgnored private let role: MacHostRole
    @ObservationIgnored private let policy: BackendRestartPolicy
    /// `defaultPort`, except in tests with a real server.
    @ObservationIgnored private let ownPort: Int

    /// The one piece of work under way. Another one waits for it.
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var isStopping = false
    /// How often the server was stopped, so that a start which waited for a stop does not undo it.
    @ObservationIgnored private var stops = 0
    /// Nil until Desk uses a server on this Mac, and again after it stopped its own.
    @ObservationIgnored private var port: Int?
    @ObservationIgnored private var runningSince = 0.0
    @ObservationIgnored private var watched: BackendProcessIdentity?

    private nonisolated enum Limit {
        static let poll = 0.25
        /// For a server that has the port but says nothing.
        static let answer = 10.0
        static let start = 30.0
        /// For a server to close its files before it is ended.
        static let finish = 10.0
        static let kill = 2.0
    }

    public init(
        system: any BackendSystem,
        host: MacCPUArchitecture = DeskBackendArchitecture.currentHost,
        policy: BackendRestartPolicy = .standard,
        ownPort: Int = EmbeddedBackendManager.defaultPort
    ) {
        self.system = system
        role = DeskBackendArchitecture.role(of: host)
        self.policy = policy
        self.ownPort = ownPort
    }

    public var ownsRunningServer: Bool {
        if case .running(let instance) = status { return instance.isOwned }
        return false
    }

    /// Whether a silent Desk Server on this Mac is one that Desk starts itself, now or when the person connects.
    public var startsServerItself: Bool {
        guard role == .hub, system.bundledBuild != nil, let setting = try? system.modeSetting() else { return false }
        return setting == .newMac || setting == .set(.embedded)
    }

    // MARK: - Use a server

    /// For the person's choice to connect Desk to this Mac. On a new Mac that choice makes Desk run the backend.
    /// Throws the reason when there is no server to connect to and Desk knows why.
    public func prepareToConnect(to url: URL) async throws {
        guard role == .hub, DeskURLPolicy.isLoopbackHTTP(url), let port = url.port else { return }
        failures = 0
        switch await ensureRunning(port: port, mayChooseEmbedded: true) {
        case .unavailable(let problem): throw problem
        case .waitingToRestart: throw BackendProblem.startingAgain
        case .idle, .starting, .running, .stopped: return
        }
    }

    /// The Mac woke up. This does not wait for the next retry, and earlier failures no longer count.
    public func macDidWake() async {
        guard let port, !isStopping else { return }
        failures = 0
        await ensureRunning(port: port)
    }

    /// Uses the server at `port`, and starts it first when that is Desk's to do.
    @discardableResult
    public func ensureRunning(port: Int = EmbeddedBackendManager.defaultPort, mayChooseEmbedded: Bool = false) async -> BackendStatus {
        guard role == .hub else { return status }
        let stopsBefore = stops
        while let work { await work.value }
        guard !isStopping, stops == stopsBefore else { return status }
        retry?.cancel()
        retry = nil
        self.port = port
        let task = Task {
            let result = await settle(port: port, mayChooseEmbedded: mayChooseEmbedded)
            work = nil
            finish(result)
        }
        work = task
        await task.value
        return status
    }

    private func finish(_ result: BackendStatus) {
        let before = status
        status = result
        switch result {
        case .running(let instance):
            if before != result { runningSince = system.now }
            // Its end may have been reported while the work was still under way.
            if let own = instance.ownProcess, system.process(own.pid) != own {
                ownServerEnded(own)
            } else if before != result {
                onServerReady?()
            }
        case .waitingToRestart:
            scheduleRetry()
        case .unavailable(let problem):
            if before != result, problem.needsNotice { onProblem?(problem) }
        case .idle, .starting, .stopped:
            break
        }
    }

    // MARK: - Look, adopt or start

    private enum Finding {
        case server(BackendServerIdentity)
        case otherProgram
        case notAnswering
        case nobody
    }

    private func look(at port: Int) async -> Finding {
        let begin = system.now
        while true {
            let limit: Double
            switch await system.health(port: port) {
            case .desk(let server): return .server(server)
            case .otherProgram: return .otherProgram
            case .starting: limit = Limit.start
            case .silent:
                if await system.portState(port) == .free { return .nobody }
                limit = Limit.answer
            }
            if isStopping || system.now - begin >= limit { return .notAnswering }
            await system.sleep(Limit.poll)
        }
    }

    private func settle(port: Int, mayChooseEmbedded: Bool) async -> BackendStatus {
        while true {
            if let result = await attempt(port: port, mayChooseEmbedded: mayChooseEmbedded) { return result }
        }
    }

    /// Nil when it ended Desk's own server from before an update. The next look then finds nobody and starts the
    /// new one, which is of the right build, so this happens once.
    private func attempt(port: Int, mayChooseEmbedded: Bool) async -> BackendStatus? {
        var finding = await look(at: port)
        guard case .nobody = finding else { return await use(finding, port: port) }
        guard !isStopping else { return status }
        if let answer = reasonNotToStart(at: port, mayChooseEmbedded: mayChooseEmbedded) { return answer }

        // Another open copy of Desk may be starting the server right now. Then this one uses it.
        guard let hold = await system.holdStart() else { return .unavailable(.cannotSave) }
        defer { hold.release() }
        finding = await look(at: port)
        guard case .nobody = finding else { return await use(finding, port: port) }
        guard !isStopping else { return status }
        // The wait for the hold can be long enough for somebody to choose the mode.
        if let answer = reasonNotToStart(at: port, mayChooseEmbedded: mayChooseEmbedded) { return answer }

        if let record = liveRecord(), record.port == port {
            // Desk's own server runs but has no port yet: an earlier run of Desk ended while it was starting.
            return await waitForStart(of: record)
        }
        guard system.folderUse() == .free else { return .unavailable(.folderInUse) }
        // Before the start, because the server reads its mode from there.
        do {
            if try system.modeSetting() != .set(.embedded) { try system.saveMode(.embedded) }
        } catch {
            return .unavailable(.cannotSave)
        }
        return await start(port: port)
    }

    /// Nobody answers at `port`. Nil when it is for Desk to start the server, else what to say instead.
    private func reasonNotToStart(at port: Int, mayChooseEmbedded: Bool) -> BackendStatus? {
        guard port == ownPort else { return .idle }
        guard let setting = try? system.modeSetting() else { return .unavailable(.configUnreadable) }
        switch setting {
        case .set(.external), .unset:
            if case .held = system.folderUse() { return .unavailable(.folderInUse) }
            return .unavailable(.externalStopped)
        case .set(.embedded):
            return system.bundledBuild == nil ? .idle : nil
        case .newMac:
            return mayChooseEmbedded && system.bundledBuild != nil ? nil : .idle
        }
    }

    private func use(_ finding: Finding, port: Int) async -> BackendStatus? {
        switch finding {
        case .otherProgram: return .unavailable(.portTaken)
        case .notAnswering, .nobody: return .unavailable(.notAnswering)
        case .server(let server): return await adopt(server, port: port)
        }
    }

    private func adopt(_ server: BackendServerIdentity, port: Int) async -> BackendStatus? {
        // From now on a stopped server is not taken for a new Mac.
        if port == ownPort, let setting = try? system.modeSetting(), setting == .newMac || setting == .unset {
            try? system.saveMode(server.mode ?? .external)
        }
        guard var record = liveRecord(), owns(record, server, port: port) else {
            return .running(BackendInstance(port: port, server: server, ownProcess: nil))
        }
        if let bundled = system.bundledBuild, bundled != record.build, !isStopping {
            // Desk was updated. Its server still runs the build from before; the agents do not depend on it.
            status = .starting
            if await end(record.process) {
                system.removeRecord()
                return nil
            }
        }
        if record.instanceId != server.instanceId {
            record.instanceId = server.instanceId
            try? system.saveRecord(record)
        }
        let process = record.process
        if watched != process {
            watched = process
            system.whenItEnds(process) { [weak self] in
                Task { @MainActor in self?.ownServerEnded(process) }
            }
        }
        return .running(BackendInstance(port: port, server: server, ownProcess: process))
    }

    private func start(port: Int) async -> BackendStatus? {
        guard let build = system.bundledBuild, !isStopping else { return status }
        status = .starting
        var written: DeskBackendRecord?
        do {
            try system.launchServer(port: port) { process in
                let record = DeskBackendRecord(process: process, port: port, socket: system.herdrSocket, build: build)
                do { try system.saveRecord(record) } catch { throw BackendProblem.cannotSave }
                written = record
            }
        } catch BackendProblem.cannotSave {
            return .unavailable(.cannotSave)
        } catch {
            if written != nil { system.removeRecord() }
            return failed()
        }
        guard let written else { return failed() }
        return await waitForStart(of: written)
    }

    private func waitForStart(of record: DeskBackendRecord) async -> BackendStatus? {
        let begin = system.now
        while !isStopping, system.now - begin < Limit.start {
            if case .desk(let server) = await system.health(port: record.port), owns(record, server, port: record.port) {
                return await adopt(server, port: record.port)
            }
            if system.process(record.pid) != record.process {
                system.removeRecord()
                // It ended by itself, perhaps because another server was faster.
                let finding = await look(at: record.port)
                if case .nobody = finding { return failed() }
                return await use(finding, port: record.port)
            }
            await system.sleep(Limit.poll)
        }
        guard !isStopping else { return status }
        if await end(record.process) { system.removeRecord() }
        return failed()
    }

    // MARK: - Ownership

    /// The record, when its process still runs. One that is out of date goes away.
    private func liveRecord() -> DeskBackendRecord? {
        guard let record = system.record() else { return nil }
        guard record.mode == .embedded, system.process(record.pid) == record.process else {
            system.removeRecord()
            return nil
        }
        return record
    }

    private func owns(_ record: DeskBackendRecord, _ server: BackendServerIdentity, port: Int) -> Bool {
        guard record.port == port, system.process(record.pid) == record.process else { return false }
        if let known = record.instanceId { return known == server.instanceId }
        // The first answer after the start. The process that holds the state folder is the one that answers.
        return server.instanceId != nil && system.folderUse() == .held(pid: record.pid)
    }

    // MARK: - Restart

    private func ownServerEnded(_ process: BackendProcessIdentity) {
        // Work under way looks at the process itself when it is done.
        guard work == nil, !isStopping, case .running(let instance) = status, instance.ownProcess == process else { return }
        if system.record()?.process == process { system.removeRecord() }
        if system.now - runningSince >= policy.healthyAfter { failures = 0 }
        finish(failed())
    }

    private func failed() -> BackendStatus {
        failures += 1
        return policy.delay(afterFailures: failures) == nil ? .unavailable(.gaveUp) : .waitingToRestart(failures: failures)
    }

    private func scheduleRetry() {
        guard let port, let delay = policy.delay(afterFailures: failures) else { return }
        retry?.cancel()
        retry = Task {
            await system.sleep(delay)
            guard !Task.isCancelled else { return }
            retry = nil
            await ensureRunning(port: port)
        }
    }

    // MARK: - Stop

    /// Stops the server that Desk started, and no other. For "Quit and Stop All Agents" and before an uninstall.
    public func stopOwnedServer() async -> BackendStopOutcome {
        guard !isStopping else { return .stillRunning }
        isStopping = true
        stops += 1
        defer { isStopping = false }
        while let work { await work.value }
        // Only now, because work that failed has planned the next try.
        retry?.cancel()
        retry = nil
        guard let record = liveRecord() else {
            if wouldStartAgain { settleAsStopped() }
            return .nothingToStop
        }
        guard await end(record.process) else { return .stillRunning }
        system.removeRecord()
        settleAsStopped()
        return .stopped
    }

    private func settleAsStopped() {
        port = nil
        status = .stopped
    }

    /// Whether this status leads to a new start of Desk's own server, by itself or after the Mac wakes.
    private var wouldStartAgain: Bool {
        switch status {
        case .starting, .waitingToRestart, .unavailable(.gaveUp): return true
        case .running(let instance): return instance.isOwned
        case .idle, .unavailable, .stopped: return false
        }
    }

    /// Whether that process is gone. It is asked to finish first, and ended only when it does not.
    private func end(_ process: BackendProcessIdentity) async -> Bool {
        for (signal, limit) in [(BackendStopSignal.finish, Limit.finish), (.kill, Limit.kill)] {
            guard system.process(process.pid) == process else { return true }
            system.signal(signal, to: process)
            let begin = system.now
            while system.now - begin < limit {
                if system.process(process.pid) != process { return true }
                await system.sleep(Limit.poll)
            }
        }
        return system.process(process.pid) != process
    }
}
