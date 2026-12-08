import Foundation

/// Actionable blocker entry surfaced in the pinned cross-Space blocker banner on iOS and macOS.
public enum CrossSpaceBlockerKind: Sendable, Equatable, Hashable {
    /// Actionable permission/input prompt (either non-private, or private while unlocked).
    case prompt(PermissionPrompt)
    /// Locked private `local: true` Space currently blocked. Zero prompt text is ever attached.
    case lockedPrivateSpace(Space)
}

public struct CrossSpaceBlockerItem: Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let spaceKey: String
    public let spaceLabel: String
    public let isPrivateLocal: Bool
    public let isLocked: Bool
    public let isCurrentSpace: Bool
    public let waitingSince: Date?
    public let kind: CrossSpaceBlockerKind

    public init(
        id: String,
        spaceKey: String,
        spaceLabel: String,
        isPrivateLocal: Bool,
        isLocked: Bool,
        isCurrentSpace: Bool,
        waitingSince: Date?,
        kind: CrossSpaceBlockerKind
    ) {
        self.id = id
        self.spaceKey = spaceKey
        self.spaceLabel = spaceLabel
        self.isPrivateLocal = isPrivateLocal
        self.isLocked = isLocked
        self.isCurrentSpace = isCurrentSpace
        self.waitingSince = waitingSince
        self.kind = kind
    }

    public var prompt: PermissionPrompt? {
        if case .prompt(let prompt) = kind { return prompt }
        return nil
    }

    public var lockedSpace: Space? {
        if case .lockedPrivateSpace(let space) = kind { return space }
        return nil
    }
}

public struct CrossSpaceBlockerSummary: Sendable, Equatable {
    public let items: [CrossSpaceBlockerItem]
    public let otherSpaceCount: Int
    public let currentSpaceCount: Int
    public let hasLockedPrivateBlocker: Bool

    public static let empty = CrossSpaceBlockerSummary(
        items: [],
        otherSpaceCount: 0,
        currentSpaceCount: 0,
        hasLockedPrivateBlocker: false
    )

    public init(
        items: [CrossSpaceBlockerItem],
        otherSpaceCount: Int,
        currentSpaceCount: Int,
        hasLockedPrivateBlocker: Bool
    ) {
        self.items = items
        self.otherSpaceCount = otherSpaceCount
        self.currentSpaceCount = currentSpaceCount
        self.hasLockedPrivateBlocker = hasLockedPrivateBlocker
    }

    public var isEmpty: Bool { items.isEmpty }
    public var totalCount: Int { items.count }
}

/// Pure, platform-agnostic evaluator and formatter for cross-Space blocker visibility and privacy-safe alert copy.
public enum CrossSpaceBlockerEvaluator {
    public static let privateNotificationTitle = "Action Needed • Private Space"
    public static let privateNotificationBody = "Private Space needs confirmation in Desk."
    public static let defaultBlockedNotificationBody = "Agent is waiting for approval or input."

    /// Computes ordered cross-Space blockers while strictly honoring the `local: true` privacy boundary.
    /// Ordering: current Space's blockers first (when viewing a blocked Space), then oldest-waiting first,
    /// with deterministic tie-breakers on Space number, Space key, and item ID.
    public static func summarize(
        snapshot: DeskSnapshot,
        currentSpaceKey: String?,
        canAccessLocalSpaces: Bool
    ) -> CrossSpaceBlockerSummary {
        let sortedSpaces = snapshot.sortedSpaces
        let spacesByKey = Dictionary(sortedSpaces.map { ($0.spaceKey, $0) }, uniquingKeysWith: { first, _ in first })
        let spaceNumbersByKey = Dictionary(sortedSpaces.map { ($0.spaceKey, $0.number) }, uniquingKeysWith: { first, _ in first })
        let privateSpaceKeys = Set(sortedSpaces.filter(\.isPrivateLocal).map(\.spaceKey))

        var items: [CrossSpaceBlockerItem] = []

        // 1. Visible non-locked permission prompts
        for perm in snapshot.permissions {
            let isPrivate = perm.local || privateSpaceKeys.contains(perm.spaceKey)
            if isPrivate && !canAccessLocalSpaces {
                continue
            }
            let space = spacesByKey[perm.spaceKey]
            let waitingSince = resolveWaitingSince(space: space, prompt: perm)
            items.append(
                CrossSpaceBlockerItem(
                    id: "perm:\(perm.id)",
                    spaceKey: perm.spaceKey,
                    spaceLabel: space?.label ?? perm.spaceLabel,
                    isPrivateLocal: isPrivate,
                    isLocked: false,
                    isCurrentSpace: currentSpaceKey == perm.spaceKey,
                    waitingSince: waitingSince,
                    kind: .prompt(perm)
                )
            )
        }

        // 2. Fail-closed locked private local blocked Spaces (never reveals prompt text)
        if !canAccessLocalSpaces {
            let permSpaceKeys = Set(snapshot.permissions.map(\.spaceKey))
            let localPermSpaceKeys = Set(snapshot.permissions.filter(\.local).map(\.spaceKey))
            for space in sortedSpaces {
                let hasLocalPerm = localPermSpaceKeys.contains(space.spaceKey)
                let isLockedBlockedPrivate = space.isPrivateLocal && (space.isBlocked || permSpaceKeys.contains(space.spaceKey))
                guard hasLocalPerm || isLockedBlockedPrivate else { continue }
                let waitingSince = SpaceAttentionEvaluator.parseTimestamp(space.blockedSince)
                    ?? (space.updatedAt > 0 ? epochDate(space.updatedAt) : nil)
                items.append(
                    CrossSpaceBlockerItem(
                        id: "locked:\(space.spaceKey)",
                        spaceKey: space.spaceKey,
                        spaceLabel: space.label,
                        isPrivateLocal: true,
                        isLocked: true,
                        isCurrentSpace: currentSpaceKey == space.spaceKey,
                        waitingSince: waitingSince,
                        kind: .lockedPrivateSpace(space)
                    )
                )
            }
        }

        guard !items.isEmpty else { return .empty }

        items.sort { lhs, rhs in
            if lhs.isCurrentSpace != rhs.isCurrentSpace {
                return lhs.isCurrentSpace
            }
            switch (lhs.waitingSince, rhs.waitingSince) {
            case (let l?, let r?) where l != r:
                return l < r
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            default:
                break
            }
            let lNum = spaceNumbersByKey[lhs.spaceKey] ?? Int.max
            let rNum = spaceNumbersByKey[rhs.spaceKey] ?? Int.max
            if lNum != rNum {
                return lNum < rNum
            }
            let keyCmp = lhs.spaceKey.localizedCaseInsensitiveCompare(rhs.spaceKey)
            if keyCmp != .orderedSame {
                return keyCmp == .orderedAscending
            }
            return lhs.id < rhs.id
        }

        let currentSpaceCount = items.filter(\.isCurrentSpace).count
        let otherSpaceCount = items.count - currentSpaceCount
        let hasLocked = items.contains(where: \.isLocked)

        return CrossSpaceBlockerSummary(
            items: items,
            otherSpaceCount: otherSpaceCount,
            currentSpaceCount: currentSpaceCount,
            hasLockedPrivateBlocker: hasLocked
        )
    }

