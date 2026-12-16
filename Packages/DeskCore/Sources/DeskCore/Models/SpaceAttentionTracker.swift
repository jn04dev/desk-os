import Foundation

/// Attention reason for a Space waiting on your eyes or action.
public enum SpaceAttentionKind: String, Sendable, Equatable, Hashable {
    case blocked
    case doneUnread = "done_unread"
}

/// Ordered waiting Space entry produced without ever reordering the primary Spaces list.
public struct WaitingSpaceEntry: Identifiable, Sendable, Equatable, Hashable {
    public var id: String { space.spaceKey }
    public let space: Space
    public let kind: SpaceAttentionKind
    public let waitingSince: Date

    public init(space: Space, kind: SpaceAttentionKind, waitingSince: Date) {
        self.space = space
        self.kind = kind
        self.waitingSince = waitingSince
    }
}

/// Crisp one-line fleet rollup counts displayed in the Spaces header on iPhone and Mac.
public struct FleetRollupSummary: Sendable, Equatable, Hashable {
    public let blockedCount: Int
    public let doneUnreadCount: Int
    public let workingCount: Int

    public init(blockedCount: Int, doneUnreadCount: Int, workingCount: Int) {
        self.blockedCount = blockedCount
        self.doneUnreadCount = doneUnreadCount
        self.workingCount = workingCount
    }

    public var isAllQuiet: Bool {
        blockedCount == 0 && doneUnreadCount == 0 && workingCount == 0
    }

    public var formattedText: String {
        var parts: [String] = []
        if blockedCount > 0 {
            parts.append("\(blockedCount) blocked")
        }
        if doneUnreadCount > 0 {
            parts.append("\(doneUnreadCount) done")
        }
        if workingCount > 0 {
            parts.append("\(workingCount) working")
        }
        return parts.isEmpty ? "All quiet" : parts.joined(separator: " · ")
    }
}

/// Pure evaluator for waiting Spaces ordering, done-unread status, and fleet rollup summaries.
public enum SpaceAttentionEvaluator {
    public static func parseTimestamp(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        return OptimisticFeedSendReconciler.parseTimestamp(raw)?.date
    }

    /// Returns true when the Space is settled (`idle` / `done`, not blocked or working)
    /// and its `lastFinishedAt` is strictly newer than the device's `lastViewedAt` timestamp.
    public static func isDoneUnread(
        space: Space,
        lastViewedAt: Date?,
        canAccessLocalSpaces: Bool,
        lastLockAt: Date? = nil
    ) -> Bool {
        doneUnreadSince(
            space: space,
            isPrivateLocal: { space.isPrivateLocal },
            lastViewedAt: lastViewedAt,
            canAccessLocalSpaces: canAccessLocalSpaces,
            lastLockAt: lastLockAt
        ) != nil
    }

    /// `isDoneUnread` with a caller-supplied `isPrivateLocal` (evaluated only for settled Spaces, so a
    /// caller that already knows it avoids a feed scan). Returns the parsed `lastFinishedAt` when the
    /// Space is done-unread, so callers need not parse it again.
    static func doneUnreadSince(
        space: Space,
        isPrivateLocal: () -> Bool,
        lastViewedAt: Date?,
        canAccessLocalSpaces: Bool,
        lastLockAt: Date?
    ) -> Date? {
        guard !space.isBlocked, !space.isActivelyWorking else { return nil }
        guard space.status == .idle || space.status == .done else { return nil }
        guard let finishedAt = parseTimestamp(space.lastFinishedAt) else { return nil }
        return isUnread(
            finishedAt: finishedAt,
            isPrivateLocal: isPrivateLocal(),
            lastViewedAt: lastViewedAt,
            canAccessLocalSpaces: canAccessLocalSpaces,
            lastLockAt: lastLockAt
        ) ? finishedAt : nil
    }

