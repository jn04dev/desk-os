import Foundation

/// One process, and never another one that later got the same number: macOS reuses process IDs, but not together
/// with the microsecond a process started.
public struct BackendProcessIdentity: Codable, Sendable, Equatable {
    public let pid: Int32
    /// Microseconds since 1970, as the system recorded it for the process.
    public let startTime: Int64

    public init(pid: Int32, startTime: Int64) {
        self.pid = pid
        self.startTime = startTime
    }
}

/// What Desk writes down about a Desk Server it started, so that a later run of Desk knows it again (JND-207).
///
/// No record, no ownership: Desk only ever stops or restarts the exact process named here.
public struct DeskBackendRecord: Codable, Sendable, Equatable {
    public static let currentSchema = 1

    public let schema: Int
    public let pid: Int32
    public let startTime: Int64
    public let port: Int
    /// From `/api/health`. Nil until the server answered for the first time.
    public var instanceId: String?
    public let mode: DeskBackendMode
    /// The Herdr socket the server works with.
    public let socket: String
    /// Which build of the server it runs, to see after an update that it is an older one.
    public let build: String

    public init(
        process: BackendProcessIdentity, port: Int, instanceId: String? = nil,
        mode: DeskBackendMode = .embedded, socket: String, build: String
    ) {
        schema = Self.currentSchema
        pid = process.pid
        startTime = process.startTime
        self.port = port
        self.instanceId = instanceId
        self.mode = mode
        self.socket = socket
        self.build = build
    }

    public var process: BackendProcessIdentity { BackendProcessIdentity(pid: pid, startTime: startTime) }
}

/// The waits between two starts of a server that keeps failing.
public struct BackendRestartPolicy: Sendable, Equatable {
    public static let standard = BackendRestartPolicy(delays: [1, 2, 4, 8, 16, 30], healthyAfter: 60)

    /// Seconds before each new try. When they are used up, Desk stops trying.
    public let delays: [Double]
    /// A server that ran this long was fine, so its end counts as a first failure again.
    public let healthyAfter: Double

    public init(delays: [Double], healthyAfter: Double) {
        self.delays = delays
        self.healthyAfter = healthyAfter
    }

    /// The wait after `failures` failures in a row, or nil when it is time to give up.
    public func delay(afterFailures failures: Int) -> Double? {
        guard failures > 0 else { return 0 }
        return failures <= delays.count ? delays[failures - 1] : nil
    }
}
