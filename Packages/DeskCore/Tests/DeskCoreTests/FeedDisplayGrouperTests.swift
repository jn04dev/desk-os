import Foundation
import Testing
@testable import DeskCore

@Suite("FeedDisplayGrouper")
struct FeedDisplayGrouperTests {
    private func makeItem(
        id: String,
        role: FeedRole,
        text: String,
        local: Bool = false
    ) -> FeedItem {
        FeedItem(id: id, paneId: "w1:p1", role: role, text: text, at: "2026-11-28T17:40:00Z", local: local)
    }

    @Test("Returns empty array for empty feed")
    func emptyFeedReturnsEmpty() {
        #expect(FeedDisplayGrouper.group([]).isEmpty)
    }

    @Test("Groups consecutive activity items while preserving chronological order around messages")
    func groupsConsecutiveActivityItemsInOrder() {
        let items = [
            makeItem(id: "u1", role: .user, text: "Check git status and run tests"),
            makeItem(id: "a1", role: .activity, text: "Run git status"),
            makeItem(id: "a2", role: .activity, text: "Read DeskStore.swift"),
            makeItem(id: "a3", role: .activity, text: "Run swift test"),
            makeItem(id: "m1", role: .assistant, text: "All 40 tests passed."),
            makeItem(id: "a4", role: .activity, text: "Update HANDOVER.md"),
            makeItem(id: "s1", role: .system, text: "Snapshot refreshed"),
        ]

        let grouped = FeedDisplayGrouper.group(items)
        #expect(grouped.count == 5)

        if case .message(let first) = grouped[0] {
            #expect(first.id == "u1")
        } else {
            Issue.record("Expected user message at index 0")
        }

        if case .activityGroup(let run1) = grouped[1] {
            #expect(run1.id == "act:a1")
            #expect(run1.count == 3)
            #expect(run1.items.map(\.id) == ["a1", "a2", "a3"])
            #expect(run1.summaryText == "Run swift test")
            #expect(run1.isExpandable)
            #expect(!run1.isLocal)
        } else {
            Issue.record("Expected activityGroup at index 1")
        }

        if case .message(let reply) = grouped[2] {
            #expect(reply.id == "m1")
        } else {
            Issue.record("Expected assistant message at index 2")
        }

        if case .activityGroup(let run2) = grouped[3] {
            #expect(run2.id == "act:a4")
            #expect(run2.count == 1)
            #expect(run2.summaryText == "Update HANDOVER.md")
            #expect(!run2.isExpandable)
        } else {
            Issue.record("Expected single-item activityGroup at index 3")
        }

        if case .message(let sys) = grouped[4] {
            #expect(sys.id == "s1")
        } else {
            Issue.record("Expected system message at index 4")
        }
    }

    @Test("Never merges local:true activity items with local:false activity items")
    func preservesStrictLocalPrivacyBoundaryAcrossActivityRuns() {
        let items = [
            makeItem(id: "a1", role: .activity, text: "Public step 1", local: false),
            makeItem(id: "a2", role: .activity, text: "Public step 2", local: false),
            makeItem(id: "a3", role: .activity, text: "Private local step 1", local: true),
            makeItem(id: "a4", role: .activity, text: "Private local step 2", local: true),
            makeItem(id: "a5", role: .activity, text: "Public step 3", local: false),
        ]

        let grouped = FeedDisplayGrouper.group(items)
        #expect(grouped.count == 3)

        if case .activityGroup(let g1) = grouped[0],
           case .activityGroup(let g2) = grouped[1],
           case .activityGroup(let g3) = grouped[2]
        {
            #expect(!g1.isLocal && g1.items.map(\.id) == ["a1", "a2"])
            #expect(g2.isLocal && g2.items.map(\.id) == ["a3", "a4"])
            #expect(!g3.isLocal && g3.items.map(\.id) == ["a5"])
        } else {
            Issue.record("Expected three privacy-separated activity groups")
        }
    }

    @Test("Keeps group identity stable when new activity steps stream onto the same run")
    func groupIdentityRemainsStableAsRunGrows() {
        let initial = FeedDisplayGrouper.group([
            makeItem(id: "a1", role: .activity, text: "Step 1"),
        ])
        let grown = FeedDisplayGrouper.group([
            makeItem(id: "a1", role: .activity, text: "Step 1"),
            makeItem(id: "a2", role: .activity, text: "Step 2"),
            makeItem(id: "a3", role: .activity, text: "Step 3"),
        ])

        #expect(initial.count == 1)
        #expect(grown.count == 1)
        #expect(initial[0].id == grown[0].id)
        #expect(grown[0].id == "act:a1")
    }

