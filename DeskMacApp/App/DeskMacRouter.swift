import DeskCore
import Observation
import SwiftUI

enum MacSidebarDestination: Hashable, Sendable {
    case space(String)
    case roadmap
    case files
}

@MainActor
@Observable
final class DeskMacRouter {
    var destination: MacSidebarDestination?
    /// How often Roadmap or File Map was asked for, also while it was already the destination.
    private(set) var topLevelRequests = 0
    /// The Space artifact shown in a sheet over the workspace.
    var modalArtifact: ArtifactPreview?

    var showQuickJump: Bool = false
    var showSettings: Bool = false
    var showBookmarks: Bool = false
    var showCreateSpace: Bool = false
    let tour: TourState
    let setup: SetupWizardState
    /// Where the person was when the tour asked them to open File Map. Next goes back there.
    private var destinationBeforeFileMap: MacSidebarDestination?
    private(set) var sidebars = WorkspaceSidebars()
    var isAgendaNeedsYouExpanded: Bool = true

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

    init(onboarding: OnboardingStore = .forThisApp()) {
        tour = TourState(stops: TourContent.stops(for: .mac), store: onboarding)
        setup = SetupWizardState(store: onboarding, tour: tour)
    }

    /// The Spaces sidebar. Setting it is the user's choice, which an open file preview respects.
    var isSidebarExpanded: Bool {
        get { sidebars.isExpanded(.spaces) }
        set { sidebars.setExpanded(newValue, .spaces) }
    }

    /// The Agenda rail. Setting it is the user's choice, which an open file preview respects.
    var isAgendaRailExpanded: Bool {
        get { sidebars.isExpanded(.agenda) }
        set { sidebars.setExpanded(newValue, .agenda) }
    }

    /// Whether the split file preview is open. The workspace slides it by this and not by the store's request:
    /// it changes in the same update as the sidebars, so all of them start in the same frame.
    var isFilePreviewOpen: Bool { sidebars.isPreviewOpen }

    /// Hides the sidebars for a file preview, or brings back the ones the last preview hid.
    func filePreviewChanged(isOpen: Bool) {
        sidebars.filePreviewChanged(isOpen: isOpen, autoHides: AutoHideSidebarsSetting.isOn(in: .standard))
    }

    // MARK: - Guided tour

    /// "Show It" on the tour's card: brings the control back that the tour wants to show.
    func revealForTour(_ region: TourRegion, store: DeskStore) {
        switch region {
        case .spaces, .sidebarEdge, .newSpace, .appearance, .settings:
            isSidebarExpanded = true
        case .agenda, .feedSwitch, .voice:
            if region == .agenda { isAgendaRailExpanded = true }
            if region == .voice { store.selectedTab = .feed }
            destination = spaceDestination(store)
        case .stats, .roadmap, .fileMap:
            break // always in the top bar
        }
    }

    /// The File Map that was opened as a task closes again when the tour moves on. Nil: the tour is closed.
    func tourMoved(from old: TourStop.ID?, to new: TourStop.ID?, store: DeskStore) {
        if new == .fileMap {
            if destination == .files {
                // Already there, so there is nothing left to click.
                destinationBeforeFileMap = spaceDestination(store)
                tour.record(.openedFileMap)
            } else {
                destinationBeforeFileMap = destination
            }
        } else if old == .fileMap, new != nil, destination == .files, let before = destinationBeforeFileMap {
            destination = before
        }
    }

    private func spaceDestination(_ store: DeskStore) -> MacSidebarDestination? {
        (store.chrome.currentSpace ?? store.chrome.sortedSpaces.first).map { .space($0.spaceKey) }
    }

    /// Opens the rail on Needs You with no text filter, so the rows shown match the "Needs N" count.
    func revealAgendaNeedsYou() {
        if !isAgendaRailExpanded { isAgendaRailExpanded = true }
        if !isAgendaNeedsYouExpanded { isAgendaNeedsYouExpanded = true }
    }

    /// Keeps `destination` synchronized with `store.currentSpace` on first load or when a Space closes.
    func syncSelectionFromStore(_ store: DeskStore) {
        if destination == .roadmap || destination == .files { return }

        if case .space(let key) = destination,
           store.snapshot.spaces.contains(where: { $0.spaceKey == key })
        {
            return
        }

        if let current = store.currentSpace {
            destination = .space(current.spaceKey)
        }
    }

    /// Roadmap or File Map, from the top bar, the menu or Quick Jump.
    func openTopLevel(_ page: MacSidebarDestination) {
        destination = page
        topLevelRequests += 1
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

    /// Shows a Space artifact over the workspace, from the artifact strip of the Feed.
    func openArtifact(_ artifact: ArtifactPreview, store _: DeskStore) {
        modalArtifact = artifact
    }

    func toggleVoice(store: DeskStore) {
        guard store.isPaired else { return }
        if store.voice.isOpen {
            store.voice.hangUp()
        } else {
            guard let space = store.currentSpace else { return }
            if space.isVoiceSealed {
                let reason = VoiceEligibility.privateLocal
                store.showToast("\(reason.headline): \(reason.explanation)", isError: true)
                return
            }
            Task { await store.voice.start(space: space) }
        }
    }
}
