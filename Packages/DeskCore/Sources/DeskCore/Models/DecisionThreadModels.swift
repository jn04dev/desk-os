import Foundation

// MARK: - Threaded decision cards (JND-145)
//
// Around an open decision, Desk Server adds facts that it read itself from git and GitHub, a short thread
// with the agent, and one draft that all devices share. Nothing here answers the decision.

public struct DecisionFact: Codable, Sendable, Hashable, Identifiable {
    public enum Tone: String, Codable, Sendable, Hashable {
        case good, warn, bad, neutral

        public init(from decoder: Decoder) throws {
            self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .neutral
        }
    }

    /// Stable name of the fact, for example `ci`.
    public let key: String
    public let label: String
    public let value: String
    public let tone: Tone
    public var id: String { key }

    public init(key: String, label: String, value: String, tone: Tone = .neutral) {
        self.key = key
        self.label = label
        self.value = value
        self.tone = tone
    }
}

public struct DecisionMessage: Codable, Sendable, Hashable, Identifiable {
    public enum Author: String, Codable, Sendable, Hashable { case person, agent }

    public let id: String
    public let from: Author
    public let text: String
    public let at: String
    public let local: Bool

    public init(id: String, from: Author, text: String, at: String, local: Bool = true) {
        self.id = id
        self.from = from
        self.text = text
        self.at = at
        self.local = local
    }
}

public struct DecisionDraft: Codable, Sendable, Hashable {
    public let text: String
    /// Grows with every saved change, a cleared draft included.
    public let revision: Int
    /// The app that wrote it.
    public let clientId: String
    /// Written while the decision was private.
    public let local: Bool

    public init(text: String, revision: Int, clientId: String, local: Bool = true) {
        self.text = text
        self.revision = revision
        self.clientId = clientId
        self.local = local
    }
}

public struct DecisionThread: Codable, Sendable, Hashable, Identifiable {
    public let decisionId: String
    public let facts: [DecisionFact]
    /// Milliseconds since 1970, or nil while the facts have not been read.
    public let factsCheckedAt: Double?
    public let messages: [DecisionMessage]
    public let awaitingReply: Bool
    public let draft: DecisionDraft?
    public var id: String { decisionId }

    public init(
        decisionId: String,
        facts: [DecisionFact] = [],
        factsCheckedAt: Double? = nil,
        messages: [DecisionMessage] = [],
        awaitingReply: Bool = false,
        draft: DecisionDraft? = nil
    ) {
        self.decisionId = decisionId
        self.facts = facts
        self.factsCheckedAt = factsCheckedAt
        self.messages = messages
        self.awaitingReply = awaitingReply
        self.draft = draft
    }

    private enum CodingKeys: String, CodingKey {
        case decisionId, facts, factsCheckedAt, messages, awaitingReply, draft
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            decisionId: try c.decode(String.self, forKey: .decisionId),
            facts: try c.decodeIfPresent(LenientList<DecisionFact>.self, forKey: .facts)?.elements ?? [],
            factsCheckedAt: try c.decodeIfPresent(Double.self, forKey: .factsCheckedAt),
            messages: try c.decodeIfPresent(LenientList<DecisionMessage>.self, forKey: .messages)?.elements ?? [],
            awaitingReply: try c.decodeIfPresent(Bool.self, forKey: .awaitingReply) ?? false,
            draft: (try? c.decodeIfPresent(DecisionDraft.self, forKey: .draft)) ?? nil
        )
    }
}

/// `DeskSnapshot.decisionThreads`. Nil there means that the server has no threads.
public struct DecisionThreads: Codable, Sendable, Hashable {
    public let items: [DecisionThread]

    public init(_ items: [DecisionThread] = []) { self.items = items }

    public init(from decoder: Decoder) throws {
        items = try LenientList<DecisionThread>(from: decoder).elements
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(items)
    }

    public subscript(decisionId: String) -> DecisionThread? { items.first { $0.decisionId == decisionId } }

    /// What may be shown while private content is locked.
    public func redacted(publicDecisionIds: Set<String>) -> DecisionThreads {
        DecisionThreads(items.filter { publicDecisionIds.contains($0.decisionId) }.map { thread in
            DecisionThread(
                decisionId: thread.decisionId,
                facts: thread.facts,
                factsCheckedAt: thread.factsCheckedAt,
                // What was written while the decision was private stays hidden.
                messages: thread.messages.filter { !$0.local },
                awaitingReply: thread.awaitingReply,
                draft: thread.draft.flatMap { $0.local ? nil : $0 }
            )
        })
    }

