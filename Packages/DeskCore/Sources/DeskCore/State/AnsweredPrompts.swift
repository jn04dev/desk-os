import Foundation

/// What tells one permission prompt from every other. Older servers reuse one id for every prompt in a
/// pane, so the text has to match as well. `detectedAt` is no part of it: the server moves it whenever
/// anything about the pane changes while the same prompt is still waiting.
struct PromptKey: Hashable, Sendable {
    let id: String
    let paneId: String
    let promptText: String
}

extension PermissionPrompt {
    var promptKey: PromptKey { PromptKey(id: id, paneId: paneId, promptText: promptText) }
}

/// One answer on its way to the server. Its outcome counts only while the pairing and the private access it
/// was given under still stand, and never for a later answer to the same prompt.
struct AnswerAttempt: Equatable, Sendable {
    let key: PromptKey
    let number: UInt64
    let pairingGeneration: UInt64
    let localAccessEpoch: UInt64
}

/// Permission prompts answered on this device whose cards are hidden before a snapshot confirms it.
/// `snapshot` itself keeps the prompt: only what the cards, counts and banners show is filtered.
struct AnsweredPrompts: Equatable, Sendable {
    /// Hiding a card moves the next one under the finger. A tap on a different prompt this soon is
    /// the second half of a double tap, not a choice.
    static let doubleTapInterval: Duration = .milliseconds(500)

    /// The attempt that hides each prompt.
    private var attempts: [PromptKey: AnswerAttempt] = [:]

    var isEmpty: Bool { attempts.isEmpty }
    var count: Int { attempts.count }

    func contains(_ prompt: PermissionPrompt) -> Bool {
        !isEmpty && attempts[prompt.promptKey] != nil
    }

    func isHidden(by attempt: AnswerAttempt) -> Bool {
        attempts[attempt.key] == attempt
    }

    /// Returns whether the prompt was still shown.
    mutating func hide(_ attempt: AnswerAttempt) -> Bool {
        attempts.updateValue(attempt, forKey: attempt.key) == nil
    }

    mutating func remove(_ key: PromptKey) {
        attempts[key] = nil
    }

    /// The hidden prompts that `permissions` no longer lists.
    func gone(from permissions: [PermissionPrompt]) -> [PromptKey] {
        let listed = Set(permissions.map(\.promptKey))
        return attempts.keys.filter { !listed.contains($0) }
    }

    /// `snapshot` as the cards should see it.
    func hiding(from snapshot: DeskSnapshot) -> DeskSnapshot {
        guard !isEmpty else { return snapshot }
        return DeskSnapshot(
            schemaVersion: snapshot.schemaVersion,
            generatedAt: snapshot.generatedAt,
            port: snapshot.port,
            portKind: snapshot.portKind,
            herdrOnline: snapshot.herdrOnline,
            herdrError: snapshot.herdrError,
            spaces: snapshot.spaces,
            decisions: snapshot.decisions,
            permissions: snapshot.permissions.filter { !contains($0) },
            rolloverCandidates: snapshot.rolloverCandidates,
            voice: snapshot.voice,
            telemetry: snapshot.telemetry,
            reviewQueue: snapshot.reviewQueue,
            agenda: snapshot.agenda,
            approvals: snapshot.approvals,
            inbox: snapshot.inbox,
            spaceGroups: snapshot.spaceGroups,
            decisionThreads: snapshot.decisionThreads,
            security: snapshot.security,
            attendance: snapshot.attendance
        )
    }
}
