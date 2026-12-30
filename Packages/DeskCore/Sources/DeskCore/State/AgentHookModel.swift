import Foundation
import Observation

/// The hook that lets Herdr bring one agent back into its conversation after a restart (JND-216).
///
/// The install changes the person's own files. So it happens only on a click, and only for the very change that was
/// on the screen at that click. Looking never installs anything.
@MainActor
@Observable
public final class AgentHookModel: Identifiable {
    public enum State: Sendable, Equatable {
        case checking
        case installed
        case notInstalled(AgentHookPreview)
        case agentMissing
        case serverTooOld
        case failed
    }

    public enum Outcome: Sendable, Equatable {
        case installed
        /// Nothing was installed. The state has the new change, which needs a new click.
        case changedMeanwhile
        case failed(String?)
    }

    /// The agents that Desk Server has a hook for.
    public static let agents: [AgentCLI] = [.claude, .codex]

    public let agent: AgentCLI
    public nonisolated var id: AgentCLI { agent }
    public private(set) var state: State = .checking
    public private(set) var isInstalling = false
    /// Of the last install.
    public private(set) var outcome: Outcome?

    @ObservationIgnored private let api: DeskAPIClient
    /// How long a changed preview stands there before the button works again.
    @ObservationIgnored private let readingPause: Duration

    public init(agent: AgentCLI, api: DeskAPIClient, readingPause: Duration = .seconds(1.5)) {
        self.agent = agent
        self.api = api
        self.readingPause = readingPause
    }

    public func check() async {
        guard !isInstalling else { return }
        outcome = nil
        if state == .failed || state == .agentMissing { state = .checking }
        let found = await look()
        // An install that began in the meantime knows better.
        guard !Task.isCancelled, !isInstalling else { return }
        state = found
    }

    /// - Parameter shown: The change the person looked at when they agreed.
    public func install(_ shown: AgentHookPreview) async {
        guard !isInstalling, state == .notInstalled(shown) else { return }
        isInstalling = true
        defer { isInstalling = false }
        outcome = nil
        do {
            _ = try await api.installAgentHook(agent, previewId: shown.previewId)
            state = .installed
            outcome = .installed
        } catch {
            state = await look()
            switch error {
            case .changed:
                outcome = .changedMeanwhile
                // The second half of a double click must not agree to a change that nobody has read.
                try? await Task.sleep(for: readingPause)
            case .failed(let reason):
                outcome = .failed(reason)
            case .agentMissing, .serverTooOld:
                outcome = .failed(nil)
            }
        }
    }

    private func look() async -> State {
        do {
            let preview = try await api.agentHookPreview(agent)
            return preview.installed ? .installed : .notInstalled(preview)
        } catch {
            switch error {
            case .agentMissing: return .agentMissing
            case .serverTooOld: return .serverTooOld
            case .changed, .failed: return .failed
            }
        }
    }
}
