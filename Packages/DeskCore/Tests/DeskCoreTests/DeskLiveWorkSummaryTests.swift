import Foundation
import Testing
@testable import DeskCore

@Suite("DeskLiveWorkSummary projection, privacy and chrome observation (JND-144)")
@MainActor
struct DeskLiveWorkSummaryTests {
    typealias F = DeskChromeStateTests

    // MARK: - Helpers

    private static let referenceNow = Date(timeIntervalSince1970: 1_800_000_000)

    private static func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    private static func makeSpace(
        _ key: String,
        label: String? = nil,
        number: Int = 1,
        isAthena: Bool = false,
        status: PaneStatus = .idle,
        summary: String = "",
        checklist: [ChecklistItem] = [],
        activeOffload: String? = nil,
        openDecisionCount: Int = 0,
        blockedCount: Int = 0,
        blockedSince: String? = nil,
        local: Bool = false,
        lastFinishedAt: String? = nil,
        lastLine: String? = nil,
        gitBranch: String? = nil,
        primaryPaneStatus: PaneStatus? = nil,
        feed: [FeedItem] = []
    ) -> Space {
        let paneStatus = primaryPaneStatus ?? status
        return Space(
            spaceKey: key,
            workspaceId: "w-\(key)",
            number: number,
            label: label ?? key.uppercased(),
            isAthena: isAthena,
            focused: false,
            status: status,
            summary: summary,
            checklist: checklist,
            checklistSource: .live,
            ctxPct: 35,
            activeOffload: activeOffload,
            paneCount: 1,
            tabCount: 1,
            openDecisionCount: openDecisionCount,
            blockedCount: blockedCount,
            local: local,
            primaryPaneId: "w-\(key):p1",
            panes: [
                Pane(
                    paneId: "w-\(key):p1",
                    workspaceId: "w-\(key)",
                    tabId: "t-\(key)",
                    title: "\(key) lead",
                    agent: .claude,
                    status: paneStatus,
                    role: .coordinator,
                    cwd: "/tmp/\(key)",
                    model: "opus-5.6",
                    effort: "high",
                    ctxPct: 35,
                    local: local,
                    updatedAt: 1_000
                ),
            ],
            feed: feed,
            artifacts: [],
            updatedAt: 1_000,
            lastFinishedAt: lastFinishedAt,
            blockedSince: blockedSince,
            lastLine: lastLine,
            gitBranch: gitBranch
        )
    }

    // MARK: - 1. Classification and ordering

    @Test("Classifies blocked, working, and offloading Spaces and orders blocked first with project Spaces before ATHENA")
    func activeClassificationAndOrdering() {
        let athenaWorking = Self.makeSpace(
            "athena",
            label: "ATHENA",
            number: 0,
            isAthena: true,
            status: .working,
            summary: "Coordinating release checks"
        )
        let workingBeta = Self.makeSpace(
            "beta",
            label: "Beta",
            number: 2,
            status: .working,
            summary: "Building live work view",
            gitBranch: "feat/beta"
        )
        let workingAlpha = Self.makeSpace(
            "alpha",
            label: "Alpha",
            number: 1,
            status: .working,
            summary: "Refactoring state"
        )
        let blockedByDecision = Self.makeSpace(
            "gamma",
            label: "Gamma",
            number: 3,
            status: .waiting,
            summary: "Awaiting pricing sign-off",
            openDecisionCount: 1
        )
        let blockedDirectly = Self.makeSpace(
            "delta",
            label: "Delta",
            number: 4,
            status: .blocked,
            summary: "Needs permission approval",
            blockedCount: 1
        )
        let offloadingSpace = Self.makeSpace(
            "epsilon",
            label: "Epsilon",
            number: 5,
            status: .idle,
            summary: "Running suite on mini",
            activeOffload: "office-mini-cg"
        )

        let result = DeskLiveWorkSummary.make(
            spaces: [athenaWorking, offloadingSpace, workingBeta, blockedDirectly, blockedByDecision, workingAlpha],
            canAccessLocalSpaces: true,
            now: Self.referenceNow
        )

        #expect(result.activeCount == 6)
        #expect(!result.isEmpty)
        #expect(result.inMotion.map(\.spaceKey) == ["gamma", "delta", "alpha", "beta", "athena", "epsilon"])
        #expect(result.inMotion.map(\.state) == [.blocked, .blocked, .working, .working, .working, .offloading])
        #expect(result.inMotion[3].gitBranch == "feat/beta")
        #expect(result.inMotion[5].activeOffload == "office-mini-cg")
        #expect(result.inMotion.allSatisfy { $0.finishedAt == nil })
    }

