import Foundation

/// `embeddedHerdr` in the health answer: how the Herdr is that Desk Server runs itself (JND-216).
public struct EmbeddedHerdrStatus: Codable, Sendable, Equatable {
    public enum State: String, Codable, Sendable, CaseIterable {
        case starting
        case running
        /// It ended, and the server starts it again after a delay.
        case backingOff = "backing_off"
        /// It is alive and does not answer. Nobody ends it, because agents may still work in it.
        case unresponsive
        /// It ended several times. The server starts it again only when somebody asks.
        case failed
        /// From a later server.
        case unknown
    }

    public let state: State
    /// The one that runs.
    public let version: String?
    /// The one inside Desk, which runs after the next start of Herdr.
    public let bundledVersion: String?
    public let restartNeeded: Bool
    /// Since the start of the server.
    public let restarts: Int
    /// The server found it running and did not start it.
    public let adopted: Bool
    public let error: String?

    public init(
        state: State, version: String? = nil, bundledVersion: String? = nil, restartNeeded: Bool = false, restarts: Int = 0,
        adopted: Bool = false, error: String? = nil
    ) {
        self.state = state
        self.version = version
        self.bundledVersion = bundledVersion
        self.restartNeeded = restartNeeded
        self.restarts = restarts
        self.adopted = adopted
        self.error = error
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        state = State(rawValue: try container.decode(String.self, forKey: .state)) ?? .unknown
        version = try container.decodeIfPresent(String.self, forKey: .version)
        bundledVersion = try container.decodeIfPresent(String.self, forKey: .bundledVersion)
        restartNeeded = try container.decodeIfPresent(Bool.self, forKey: .restartNeeded) ?? false
        restarts = try container.decodeIfPresent(Int.self, forKey: .restarts) ?? 0
        adopted = try container.decodeIfPresent(Bool.self, forKey: .adopted) ?? false
        error = try container.decodeIfPresent(String.self, forKey: .error)
    }

    /// Both versions, when the new one waits for a restart of the Mac.
    public var waitingUpdate: (running: String, bundled: String)? {
        guard state == .running, restartNeeded, let version, let bundledVersion else { return nil }
        return (version, bundledVersion)
    }
}

/// `GET` and `PATCH /api/settings/backend`.
public struct BackendSettings: Codable, Sendable, Equatable {
    /// Herdr may look for new rules for telling what an agent is doing.
    public var detectionRuleUpdates: Bool

    public init(detectionRuleUpdates: Bool) { self.detectionRuleUpdates = detectionRuleUpdates }
}

public enum BackendSettingsOutcome: Sendable, Equatable {
    case applied(BackendSettings)
    /// Saved, but the running Herdr did not take it. It counts after the next start of Herdr.
    case savedForNextStart(BackendSettings)
}

/// `GET /api/system/agent-hooks/:agent`: what an install would change. Asking for it changes nothing.
public struct AgentHookPreview: Decodable, Sendable, Equatable {
    public struct File: Decodable, Sendable, Equatable, Identifiable {
        public enum Change: String, Decodable, Sendable {
            case create, modify, unchanged
        }

        public let path: String
        public let change: Change
        public let added: Int
        public let removed: Int
        /// The changed lines, each with `+ ` or `- ` first. The server hides passwords and keys.
        public let diff: [String]
        public let truncated: Bool

        public var id: String { path }

        public init(path: String, change: Change, added: Int = 0, removed: Int = 0, diff: [String] = [], truncated: Bool = false) {
            self.path = path
            self.change = change
            self.added = added
            self.removed = removed
            self.diff = diff
            self.truncated = truncated
        }
    }

    public let agent: String
    public let installed: Bool
    public let files: [File]
    /// Names exactly this change. An install sends it back, so nobody can agree to one change and get another.
    public let previewId: String

    public init(agent: String, installed: Bool, files: [File], previewId: String) {
        self.agent = agent
        self.installed = installed
        self.files = files
        self.previewId = previewId
    }
}

/// Why there is no preview, or no install.
public enum AgentHookError: Error, Sendable, Equatable {
    /// The agent was never started on this Mac.
    case agentMissing
    /// A Desk Server from before this feature.
    case serverTooOld
    /// The files or Herdr changed after the preview. Nothing was installed.
    case changed
    case failed(String?)
}
