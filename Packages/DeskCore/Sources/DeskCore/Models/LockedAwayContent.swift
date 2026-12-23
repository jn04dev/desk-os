import Foundation

/// The placeholders that stand in for private content while private Spaces are locked: the server's
/// (`remotePrivacy.ts`) and the ones Desk itself puts in when it locks.
enum LockedAwayContent {
    static let clientSummary = "Private local Space (locked)"
    static let clientPaneTitle = "[Locked local pane]"

    static let summaries: Set<String> = [clientSummary, "Private local Space (content hidden on remote view)"]
    static let feedText = "[Private local message hidden on remote view]"
}

extension Space {
    /// Whether this private Space is hidden as a whole.
    private var isLockedAway: Bool {
        isPrivateLocal && LockedAwayContent.summaries.contains(summary)
    }

    /// Whether `next`, the same Space in a newer snapshot, hides something this one shows. In a Space that is
    /// open otherwise the server hides single messages and leaves the rest as it is. Never true again once
    /// `next` has been applied, so a Space that stays hidden does not lock Desk with every snapshot.
    func isHidden(by next: Space) -> Bool {
        if next.isLockedAway, !isLockedAway { return true }
        let hiddenIds = Set(next.feed.lazy.filter { $0.text == LockedAwayContent.feedText }.map(\.id))
        guard !hiddenIds.isEmpty else { return false }
        return feed.contains { $0.text != LockedAwayContent.feedText && ($0.local || hiddenIds.contains($0.id)) }
    }
}
