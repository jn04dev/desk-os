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
        return await sendApproval(for: [item.id], failure: "Could not approve that command.") {
            try await self.api.approveDeferred(id: item.id, allowStale: action == .forceApprove)
        }
    }

    /// Approves the ticked commands together. Anything that needs its own approval is left out here, and
    /// refused by the server.
    @discardableResult
    func approveDeferredBatch(ids: [String]) async -> Bool {
        let allowed = Set(chrome.approvals.items.filter(\.isBulkSelectable).map(\.id))
        let ids = ids.filter(allowed.contains)
        guard !ids.isEmpty else { return false }
        return await sendApproval(for: ids, failure: "Could not approve those commands.") {
            try await self.api.approveDeferredBatch(ids: ids)
        }
    }

    /// Closes a command without running it.
    @discardableResult
    func dismissDeferred(_ item: DeferredApproval) async -> Bool {
        guard item.canDismiss else { return false }
        return await sendApproval(for: [item.id], failure: "Could not dismiss that command.") {
            try await self.api.dismissDeferred(id: item.id)
        }
    }

    private func sendApproval(
        for ids: [String],
        failure: String,
        _ send: () async throws -> ApprovalMutationResponse
    ) async -> Bool {
        // A second tap while the first is on its way sends nothing.
        guard approvalsInFlight.isDisjoint(with: ids) else { return false }
        approvalsInFlight.formUnion(ids)
        defer { approvalsInFlight.subtract(ids) }
        do {
            let response = try await send()
            if let item = response.item { applyApproval(item) }
            if !response.ok { showToast(response.error ?? failure, isError: true) }
            await refreshIfWebSocketDisconnected()
            return response.ok
        } catch {
            showToast(error.localizedDescription, isError: true)
            await refreshIfWebSocketDisconnected()
            return false
        }
    }
}
