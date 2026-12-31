import Foundation

/// An agent program Desk can work with.
public enum AgentCLI: String, Sendable, CaseIterable, Hashable {
    case claude
    case codex
    case antigravity = "agy"

    /// The program's file name.
    public var executableName: String { rawValue }

    public var displayName: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        case .antigravity: return "Antigravity"
        }
    }

    /// The maker's own installer, as its site shows it (checked 2026-12-29).
    public var installCommand: String {
        switch self {
        case .claude: return "curl -fsSL https://claude.ai/install.sh | bash"
        case .codex: return "curl -fsSL https://chatgpt.com/codex/install.sh | sh"
        case .antigravity: return "curl -fsSL https://antigravity.google/cli/install.sh | bash"
        }
    }
}

/// What the check found on a Mac that can be the hub.
public struct MacHubFacts: Sendable, Equatable {
    public enum Server: Sendable, Equatable {
        case answers(herdrOnline: Bool?, backendMode: DeskBackendMode?, embeddedHerdr: EmbeddedHerdrStatus? = nil)
        /// Something answers at the address, but it is not Desk Server's local port.
        case otherProgram
        case silent
    }

    public var server: Server
    /// Desk Server left its folder here, so it was used on this Mac.
    public var hasServerFolder: Bool
    public var hasHerdr: Bool
    public var agents: Set<AgentCLI>
    /// Desk runs Desk Server on this Mac itself, or will once the person connects to this Mac.
    public var hasBuiltInServer: Bool

    public init(server: Server, hasServerFolder: Bool, hasHerdr: Bool, agents: Set<AgentCLI>, hasBuiltInServer: Bool = false) {
        self.server = server
        self.hasServerFolder = hasServerFolder
        self.hasHerdr = hasHerdr
        self.agents = agents
        self.hasBuiltInServer = hasBuiltInServer
    }
}

/// What the check found on a Mac that is a remote.
public enum MacRemoteFacts: Sendable, Equatable {
    case notPaired
    case answers(hub: String)
    case silent(hub: String)
}

public struct MacSetupStep: Sendable, Hashable {
    public let text: String
    /// A Terminal command for this step.
    public let command: String?

    public init(_ text: String, command: String? = nil) {
        self.text = text
        self.command = command
    }
}

public struct MacSetupItem: Sendable, Hashable, Identifiable {
    public enum Kind: String, Sendable {
        case server, herdr, agents, hub
    }

    public enum Status: Sendable, Equatable {
        case ready, needsAttention, missing
    }

    public let kind: Kind
    public let status: Status
    public let title: String
    public let detail: String
    public let steps: [MacSetupStep]

    public var id: Kind { kind }
}

/// The setup check of the Mac app (JND-203): what this Mac needs for its role, and how to get what is missing.
public struct MacSetupReport: Sendable, Equatable {
    public let role: MacHostRole
    public let items: [MacSetupItem]
    /// Desk can connect to the server on this Mac now: it answers, or Desk starts the built-in one.
    public let canConnectHere: Bool

    public var isReady: Bool { items.allSatisfy { $0.status == .ready } }

    // MARK: - Hub (Apple silicon)

    public init(hub facts: MacHubFacts) {
        role = .hub
        canConnectHere = switch facts.server {
        case .answers: true
        case .otherProgram: false
        case .silent: facts.hasBuiltInServer
        }
        items = [Self.server(facts), Self.herdr(facts), Self.agents(facts)]
    }

    private static func server(_ facts: MacHubFacts) -> MacSetupItem {
        typealias Copy = MacSetupCopy.Server
        func item(_ status: MacSetupItem.Status, _ detail: String, _ steps: [MacSetupStep] = []) -> MacSetupItem {
            MacSetupItem(kind: .server, status: status, title: Copy.title, detail: detail, steps: steps)
        }
        switch facts.server {
        case .answers:
            return item(.ready, Copy.ready)
        case .otherProgram:
            return item(.needsAttention, Copy.otherProgram, [MacSetupStep(Copy.otherProgramStep)])
        case .silent where facts.hasBuiltInServer:
            return item(.needsAttention, Copy.builtIn, [MacSetupStep(Copy.builtInStep)])
        case .silent where facts.hasServerFolder:
            return item(.needsAttention, Copy.stopped, [MacSetupStep(Copy.stoppedStep, command: MacSetupCommand.startServer)])
        case .silent:
            return item(.missing, Copy.missing, [
                MacSetupStep(Copy.missingSteps[0]),
                MacSetupStep(Copy.missingSteps[1], command: MacSetupCommand.buildServer),
                MacSetupStep(Copy.missingSteps[2], command: MacSetupCommand.startServer),
            ])
        }
    }

