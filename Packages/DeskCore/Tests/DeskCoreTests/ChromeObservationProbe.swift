import Foundation
import Observation
import os
@testable import DeskCore

/// Records which named readers were invalidated, using the same Observation tracking SwiftUI uses
/// for view bodies. One registration per reader; each fires at most once.
final class ObservationProbe: Sendable {
    private let fired = OSAllocatedUnfairLock(initialState: [String]())

    func track(_ name: String, _ read: () -> Void) {
        let fired = self.fired
        withObservationTracking {
            read()
        } onChange: {
            fired.withLock { $0.append(name) }
        }
    }

    var firedNames: [String] {
        fired.withLock { $0 }.sorted()
    }

    var count: Int {
        fired.withLock { $0.count }
    }
}

/// What each chrome body reads after JND-113 lane `store`, one reader per body (sidebar rows are one
/// reader per Space, as each row is its own view). Kept next to the views' real reads so the
/// "zero chrome invalidations" tests and the `chrome.invalidations.backgroundUpdate` benchmark
/// measure the shipped read pattern.
@MainActor
enum ChromeReaders {
    static func touchSummary(_ summary: SpaceChromeSummary) {
        _ = summary.workspaceId
        _ = summary.number
        _ = summary.label
        _ = summary.status
        _ = summary.isAthena
        _ = summary.isProtectedSystemSpace
        _ = summary.isPrivateLocal
        _ = summary.isVoiceSealed
        _ = summary.isActivelyWorking
        _ = summary.isBlocked
        _ = summary.openDecisionCount
        _ = summary.canRollOver
        _ = summary.rolloverCandidate
        _ = summary.lastLine
        _ = summary.gitBranch
        _ = summary.artifactCount
        _ = summary.panes
        _ = summary.primaryPaneId
        _ = summary.primaryPaneMetadata
        _ = summary.attention
    }

    static func readers(_ store: DeskStore) -> [(name: String, read: () -> Void)] {
        var list: [(name: String, read: () -> Void)] = [
            ("MacSidebarView", {
                _ = store.chrome.sortedSpaces.count
                _ = store.chrome.fleetRollup
                _ = store.isConnected
                _ = store.showSpacePreviewAndBranch
            }),
            ("MacOperationsTopHeaderBar", {
                _ = store.chrome.queue
                _ = store.chrome.nextWaitingSpace(excluding: store.selectedSpaceKey)
                _ = store.chrome.fleetHealthTone
                if let current = store.chrome.currentSpace {
                    _ = current.label
                    _ = current.status
                }
                _ = store.hasVisibleBookmarks
            }),
            ("MacSpaceTopBar", {
                if let current = store.chrome.currentSpace {
                    touchSummary(current)
                    _ = current.metadata(forPaneId: store.selectedPaneId)
                }
                _ = store.showSessionMetadataStrip
                _ = store.isRollingOver
            }),
            ("CrossSpaceBlockerBanner", {
                _ = store.chrome.crossSpaceBlockers
                _ = store.selectedSpaceKey
            }),
            ("DeskMacCommands", {
                _ = store.isPaired
                _ = store.chrome.waitingSpaces.isEmpty
                for summary in store.chrome.sortedSpaces.prefix(9) {
                    _ = summary.label
                }
                _ = store.chrome.currentSpace?.isPrivateLocal
            }),
            ("VoiceBar", {
                if let current = store.chrome.currentSpace {
                    _ = current.spaceKey
                    _ = current.isPrivateLocal
                    _ = current.label
                }
            }),
            ("MainWorkspaceView", {
                _ = store.chrome.queue
                _ = store.chrome.waitingSpaces
                _ = store.chrome.crossSpaceBlockers.isEmpty
                if let current = store.chrome.currentSpace {
                    touchSummary(current)
                    _ = current.metadata(forPaneId: store.selectedPaneId)
                }
            }),
            ("NavigationShelfView", {
                _ = store.chrome.queue
                _ = store.chrome.fleetRollup
                _ = store.chrome.fleetHealthTone
                _ = store.chrome.nextWaitingSpace(excluding: store.selectedSpaceKey)
                _ = store.chrome.sortedSpaces.count
                _ = store.chrome.currentSpace?.spaceKey
            }),
            ("MacAgendaRail", { AgendaRailIsolationTests.railBodyRead(store) }),
        ]
        for summary in store.chrome.sortedSpaces {
            list.append(("SidebarRow.\(summary.spaceKey)", { touchSummary(summary) }))
        }
        return list
    }

    /// The same bodies as they read the store before this change (through `snapshot`).
    static func legacyReaders(_ store: DeskStore) -> [(name: String, read: () -> Void)] {
        var list: [(name: String, read: () -> Void)] = [
            ("MacSidebarView", { _ = store.fleetRollup; _ = store.sortedSpaces }),
            ("MacOperationsTopHeaderBar", {
                _ = store.unifiedQueueBadgeCount
                _ = store.visiblePermissions
                _ = store.waitingSpaces
                _ = FleetDashboardFormatter.healthStrip(snapshot: store.snapshot).overallTone
                _ = store.currentSpace
            }),
            ("MacSpaceTopBar", { _ = store.currentSpace; _ = store.currentPane }),
            ("CrossSpaceBlockerBanner", { _ = store.crossSpaceBlockers }),
            ("DeskMacCommands", { _ = store.waitingSpaces; _ = store.sortedSpaces; _ = store.currentSpace }),
            ("VoiceBar", { _ = store.currentSpace }),
            ("MainWorkspaceView", { _ = store.openDecisions; _ = store.snapshot.spaces; _ = store.currentSpace }),
            ("NavigationShelfView", { _ = store.openDecisions; _ = store.sortedSpaces; _ = store.fleetRollup }),
            ("MacAgendaRail", { AgendaRailIsolationTests.legacyRailBodyRead(store) }),
        ]
        for space in store.sortedSpaces {
            list.append(("SidebarRow.\(space.spaceKey)", { _ = store.attentionKind(for: space); _ = store.sortedSpaces }))
        }
        return list
    }

    /// Registers every reader on `probe`.
    static func trackAll(_ readers: [(name: String, read: () -> Void)], on probe: ObservationProbe) {
        for reader in readers {
            probe.track(reader.name, reader.read)
        }
    }
}