    /// Returns visible active permission prompts ordered by oldest waiting first (fail-closed on `local: true`).
    public static func activeBlockedPrompts(
        snapshot: DeskSnapshot,
        canAccessLocalSpaces: Bool
    ) -> [PermissionPrompt] {
        summarize(snapshot: snapshot, currentSpaceKey: nil, canAccessLocalSpaces: canAccessLocalSpaces)
            .items
            .compactMap(\.prompt)
    }

    /// Returns visible active permission prompts belonging to Spaces other than `currentSpaceKey`.
    public static func otherSpaceBlockedPermissions(
        snapshot: DeskSnapshot,
        currentSpaceKey: String?,
        canAccessLocalSpaces: Bool
    ) -> [PermissionPrompt] {
        activeBlockedPrompts(snapshot: snapshot, canAccessLocalSpaces: canAccessLocalSpaces)
            .filter { $0.spaceKey != currentSpaceKey }
    }

    /// Formats elapsed wait duration such as `"waiting <1m"`, `"waiting 2m"`, or `"waiting 1h 15m"`.
    public static func waitingElapsedLabel(since date: Date?, now: Date) -> String? {
        guard let date else { return nil }
        let seconds = Int(now.timeIntervalSince(date))
        if seconds < 60 {
            return "waiting <1m"
        }
        if seconds < 3600 {
            return "waiting \(seconds / 60)m"
        }
        let hours = seconds / 3600
        let mins = (seconds % 3600) / 60
        if mins == 0 {
            return "waiting \(hours)h"
        }
        return "waiting \(hours)h \(mins)m"
    }

    /// Formats a clean multi-line preview snippet of a non-locked prompt, stripping blank lines and excess padding.
    public static func compactSnippet(for prompt: PermissionPrompt, maxLines: Int = 3, maxChars: Int = 220) -> String {
        let lines = prompt.promptText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else {
            return defaultBlockedNotificationBody
        }
        let joined = lines.prefix(max(1, maxLines)).joined(separator: "\n")
        if joined.count <= maxChars {
            return joined
        }
        let clipped = joined.prefix(max(1, maxChars - 1)).trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(clipped)…"
    }

    /// True if expanding the prompt reveals more text than the compact banner preview shows.
    public static func isSnippetTruncated(for prompt: PermissionPrompt, maxLines: Int = 3, maxChars: Int = 220) -> Bool {
        let lines = prompt.promptText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if lines.count > maxLines {
            return true
        }
        return lines.joined(separator: "\n").count > maxChars
    }

    /// Privacy-safe OS notification title for a blocked Space.
    /// Hard privacy invariant: private `local: true` Spaces NEVER expose Space labels on OS banners.
    public static func notificationTitle(for space: Space) -> String {
        space.isPrivateLocal ? privateNotificationTitle : "Action Needed • \(space.label)"
    }

    /// Privacy-safe OS notification body for a blocked Space and optional permission prompt.
    /// Hard privacy invariant: NEVER leaks `local: true` prompt text onto Lock Screen or Notification Center banners.
    public static func notificationBody(for space: Space, prompt: PermissionPrompt?) -> String {
        if space.isPrivateLocal || prompt?.local == true {
            return privateNotificationBody
        }
        guard let prompt else {
            return defaultBlockedNotificationBody
        }
        let singleLine = prompt.promptText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
        guard !singleLine.isEmpty else {
            return defaultBlockedNotificationBody
        }
        if singleLine.count <= 140 {
            return singleLine
        }
        let clipped = singleLine.prefix(139).trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(clipped)…"
    }

    private static func resolveWaitingSince(space: Space?, prompt: PermissionPrompt) -> Date? {
        if let blockedSince = SpaceAttentionEvaluator.parseTimestamp(space?.blockedSince) {
            return blockedSince
        }
        if prompt.detectedAt > 0 {
            return epochDate(prompt.detectedAt)
        }
        if let updatedAt = space?.updatedAt, updatedAt > 0 {
            return epochDate(updatedAt)
        }
        return nil
    }

    private static func epochDate(_ raw: Double) -> Date {
        let seconds = raw > 1_000_000_000_000 ? raw / 1000.0 : raw
        return Date(timeIntervalSince1970: seconds)
    }
}
