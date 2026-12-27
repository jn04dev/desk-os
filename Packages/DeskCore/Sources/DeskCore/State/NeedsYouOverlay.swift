import Foundation

/// What the floating Needs You panel of the Mac shows (JND-145): blocked Spaces and open decisions that
/// came up while the person works in another app.
///
/// It takes the same alerts as the notifications, so private Spaces are named only in general words. An
/// item that was dismissed, or that was there while Desk was in front, does not come back.
public struct NeedsYouOverlay: Equatable, Sendable {
    public struct Item: Equatable, Sendable, Identifiable {
        public enum Kind: Sendable { case blocked, decision }

        public let id: String
        public let kind: Kind
        public let spaceKey: String
        public let title: String
        public let detail: String

        public init(id: String, kind: Kind, spaceKey: String, title: String, detail: String) {
            self.id = id
            self.kind = kind
            self.spaceKey = spaceKey
            self.title = title
            self.detail = detail
        }
    }

    /// The newest first.
    public private(set) var items: [Item] = []
    /// While Desk is in front it shows all of this itself, so nothing is collected.
    public private(set) var isDeskInFront = true

    public init() {}

    mutating func setDeskInFront(_ inFront: Bool) {
        isDeskInFront = inFront
        if inFront { items = [] }
    }

    mutating func dismiss(_ id: String) { items.removeAll { $0.id == id } }
    mutating func dismissAll() { items = [] }

    /// `tracker` has already taken `snapshot` in, and `batch` is what it found new there.
    mutating func ingest(_ batch: DeskAlertBatch, snapshot: DeskSnapshot, tracker: DeskAlertTracker) {
        guard !isDeskInFront else { return }
        let privateSpaceKeys = Set(snapshot.spaces.filter(\.isPrivateLocal).map(\.spaceKey))
        items = items.compactMap { item in
            let isStillOpen = switch item.kind {
            case .decision: tracker.activeDecisionIds.contains(item.id)
            case .blocked: tracker.activeBlockerKeys.contains { $0 == item.id || $0.hasPrefix("perm:\(item.spaceKey):") }
            }
            guard isStillOpen else { return nil }
            return privateSpaceKeys.contains(item.spaceKey) ? Self.generalised(item) : item
        }
        let found = batch.newBlockers.map { blocked in
            Item(
                id: "space:\(blocked.space.spaceKey)",
                kind: .blocked,
                spaceKey: blocked.space.spaceKey,
                title: blocked.space.isPrivateLocal ? Self.privateTitle : blocked.space.label,
                detail: CrossSpaceBlockerEvaluator.notificationBody(for: blocked.space, prompt: blocked.prompt)
            )
        } + batch.newDecisions.map { card in
            Item(
                id: card.id,
                kind: .decision,
                spaceKey: card.spaceKey,
                title: card.local ? Self.privateTitle : card.space,
                detail: card.local ? CrossSpaceBlockerEvaluator.privateNotificationBody : card.question
            )
        }
        // A Space that asks the next thing replaces its older line.
        let foundIds = Set(found.map(\.id))
        items = found + items.filter { !foundIds.contains($0.id) }
    }

    private static let privateTitle = "Private Space"

    private static func generalised(_ item: Item) -> Item {
        Item(
            id: item.id,
            kind: item.kind,
            spaceKey: item.spaceKey,
            title: privateTitle,
            detail: CrossSpaceBlockerEvaluator.privateNotificationBody
        )
    }
}

public extension DeskStore {
    /// Tells the panel whether the person looks at Desk now.
    func setDeskInFront(_ inFront: Bool) {
        guard needsYouOverlay.isDeskInFront != inFront else { return }
        needsYouOverlay.setDeskInFront(inFront)
    }

    func dismissNeedsYou(_ id: String) { needsYouOverlay.dismiss(id) }
    func dismissAllNeedsYou() { needsYouOverlay.dismissAll() }
}
