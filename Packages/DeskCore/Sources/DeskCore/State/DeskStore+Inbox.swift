import Foundation

// MARK: - Space inbox, calendar and decision threads (JND-145)
//
// Every action here is a request to the server, which then sends the new state to all devices, this one
// included. So nothing is changed locally first, and a slow answer can never undo something newer.

public extension DeskStore {
    /// Whether the server knows pinned and settled Spaces at all.
    var hasSpaceInbox: Bool { chrome.inboxSections != nil }

    /// Takes the Space out of the inbox and writes it to the calendar. Its agent and terminal keep running.
    @discardableResult
    func settleSpace(_ space: SpaceChromeSummary, as outcome: SpaceOutcome) async -> Bool {
        await changeInbox(of: space, failure: "Could not settle \(space.label).") { pairing in
            try await self.api.settleSpace(key: space.spaceKey, outcome: outcome, expectedPairingGeneration: pairing)
        }
    }

    /// Brings a settled Space back into the inbox.
    @discardableResult
    func wakeSpace(_ space: SpaceChromeSummary) async -> Bool {
        await changeInbox(of: space, failure: "Could not bring \(space.label) back.") { pairing in
            try await self.api.wakeSpace(key: space.spaceKey, expectedPairingGeneration: pairing)
        }
    }

    @discardableResult
    func setPinned(_ space: SpaceChromeSummary, _ pinned: Bool) async -> Bool {
        await changeInbox(of: space, failure: "Could not \(pinned ? "pin" : "unpin") \(space.label).") { pairing in
            try await self.api.pinSpace(key: space.spaceKey, pinned: pinned, expectedPairingGeneration: pairing)
        }
    }

    private func changeInbox(
        of space: SpaceChromeSummary,
        failure: String,
        _ send: (UInt64) async throws -> SpaceInboxResponse
    ) async -> Bool {
        // A second tap while the first is on its way sends nothing.
        guard inboxInFlight.insert(space.spaceKey).inserted else { return false }
        defer { inboxInFlight.remove(space.spaceKey) }
        return await ask(isPrivate: space.isPrivateLocal, failure: failure, send) != nil
    }

    // MARK: Decisions

    /// Sends a message to the agent of an open decision. The decision stays open.
    func steerDecision(_ card: DecisionCard, text: String) async -> Bool {
        let requestId = UUID().uuidString
        let answer = await ask(isPrivate: isPrivateDecision(card), failure: "Could not send this message.") { pairing in
            try await self.api.steerDecision(id: card.id, text: text, requestId: requestId, expectedPairingGeneration: pairing)
        }
        if answer?.uncertain == true {
            showToast("Desk could not confirm that this arrived. Look at the Space before you send it again.", isError: true)
        }
        return answer != nil
    }

    /// The text field of a decision card. Its draft is shared with the person's other devices.
    func makeDecisionComposer(for card: DecisionCard) -> DecisionComposer {
        let composer = DecisionComposer(isPrivate: { [weak self] in self?.isPrivateDecision(card) ?? true }) { [weak self] text in
            guard let self, self.chrome.decisionThreads != nil else { return nil }
            let answer = await self.ask(isPrivate: self.isPrivateDecision(card), failure: nil) { pairing in
                try await self.api.saveDecisionDraft(
                    id: card.id,
                    text: text,
                    clientId: self.draftClientId,
                    expectedPairingGeneration: pairing
                )
            }
            return answer?.thread?.draft?.revision
        }
        registerPrivateContentHolder(composer)
        return composer
    }

    private func isPrivateDecision(_ card: DecisionCard) -> Bool {
        card.local || isPrivateDecision(card.id)
    }
}

extension DeskStore {
    /// Sends one request and returns its answer, or nil when it was refused, failed, or came too late: an
    /// answer belongs to the pairing and the privacy lock it was asked under. `failure` is shown when the
    /// server gives no reason. Nil keeps quiet, for something the person did not ask for.
    func ask<Answer: ServerAnswer>(
        isPrivate: Bool,
        failure: String?,
        _ send: (_ pairingGeneration: UInt64) async throws -> Answer
    ) async -> Answer? {
        func complain(_ text: String?) {
            if let failure { showToast(text ?? failure, isError: true) }
        }
        guard !isPrivate || canAccessLocalSpaces else {
            complain("Unlock private local Spaces first.")
            return nil
        }
        let storePairing = pairingGeneration
        let lock = localUnlockGeneration
        func isStillAllowed() -> Bool {
            storePairing == pairingGeneration && (!isPrivate || (lock == localUnlockGeneration && canAccessLocalSpaces))
        }
        do {
            let authPairing = await auth.currentPairingGeneration()
            guard isStillAllowed() else { return nil }
            let answer = try await send(authPairing)
            guard isStillAllowed() else { return nil }
            if !answer.ok { complain(answer.error) }
            if failure != nil { await refreshIfWebSocketDisconnected() }
            return answer.ok ? answer : nil
        } catch {
            if isStillAllowed() { complain(error.localizedDescription) }
            return nil
        }
    }
}
