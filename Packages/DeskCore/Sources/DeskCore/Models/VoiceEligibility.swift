import Foundation

/// Alias used by the voice UX language. The wire model calls this value `AgentKind`.
public typealias PaneAgent = AgentKind

public enum VoiceEligibility: Equatable, Sendable, Hashable {
    case supported
    case privateLocal
    case unsupportedAgent(agent: PaneAgent, spaceLabel: String)
    case noLiveAgyPane(spaceLabel: String)

    public var isSupported: Bool {
        if case .supported = self { return true }
        return false
    }

    public var headline: String {
        switch self {
        case .supported: return "Live Voice is ready"
        case .privateLocal: return "Live Voice is unavailable here"
        case .unsupportedAgent: return "Live Voice requires a Gemini session"
        case .noLiveAgyPane: return "Live Voice requires a Gemini session"
        }
    }

    public var explanation: String {
        switch self {
        case .supported:
            return "This Space has an active Gemini session."
        case .privateLocal:
            return "Private local Spaces stay sealed, so Live Voice cannot be enabled here."
        case .unsupportedAgent(let agent, let label):
            return "You're currently in \(label) (a \(agent.displayName) session). Live Voice only works in Gemini (Antigravity) sessions."
        case .noLiveAgyPane(let label):
            return "You're currently in \(label), but it has no active Gemini session. Open a Gemini session to use Live Voice."
        }
    }
}

public extension AgentKind {
    var displayName: String {
        switch self {
        case .agy: return "Gemini"
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .shell: return "shell"
        case .unknown: return "different agent"
        }
    }
}

public extension Space {
    var voiceEligibility: VoiceEligibility {
        if isPrivateLocal { return .privateLocal }
        if panes.contains(where: { $0.agent == .agy && $0.role != .retired && $0.status != .stopped && !$0.local }) {
            return .supported
        }
        if let primary = primaryPane, primary.agent != .agy {
            return .unsupportedAgent(agent: primary.agent, spaceLabel: label)
        }
        if let agent = panes.first(where: { $0.agent != .agy && $0.role != .retired && $0.status != .stopped })?.agent {
            return .unsupportedAgent(agent: agent, spaceLabel: label)
        }
        return .noLiveAgyPane(spaceLabel: label)
    }

    var supportsVoiceTarget: Bool { voiceEligibility.isSupported }
}

public extension SpaceChromeSummary {
    var voiceEligibility: VoiceEligibility {
        if isPrivateLocal { return .privateLocal }
        if panes.contains(where: { $0.agent == .agy && $0.role != .retired && $0.status != .stopped && !$0.local }) {
            return .supported
        }
        if let primary = resolvedPane(id: primaryPaneId), primary.agent != .agy {
            return .unsupportedAgent(agent: primary.agent, spaceLabel: label)
        }
        return .noLiveAgyPane(spaceLabel: label)
    }
}

public enum VoiceEligibilityResolver {
    /// Chooses a public live Gemini Space, with ATHENA and the focused Space first.
    public static func bestFallbackSpace(
        from spaces: [Space],
        focusedSpaceKey: String? = nil,
        excluding excludedSpaceKey: String? = nil
    ) -> Space? {
        spaces
            .filter { $0.spaceKey != excludedSpaceKey && $0.voiceEligibility.isSupported }
            .sorted { lhs, rhs in
                let lhsRank = lhs.isAthena ? 0 : (lhs.spaceKey == focusedSpaceKey || lhs.focused ? 1 : 2)
                let rhsRank = rhs.isAthena ? 0 : (rhs.spaceKey == focusedSpaceKey || rhs.focused ? 1 : 2)
                if lhsRank != rhsRank { return lhsRank < rhsRank }
                return lhs.label.localizedCaseInsensitiveCompare(rhs.label) == .orderedAscending
            }
            .first
    }
}

public struct VoiceErrorPresentation: Equatable, Sendable {
    public let title: String
    public let message: String

    public init(title: String, message: String) {
        self.title = title
        self.message = message
    }
}

public enum VoiceErrorPresenter {
    public static func present(
        raw: String?,
        errorCode: String? = nil,
        foundAgent: PaneAgent? = nil,
        spaceLabel: String? = nil
    ) -> VoiceErrorPresentation {
        let text = [raw, errorCode].compactMap { $0?.lowercased() }.joined(separator: " ")
        if text.contains("busy") || text.contains("already active") {
            return VoiceErrorPresentation(title: "Live Voice is already in use", message: "Live Voice is active on another device. End that call or take over from a public Gemini Space.")
        }
        if text.contains("coreaudio") || text.contains("audio") && text.contains("timed out") {
            return VoiceErrorPresentation(title: "Audio could not start", message: "Your microphone or speaker took too long to become ready. Check the selected audio device and try again.")
        }
        if text.contains("agy") || text.contains("gemini") || text.contains("native cli") || text.contains("foundagent") {
            let agent = foundAgent?.displayName ?? "Gemini"
            let label = spaceLabel.map { " in \($0)" } ?? ""
            return VoiceErrorPresentation(title: "Live Voice requires a Gemini session", message: "This Space\(label) is using \(agent). Switch to a Space with a live Gemini session and try again.")
        }
        if text.contains("local") || text.contains("private") || text.contains("sealed") {
            return VoiceErrorPresentation(title: "Live Voice is unavailable here", message: "Private local Spaces stay sealed, so Live Voice cannot be enabled here.")
        }
        return VoiceErrorPresentation(title: "Live Voice could not start", message: "Check that a public Gemini session is active, then try again.")
    }
}

public func friendlyVoiceError(
    from raw: String?,
    errorCode: String? = nil,
    foundAgent: PaneAgent? = nil,
    spaceLabel: String? = nil
) -> VoiceErrorPresentation {
    VoiceErrorPresenter.present(raw: raw, errorCode: errorCode, foundAgent: foundAgent, spaceLabel: spaceLabel)
}

public enum VoiceSelectionSanitizer {
    public static func text(_ selected: String) -> String? {
        selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : selected
    }
}
