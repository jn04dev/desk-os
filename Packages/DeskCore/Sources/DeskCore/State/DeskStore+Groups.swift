import Foundation

// MARK: - Space groups (JND-182)
//
// As with the inbox, every action is a request, and the server sends the new state to all devices.

public extension DeskStore {
    /// Whether the server knows groups at all.
    var hasSpaceGroups: Bool { chrome.inboxSections?.groups != nil }

    /// Makes a group and, with `space`, puts that Space into it.
    @discardableResult
    func createGroup(named name: String, with space: SpaceChromeSummary? = nil) async -> Bool {
        await changeGroups(
            "group-new",
            isPrivate: space?.isPrivateLocal ?? false,
            failure: "Could not create the group \(name)."
        ) { pairing in
            try await self.api.createSpaceGroup(name: name, spaceKey: space?.spaceKey, expectedPairingGeneration: pairing)
        }
    }

    @discardableResult
    func renameGroup(id: String, to name: String) async -> Bool {
        await changeGroup(id, failure: { "Could not rename the group \($0)." }) { pairing in
            try await self.api.renameSpaceGroup(id: id, name: name, expectedPairingGeneration: pairing)
        }
    }

    /// Ungroups its Spaces. They, their agents and their terminals stay as they are.
    @discardableResult
    func deleteGroup(id: String) async -> Bool {
        await changeGroup(id, failure: { "Could not delete the group \($0)." }) { pairing in
            try await self.api.deleteSpaceGroup(id: id, expectedPairingGeneration: pairing)
        }
    }

    /// One place up (-1) or down (1). False at the end of the list.
    @discardableResult
    func moveGroup(id: String, by step: Int) async -> Bool {
        let ids = groupIds
        guard step != 0, let from = ids.firstIndex(of: id), ids.indices.contains(from + step) else { return false }
        return await moveGroup(id: id, before: Self.groupAfterMove(of: id, onto: ids[from + step], in: ids))
    }

    /// Puts the Space into the group, or out of any with nil. From now on no agent moves it.
    @discardableResult
    func moveSpace(_ space: SpaceChromeSummary, toGroup groupId: String?) async -> Bool {
        await place(space, .group(groupId))
    }

    /// Takes back what the person chose, so that Desk and agents sort this Space again.
    @discardableResult
    func resetGroup(of space: SpaceChromeSummary) async -> Bool {
        await place(space, .auto)
    }

    // MARK: Drag and drop

    /// What dropping `item` on `target` would change, or nil when that is nothing.
    func railDropAction(for item: RailDragItem, on target: RailDropTarget) -> RailDropAction? {
        switch item {
        case .group(let id):
            let ids = groupIds
            guard case .group(let onto) = target, onto != id, ids.contains(id), ids.contains(onto) else { return nil }
            return .moveGroup(id: id, beforeId: Self.groupAfterMove(of: id, onto: onto, in: ids))
        case .space(let workspaceId):
            guard let space = chrome.sortedSpaces.first(where: { $0.workspaceId == workspaceId }) else { return nil }
            switch target {
            case .group(let id):
                guard groupIds.contains(id), space.groupId != id else { return nil }
                return .assign(spaceKey: space.spaceKey, groupId: id)
            case .needsYou, .working:
                // A grouped Space that waits for the person stands in Needs You already, so nothing would be seen to move.
                let isThere = target == .needsYou && chrome.inboxSections?.needsYou.contains(space.spaceKey) == true
                return space.groupId == nil || isThere ? nil : .assign(spaceKey: space.spaceKey, groupId: nil)
            }
        }
    }

    /// Carries out a drop. False when it changes nothing.
    @discardableResult
    func dropOnRail(_ item: RailDragItem, on target: RailDropTarget) -> Bool {
        switch railDropAction(for: item, on: target) {
        case .assign(let spaceKey, let groupId):
            guard let space = chrome.summary(for: spaceKey) else { return false }
            Task { await moveSpace(space, toGroup: groupId) }
            return true
        case .moveGroup(let id, let beforeId):
            Task { await moveGroup(id: id, before: beforeId) }
            return true
        case nil:
            return false
        }
    }
}

private extension DeskStore {
    var groupIds: [String] { chrome.inboxSections?.groups?.map(\.id) ?? [] }

    /// The group that stands behind `id` once `id` took the place of `target`, or nil at the end.
    static func groupAfterMove(of id: String, onto target: String, in ids: [String]) -> String? {
        guard let from = ids.firstIndex(of: id), let to = ids.firstIndex(of: target) else { return nil }
        let rest = ids.filter { $0 != id }
        return rest.indices.contains(to) && from != to ? rest[to] : nil
    }

    func moveGroup(id: String, before beforeId: String?) async -> Bool {
        await changeGroup(id, failure: { "Could not move the group \($0)." }) { pairing in
            try await self.api.moveSpaceGroup(id: id, beforeId: beforeId, expectedPairingGeneration: pairing)
        }
    }

    func place(_ space: SpaceChromeSummary, _ choice: AssignSpaceGroupRequest) async -> Bool {
        await changeGroups(space.spaceKey, isPrivate: space.isPrivateLocal, failure: "Could not move \(space.label).") { pairing in
            try await self.api.assignSpaceGroup(spaceKey: space.spaceKey, choice, expectedPairingGeneration: pairing)
        }
    }

    func changeGroup(
        _ id: String,
        failure: (_ name: String) -> String,
        _ send: (UInt64) async throws -> SpaceGroupsResponse
    ) async -> Bool {
        let groups = snapshot.spaceGroups
        guard let group = groups?.groups.first(where: { $0.id == id }) else { return false }
        // Its name must not show up in a message after a lock.
        let isPrivate = groups?.redacted(publicWorkspaceIds: snapshot.publicWorkspaceIds).groups.contains(group) != true
        return await changeGroups("group-\(id)", isPrivate: isPrivate, failure: failure(group.name), send)
    }

    func changeGroups(
        _ key: String,
        isPrivate: Bool,
        failure: String,
        _ send: (UInt64) async throws -> SpaceGroupsResponse
    ) async -> Bool {
        // A second tap while the first is on its way sends nothing.
        guard inboxInFlight.insert(key).inserted else { return false }
        defer { inboxInFlight.remove(key) }
        return await ask(isPrivate: isPrivate, failure: failure, send) != nil
    }
}
