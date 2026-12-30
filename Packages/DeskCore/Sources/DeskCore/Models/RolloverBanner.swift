import Foundation

/// What the banner above the Feed says when a Space should get a fresh session (JND-213).
public struct RolloverBannerContent: Equatable, Sendable {
    /// Also the hint of the microphone while an updated Gemini CLI blocks Live Voice.
    public static let liveVoiceRefreshTitle = "Refresh this session to enable Live Voice"

    public let title: String
    public let subtitle: String
    /// An update of the Gemini CLI blocks Live Voice until this session is refreshed.
    public let restoresLiveVoice: Bool

    public static let staleAgy = RolloverBannerContent(
        title: liveVoiceRefreshTitle,
        subtitle: "An update replaced the local Gemini CLI. Refresh to reconnect Live Voice.",
        restoresLiveVoice: true
    )

    /// Any other rollover candidate, for example a high context. `reason` comes from the server.
    public static func leadReady(reason: String) -> RolloverBannerContent {
        RolloverBannerContent(title: "Lead ready for refresh", subtitle: reason, restoresLiveVoice: false)
    }
}

public extension SpaceChromeSummary {
    /// The banner to show for this Space, or nil when there is nothing to say or no way to refresh it.
    /// - Parameter staleAgySpaceKey: the Space whose Live Voice the server last refused for an old Gemini CLI.
    func rolloverBanner(staleAgySpaceKey: String?) -> RolloverBannerContent? {
        guard canRollOver else { return nil }
        // A private Space has no Live Voice, so a refresh cannot enable it.
        if !isVoiceSealed, isStaleAgyBlocked || staleAgySpaceKey == spaceKey {
            return .staleAgy
        }
        return rolloverCandidate.map { .leadReady(reason: $0.reason) }
    }
}
