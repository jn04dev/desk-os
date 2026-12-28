import Foundation

/// The left rail as an inbox (JND-145): which Space stands in which section, by `spaceKey`.
///
/// Every live Space is in exactly one section, so none can get lost. Whatever does not work, and is
/// neither pinned nor settled, is ready for the person: blocked ones first, then open decisions, then
/// the ones that finished last.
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

    public let pinned: [String]
    public let needsYou: [String]
    public let working: [String]
    /// The Space settled last comes first.
    public let settled: [SettledRow]

    public init(pinned: [String] = [], needsYou: [String] = [], working: [String] = [], settled: [SettledRow] = []) {
        self.pinned = pinned
        self.needsYou = needsYou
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
        let openDecisionCount: Int
        let blockedSince: Date?
        let finishedAt: Date?
    }

    /// `candidates` come in the fixed Space order. Pinned and working Spaces keep it, so they never jump.
    static func make(_ candidates: [Candidate], inbox: SpaceInboxSummary) -> SpaceInboxSections {
        let pinnedIds = Set(inbox.pinnedWorkspaceIds)
        let settledById = Dictionary(inbox.settled.map { ($0.workspaceId, $0) }, uniquingKeysWith: { first, _ in first })
        var pinned: [String] = []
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
            } else if space.isWorking {
                working.append(space.spaceKey)
            } else {
                needsYou.append((2, -(space.finishedAt?.timeIntervalSince1970 ?? 0), index, space.spaceKey))
            }
        }
        return SpaceInboxSections(
            pinned: pinned,
            needsYou: needsYou.sorted { ($0.rank, $0.date, $0.index) < ($1.rank, $1.date, $1.index) }.map(\.key),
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

    public init(isFlat: Bool = false, isWorkingCollapsed: Bool = false, isSettledCollapsed: Bool = true) {
        self.isFlat = isFlat
        self.isWorkingCollapsed = isWorkingCollapsed
        self.isSettledCollapsed = isSettledCollapsed
    }

    enum Keys {
        static let isFlat = "desk.rail.isFlat"
        static let isWorkingCollapsed = "desk.rail.isWorkingCollapsed"
        static let isSettledCollapsed = "desk.rail.isSettledCollapsed"
    }

    static func load(from defaults: UserDefaults) -> SpaceRailPreferences {
        SpaceRailPreferences(
            isFlat: defaults.bool(forKey: Keys.isFlat),
            isWorkingCollapsed: defaults.bool(forKey: Keys.isWorkingCollapsed),
            isSettledCollapsed: defaults.object(forKey: Keys.isSettledCollapsed) as? Bool ?? true
        )
    }

    func save(to defaults: UserDefaults) {
        defaults.set(isFlat, forKey: Keys.isFlat)
        defaults.set(isWorkingCollapsed, forKey: Keys.isWorkingCollapsed)
        defaults.set(isSettledCollapsed, forKey: Keys.isSettledCollapsed)
    }
}