    private static func isUnread(
        finishedAt: Date,
        isPrivateLocal: Bool,
        lastViewedAt: Date?,
        canAccessLocalSpaces: Bool,
        lastLockAt: Date?
    ) -> Bool {
        if isPrivateLocal {
            if !canAccessLocalSpaces {
                if let lastLockAt {
                    return finishedAt > lastLockAt
                }
                return true
            }
            // Unlocked private Space: compare against whichever baseline is newer (`lastViewedAt` or `lastLockAt`)
            // so already-read private Spaces do not all reappear as Done (unread) right after each unlock.
            let baseline: Date? = {
                switch (lastViewedAt, lastLockAt) {
                case (let v?, let l?): return max(v, l)
                case (let v?, nil): return v
                case (nil, let l?): return l
                case (nil, nil): return nil
                }
            }()
            if let baseline {
                return finishedAt > baseline
            }
            return true
        }

        if let lastViewedAt {
            return finishedAt > lastViewedAt
        }
        return true
    }

    /// Classifies a Space's attention state (`.blocked` takes precedence over `.doneUnread`).
    public static func attentionKind(
        for space: Space,
        lastViewedAt: Date?,
        canAccessLocalSpaces: Bool,
        lastLockAt: Date? = nil
    ) -> SpaceAttentionKind? {
        if space.isBlocked {
            return .blocked
        }
        if isDoneUnread(
            space: space,
            lastViewedAt: lastViewedAt,
            canAccessLocalSpaces: canAccessLocalSpaces,
            lastLockAt: lastLockAt
        ) {
            return .doneUnread
        }
        return nil
    }

    /// Computes waiting Spaces ordered by oldest `blockedSince` first, then oldest `done-unread` (`lastFinishedAt`).
    /// Never modifies or reorders the caller's Spaces list.
    public static func waitingSpaces(
        spaces: [Space],
        lastViewedAt: (Space) -> Date?,
        canAccessLocalSpaces: Bool,
        lastLockAt: Date? = nil
    ) -> [WaitingSpaceEntry] {
        var blockedEntries: [WaitingSpaceEntry] = []
        var doneEntries: [WaitingSpaceEntry] = []

        for space in spaces {
            if space.isBlocked {
                let since = parseTimestamp(space.blockedSince)
                    ?? Date(timeIntervalSince1970: space.updatedAt / 1000.0)
                blockedEntries.append(WaitingSpaceEntry(space: space, kind: .blocked, waitingSince: since))
            } else if isDoneUnread(
                space: space,
                lastViewedAt: lastViewedAt(space),
                canAccessLocalSpaces: canAccessLocalSpaces,
                lastLockAt: lastLockAt
            ), let finishedAt = parseTimestamp(space.lastFinishedAt) {
                doneEntries.append(WaitingSpaceEntry(space: space, kind: .doneUnread, waitingSince: finishedAt))
            }
        }

        let comparator: (WaitingSpaceEntry, WaitingSpaceEntry) -> Bool = { lhs, rhs in
            if lhs.waitingSince != rhs.waitingSince {
                return lhs.waitingSince < rhs.waitingSince
            }
            if lhs.space.number != rhs.space.number {
                return lhs.space.number < rhs.space.number
            }
            return lhs.space.spaceKey.localizedCaseInsensitiveCompare(rhs.space.spaceKey) == .orderedAscending
        }

        blockedEntries.sort(by: comparator)
        doneEntries.sort(by: comparator)
        return blockedEntries + doneEntries
    }

    /// Picks the next waiting Space to jump to, preferring a Space other than `currentSpaceKey`
    /// when another waiting Space exists.
    public static func nextWaitingSpace(
        from waiting: [WaitingSpaceEntry],
        excluding currentSpaceKey: String?
    ) -> WaitingSpaceEntry? {
        guard !waiting.isEmpty else { return nil }
        if let currentSpaceKey,
           let other = waiting.first(where: { $0.space.spaceKey != currentSpaceKey })
        {
            return other
        }
        return waiting.first
    }