    // MARK: - 2. Activity summary extraction & cleaning

    @Test("Prefers meaningful in-progress checklist item, skips raw tool traces, and cleans markdown")
    func activitySummaryExtractionAndCleaning() {
        let withChecklist = Self.makeSpace(
            "s1",
            number: 1,
            status: .working,
            summary: "Fallback summary",
            checklist: [
                ChecklistItem(id: "c0", text: "Completed step", status: .done, source: .live),
                ChecklistItem(
                    id: "c1",
                    text: "Wire [DeskLiveWorkSummary](file:///Users/Jake/Code/desk-os/DeskLiveWorkSummary.swift) into **DeskChromeState** using `liveWork`",
                    status: .inProgress,
                    source: .live
                ),
            ],
            lastLine: "tail line"
        )

        let withRawToolTrace = Self.makeSpace(
            "s2",
            number: 2,
            status: .working,
            summary: "Implementing **LIVE WORK** sidebar cards",
            checklist: [
                ChecklistItem(id: "c1", text: "Running swift test --parallel", status: .inProgress, source: .live),
            ],
            lastLine: "Running bash..."
        )

        let fallbackToLastLine = Self.makeSpace(
            "s3",
            number: 3,
            status: .working,
            summary: "",
            checklist: [
                ChecklistItem(id: "c1", text: "read_file MacAgendaRail.swift", status: .inProgress, source: .live),
            ],
            lastLine: "Verified `AgendaSheetView` navigation\nwith clean dismiss"
        )

        let completelyEmpty = Self.makeSpace(
            "s4",
            number: 4,
            status: .working,
            summary: "",
            checklist: [],
            lastLine: nil
        )

        let onlyRawTrace = Self.makeSpace(
            "s5",
            number: 5,
            status: .working,
            summary: "",
            checklist: [
                ChecklistItem(id: "c1", text: "Running bash...", status: .inProgress, source: .live),
            ],
            lastLine: "Running swift test"
        )

        let result = DeskLiveWorkSummary.make(
            spaces: [withChecklist, withRawToolTrace, fallbackToLastLine, completelyEmpty, onlyRawTrace],
            canAccessLocalSpaces: true,
            now: Self.referenceNow
        )

        #expect(result.inMotion.count == 5)
        #expect(result.inMotion[0].activitySummary == "Wire DeskLiveWorkSummary into DeskChromeState using liveWork")
        #expect(result.inMotion[1].activitySummary == "Implementing LIVE WORK sidebar cards")
        #expect(result.inMotion[2].activitySummary == "Verified AgendaSheetView navigation with clean dismiss")
        #expect(result.inMotion[3].activitySummary == "Working...")
        #expect(result.inMotion[4].activitySummary == "Working...")
    }

    @Test("cleanSummary strips markdown links, markers, collapses whitespace and caps without cutting mid-word")
    func cleanSummaryFormattingAndTruncation() {
        let raw = "  ## Updated [MacAgendaRail.swift](file:///Users/Jake/01 JN VAULT/note.md) with **bold** and `__init__` code\n\t across multiple   lines  "
        let cleaned = DeskLiveWorkSummary.cleanSummary(raw)
        #expect(cleaned == "Updated MacAgendaRail.swift with bold and __init__ code across multiple lines")

        let longText = "Implemented the live work summary projection in DeskCore with strict observation isolation, markdown cleanup, privacy fail-closed filtering, and clean sidebar rows for macOS and iOS apps"
        let capped = DeskLiveWorkSummary.cleanSummary(longText, maxLength: 140)
        #expect(capped.count <= 140)
        #expect(capped.hasSuffix("..."))
        // Should end on a full word boundary (not cutting "filtering" or "sidebar" in half).
        let withoutEllipsis = String(capped.dropLast(3))
        #expect(longText.hasPrefix(withoutEllipsis))
        let nextIndex = longText.index(longText.startIndex, offsetBy: withoutEllipsis.count)
        let boundaryChar = longText[nextIndex]
        #expect(boundaryChar == " " || boundaryChar == ",")
    }

    // MARK: - 3. Finished today filtering, sorting, and cap

