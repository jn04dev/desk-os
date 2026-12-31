import Foundation
import Observation

/// Asks an agent program whether it is signed in. The app starts the program; the tests answer for it.
public protocol AgentSignInProbing: Sendable {
    func signIn(of agent: AgentCLI) async -> AgentSignIn
}

/// Holds what the setup knows about the agents on this Mac.
@MainActor
@Observable
public final class AgentSignInChecker {
    /// Empty until the first check is done; then it has every agent.
    public private(set) var results: [AgentCLI: AgentSignIn] = [:]
    public private(set) var isChecking = false

    @ObservationIgnored private let probe: any AgentSignInProbing

    public init(probe: any AgentSignInProbing) {
        self.probe = probe
    }

    /// One signed-in agent is enough to work with Desk.
    public var hasSignedInAgent: Bool { results.values.contains(.signedIn) }

    public func check() async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        let probe = probe
        let found = await withTaskGroup(of: (AgentCLI, AgentSignIn).self) { group in
            for agent in AgentCLI.allCases { group.addTask { (agent, await probe.signIn(of: agent)) } }
            var found: [AgentCLI: AgentSignIn] = [:]
            for await (agent, state) in group { found[agent] = state }
            return found
        }
        // The page was closed, which stops the questions half-way.
        guard !Task.isCancelled else { return }
        results = found
    }
}
