import Foundation

/// Alias used by the voice UX language. The wire model calls this value `AgentKind`.
public typealias PaneAgent = AgentKind

public enum VoiceEligibility: Equatable, Sendable, Hashable {
    case supported
    case privateLocal
    case staleAgyBinary(spaceLabel: String)
    case unsupportedAgent(agent: PaneAgent, spaceLabel: String)
    case noLiveAgyPane(spaceLabel: String)

    public var isSupported: Bool {
        if case .supported = self { return true }
        return false
    }

    public var isStaleAgyBinary: Bool {
        if case .staleAgyBinary = self { return true }
        return false
    }

    public var headline: String {
        switch self {
        case .supported: return "Live Voice is ready"
        case .privateLocal: return "Private local Space"
        case .staleAgyBinary: return "Quick refresh needed for Live Voice"
        case .unsupportedAgent: return "Live Voice requires a Gemini session"
        case .noLiveAgyPane: return "Live Voice requires a Gemini session"
        }
    }

    public var explanation: String {
        switch self {
        case .supported:
            return "This Space has an active Gemini session."
        case .privateLocal:
            return "Audio from this Space stays on the Mac, so Live Voice is off here. You can still type."
        case .staleAgyBinary(let label):
            let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = trimmed.isEmpty ? "This Space" : trimmed
            return "\(name) is still running an older Gemini session after an update. Refresh \(name) to restart it cleanly, and Live Voice will work right away."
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
        VoiceEligibilityResolver.classify(label: label, isVoiceSealed: isVoiceSealed, panes: panes, primaryPane: primaryPane)
    }

    var supportsVoiceTarget: Bool { voiceEligibility.isSupported }
}

public extension SpaceChromeSummary {
    var voiceEligibility: VoiceEligibility {
        VoiceEligibilityResolver.classify(label: label, isVoiceSealed: isVoiceSealed, panes: panes, primaryPane: resolvedPane(id: primaryPaneId))
    }
}

public enum VoiceEligibilityResolver {
    /// The Gemini panes Live Voice could use.
    static func livePublicAgyPanes(_ panes: [Pane]) -> [Pane] {
        panes.filter { $0.agent == .agy && $0.role != .retired && $0.status != .stopped && !$0.local }
    }

    static func classify(label: String, isVoiceSealed: Bool, panes: [Pane], primaryPane: Pane?) -> VoiceEligibility {
        if isVoiceSealed { return .privateLocal }
        let livePublicAgyPanes = livePublicAgyPanes(panes)
        if livePublicAgyPanes.contains(where: { $0.staleAgyBinary != true }) {
            return .supported
        }
        if livePublicAgyPanes.contains(where: { $0.staleAgyBinary == true }) {
            return .staleAgyBinary(spaceLabel: label)
        }
        if let primaryPane, primaryPane.agent != .agy {
            return .unsupportedAgent(agent: primaryPane.agent, spaceLabel: label)
        }
        if let agent = panes.first(where: { $0.agent != .agy && $0.role != .retired && $0.status != .stopped })?.agent {
            return .unsupportedAgent(agent: agent, spaceLabel: label)
        }
        return .noLiveAgyPane(spaceLabel: label)
    }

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
        let code = errorCode?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let rawLower = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let trimmedLabel = spaceLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedLabel = (trimmedLabel?.isEmpty == false) ? trimmedLabel : nil
        let labelOrThisSpace = resolvedLabel ?? "This Space"
        let inLabel = resolvedLabel.map { " in \($0)" } ?? ""

        if code == "stale_agy_binary" || rawLower.contains("stale_agy") || rawLower.contains("older gemini") {
            return VoiceErrorPresentation(
                title: "Quick refresh needed for Live Voice",
                message: "\(labelOrThisSpace) is still running an older Gemini session after an update. Refresh the Space (Roll Over) to turn Live Voice back on."
            )
        }

        if code == "router_agy_unsupported" || rawLower.contains("router_agy") || rawLower.contains("shared api router") {
            return VoiceErrorPresentation(
                title: "Switch Space for Live Voice",
                message: "\(labelOrThisSpace) uses the shared API router, which does not support Live Voice. Switch to a direct Gemini Space like ATHENA to start Live Voice."
            )
        }

        if code == "private_space"
            || code == "local_space"
            || code == "sealed_space"
            || code == "local_space_blocked"
            || rawLower.contains("private_space")
            || rawLower.contains("local_space")
            || rawLower.contains("sealed_space")
            || rawLower.contains("private local space")
        {
            return VoiceErrorPresentation(
                title: "Live Voice is unavailable here",
                message: "Private local Spaces stay sealed, so Live Voice cannot be enabled here."
            )
        }

        if code == "private_mac_voice_active"
            || rawLower.contains("private_mac_voice_active")
            || (rawLower.contains("already running") && rawLower.contains("private space"))
        {
            return VoiceErrorPresentation(
                title: "Live Voice is already in use",
                message: "Live Voice is already running on your Mac in a private Space. Hang up there first, then try again."
            )
        }

        if code == "mac_voice_active"
            || code == "desk_session_active"
            || code == "busy"
            || rawLower.contains("busy")
            || rawLower.contains("already active")
            || rawLower.contains("already running")
            || rawLower.contains("already in use")
        {
            return VoiceErrorPresentation(
                title: "Live Voice is already in use",
                message: "Live Voice is active on another device. End that call or take over from a public Gemini Space."
            )
        }

        if code.contains("coreaudio")
            || code.contains("audio_bridge")
            || rawLower.contains("coreaudio")
            || rawLower.contains("audio bridge")
            || (rawLower.contains("audio") && (rawLower.contains("timed out") || rawLower.contains("stopped") || rawLower.contains("crashed")))
        {
            return VoiceErrorPresentation(
                title: "Audio could not start",
                message: "Your microphone or speaker took too long to become ready. Check the selected audio device and try again."
            )
        }

        if code == "pane_stopped" || code == "pane_not_live" || rawLower.contains("no longer running") {
            return VoiceErrorPresentation(
                title: "Session is no longer running",
                message: "That session stopped. Switch to an active Gemini Space or start a fresh session to use Live Voice."
            )
        }

        if code == "voice_unavailable" {
            return VoiceErrorPresentation(
                title: "Live Voice is temporarily unavailable",
                message: "Live Voice is turned off or Desk is restarting. Wait a moment and try again."
            )
        }

        if code == "unsupported_agent"
            || code == "no_agy_pane"
            || rawLower.contains("requires a live agy")
            || rawLower.contains("foundagent")
            || rawLower.contains("native cli")
            || rawLower.contains("doesn't have an active gemini")
            || rawLower.contains("does not have an active gemini")
            || rawLower.contains("not gemini")
        {
            if code != "no_agy_pane", let agent = foundAgent, agent != .agy {
                return VoiceErrorPresentation(
                    title: "Live Voice requires a Gemini session",
                    message: "This Space\(inLabel) is using \(agent.displayName). Switch to a Space with a live Gemini session and try again."
                )
            }
            return VoiceErrorPresentation(
                title: "Live Voice requires a Gemini session",
                message: "\(labelOrThisSpace) does not have a live Gemini session ready. Switch to a Gemini Space or refresh this Space and try again."
            )
        }

        return VoiceErrorPresentation(
            title: "Live Voice could not start",
            message: "Check that a public Gemini session is active, then try again."
        )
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