    @Test("finishedToday includes Spaces within 12h, excludes older and idle protected DESK/ATHENA, sorts newest-first and caps at 6")
    func finishedTodayFilteringSortingAndCap() {
        let now = Self.referenceNow
        var spaces: [Space] = []

        // 8 Spaces finished within 12 hours (10m..80m ago) -> should keep newest 6 only.
        for index in 1...8 {
            let finishedAt = now.addingTimeInterval(-Double(index * 600))
            spaces.append(
                Self.makeSpace(
                    "proj-\(index)",
                    label: "Project \(index)",
                    number: index,
                    status: .done,
                    summary: "Shipped milestone \(index)",
                    lastFinishedAt: Self.iso(finishedAt)
                )
            )
        }

        // Finished 13 hours ago -> excluded (> 12h).
        let stale = Self.makeSpace(
            "stale",
            label: "Stale",
            number: 20,
            status: .done,
            summary: "Finished yesterday",
            lastFinishedAt: Self.iso(now.addingTimeInterval(-(13 * 3_600)))
        )

        // Idle protected DESK server Space finished 5m ago -> excluded.
        let deskServer = Self.makeSpace(
            "desk",
            label: "DESK",
            number: 99,
            status: .idle,
            summary: "Server healthy",
            lastFinishedAt: Self.iso(now.addingTimeInterval(-300))
        )

        // Idle ATHENA finished 2m ago -> excluded (protected system Space).
        let athenaIdle = Self.makeSpace(
            "athena",
            label: "ATHENA",
            number: 0,
            isAthena: true,
            status: .idle,
            summary: "Answered question",
            lastFinishedAt: Self.iso(now.addingTimeInterval(-120))
        )

        // Unrelated idle Space with no lastFinishedAt -> excluded.
        let idleEmpty = Self.makeSpace("idle", number: 30, status: .idle, summary: "Idle")

        spaces.append(contentsOf: [stale, deskServer, athenaIdle, idleEmpty])

        let result = DeskLiveWorkSummary.make(
            spaces: spaces.reversed(),
            canAccessLocalSpaces: true,
            now: now
        )

        #expect(result.inMotion.isEmpty)
        #expect(result.finishedToday.count == 6)
        #expect(result.finishedToday.map(\.spaceKey) == ["proj-1", "proj-2", "proj-3", "proj-4", "proj-5", "proj-6"])
        #expect(result.finishedToday.allSatisfy { $0.state == .finishedToday })
        #expect(result.finishedToday.allSatisfy { $0.finishedAt != nil })
        let finishedKeys = Set(result.finishedToday.map(\.spaceKey))
        #expect(!finishedKeys.contains("stale"))
        #expect(!finishedKeys.contains("desk"))
        #expect(!finishedKeys.contains("athena"))
    }

    @Test("doneUnread Space appears in finishedToday even if lastFinishedAt is older than 12h")
    func doneUnreadAppearsInFinishedToday() {
        let now = Self.referenceNow
        let unread = Self.makeSpace(
            "unread",
            label: "Unread",
            number: 1,
            status: .done,
            summary: "Finished overnight batch",
            lastFinishedAt: Self.iso(now.addingTimeInterval(-(14 * 3_600)))
        )

        let result = DeskLiveWorkSummary.make(
            spaces: [unread],
            canAccessLocalSpaces: true,
            doneUnreadSpaceKeys: ["unread"],
            now: now
        )

        #expect(result.finishedToday.map(\.spaceKey) == ["unread"])
        #expect(result.finishedToday.first?.activitySummary == "Finished overnight batch")
    }

    // MARK: - 4. Privacy fail-closed

    @Test("Excludes private-local Spaces when locked and includes them when unlocked")
    func privacyFailClosed() {
        let now = Self.referenceNow
        let publicActive = Self.makeSpace(
            "public",
            number: 1,
            status: .working,
            summary: "Public build"
        )
        let privateActive = Self.makeSpace(
            "vault",
            number: 2,
            status: .working,
            summary: "Private tax prep",
            local: true
        )
        let privateFinished = Self.makeSpace(
            "health",
            number: 3,
            status: .done,
            summary: "Private health summary",
            local: false,
            lastFinishedAt: Self.iso(now.addingTimeInterval(-600))
        )

        let locked = DeskLiveWorkSummary.make(
            spaces: [publicActive, privateActive, privateFinished],
            privateSpaceKeys: ["vault", "health"],
            canAccessLocalSpaces: false,
            now: now
        )
        #expect(locked.inMotion.map(\.spaceKey) == ["public"])
        #expect(locked.finishedToday.isEmpty)

        let unlocked = DeskLiveWorkSummary.make(
            spaces: [publicActive, privateActive, privateFinished],
            privateSpaceKeys: ["vault", "health"],
            canAccessLocalSpaces: true,
            now: now
        )
        #expect(unlocked.inMotion.map(\.spaceKey) == ["public", "vault"])
        #expect(unlocked.finishedToday.map(\.spaceKey) == ["health"])
    }

