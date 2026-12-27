import Foundation

// MARK: - Deferred approvals (JND-167)
//
// The app only passes a person's tap on. The server checks the command, the folder and the bulk rules
// again, and its answer is what the list then shows.

public extension DeskStore {
    /// Runs one command. A stale item is approved with `allowStale`, which only its own button can do.
    @discardableResult
    func approveDeferred(_ item: DeferredApproval) async -> Bool {
        guard let action = item.approveAction else { return false }
        return await sendApproval(for: [item], failure: "Could not approve that command.") { pairing in
            try await self.api.approveDeferred(
                id: item.id,
                reviewedStaleAt: action == .forceApprove ? item.updatedAt : nil,
                expectedPairingGeneration: pairing
            )
        }
    }

    /// Approves the ticked commands together. Anything that needs its own approval is left out here, and
    /// refused by the server.
    @discardableResult
    func approveDeferredBatch(ids: [String]) async -> Bool {
        let wanted = Set(ids).subtracting(approvalsInFlight)
        let items = chrome.approvals.items.filter { wanted.contains($0.id) && $0.isBulkSelectable }
        guard !items.isEmpty else { return false }
        return await sendApproval(for: items, failure: "Could not approve those commands.") { pairing in
            try await self.api.approveDeferredBatch(ids: items.map(\.id), expectedPairingGeneration: pairing)
        }
    }

    /// Closes a command without running it.
    @discardableResult
    func dismissDeferred(_ item: DeferredApproval) async -> Bool {
        guard item.canDismiss else { return false }
        return await sendApproval(for: [item], failure: "Could not dismiss that command.") { pairing in
            try await self.api.dismissDeferred(id: item.id, expectedPairingGeneration: pairing)
        }
    }

    /// Sends one answer for `items`. An answer belongs to the pairing and the privacy lock it was tapped
    /// under: when either changes on the way, it is not sent, or its result is neither stored nor shown.
    private func sendApproval(
        for items: [DeferredApproval],
        failure: String,
        _ send: (_ pairingGeneration: UInt64) async throws -> ApprovalMutationResponse
    ) async -> Bool {
        let ids = items.map(\.id)
        // A second tap while the first is on its way sends nothing.
        guard approvalsInFlight.isDisjoint(with: ids) else { return false }
        let publicSpaces = snapshot.publicWorkspaceIds
        let isPrivate = items.contains { $0.local || !publicSpaces.contains($0.spaceId) }
        if isPrivate && !canAccessLocalSpaces {
            showToast("Unlock private local Spaces first.", isError: true)
            return false
        }
        let storePairing = pairingGeneration
        let lock = localUnlockGeneration
        func isStillAllowed() -> Bool {
            storePairing == pairingGeneration && (!isPrivate || (lock == localUnlockGeneration && canAccessLocalSpaces))
        }
        approvalsInFlight.formUnion(ids)
        defer { approvalsInFlight.subtract(ids) }
        do {
            let authPairing = await auth.currentPairingGeneration()
            guard isStillAllowed() else { return false }
            let response = try await send(authPairing)
            guard isStillAllowed() else { return response.ok }
            if let item = response.item { applyApproval(item) }
            if response.ok, let accepted = response.accepted {
                changeApprovals { $0.markingApproved(items.filter { accepted.contains($0.id) }) }
            }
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
