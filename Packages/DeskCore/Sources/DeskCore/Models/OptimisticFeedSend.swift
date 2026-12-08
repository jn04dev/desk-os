import Foundation

/// Lifecycle phase of an optimistically displayed user prompt before the real transcript updates.
public enum OptimisticSendPhase: String, Sendable, Equatable, Hashable {
    /// `POST /api/prompt` is currently in flight.
    case sending
    /// `POST /api/prompt` confirmed delivery; waiting for the transcript feed or live working state to update.
    case delivered
}

/// Lightweight per-Space optimistic sent-message record shown immediately in the Feed on submit.
public struct OptimisticFeedSend: Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let spaceKey: String
    public let paneId: String
    public let text: String
    public let isLocal: Bool
    public let sentAt: Date
    public let baselineFeedIds: Set<String>
    public var phase: OptimisticSendPhase

    public init(
        id: String = UUID().uuidString,
        spaceKey: String,
        paneId: String,
        text: String,
        isLocal: Bool,
        sentAt: Date = Date(),
        baselineFeedIds: Set<String> = [],
        phase: OptimisticSendPhase = .sending
    ) {
        self.id = id
        self.spaceKey = spaceKey
        self.paneId = paneId
        self.text = text
        self.isLocal = isLocal
        self.sentAt = sentAt
        self.baselineFeedIds = baselineFeedIds
        self.phase = phase
    }
}

/// Pure, platform-agnostic reconciliation engine for matching optimistic sent prompts against real Space feeds.
public enum OptimisticFeedSendReconciler {
    /// Maximum time an optimistic bubble may linger without a matching feed update.
    public static let defaultTimeoutInterval: TimeInterval = 20.0