    /// Builds the one-line fleet rollup counts (`blocked`, `done`, `working`).
    public static func fleetRollup(
        spaces: [Space],
        lastViewedAt: (Space) -> Date?,
        canAccessLocalSpaces: Bool,
        lastLockAt: Date? = nil
    ) -> FleetRollupSummary {
        var blocked = 0
        var doneUnread = 0
        var working = 0

        for space in spaces {
            if space.isBlocked {
                blocked += 1
            } else if space.isActivelyWorking {
                working += 1
            } else if isDoneUnread(
                space: space,
                lastViewedAt: lastViewedAt(space),
                canAccessLocalSpaces: canAccessLocalSpaces,
                lastLockAt: lastLockAt
            ) {
                doneUnread += 1
            }
        }

        return FleetRollupSummary(blockedCount: blocked, doneUnreadCount: doneUnread, workingCount: working)
    }
}

/// Per-device tracker for `lastViewedAt` timestamps per `spaceKey`.
/// Persists non-private Spaces in `UserDefaults`; keeps private `local: true` Space timestamps
/// strictly in memory and scrubs them on privacy lock.
public struct SpaceViewedTracker: Sendable {
    public static let defaultsKey = "desk.space.lastViewedAt.v1"

    private var publicViewedAt: [String: TimeInterval]
    private var privateViewedAt: [String: TimeInterval]
    public private(set) var lastLockAt: Date?

    public init(defaults: UserDefaults? = nil) {
        if let defaults, let stored = defaults.dictionary(forKey: Self.defaultsKey) as? [String: Double] {
            self.publicViewedAt = stored
        } else {
            self.publicViewedAt = [:]
        }
        self.privateViewedAt = [:]
        self.lastLockAt = nil
    }

    public func lastViewedAt(for space: Space) -> Date? {
        lastViewedAt(spaceKey: space.spaceKey, isPrivateLocal: space.isPrivateLocal)
    }

    /// `lastViewedAt(for:)` with an already-known `isPrivateLocal` (no feed scan).
    public func lastViewedAt(spaceKey: String, isPrivateLocal: Bool) -> Date? {
        if isPrivateLocal {
            return privateViewedAt[spaceKey].map { Date(timeIntervalSince1970: $0) }
        }
        return publicViewedAt[spaceKey].map { Date(timeIntervalSince1970: $0) }
    }

    @discardableResult
    public mutating func markViewed(
        space: Space,
        at now: Date,
        canAccessLocalSpaces: Bool,
        defaults: UserDefaults? = nil
    ) -> Bool {
        if space.isPrivateLocal && !canAccessLocalSpaces {
            return false
        }

        var stamp = now.timeIntervalSince1970
        if let finishedAt = SpaceAttentionEvaluator.parseTimestamp(space.lastFinishedAt) {
            stamp = max(stamp, finishedAt.timeIntervalSince1970)
        }

        if space.isPrivateLocal {
            let existing = privateViewedAt[space.spaceKey] ?? 0
            guard stamp > existing else { return false }
            privateViewedAt[space.spaceKey] = stamp
            // Defense-in-depth: ensure private space keys never remain in UserDefaults.
            if publicViewedAt.removeValue(forKey: space.spaceKey) != nil {
                persistPublic(to: defaults)
            }
            return true
        } else {
            let existing = publicViewedAt[space.spaceKey] ?? 0
            guard stamp > existing else { return false }
            publicViewedAt[space.spaceKey] = stamp
            persistPublic(to: defaults)
            return true
        }
    }

    public mutating func scrubPrivateOnLock(
        privateSpaceKeys: Set<String>,
        at now: Date,
        defaults: UserDefaults? = nil
    ) {
        privateViewedAt.removeAll()
        var mutatedPublic = false
        for key in privateSpaceKeys {
            if publicViewedAt.removeValue(forKey: key) != nil {
                mutatedPublic = true
            }
        }
        if mutatedPublic {
            persistPublic(to: defaults)
        }
        lastLockAt = now
    }

    public mutating func clearAll(defaults: UserDefaults? = nil) {
        publicViewedAt.removeAll()
        privateViewedAt.removeAll()
        lastLockAt = nil
        defaults?.removeObject(forKey: Self.defaultsKey)
    }

    private func persistPublic(to defaults: UserDefaults?) {
        defaults?.set(publicViewedAt, forKey: Self.defaultsKey)
    }
}