    func replacing(_ thread: DecisionThread) -> DecisionThreads {
        guard let index = items.firstIndex(where: { $0.decisionId == thread.decisionId }) else { return self }
        // An answer that arrives after a newer snapshot must not bring an older draft back.
        if (thread.draft?.revision ?? 0) < (items[index].draft?.revision ?? 0) { return self }
        var next = items
        next[index] = thread
        return DecisionThreads(next)
    }
}

// MARK: - Since you looked

/// What a card showed when this device looked at it last.
public struct DecisionLook: Codable, Sendable, Equatable {
    public let facts: [String: String]
    /// The newest message at that moment.
    public let lastMessageId: String?

    public init(_ thread: DecisionThread) {
        facts = Dictionary(thread.facts.map { ($0.key, $0.value) }, uniquingKeysWith: { first, _ in first })
        lastMessageId = thread.messages.last?.id
    }
}

public struct DecisionChange: Sendable, Equatable, Identifiable {
    public let id: String
    public let text: String

    /// What is different now, for example `CI: 2 checks still running, now 14 checks passed`.
    public static func since(_ look: DecisionLook?, in thread: DecisionThread) -> [DecisionChange] {
        guard let look else { return [] }
        var changes = thread.facts.compactMap { fact -> DecisionChange? in
            guard let before = look.facts[fact.key], before != fact.value else { return nil }
            return DecisionChange(id: fact.key, text: "\(fact.label): \(before), now \(fact.value)")
        }
        // A message that is not in the list any more was replaced by newer ones, so all of them are new.
        let lastSeen = thread.messages.firstIndex { $0.id == look.lastMessageId }
        let fresh = thread.messages[(lastSeen.map { $0 + 1 } ?? 0)...].count { $0.from == .agent }
        if fresh > 0 {
            changes.append(DecisionChange(id: "messages", text: fresh == 1 ? "1 new answer from the agent" : "\(fresh) new answers from the agent"))
        }
        return changes
    }
}

/// The last look at each decision, on this device. Looks at private decisions stay in memory.
struct DecisionLookStore {
    static let defaultsKey = "desk.decisions.looks.v1"
    private static let maxLooks = 100

    private struct Saved: Codable {
        var order: [String] = []
        var looks: [String: DecisionLook] = [:]
    }

    private var saved: Saved
    private var privateLooks: [String: DecisionLook] = [:]

    init(defaults: UserDefaults) {
        saved = defaults.data(forKey: Self.defaultsKey).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
    }

    subscript(decisionId: String) -> DecisionLook? { privateLooks[decisionId] ?? saved.looks[decisionId] }

    mutating func record(_ look: DecisionLook, for decisionId: String, isPrivate: Bool, defaults: UserDefaults) {
        if isPrivate {
            privateLooks[decisionId] = look
            guard saved.looks.removeValue(forKey: decisionId) != nil else { return }
            saved.order.removeAll { $0 == decisionId }
        } else {
            privateLooks.removeValue(forKey: decisionId)
            guard saved.looks[decisionId] != look else { return }
            saved.order.removeAll { $0 == decisionId }
            saved.order.append(decisionId)
            saved.looks[decisionId] = look
            while saved.order.count > Self.maxLooks { saved.looks.removeValue(forKey: saved.order.removeFirst()) }
        }
        defaults.set(try? JSONEncoder().encode(saved), forKey: Self.defaultsKey)
    }

    mutating func scrubPrivate() { privateLooks = [:] }

    mutating func clearAll(defaults: UserDefaults) {
        saved = Saved()
        privateLooks = [:]
        defaults.removeObject(forKey: Self.defaultsKey)
    }
}

// MARK: - Requests

struct DecisionSteerRequest: Encodable, Sendable {
    let text: String
    let requestId: String
}

struct DecisionDraftRequest: Encodable, Sendable {
    let text: String
    let clientId: String
}

public struct DecisionThreadResponse: ServerAnswer, Equatable {
    public let ok: Bool
    public let thread: DecisionThread?
    /// The message may have arrived, but Desk could not confirm it.
    public let uncertain: Bool?
    public let error: String?

    var explainsRefusal: Bool { error != nil }
}
