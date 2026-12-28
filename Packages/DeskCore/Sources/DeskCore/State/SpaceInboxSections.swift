import Foundation

/// The left rail as an inbox (JND-145): which Space stands in which section, by `spaceKey`.
///
/// Every live Space is in exactly one section, so none can get lost. Whatever does not work, and is
/// neither pinned nor settled, is ready for the person: blocked ones first, then open decisions, then
/// the ones that finished last.
///
/// A Space in a group (JND-182) stands there instead of in Working or among the ones that are only done. While it
/// is blocked or has an open decision it stands in Needs You, so that section still has everything that waits.
public struct SpaceInboxSections: Equatable, Sendable {
    public struct SettledRow: Equatable, Sendable, Identifiable {
        public let spaceKey: String
        public let outcome: SpaceOutcome
        public var id: String { spaceKey }

        public init(spaceKey: String, outcome: SpaceOutcome) {
            self.spaceKey = spaceKey
            self.outcome = outcome
        }
    }

    public struct GroupSection: Equatable, Sendable, Identifiable {
        public let id: String
        public let name: String
        /// The Spaces that stand here now, in the fixed order.
        public let spaceKeys: [String]
        /// How many of them finished and were not looked at yet.
        public let unreadCount: Int

        public init(id: String, name: String, spaceKeys: [String] = [], unreadCount: Int = 0) {
            self.id = id
            self.name = name
            self.spaceKeys = spaceKeys
            self.unreadCount = unreadCount
        }
    }

    public let pinned: [String]
    public let needsYou: [String]
    /// Every group in its order, empty ones too. Nil when the server has no groups.
    public let groups: [GroupSection]?
    public let working: [String]
    /// The Space settled last comes first.
    public let settled: [SettledRow]

    public init(pinned: [String] = [], needsYou: [String] = [], groups: [GroupSection]? = nil, working: [String] = [], settled: [SettledRow] = []) {
        self.pinned = pinned
        self.needsYou = needsYou
        self.groups = groups
        self.working = working
        self.settled = settled
    }

    public func outcome(ofSettled spaceKey: String) -> SpaceOutcome? {
        settled.first { $0.spaceKey == spaceKey }?.outcome
    }

    /// The facts of one Space that decide where it goes.
    struct Candidate {
        let spaceKey: String
        let workspaceId: String
        let isBlocked: Bool
        let isWorking: Bool
        /// Finished, and not looked at yet.
        let isUnread: Bool
        /// A group that exists, or nil.
        let groupId: String?
        let openDecisionCount: Int
        let blockedSince: Date?
        let finishedAt: Date?
    }

    /// `candidates` come in the fixed Space order. Pinned and working Spaces keep it, so they never jump.
    static func make(_ candidates: [Candidate], inbox: SpaceInboxSummary, groups: [SpaceGroup]? = nil) -> SpaceInboxSections {
        let pinnedIds = Set(inbox.pinnedWorkspaceIds)
        let settledById = Dictionary(inbox.settled.map { ($0.workspaceId, $0) }, uniquingKeysWith: { first, _ in first })
        var pinned: [String] = []
        var grouped: [String: [Candidate]] = [:]
        var working: [String] = []
        var needsYou: [(rank: Int, date: TimeInterval, index: Int, key: String)] = []
        var settled: [(at: String, row: SettledRow)] = []
        for (index, space) in candidates.enumerated() {
            if let entry = settledById[space.workspaceId] {
                settled.append((entry.settledAt, SettledRow(spaceKey: space.spaceKey, outcome: entry.outcome)))
            } else if pinnedIds.contains(space.workspaceId) {
                pinned.append(space.spaceKey)
            } else if space.isBlocked {
                // The longest wait first.
                needsYou.append((0, space.blockedSince?.timeIntervalSince1970 ?? 0, index, space.spaceKey))
            } else if space.openDecisionCount > 0 {
                needsYou.append((1, 0, index, space.spaceKey))
            } else if let groupId = space.groupId {
                grouped[groupId, default: []].append(space)
            } else if space.isWorking {
                working.append(space.spaceKey)
            } else {
                needsYou.append((2, -(space.finishedAt?.timeIntervalSince1970 ?? 0), index, space.spaceKey))
            }
        }
        return SpaceInboxSections(
            pinned: pinned,
            needsYou: needsYou.sorted { ($0.rank, $0.date, $0.index) < ($1.rank, $1.date, $1.index) }.map(\.key),
            groups: groups?.map { group in
                let spaces = grouped[group.id] ?? []
                return GroupSection(
                    id: group.id,
                    name: group.name,
                    spaceKeys: spaces.map(\.spaceKey),
                    unreadCount: spaces.count(where: \.isUnread)
                )
            },
            working: working,
            settled: settled.sorted { $0.at > $1.at }.map(\.row)
        )
    }
}

/// How this device shows the rail. Kept per device, because a phone and a Mac are used differently.
public struct SpaceRailPreferences: Equatable, Sendable {
    /// The fixed list of all Spaces instead of the inbox.
    public var isFlat: Bool
    public var isWorkingCollapsed: Bool
    public var isSettledCollapsed: Bool
    public var collapsedGroupIds: Set<String>

    public init(
        isFlat: Bool = false,
        isWorkingCollapsed: Bool = false,
        isSettledCollapsed: Bool = true,
        collapsedGroupIds: Set<String> = []
    ) {
        self.isFlat = isFlat
        self.isWorkingCollapsed = isWorkingCollapsed
        self.isSettledCollapsed = isSettledCollapsed
        self.collapsedGroupIds = collapsedGroupIds
    }

    /// The same preferences with this group folded, or open again.
    public func togglingGroup(_ id: String) -> SpaceRailPreferences {
        var next = self
        next.collapsedGroupIds.formSymmetricDifference([id])
        return next
    }

    enum Keys {
        static let isFlat = "desk.rail.isFlat"
        static let isWorkingCollapsed = "desk.rail.isWorkingCollapsed"
        static let isSettledCollapsed = "desk.rail.isSettledCollapsed"
        static let collapsedGroupIds = "desk.rail.collapsedGroupIds"
    }

    static func load(from defaults: UserDefaults) -> SpaceRailPreferences {
        SpaceRailPreferences(
            isFlat: defaults.bool(forKey: Keys.isFlat),
            isWorkingCollapsed: defaults.bool(forKey: Keys.isWorkingCollapsed),
            isSettledCollapsed: defaults.object(forKey: Keys.isSettledCollapsed) as? Bool ?? true,
            collapsedGroupIds: Set(defaults.stringArray(forKey: Keys.collapsedGroupIds) ?? [])
        )
    }

    func save(to defaults: UserDefaults) {
        defaults.set(isFlat, forKey: Keys.isFlat)
        defaults.set(isWorkingCollapsed, forKey: Keys.isWorkingCollapsed)
        defaults.set(isSettledCollapsed, forKey: Keys.isSettledCollapsed)
        defaults.set(collapsedGroupIds.sorted(), forKey: Keys.collapsedGroupIds)
    }
}
