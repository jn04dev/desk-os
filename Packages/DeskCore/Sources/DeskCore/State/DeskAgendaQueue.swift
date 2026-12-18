import Foundation

// MARK: - Agenda rail queue (Desk 1.5.0, JND-114)
//
// The Mac Telemetry + Agenda rail stays mounted beside the live Space Feed (and behind Roadmap).
// Reading `store.visiblePermissions` / `store.openDecisions` / `store.deduplicatedOpenReviewQueueItems`
// from its body subscribed it to `store.snapshot`, so every streamed feed line re-ran the rail.
// `DeskChromeState.agenda` holds the same three lists as a stored value, assigned only when one of
// them (or the privacy state that filters them) actually changes.

/// Everything the agenda rail's Needs You and Today's Agenda sections show, already filtered for the
/// current privacy state (fail closed while `!canAccessLocalSpaces`).
public struct DeskAgendaQueue: Equatable, Sendable {
    /// Permission prompts safe to show (`DeskStore.visiblePermissions`), in snapshot order.
    public let permissions: [PermissionPrompt]
    /// Open decision cards (`DeskStore.openDecisions`) safe to show, in snapshot order: while local
    /// Spaces are locked, cards marked `local` or belonging to a private-local Space are left out.
    public let decisions: [DecisionCard]
    /// Open Review Queue items de-duplicated against decisions and permissions, sorted like
    /// `DeskStore.openReviewQueueItems` (high priority first). Same as `DeskStore.deduplicatedOpenReviewQueueItems`.
    public let reviewItems: [ReviewQueueItem]

    public init(permissions: [PermissionPrompt], decisions: [DecisionCard], reviewItems: [ReviewQueueItem]) {
        self.permissions = permissions
        self.decisions = decisions
        self.reviewItems = reviewItems
    }

    public static let empty = DeskAgendaQueue(permissions: [], decisions: [], reviewItems: [])

    /// High-priority review items: shown under Needs You.
    public var urgentReviewItems: [ReviewQueueItem] {
        reviewItems.filter { $0.priority == .high }
    }

    /// Every other open review item: shown under Today's Agenda.
    public var agendaReviewItems: [ReviewQueueItem] {
        reviewItems.filter { $0.priority != .high }
    }

    public var urgentReviewItemCount: Int {
        reviewItems.reduce(into: 0) { count, item in
            if item.priority == .high { count += 1 }
        }
    }

    /// The Needs You count: permissions, open decisions and high-priority review items. The header
    /// "Needs N" badge reads the same number from `DeskQueueBadgeCounts.needsYouCount`.
    public var needsYouCount: Int {
        permissions.count + decisions.count + urgentReviewItemCount
    }

    /// Builds the queue from a snapshot under the given privacy state. `privateSpaceKeys` are the
    /// Spaces whose content is private-local (`Space.isPrivateLocal`).
    @MainActor
    static func make(
        snapshot: DeskSnapshot,
        privateSpaceKeys: Set<String>,
        canAccessLocalSpaces: Bool
    ) -> DeskAgendaQueue {
        let permissions = snapshot.permissions.filter { perm in
            let isLocal = perm.local || privateSpaceKeys.contains(perm.spaceKey)
            return !(isLocal && !canAccessLocalSpaces)
        }
        let decisions = snapshot.openDecisions.filter { card in
            let isLocal = card.local || privateSpaceKeys.contains(card.spaceKey)
            return !(isLocal && !canAccessLocalSpaces)
        }
        var reviewItems: [ReviewQueueItem] = []
        if let reviewQueue = snapshot.reviewQueue {
            reviewItems = reviewQueue.items.filter { item in
                guard item.status == .open else { return false }
                if !canAccessLocalSpaces && !DeskStore.isReviewItemVisibleWhileLocked(item, spaces: snapshot.spaces) {
                    return false
                }
                return !DeskStore.isDuplicateAutoReviewItem(item)
            }
            reviewItems = DeskStore.sortedOpenReviewItems(reviewItems)
        }
        return DeskAgendaQueue(permissions: permissions, decisions: decisions, reviewItems: reviewItems)
    }
}
