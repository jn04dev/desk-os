import Foundation

/// What the iPhone widget shows (JND-146): how many things need the person, and the one that waits longest.
///
/// The app writes it to a folder that the widget can read, also while the phone is locked. So nothing of a
/// private Space ever goes in, whether the app is unlocked or not: it only counts, under a general name.
public struct DeskGlance: Codable, Sendable, Equatable {
    public struct Item: Codable, Sendable, Equatable {
        public enum Kind: String, Codable, Sendable { case blocked, decision }

        public let kind: Kind
        public let space: String
        public let detail: String
    }

    /// Without a new snapshot for this long, the widget no longer presents the count as current.
    public static let freshFor: TimeInterval = 60 * 60

    public let needsYou: Int
    public let top: Item?
    public let updatedAt: Date

    public init(needsYou: Int, top: Item?, updatedAt: Date) {
        self.needsYou = needsYou
        self.top = top
        self.updatedAt = updatedAt
    }

    /// Nil when the snapshot says nothing about what is open.
    public init?(_ snap: DeskSnapshot, now: Date) {
        guard !DeskAlertTracker.saysNothing(snap) else { return nil }
        // A tracker that has seen nothing yet finds everything that is open, already free of private text.
        var tracker = DeskAlertTracker()
        let found = tracker.ingest(snap)
        let open = found.split(DeskAlertDelivery.openNames(snap, tracker: tracker).contains).0

        // A Space that asks two things at once counts once, as in the app.
        var spaces: Set<String> = []
        let blocked = open.newBlockers
            .filter { spaces.insert($0.space.spaceKey).inserted }
            .map { (since: SpaceAttentionEvaluator.parseTimestamp($0.space.blockedSince) ?? now, item: Item(
                kind: .blocked,
                space: $0.space.label,
                detail: CrossSpaceBlockerEvaluator.notificationBody(for: $0.space, prompt: $0.prompt)
            )) }
        let decisions = open.newDecisions.map { (since: SpaceAttentionEvaluator.parseTimestamp($0.since) ?? now, item: Item(
            kind: .decision,
            space: $0.space,
            detail: String($0.question.prefix(140))
        )) }
        // A blocked agent stands still, so it goes before a decision.
        let top = blocked.min { $0.since < $1.since } ?? decisions.min { $0.since < $1.since }
        self.init(needsYou: blocked.count + decisions.count, top: top?.item, updatedAt: now)
    }

    /// Whether the widget should be drawn again after `previous`. A new time alone counts every ten minutes.
    public func isWorthShowing(after previous: DeskGlance?) -> Bool {
        guard let previous, previous.needsYou == needsYou, previous.top == top else { return true }
        return updatedAt.timeIntervalSince(previous.updatedAt) >= 10 * 60
    }
}

/// The file through which the app and its widget share a glance.
public struct DeskGlanceFile: Sendable {
    public static let widgetKind = "DeskGlance"

    private let url: URL

    public init(folder: URL) {
        url = folder.appendingPathComponent("glance.json")
    }

    /// Nil when this copy of the app was signed without a shared folder. Then there is no widget content.
    public init?(bundle: Bundle = .main) {
        guard let group = Self.appGroup(info: bundle.infoDictionary ?? [:]),
              let folder = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
        else { return nil }
        self.init(folder: folder)
    }

    /// AltStore and SideStore give the group another name when they sign the app, and write it down here.
    static func appGroup(info: [String: Any]) -> String? {
        let own = info["DeskAppGroup"] as? String
        let renamed = info["ALTAppGroups"] as? [String] ?? []
        return renamed.first { group in own.map(group.hasPrefix) ?? false } ?? renamed.first ?? own
    }

    public func read() -> DeskGlance? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(DeskGlance.self, from: $0) }
    }

    public func write(_ glance: DeskGlance?) {
        if let glance {
            try? JSONEncoder().encode(glance).write(to: url, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: url)
        }
    }
}
