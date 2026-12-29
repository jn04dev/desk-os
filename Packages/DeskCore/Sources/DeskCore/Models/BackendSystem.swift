import Foundation

/// Which run of Desk Server answered `/api/health`. A server from 1.6.0 or older names none of the three.
public struct BackendServerIdentity: Sendable, Equatable {
    public let instanceId: String?
    public let version: String?
    public let mode: DeskBackendMode?

    public init(instanceId: String? = nil, version: String? = nil, mode: DeskBackendMode? = nil) {
        self.instanceId = instanceId
        self.version = version
        self.mode = mode
    }
}

/// The answer at the address of Desk Server.
public enum BackendHealth: Sendable, Equatable {
    case desk(BackendServerIdentity)
    /// Desk Server has the port and is still getting ready.
    case starting
    case otherProgram
    /// No answer. That alone does not mean that nothing runs there: a busy server is silent too.
    case silent
}

public enum BackendPortState: Sendable, Equatable {
    /// The system refused the connection, so no program has the port.
    case free
    /// A program has the port, or it cannot be told.
    case taken
}

/// Whether a Desk Server uses the state folder, whatever port it answers on.
public enum BackendFolderUse: Sendable, Equatable {
    case free
    case held(pid: Int32)
    case unknown
}

/// Held while Desk starts a server, so that two open copies of Desk do not both start one.
public protocol BackendStartHold: Sendable {
    func release()
}

public enum BackendStopSignal: Sendable, Equatable {
    /// Lets the server close its files.
    case finish
    /// Ends it at once.
    case kill
}

/// Everything the backend manager asks of this Mac. The app answers with the real system, the tests with a script.
public protocol BackendSystem: Sendable {
    /// Which server build this copy of Desk brings along, or nil when it brings none.
    var bundledBuild: String? { get }
    var herdrSocket: String { get }
    /// Seconds on a clock that never goes back.
    var now: Double { get }

    func sleep(_ seconds: Double) async

    func health(port: Int) async -> BackendHealth
    func portState(_ port: Int) async -> BackendPortState
    func folderUse() -> BackendFolderUse

    func modeSetting() throws -> BackendModeSetting
    func saveMode(_ mode: DeskBackendMode) throws

    /// Nil when there is no record, or none that can be read: then Desk owns no server.
    func record() -> DeskBackendRecord?
    func saveRecord(_ record: DeskBackendRecord) throws
    func removeRecord()

    func holdStart() async -> (any BackendStartHold)?
    /// Starts the bundled server. It must not run a single instruction before `beforeItRuns` returned, so there is
    /// never a running server that Desk did not write down.
    func launchServer(port: Int, beforeItRuns: (BackendProcessIdentity) throws -> Void) throws
    /// The process that has this number now, or nil when none has.
    func process(_ pid: Int32) -> BackendProcessIdentity?
    /// Does nothing unless that very process still runs.
    func signal(_ signal: BackendStopSignal, to process: BackendProcessIdentity)
    func whenItEnds(_ process: BackendProcessIdentity, _ handler: @escaping @Sendable () -> Void)
}

/// The Desk Server that Desk is using.
public struct BackendInstance: Sendable, Equatable {
    public let port: Int
    public let server: BackendServerIdentity
    /// Set when Desk started this server itself. Desk never stops or restarts any other.
    public let ownProcess: BackendProcessIdentity?

    public var isOwned: Bool { ownProcess != nil }

    public init(port: Int, server: BackendServerIdentity, ownProcess: BackendProcessIdentity?) {
        self.port = port
        self.server = server
        self.ownProcess = ownProcess
    }
}

/// Why there is no server to use. In every case Desk left what it found as it was.
public enum BackendProblem: Error, Sendable, Equatable {
    case portTaken
    case notAnswering
    case folderInUse
    /// The person runs the server on this Mac, and it is not running.
    case externalStopped
    case configUnreadable
    case cannotSave
    /// Desk Server did not start or ended. Desk tries again by itself.
    case startingAgain
    case gaveUp
}

public enum BackendStatus: Sendable, Equatable {
    /// Desk has nothing to do with a server on this Mac.
    case idle
    case starting
    case running(BackendInstance)
    case waitingToRestart(failures: Int)
    case unavailable(BackendProblem)
    case stopped
}

public enum BackendStopOutcome: Sendable, Equatable {
    case stopped
    /// Desk started no server, or the one it started has ended already.
    case nothingToStop
    case stillRunning
}