    private static func herdr(_ facts: MacHubFacts) -> MacSetupItem {
        typealias Copy = MacSetupCopy.Herdr
        func item(_ status: MacSetupItem.Status, _ detail: String, _ steps: [MacSetupStep] = []) -> MacSetupItem {
            MacSetupItem(kind: .herdr, status: status, title: Copy.title, detail: detail, steps: steps)
        }
        switch facts.server {
        case .answers(let online, let mode, let builtIn):
            // The server knows better than a search for the program, and a Herdr built into Desk is found by no search.
            // The one built in it runs itself, so what it says about that one counts more than its last look.
            if let builtIn, builtIn.state == .running { return item(.ready, HerdrCopy.note(builtIn) ?? Copy.ready) }
            if online == true { return item(.ready, Copy.ready) }
            if mode == .embedded {
                let steps = builtIn?.state == .failed ? [MacSetupStep(HerdrCopy.checkFailedStep)] : []
                return item(.needsAttention, builtIn.flatMap(HerdrCopy.note) ?? Copy.builtInNotRunning, steps)
            }
            if facts.hasHerdr, online == false {
                return item(.needsAttention, Copy.notRunning, [
                    MacSetupStep(Copy.notRunningStep, command: MacSetupCommand.startHerdr),
                ])
            }
        case .silent where facts.hasBuiltInServer:
            // It comes with the server, whose row says how to start it.
            return item(.ready, HerdrCopy.checkBuiltIn)
        case .silent, .otherProgram:
            break
        }
        if facts.hasHerdr { return item(.ready, Copy.installed) }
        return item(.missing, Copy.missing, [
            MacSetupStep(Copy.missingSteps[0], command: MacSetupCommand.installHerdr),
            MacSetupStep(Copy.missingSteps[1], command: MacSetupCommand.startHerdr),
        ])
    }

    private static func agents(_ facts: MacHubFacts) -> MacSetupItem {
        typealias Copy = MacSetupCopy.Agents
        let names = AgentCLI.allCases.filter(facts.agents.contains).map(\.displayName)
        guard !names.isEmpty else {
            let steps = zip(Copy.missingSteps, AgentCLI.allCases).map { MacSetupStep($0, command: $1.installCommand) }
            return MacSetupItem(kind: .agents, status: .missing, title: Copy.title, detail: Copy.missing, steps: steps)
        }
        return MacSetupItem(kind: .agents, status: .ready, title: Copy.title, detail: Copy.ready(names), steps: [])
    }

    // MARK: - Remote (Intel)

    public init(remote facts: MacRemoteFacts) {
        typealias Copy = MacSetupCopy.Hub
        role = .remoteClient
        canConnectHere = false
        let item: (MacSetupItem.Status, String, [String]) -> MacSetupItem = { status, detail, steps in
            MacSetupItem(kind: .hub, status: status, title: Copy.title, detail: detail, steps: steps.map { MacSetupStep($0) })
        }
        switch facts {
        case .answers(let hub): items = [item(.ready, Copy.ready(hub), [])]
        case .silent(let hub): items = [item(.needsAttention, Copy.notAnswering(hub), Copy.notAnsweringSteps)]
        case .notPaired: items = [item(.missing, Copy.notPaired, Copy.notPairedSteps)]
        }
    }
}

/// The Terminal commands of the check. Desk shows and copies them; it never runs them.
enum MacSetupCommand {
    static let buildServer = "git clone https://github.com/jn04dev/desk-server.git && cd desk-server && pnpm install --frozen-lockfile && pnpm build"
    static let startServer = "bin/desk-server --port 8765"
    static let installHerdr = "curl -fsSL https://herdr.dev/install.sh | sh"
    static let startHerdr = "herdr"
}
