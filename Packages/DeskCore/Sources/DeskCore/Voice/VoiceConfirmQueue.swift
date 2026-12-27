import Foundation

/// Confirmation cards waiting for the user, oldest first. Only the first is shown and can be answered, so a
/// card never changes its words under a finger that is about to tap it.
struct VoiceConfirmQueue {
    /// The server forgets a card after this long (`CONFIRM_TTL_MS`).
    static let lifetime: TimeInterval = 60
    /// How long Approve is ignored after the shown card went away: a double tap must not approve the next one.
    static let settleDelay: TimeInterval = 0.6

    struct Entry {
        let confirm: VoicePendingConfirm
        let arrived: TimeInterval
    }

    private var entries: [Entry] = []
    private var shownCardLeftAt: TimeInterval?

    var cards: [VoicePendingConfirm] { entries.map(\.confirm) }
    var first: VoicePendingConfirm? { entries.first?.confirm }

    mutating func add(_ confirm: VoicePendingConfirm, now: TimeInterval) {
        _ = dropExpired(now: now)
        // A newer answer to the same decision makes the older card wrong.
        remove(now: now) {
            $0.confirm.confirmId == confirm.confirmId
                || (confirm.decisionId != nil && confirm.kind == .decision && $0.confirm.kind == .decision
                    && $0.confirm.decisionId == confirm.decisionId)
        }
        entries.append(Entry(confirm: confirm, arrived: now))
    }

    /// The shown card, removed, if this answer is for it. `confirmId` is the card the user was looking at.
    mutating func take(confirmId: String?, approved: Bool, now: TimeInterval) -> Entry? {
        guard let entry = entries.first, confirmId == nil || confirmId == entry.confirm.confirmId else { return nil }
        if approved, let shownCardLeftAt, now - shownCardLeftAt < Self.settleDelay { return nil }
        entries.removeFirst()
        shownCardLeftAt = now
        return entry
    }

    /// An answer that did not reach the server: the card is shown again.
    mutating func putBack(_ entry: Entry, now: TimeInterval) {
        guard !entries.contains(where: { $0.confirm.confirmId == entry.confirm.confirmId }) else { return }
        entries.insert(entry, at: 0)
        shownCardLeftAt = now
    }

    /// True when a card was dropped.
    mutating func dropExpired(now: TimeInterval) -> Bool {
        remove(now: now) { now - $0.arrived >= Self.lifetime }
    }

    @discardableResult
    private mutating func remove(now: TimeInterval, where gone: (Entry) -> Bool) -> Bool {
        let shown = entries.first?.confirm.confirmId
        let count = entries.count
        entries.removeAll(where: gone)
        if let shown, entries.first?.confirm.confirmId != shown { shownCardLeftAt = now }
        return entries.count != count
    }
}
