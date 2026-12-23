import Foundation

/// Permission prompts answered on this device whose cards are hidden before a snapshot confirms it.
/// `snapshot` itself keeps the prompt: only what the cards, counts and banners show is filtered.
struct AnsweredPrompts: Equatable, Sendable {
    /// Hiding a card moves the next one under the finger. A tap on a different prompt this soon is
    /// the second half of a double tap, not a choice.
    static let doubleTapInterval: Duration = .milliseconds(500)

    private var prompts: [PermissionPrompt] = []

    var isEmpty: Bool { prompts.isEmpty }

    /// Older servers reuse one id for every prompt in a pane, so the text has to match as well.
    func contains(_ prompt: PermissionPrompt) -> Bool {
        prompts.contains { $0.id == prompt.id && $0.promptText == prompt.promptText }
    }

    mutating func insert(_ prompt: PermissionPrompt) {
        prompts.append(prompt)
    }

    mutating func remove(_ prompt: PermissionPrompt) {
        prompts.removeAll { $0.id == prompt.id && $0.promptText == prompt.promptText }
    }

    /// The hidden prompts that `permissions` no longer lists.
    func gone(from permissions: [PermissionPrompt]) -> [PermissionPrompt] {
        prompts.filter { hidden in
            !permissions.contains { $0.id == hidden.id && $0.promptText == hidden.promptText }
        }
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
            security: snapshot.security
        )
    }
}