    @Test("Normalizes multi-line or blank activity summaries cleanly and marks long single steps expandable")
    func summarizesMultilineAndBlankActivityText() throws {
        #expect(FeedActivityGroup(items: []) == nil)

        let multiline = makeItem(id: "a1", role: .activity, text: "\n   Read   DeskStore.swift  \nLine 2 details")
        let blank = makeItem(id: "a2", role: .activity, text: "   \n  \t ")

        let g1 = try #require(FeedActivityGroup(items: [multiline]))
        #expect(g1.summaryText == "Read DeskStore.swift")
        #expect(g1.isExpandable)

        let g2 = try #require(FeedActivityGroup(items: [blank]))
        #expect(g2.summaryText == "Working...")
        #expect(!g2.isExpandable)
    }

    @Test("activeWorkingPhaseText derives latest activity step, falls back to checklist, then Thinking...")
    func activeWorkingPhaseTextDerivation() {
        let baseSpace = Space(
            spaceKey: "desk-ios",
            workspaceId: "w-desk",
            number: 1,
            label: "DESK IOS",
            isAthena: false,
            focused: true,
            status: .working,
            summary: "",
            checklist: [
                ChecklistItem(id: "c1", text: "Build Universal macOS release", status: .inProgress, source: .live),
            ],
            checklistSource: .live,
            ctxPct: 30,
            activeOffload: nil,
            paneCount: 1,
            tabCount: 1,
            openDecisionCount: 0,
            blockedCount: 0,
            local: false,
            primaryPaneId: "w1:p1",
            panes: [
                Pane(paneId: "w1:p1", workspaceId: "w-desk", tabId: "t1", title: "Lead", agent: .agy, status: .working, local: false)
            ],
            feed: [],
            artifacts: [],
            updatedAt: 0
        )

        #expect(baseSpace.isActivelyWorking)

        // 1) Latest visible item is `.activity` -> uses its clean summary
        let withActivity = [
            makeItem(id: "u1", role: .user, text: "Ship 1.0.7"),
            makeItem(id: "a1", role: .activity, text: "Run swift test on build-node-b"),
        ]
        #expect(
            FeedDisplayGrouper.activeWorkingPhaseText(space: baseSpace, visibleItems: withActivity)
                == "Working • Run swift test on build-node-b"
        )

        // 2) Latest visible item is user message -> falls back to in-progress checklist step
        let onlyUser = [makeItem(id: "u1", role: .user, text: "Ship 1.0.7")]
        #expect(
            FeedDisplayGrouper.activeWorkingPhaseText(space: baseSpace, visibleItems: onlyUser)
                == "Working • Build Universal macOS release"
        )

        // 3) No activity or in-progress checklist -> crisp "Thinking..."
        let bareSpace = Space(
            spaceKey: "athena",
            workspaceId: "w-athena",
            number: 0,
            label: "ATHENA",
            isAthena: true,
            focused: false,
            status: .working,
            summary: "",
            checklist: [],
            checklistSource: .live,
            ctxPct: 12,
            activeOffload: nil,
            paneCount: 1,
            tabCount: 1,
            openDecisionCount: 0,
            blockedCount: 0,
            local: false,
            primaryPaneId: "w0:p1",
            panes: [],
            feed: [],
            artifacts: [],
            updatedAt: 0
        )
        #expect(FeedDisplayGrouper.activeWorkingPhaseText(space: bareSpace, visibleItems: []) == "Thinking...")
    }

    @Test("visibleItems preserves up to 150 items while enforcing the local privacy boundary")
    func visibleItemsPreserves150ItemWindowAndPrivacyBoundary() {
        #expect(FeedDisplayGrouper.maxVisibleFeedItems == 150)

        let items = (1...180).map { idx in
            makeItem(
                id: "m-\(idx)",
                role: idx % 2 == 0 ? .assistant : .user,
                text: "Message \(idx)",
                local: idx % 10 == 0
            )
        }

        // Unlocked: keeps latest 150 items (31...180)
        let unlocked = FeedDisplayGrouper.visibleItems(
            from: items,
            isSpaceLocked: false,
            canAccessLocalSpaces: true
        )
        #expect(unlocked.count == 150)
        #expect(unlocked.first?.id == "m-31")
        #expect(unlocked.last?.id == "m-180")

        // Non-local-unlocked: filters out local:true items first, then keeps up to 150 non-local items
        let publicOnly = FeedDisplayGrouper.visibleItems(
            from: items,
            isSpaceLocked: false,
            canAccessLocalSpaces: false
        )
        #expect(publicOnly.count == 150)
        #expect(publicOnly.allSatisfy { !$0.local })
        #expect(publicOnly.last?.id == "m-179")

        // Locked Space: returns empty
        let locked = FeedDisplayGrouper.visibleItems(
            from: items,
            isSpaceLocked: true,
            canAccessLocalSpaces: false
        )
        #expect(locked.isEmpty)
    }
}
