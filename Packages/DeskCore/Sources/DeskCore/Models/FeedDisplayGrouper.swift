import Foundation

/// A contiguous run of `.activity` feed items sharing the same `local` privacy boundary.
public struct FeedActivityGroup: Identifiable, Equatable, Hashable, Sendable {
    /// Anchored to the first item's ID so live appended steps keep the group's UI identity and expansion state stable.
    public let id: String
    public let items: [FeedItem]
    public let isLocal: Bool

    public init?(items: [FeedItem]) {
        guard let first = items.first else { return nil }
        self.id = "act:\(first.id)"
        self.items = items
        self.isLocal = items.contains(where: \.local)
    }

    public var count: Int { items.count }

    public var latestItem: FeedItem? { items.last }

    /// Whether tapping the collapsed row can reveal additional steps or multi-line detail.
    public var isExpandable: Bool {
        if items.count > 1 { return true }
        guard let only = items.first else { return false }
        let trimmed = only.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.contains(where: \.isNewline) || trimmed.count > 84
    }

    /// Clean single-line preview of the most recent activity step in the run.
    public var summaryText: String {
        guard let latest = items.last else { return "Working..." }
        return Self.singleLineSummary(for: latest.text)
    }

    public static func singleLineSummary(for raw: String) -> String {
        for line in raw.components(separatedBy: .newlines) {
            let collapsed = line
                .split(whereSeparator: \.isWhitespace)
                .joined(separator: " ")
            if !collapsed.isEmpty {
                return collapsed
            }
        }
        return "Working..."
    }
}

/// Display entry for rendering a Space's feed with consecutive `.activity` tool calls consolidated
/// into quiet collapsible rows while preserving chronological order and `local: true` boundaries.
public enum FeedDisplayEntry: Identifiable, Equatable, Hashable, Sendable {
    case message(FeedItem)
    case activityGroup(FeedActivityGroup)
    case turnReceipt(FeedItem, TurnReceipt)

    public var id: String {
        switch self {
        case .message(let item):
            return "msg:\(item.id)"
        case .activityGroup(let group):
            return group.id
        case .turnReceipt(let item, _):
            return "rcpt:\(item.id)"
        }
    }

    public var isLocal: Bool {
        switch self {
        case .message(let item):
            return item.local
        case .activityGroup(let group):
            return group.isLocal
        case .turnReceipt(let item, _):
            return item.local
        }
    }
}

/// Pure, platform-agnostic grouping helper for Space conversation feeds.
public enum FeedDisplayGrouper {
    /// Bounded tail window matching `desk-v2`'s 150-item `/api/snapshot` feed slice.
    public static let maxVisibleFeedItems = 150

    /// Filters a Space's feed against the local privacy boundary and returns the bounded tail window.
    public static func visibleItems(
        from feed: [FeedItem],
        isSpaceLocked: Bool,
        canAccessLocalSpaces: Bool,
        limit: Int = maxVisibleFeedItems
    ) -> [FeedItem] {
        guard !isSpaceLocked, limit > 0 else { return [] }
        let filtered = feed.filter { !($0.local && !canAccessLocalSpaces) }
        guard filtered.count > limit else { return filtered }
        return Array(filtered.suffix(limit))
    }

    /// Groups consecutive `role == .activity` items into compact `FeedActivityGroup` runs
    /// and elevates structured `turnReceipt` items into dedicated receipt cards (or hides receipt-only
    /// items cleanly when `showTurnReceipts == false`).
    /// Preserves exact chronological order and never merges `local: true` items with `local: false` items.
    public static func group(_ items: [FeedItem], showTurnReceipts: Bool = true) -> [FeedDisplayEntry] {
        guard !items.isEmpty else { return [] }

        var entries: [FeedDisplayEntry] = []
        entries.reserveCapacity(items.count)

        var pendingActivity: [FeedItem] = []

        func flushPending() {
            guard let group = FeedActivityGroup(items: pendingActivity) else { return }
            entries.append(.activityGroup(group))
            pendingActivity.removeAll(keepingCapacity: true)
        }

        for item in items {
            if let receipt = item.turnReceipt {
                flushPending()
                if item.role == .assistant || item.role == .user {
                    entries.append(.message(item))
                }
                if showTurnReceipts {
                    entries.append(.turnReceipt(item, receipt))
                }
                continue
            }

            if item.role == .activity {
                if let existingLocal = pendingActivity.first?.local, existingLocal != item.local {
                    // Never merge across the `local: true` / `local: false` privacy boundary.
                    flushPending()
                }
                pendingActivity.append(item)
            } else {
                flushPending()
                entries.append(.message(item))
            }
        }

        flushPending()
        return entries
    }

    /// Derives a concise live phase label for the Feed's active working/thinking row
    /// from already-privacy-filtered visible feed items and the Space's checklist.
    public static func activeWorkingPhaseText(space: Space, visibleItems: [FeedItem]) -> String {
        if let last = visibleItems.last, last.role == .activity, last.turnReceipt == nil {
            let summary = FeedActivityGroup.singleLineSummary(for: last.text)
            if !summary.isEmpty && summary != "Working..." {
                return "Working • \(truncated(summary, maxLength: 88))"
            }
        }
        if let step = space.checklist.first(where: { $0.status == .inProgress }) {
            let summary = FeedActivityGroup.singleLineSummary(for: step.text)
            if !summary.isEmpty && summary != "Working..." {
                return "Working • \(truncated(summary, maxLength: 88))"
            }
        }
        return "Thinking..."
    }

    private static func truncated(_ text: String, maxLength: Int) -> String {
        guard text.count > maxLength else { return text }
        let end = text.index(text.startIndex, offsetBy: max(1, maxLength - 1))
        return "\(text[..<end].trimmingCharacters(in: .whitespaces))…"
    }
}
