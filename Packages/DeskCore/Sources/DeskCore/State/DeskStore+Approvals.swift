import Foundation

// MARK: - Deferred approvals (JND-167)
//
// The app only passes a person's tap on, one command at a time. The server checks the command and the
// folder again, and its answer is what the list then shows.

public extension DeskStore {
    /// Runs one command. A stale item is approved with `allowStale`, which only its own button can do.
    @discardableResult
    func approveDeferred(_ item: DeferredApproval) async -> Bool {
        guard let action = item.approveAction else { return false }
        return await sendApproval(for: item, failure: "Could not approve that command.") { pairing in
            try await self.api.approveDeferred(
                id: item.id,
                reviewedStaleAt: action == .forceApprove ? item.updatedAt : nil,
                expectedPairingGeneration: pairing
            )
        }
    }

    /// Closes a command without running it.
    @discardableResult
    func dismissDeferred(_ item: DeferredApproval) async -> Bool {
        guard item.canDismiss else { return false }
        return await sendApproval(for: item, failure: "Could not dismiss that command.") { pairing in
            try await self.api.dismissDeferred(id: item.id, expectedPairingGeneration: pairing)
        }
    }

    /// Sends one answer for `item`. An answer belongs to the pairing and the privacy lock it was tapped
    /// under: when either changes on the way, it is not sent, or its result is neither stored nor shown.
    private func sendApproval(
        for item: DeferredApproval,
        failure: String,
        _ send: (_ pairingGeneration: UInt64) async throws -> ApprovalMutationResponse
    ) async -> Bool {
        // A second tap while the first is on its way sends nothing.
        guard !approvalsInFlight.contains(item.id) else { return false }
        let isPrivate = item.local || !snapshot.publicWorkspaceIds.contains(item.spaceId)
        if isPrivate && !canAccessLocalSpaces {
            showToast("Unlock private local Spaces first.", isError: true)
            return false
        }
        let storePairing = pairingGeneration
        let lock = localUnlockGeneration
        func isStillAllowed() -> Bool {
            storePairing == pairingGeneration && (!isPrivate || (lock == localUnlockGeneration && canAccessLocalSpaces))
        }
        approvalsInFlight.insert(item.id)
        defer { approvalsInFlight.remove(item.id) }
        do {
            let authPairing = await auth.currentPairingGeneration()
            guard isStillAllowed() else { return false }
            let response = try await send(authPairing)
            guard isStillAllowed() else { return response.ok }
            if let updated = response.item { applyApproval(updated) }
            if !response.ok { showToast(response.error ?? failure, isError: true) }
            await refreshIfWebSocketDisconnected()
            return response.ok
        } catch {
            guard isStillAllowed() else { return false }
            showToast(error.localizedDescription, isError: true)
            await refreshIfWebSocketDisconnected()
            return false
        }
    }
}
