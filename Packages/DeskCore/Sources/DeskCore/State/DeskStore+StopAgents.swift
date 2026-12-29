import Foundation

extension DeskStore {
    /// Asks Desk Server to stop every agent it manages, for "Quit and Stop All Agents" on the Mac (JND-203).
    /// It never reports `stopped` unless the server said so.
    public func stopAllAgents() async -> StopAllAgentsOutcome {
        guard isPaired, isConnected else { return .notConnected }
        do {
            return StopAllAgentsOutcome(try await api.stopAllAgents())
        } catch {
            return StopAllAgentsOutcome(error)
        }
    }

    /// The Mac the agents run on, by its short name, or nil when Desk talks to this Mac or to none.
    public var remoteHubName: String? {
        guard isPaired, !isLocalLoopbackSession else { return nil }
        guard let host = URL(string: serverURLString)?.host, !host.isEmpty else { return serverURLString }
        let isAddress = host.contains(":") || host.allSatisfy { $0.isNumber || $0 == "." }
        return isAddress ? host : host.split(separator: ".").first.map(String.init) ?? host
    }
}