    // MARK: - 5. Compact relative time helper

    @Test("compactRelativeTime formats seconds, minutes, hours, and days cleanly")
    func compactRelativeTimeFormatting() {
        let now = Self.referenceNow
        #expect(DeskLiveWorkSummary.compactRelativeTime(since: now.addingTimeInterval(-25), now: now) == "now")
        #expect(DeskLiveWorkSummary.compactRelativeTime(since: now.addingTimeInterval(-720), now: now) == "12m")
        #expect(DeskLiveWorkSummary.compactRelativeTime(since: now.addingTimeInterval(-7_200), now: now) == "2h")
        #expect(DeskLiveWorkSummary.compactRelativeTime(since: now.addingTimeInterval(-90_000), now: now) == "1d")
    }

    // MARK: - 6. DeskChromeState observation stability & updates

    @Test("DeskChromeState updates liveWork on work state/summary changes and stays stable on feed deltas")
    func chromeStateLiveWorkUpdatesAndObservationStability() {
        let store = F.makeStore()
        store.setPairedForTesting(true)

        let initial = F.snapshot(
            [
                F.space("athena", number: 0, isAthena: true, status: .idle, feed: F.feed("athena"), updatedAt: 1_000),
                F.space("alpha", number: 1, status: .working, feed: F.feed("alpha", tail: "line 0"), lastLine: "building", updatedAt: 1_000),
            ],
            generatedAt: 1_000
        )
        store.handleSnapshotEvent(.snapshot(initial))
        #expect(store.chrome.liveWork.activeCount == 1)
        #expect(store.chrome.liveWork.inMotion.map(\.spaceKey) == ["alpha"])
        #expect(store.chrome.liveWork.inMotion.first?.activitySummary == "Summary alpha")

        // Streamed feed delta leaves `chrome.liveWork` untouched (0 invalidations).
        let stableProbe = ObservationProbe()
        stableProbe.track("liveWork") { _ = store.chrome.liveWork }
        let streamed = F.snapshot(
            [
                F.space("athena", number: 0, isAthena: true, status: .idle, feed: F.feed("athena"), updatedAt: 1_100),
                F.space("alpha", number: 1, status: .working, feed: F.feed("alpha", tail: "line 1 streamed"), lastLine: "building", updatedAt: 1_100),
            ],
            generatedAt: 1_100
        )
        store.handleSnapshotEvent(.snapshot(streamed))
        #expect(stableProbe.count == 0, "feed deltas must not invalidate chrome.liveWork")

        // Changing Space from working -> done with recent lastFinishedAt moves it to finishedToday (1 invalidation).
        let changeProbe = ObservationProbe()
        changeProbe.track("liveWork") { _ = store.chrome.liveWork }
        let finishedNow = Self.iso(Date().addingTimeInterval(-120))
        let completed = F.snapshot(
            [
                F.space("athena", number: 0, isAthena: true, status: .idle, feed: F.feed("athena"), updatedAt: 1_200),
                F.space("alpha", number: 1, status: .done, feed: F.feed("alpha", tail: "done"), lastLine: "all green", lastFinishedAt: finishedNow, updatedAt: 1_200),
            ],
            generatedAt: 1_200
        )
        store.handleSnapshotEvent(.snapshot(completed))
        #expect(changeProbe.count == 1)
        #expect(store.chrome.liveWork.inMotion.isEmpty)
        #expect(store.chrome.liveWork.finishedToday.map(\.spaceKey) == ["alpha"])
        #expect(store.chrome.liveWork.finishedToday.first?.activitySummary == "Summary alpha")

        // Locking privacy drops private-local Spaces immediately.
        let withPrivate = F.snapshot(
            [
                F.space("alpha", number: 1, status: .working, feed: F.feed("alpha"), updatedAt: 1_300),
                F.space("vault", number: 2, status: .working, feed: F.feed("vault"), local: true, updatedAt: 1_300),
            ],
            generatedAt: 1_300
        )
        store.handleSnapshotEvent(.snapshot(withPrivate))
        #expect(store.chrome.liveWork.inMotion.map(\.spaceKey) == ["alpha", "vault"])

        store.setPairedForTesting(false)
        #expect(store.chrome.liveWork.inMotion.map(\.spaceKey) == ["alpha"])
    }
}
