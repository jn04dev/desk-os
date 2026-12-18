import DeskCore
import Observation
import SwiftUI

enum MacSidebarDestination: Hashable, Sendable {
    case space(String)
    case roadmap
}

@MainActor
@Observable
final class DeskMacRouter {
    var destination: MacSidebarDestination?
    var selectedArtifactId: String?
    var modalArtifact: ArtifactPreview?

    var showQuickJump: Bool = false
    var showSettings: Bool = false
    var showBookmarks: Bool = false
    var showCreateSpace: Bool = false
    var isAgendaRailExpanded: Bool = true
    var isAgendaNeedsYouExpanded: Bool = true
    /// The agenda rail's text filter. Kept here (not in the rail) so opening Needs You can clear it.
    var agendaFilter: String = ""

    var renamingSpace: Space?
    var rolloverConfirmSpace: Space?
    var closingSpace: Space?
    var forceCloseSpace: Space?

    // Persisted Linear Roadmap Lanes view state across destination switches
    var roadmapGoalsOnly: Bool = false
    var roadmapScope: LinearRoadmapScopeFilter = .myWork
    var roadmapStatus: LinearRoadmapStatusFilter = .active
    var roadmapExpandedProjectIds: Set<String> = []
    var roadmapExpandedMilestoneIds: Set<String> = []
    var roadmapExpandedParentIds: Set<String> = []

    /// Opens the rail on Needs You with no text filter, so the rows shown match the "Needs N" count.
    func revealAgendaNeedsYou() {
        if !isAgendaRailExpanded { isAgendaRailExpanded = true }
        if !isAgendaNeedsYouExpanded { isAgendaNeedsYouExpanded = true }
        if !agendaFilter.isEmpty { agendaFilter = "" }
    }

    /// Keeps `destination` synchronized with `store.currentSpace` on first load or when a Space closes.
    func syncSelectionFromStore(_ store: DeskStore) {
        if case .roadmap = destination { return }

        if case .space(let key) = destination,
           store.snapshot.spaces.contains(where: { $0.spaceKey == key })
        {
            return
        }

        if let current = store.currentSpace {
            destination = .space(current.spaceKey)
        }
    }

    func selectSpace(_ space: Space, store: DeskStore) {
        store.selectSpace(space)
        destination = .space(space.spaceKey)
    }

    func selectSpace(byKey spaceKey: String, store: DeskStore, tab: SpaceTab? = .feed) {
        let cleanKey = spaceKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else { return }
        let matched = store.selectSpace(byKey: cleanKey, tab: tab)
        if matched || store.snapshot.spaces.isEmpty {
            destination = .space(cleanKey)
        }
    }

    func selectSpaceByIndex(_ index: Int, store: DeskStore) {
        let spaces = store.sortedSpaces
        guard index >= 0 && index < spaces.count else { return }
        selectSpace(spaces[index], store: store)
    }

    func jumpToNextWaitingSpace(store: DeskStore) {
        if let target = store.jumpToNextWaitingSpace() {
            destination = .space(target.spaceKey)
        }
    }

    func openArtifact(_ artifact: ArtifactPreview, store: DeskStore) {
        selectedArtifactId = artifact.id
        if let space = store.snapshot.spaces.first(where: { $0.spaceKey == artifact.spaceKey }) {
            selectSpace(space, store: store)
        }
        store.selectedTab = .files
    }

    func toggleVoice(store: DeskStore) {
        guard store.isPaired else { return }
        if store.voice.isOpen {
            store.voice.hangUp()
        } else {
            guard let space = store.currentSpace else { return }
            if space.isPrivateLocal {
                store.showToast("Live Voice is disabled on private local Spaces.", isError: true)
                return
            }
            Task { await store.voice.start(space: space) }
        }
    }
}
