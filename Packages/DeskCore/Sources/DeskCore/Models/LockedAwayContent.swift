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
    /// Whether any part of this private Space is a placeholder: whoever sent it does not show private content.
    var hasPlaceholders: Bool {
        isPrivateLocal
            && (LockedAwayContent.summaries.contains(summary)
                || panes.contains { LockedAwayContent.paneTitles.contains($0.title) }
                || feed.contains { LockedAwayContent.feedTexts.contains($0.text) })
    }

    /// Whether nothing but placeholders is left of this private Space's content.
    var isFullyLockedAway: Bool {
        isPrivateLocal
            && LockedAwayContent.summaries.contains(summary)
            && panes.allSatisfy { LockedAwayContent.paneTitles.contains($0.title) && $0.cwd == nil }
            && feed.allSatisfy { LockedAwayContent.feedTexts.contains($0.text) }
            && lastLine == nil && gitBranch == nil && activeQueuedPrompts.isEmpty
    }
}
