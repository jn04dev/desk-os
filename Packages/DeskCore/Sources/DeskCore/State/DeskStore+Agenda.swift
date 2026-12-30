import Foundation

// MARK: - Agenda v2 edits (JND-215)
//
// Each edit shows at once and is taken back when the server refuses it. The server marks it as made by a
// person, so no agent overwrites it later.

public extension DeskStore {
    /// Adds an objective for today, or a sub-task under `parent`. An older server gets a review task.
    @discardableResult
    func addAgendaItem(title: String, under parent: AgendaItem? = nil) async -> Bool {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return false }
        guard let agenda = snapshot.agenda else {
            return parent == nil ? await createReviewTask(title: title) : false
        }
        // Sub-tasks go one level deep.
        if let parent, parent.isPending || !parent.isObjective { return false }
        let draft = AgendaItem(
            id: AgendaItem.pendingIDPrefix + UUID().uuidString,
            parentId: parent?.id,
            title: title,
            horizon: parent?.horizon ?? .today,
            local: parent?.local ?? false
        )
        return await editAgenda(
            .add(draft, knownIds: Set(agenda.items.map(\.id))),
            isPrivate: parent.map(isPrivate) ?? false,
            failure: "Could not add that to the Agenda."
        ) { pairing in
            try await self.api.createAgendaItem(title: title, parentId: parent?.id, expectedPairingGeneration: pairing)
        }
    }

    @discardableResult
    func updateAgendaItem(_ item: AgendaItem, _ patch: AgendaItemPatch) async -> Bool {
        var patch = patch
        patch.title = patch.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !item.isPending, !patch.isEmpty, patch.title?.isEmpty != true else { return false }
        return await editAgenda(
            .patch(id: item.id, patch), isPrivate: isPrivate(item), failure: "Could not change that item."
        ) { [patch] pairing in
            try await self.api.updateAgendaItem(id: item.id, patch, expectedPairingGeneration: pairing)
        }
    }

    /// Checks an item off, or opens it again.
    @discardableResult
    func toggleAgendaItem(_ item: AgendaItem) async -> Bool {
        await updateAgendaItem(item, AgendaItemPatch(status: item.isDone ? .open : .done))
    }

    /// Takes the item and its sub-tasks off the Agenda for good: no agent brings it back.
    @discardableResult
    func dismissAgendaItem(_ item: AgendaItem) async -> Bool {
        guard !item.isPending else { return false }
        return await editAgenda(
            .dismiss(id: item.id), isPrivate: isPrivate(item), failure: "Could not dismiss that item."
        ) { pairing in
            try await self.api.dismissAgendaItem(id: item.id, expectedPairingGeneration: pairing)
        }
    }

    /// The item with its details, which no snapshot carries. Nil when they cannot be had. Asked as private
    /// whatever the item says, so an answer from before a lock is dropped: the item can have become private.
    /// After a lock the answer follows the lock's own rule until the server's next snapshot.
    func loadAgendaDetails(of item: AgendaItem) async -> AgendaItem? {
        guard !item.isPending else { return nil }
        let answer = await ask(isPrivate: true, failure: nil) { pairing in
            try await self.api.fetchAgendaItem(id: item.id, expectedPairingGeneration: pairing)
        }
        guard var loaded = answer?.item, isSnapshotRedactedHere else { return answer?.item }
        guard !isPrivate(loaded) else { return nil }
        loaded.links.removeAll { $0.kind == .file }
        return loaded
    }

    /// Whether the item's content is private, which decides how a copy of it is handled. The same rule as
    /// `AgendaSummary.redacted`: private is what a lock hides.
    func isPrivate(_ item: AgendaItem) -> Bool {
        let publicWorkspaceIds = Set(chrome.sortedSpaces.lazy.filter { !$0.isPrivateLocal }.map(\.workspaceId))
        guard item.isPublic(in: publicWorkspaceIds) else { return true }
        guard let parentId = item.parentId else { return false }
        return chrome.agenda.agendaItem(id: parentId)?.isPublic(in: publicWorkspaceIds) != true
    }

    private func editAgenda(
        _ edit: PendingAgendaEdits.Edit,
        isPrivate: Bool,
        failure: String,
        _ send: (UInt64) async throws -> AgendaItemResponse
    ) async -> Bool {
        let token = beginAgendaEdit(edit)
        guard let answer = await ask(isPrivate: isPrivate, failure: failure, send) else {
            endAgendaEdit(token)
            return false
        }
        endAgendaEdit(token) { edit.settled(in: $0, with: answer.item) }
        return true
    }
}
