import Foundation

/// The placeholders that stand in for private content while private Spaces are locked: the server's
/// (`remotePrivacy.ts`) and the ones Desk itself puts in when it locks.
enum LockedAwayContent {
    static let clientSummary = "Private local Space (locked)"
    static let clientPaneTitle = "[Locked local pane]"

    static let summaries: Set<String> = [clientSummary, "Private local Space (content hidden on remote view)"]
    static let paneTitles: Set<String> = [clientPaneTitle, "[Private local pane]"]
    static let feedTexts: Set<String> = ["[Private local message hidden on remote view]"]
}

extension Space {
    /// Whether this private Space came with placeholders in place of its content.
    var isLockedAway: Bool {
        isPrivateLocal
            && (LockedAwayContent.summaries.contains(summary)
                || panes.contains { LockedAwayContent.paneTitles.contains($0.title) }
                || feed.contains { $0.local && LockedAwayContent.feedTexts.contains($0.text) })
    }
}