    /// Matches `desk-v2`'s `formatSentWrapper` envelope, e.g. `Owner (via Desk v2, 12:41): "Check tests"`.
    private static let deskEnvelopeRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"^\s*[^\n:]{1,64}\s*\(via\s+desk[^)]*\):\s*(.+)$"#,
        options: [.caseInsensitive, .dotMatchesLineSeparators]
    )

    /// Strips `desk-v2`'s `<User> (via Desk v2, HH:MM): "..."` wrapper when present.
    public static func unwrapDeskPromptEnvelope(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let regex = deskEnvelopeRegex else { return trimmed }

        let nsText = trimmed as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        guard let match = regex.firstMatch(in: trimmed, options: [], range: fullRange),
              match.numberOfRanges >= 2
        else {
            return trimmed
        }

        let bodyRange = match.range(at: 1)
        guard bodyRange.location != NSNotFound else { return trimmed }
        var body = nsText.substring(with: bodyRange).trimmingCharacters(in: .whitespacesAndNewlines)

        if body.count >= 2 {
            let startsStraight = body.hasPrefix("\"") && body.hasSuffix("\"")
            let startsCurly = body.hasPrefix("\u{201C}") && body.hasSuffix("\u{201D}")
            if startsStraight || startsCurly {
                body = String(body.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return body
    }

    /// Normalizes text for deterministic matching (unwraps Desk envelope, collapses whitespace, lowercases).
    public static func normalizedText(_ raw: String) -> String {
        let unwrapped = unwrapDeskPromptEnvelope(raw)
        return unwrapped
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .lowercased()
    }

    /// Returns true when a real `.user` feed item corresponds to the optimistically sent text.
    public static func matchesUserFeedText(sentText: String, feedText: String) -> Bool {
        let normSent = normalizedText(sentText)
        let normFeed = normalizedText(feedText)
        guard !normSent.isEmpty, !normFeed.isEmpty else { return false }

        if normFeed == normSent {
            return true
        }
        // Handle desk-v2 24,000-char feed truncation suffix cleanly.
        if normSent.count >= 24,
           normFeed.contains("[truncated at"),
           normFeed.hasPrefix(String(normSent.prefix(24)))
        {
            return true
        }
        return false
    }

    private static let fractionalISOStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let wholeSecondISOStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: false)

    /// Parses an ISO-8601 timestamp string emitted by `desk-v2` (with or without fractional seconds).
    public static func parseTimestamp(_ raw: String) -> (date: Date, hasFractionalSeconds: Bool)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let hasFractional = trimmed.contains(".")
        if hasFractional, let date = try? fractionalISOStyle.parse(trimmed) {
            return (date, true)
        }
        if let date = try? wholeSecondISOStyle.parse(trimmed) {
            return (date, false)
        }
        if let date = try? fractionalISOStyle.parse(trimmed) {
            return (date, hasFractional)
        }

        return nil
    }

    /// Returns true if an item timestamp is at or after `sentAt` (accounting for whole-second ISO truncation).
    public static func isTimestampAtOrAfterSend(_ itemTimestamp: String, sentAt: Date) -> Bool {
        guard let parsed = parseTimestamp(itemTimestamp) else { return false }
        if parsed.hasFractionalSeconds {
            return parsed.date >= sentAt
        }
        let flooredSentAt = Date(timeIntervalSince1970: floor(sentAt.timeIntervalSince1970))
        return parsed.date >= flooredSentAt
    }

    /// Reconciles a Space's pending optimistic sends against its current feed, returning only entries still pending.
    ///
    /// Pass 1 claims exact/normalized `.user` text matches 1-to-1 so rapid consecutive sends do not prematurely
    /// cancel one another. Pass 2 reconciles remaining entries on timeout, unconsumed newer `.user` items, or
    /// post-send `.assistant` replies once delivery has been confirmed.
    public static func reconcile(
        pending: [OptimisticFeedSend],
        against feed: [FeedItem],
        now: Date = Date(),
        timeoutInterval: TimeInterval = defaultTimeoutInterval
    ) -> [OptimisticFeedSend] {
        guard !pending.isEmpty else { return [] }

        var remaining = pending
        var consumedUserItemIds: Set<String> = []

        // Pass 1: 1-to-1 normalized text match against newly arrived `.user` items.
        var afterExactMatch: [OptimisticFeedSend] = []
        afterExactMatch.reserveCapacity(remaining.count)

        for send in remaining {
            if now.timeIntervalSince(send.sentAt) >= timeoutInterval {
                continue
            }
            if let matched = feed.first(where: { item in
                item.role == .user
                    && !send.baselineFeedIds.contains(item.id)
                    && !consumedUserItemIds.contains(item.id)
                    && matchesUserFeedText(sentText: send.text, feedText: item.text)
            }) {
                consumedUserItemIds.insert(matched.id)
                continue
            }
            afterExactMatch.append(send)
        }

        remaining = afterExactMatch
        guard !remaining.isEmpty else { return [] }

        // Pass 2: timestamped newer `.user` or post-send `.assistant` replies on the same pane once delivered.
        var stillPending: [OptimisticFeedSend] = []
        stillPending.reserveCapacity(remaining.count)

        for send in remaining {
            if send.phase == .delivered {
                if let matchedUser = feed.first(where: { item in
                    item.role == .user
                        && (item.paneId == nil || item.paneId == send.paneId)
                        && !send.baselineFeedIds.contains(item.id)
                        && !consumedUserItemIds.contains(item.id)
                        && isTimestampAtOrAfterSend(item.at, sentAt: send.sentAt)
                }) {
                    consumedUserItemIds.insert(matchedUser.id)
                    continue
                }

                let hasNewerAssistantReply = feed.contains { item in
                    item.role == .assistant
                        && (item.paneId == nil || item.paneId == send.paneId)
                        && !send.baselineFeedIds.contains(item.id)
                        && isTimestampAtOrAfterSend(item.at, sentAt: send.sentAt)
                }
                if hasNewerAssistantReply {
                    continue
                }
            }

            stillPending.append(send)
        }

        return stillPending
    }
}
