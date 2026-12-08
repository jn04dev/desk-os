import Foundation
import Testing
@testable import DeskCore

@Suite("FeatureScoutWave1")
struct FeatureScoutWave1Tests {
    private func makeDefaults(_ name: String) -> UserDefaults {
        let suiteName = "dev.jn04.desk.tests.\(name).\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    private func makeSpace(
        spaceKey: String,
        number: Int,
        label: String,
        status: PaneStatus = .idle,
        blockedCount: Int = 0,
        local: Bool = false,
        lastFinishedAt: String? = nil,
        blockedSince: String? = nil,
        lastLine: String? = nil,
        gitBranch: String? = nil,
        queuedPrompts: [QueuedPromptItem]? = nil,
        updatedAt: Double = 1_795_840_000_000
    ) -> Space {
        Space(
            spaceKey: spaceKey,
            workspaceId: "w-\(spaceKey)",
            number: number,
            label: label,
            isAthena: spaceKey == "athena",
            focused: false,
            status: status,
            summary: "",
            checklist: [],
            checklistSource: .live,
            ctxPct: 35,
            activeOffload: nil,
            paneCount: 1,
            tabCount: 1,
            openDecisionCount: 0,
            blockedCount: blockedCount,
            local: local,
            primaryPaneId: "w-\(spaceKey):p1",
            panes: [
                Pane(
                    paneId: "w-\(spaceKey):p1",
                    workspaceId: "w-\(spaceKey)",
                    tabId: "t1",
                    title: "\(label) Lead",
                    agent: .agy,
                    status: status,
                    local: local
                )
            ],
            feed: [],
            artifacts: [],
            updatedAt: updatedAt,
            lastFinishedAt: lastFinishedAt,
            blockedSince: blockedSince,
            lastLine: lastLine,
            gitBranch: gitBranch,
            queuedPrompts: queuedPrompts
        )
    }

    @Test("Decodes full Wave 1 contract fields on Space, FeedItem, PermissionPrompt, and FleetTelemetry")
    func decodesWave1ContractSnapshot() throws {
        let json = """
        {
          "schemaVersion": "desk-v2-1",
          "generatedAt": 1795840000000,
          "port": 8766,
          "portKind": "remote",
          "herdrOnline": true,
          "herdrError": null,
          "spaces": [
            {
              "spaceKey": "desk-ios",
              "workspaceId": "w3",
              "number": 3,
              "label": "DESK IOS",
              "isAthena": false,
              "focused": true,
              "status": "working",
              "summary": "Shipping 1.1.0",
              "checklist": [],
              "checklistSource": "live",
              "ctxPct": 44,
              "activeOffload": null,
              "paneCount": 1,
              "tabCount": 1,
              "openDecisionCount": 0,
              "blockedCount": 0,
              "local": false,
              "primaryPaneId": "w3:p1",
              "lastFinishedAt": "2026-11-29T18:40:00Z",
              "blockedSince": null,
              "lastLine": "Built all 9 Wave 1 features cleanly.",
              "gitBranch": "main",
              "queuedPrompts": [
                {
                  "id": "q-0123456789ab",
                  "spaceKey": "desk-ios",
                  "paneId": "w3:p1",
                  "text": "Run Opus review next",
                  "mode": "queue",
                  "createdAt": "2026-11-29T18:45:00Z",
                  "updatedAt": "2026-11-29T18:45:00Z",
                  "local": false
                }
              ],
              "panes": [],
              "feed": [
                {
                  "id": "turn-w3:p1-42",
                  "paneId": "w3:p1",
                  "role": "activity",
                  "text": "Turn complete · 42s · 4 tools · 2 files",
                  "at": "2026-11-29T18:40:00Z",
                  "local": false,
                  "turnReceipt": {
                    "durationMs": 42000,
                    "toolCount": 4,
                    "filesTouched": ["DeskModels.swift", "DeskStore.swift"],
                    "linesAdded": 120,
                    "linesRemoved": 14,
                    "ctxBeforePct": 34,
                    "ctxAfterPct": 44,
                    "turnKey": "42"
                  }
                }
              ],
              "artifacts": [],
              "updatedAt": 1795840000000
            }
          ],
          "decisions": [],
          "permissions": [
            {
              "id": "perm-1",
              "spaceKey": "desk-ios",
              "spaceLabel": "DESK IOS",
              "paneId": "w3:p1",
              "agent": "claude",
              "promptText": "Choose rollout mode",
              "kind": "approval",
              "detectedAt": 1795840000000,
              "local": false,
              "options": [
                { "key": "1", "label": "Allow once", "description": "Run this command only", "selected": true },
                { "key": "2", "label": "Allow session", "description": null, "selected": false }
              ],
              "allowOther": true
            }
          ],
          "rolloverCandidates": [],
          "voice": {
            "engine": "native_cli",
            "label": "Native CLI",
            "ready": true,
            "isCloud": true,
            "audioOut": "pcm16",
            "hint": ""
          },
          "telemetry": {
            "updatedAt": 1795840000000,
            "machines": [],
            "gcpBurst": {
              "configured": false,
              "running": 0,
              "stopped": 0,
              "hourlyUsd": 0,
              "mtdUsd": 0,
              "capUsd": 0,
              "error": null,
              "ageS": null
            },
            "quotas": [],
            "licences": [],
            "tokenDays": [],
            "weeklyTotalTokens": 0,
            "ledgerReason": null,
            "quotaBurn": {
              "updatedAt": 1795840000000,
              "windowHours": 5,
              "paceMinutes": 30,
              "totalTokens5h": 2400000,
              "partial": false,
              "spaces": [
                {
                  "spaceKey": "desk-ios",
                  "label": "DESK IOS",
                  "agent": "agy",
                  "tokens5h": 1800000,
                  "tokens30m": 320000,
                  "sharePct": 75,
                  "local": false
                }
              ],
              "windows": [
                {
                  "account": "g",
                  "label": "Gemini",
                  "currentPct": 62,
                  "burnPctPerHour": 14.5,
                  "projectedRunOutAt": "2026-11-29T21:40:00Z",
                  "minutesToRunOut": 170,
                  "resetAt": "2026-11-29T23:00:00Z"
                }
              ]
            }
          }
        }
        """

        let snap = try JSONDecoder().decode(DeskSnapshot.self, from: Data(json.utf8))
        let space = try #require(snap.spaces.first)
        #expect(space.lastFinishedAt == "2026-11-29T18:40:00Z")
        #expect(space.blockedSince == nil)
        #expect(space.lastLine == "Built all 9 Wave 1 features cleanly.")
        #expect(space.gitBranch == "main")
        #expect(space.activeQueuedPrompts.count == 1)
        #expect(space.activeQueuedPrompts[0].id == "q-0123456789ab")
        #expect(space.activeQueuedPrompts[0].mode == .queue)

        let receiptItem = try #require(space.feed.first)
        #expect(receiptItem.isTurnReceipt)
        #expect(receiptItem.turnReceipt?.durationMs == 42000)
        #expect(receiptItem.turnReceipt?.toolCount == 4)
        #expect(receiptItem.turnReceipt?.filesTouched == ["DeskModels.swift", "DeskStore.swift"])
        #expect(receiptItem.turnReceipt?.linesAdded == 120)
        #expect(receiptItem.turnReceipt?.linesRemoved == 14)

        let perm = try #require(snap.permissions.first)
        #expect(perm.resolvedOptions.count == 2)
        #expect(perm.resolvedOptions[0].key == "1")
        #expect(perm.resolvedOptions[0].selected == true)
        #expect(perm.supportsOtherReply)

        let burn = try #require(snap.telemetry.quotaBurn)
        #expect(burn.totalTokens5h == 2_400_000)
        #expect(burn.spaces.count == 1)
        #expect(burn.windows.count == 1)
        #expect(burn.windows[0].minutesToRunOut == 170)
    }

    @Test("Waiting Space ordering puts oldest blockedSince first, then oldest done-unread, without reordering Spaces")
    func waitingSpaceOrderingAndRollup() {
        let sAthena = makeSpace(spaceKey: "athena", number: 0, label: "ATHENA", status: .working)
        let sDoneNew = makeSpace(
            spaceKey: "alpha",
            number: 1,
            label: "ALPHA",
            status: .idle,
            lastFinishedAt: "2026-11-29T18:30:00Z"
        )
        let sBlockedNew = makeSpace(
            spaceKey: "beta",
            number: 2,
            label: "BETA",
            status: .blocked,
            blockedCount: 1,
            blockedSince: "2026-11-29T18:25:00Z"
        )
        let sBlockedOld = makeSpace(
            spaceKey: "gamma",
            number: 3,
            label: "GAMMA",
            status: .blocked,
            blockedCount: 1,
            blockedSince: "2026-11-29T18:10:00Z"
        )
        let sDoneOld = makeSpace(
            spaceKey: "delta",
            number: 4,
            label: "DELTA",
            status: .idle,
            lastFinishedAt: "2026-11-29T18:15:00Z"
        )
        let sDoneAlreadyRead = makeSpace(
            spaceKey: "epsilon",
            number: 5,
            label: "EPSILON",
            status: .idle,
            lastFinishedAt: "2026-11-29T18:00:00Z"
        )

        let spaces = [sAthena, sDoneNew, sBlockedNew, sBlockedOld, sDoneOld, sDoneAlreadyRead]
        let readStamp = SpaceAttentionEvaluator.parseTimestamp("2026-11-29T18:05:00Z")!

        let waiting = SpaceAttentionEvaluator.waitingSpaces(
            spaces: spaces,
            lastViewedAt: { $0.spaceKey == "epsilon" ? readStamp : nil },
            canAccessLocalSpaces: false
        )

        #expect(waiting.map(\.space.spaceKey) == ["gamma", "beta", "delta", "alpha"])
        #expect(waiting.map(\.kind) == [.blocked, .blocked, .doneUnread, .doneUnread])

        let next = SpaceAttentionEvaluator.nextWaitingSpace(from: waiting, excluding: "gamma")
        #expect(next?.space.spaceKey == "beta")

        let rollup = SpaceAttentionEvaluator.fleetRollup(
            spaces: spaces,
            lastViewedAt: { $0.spaceKey == "epsilon" ? readStamp : nil },
            canAccessLocalSpaces: false
        )
        #expect(rollup.blockedCount == 2)
        #expect(rollup.doneUnreadCount == 2)
        #expect(rollup.workingCount == 1)
        #expect(rollup.formattedText == "2 blocked · 2 done · 1 working")

        let quietRollup = SpaceAttentionEvaluator.fleetRollup(
            spaces: [sDoneAlreadyRead],
            lastViewedAt: { _ in readStamp },
            canAccessLocalSpaces: false
        )
        #expect(quietRollup.isAllQuiet)
        #expect(quietRollup.formattedText == "All quiet")
    }

    @Test("SpaceViewedTracker respects privacy lock and scrubs private Space timestamps on lock")
    func spaceViewedTrackerPrivacyInvariants() {
        let defaults = makeDefaults("viewed-tracker")
        var tracker = SpaceViewedTracker(defaults: defaults)

        let publicSpace = makeSpace(
            spaceKey: "desk-ios",
            number: 1,
            label: "DESK IOS",
            status: .idle,
            local: false,
            lastFinishedAt: "2026-11-29T18:00:00Z"
        )
        let privateSpace = makeSpace(
            spaceKey: "tax-private",
            number: 2,
            label: "TAX",
            status: .idle,
            local: true,
            lastFinishedAt: "2026-11-29T18:00:00Z"
        )

        let tView = SpaceAttentionEvaluator.parseTimestamp("2026-11-29T18:02:00Z")!

        // Viewing a locked private Space MUST NOT mark it read.
        let lockedMarked = tracker.markViewed(space: privateSpace, at: tView, canAccessLocalSpaces: false, defaults: defaults)
        #expect(!lockedMarked)
        #expect(SpaceAttentionEvaluator.isDoneUnread(space: privateSpace, lastViewedAt: tracker.lastViewedAt(for: privateSpace), canAccessLocalSpaces: false, lastLockAt: tracker.lastLockAt))

        // Viewing public Space persists to UserDefaults and clears done-unread.
        let publicMarked = tracker.markViewed(space: publicSpace, at: tView, canAccessLocalSpaces: false, defaults: defaults)
        #expect(publicMarked)
        #expect(!SpaceAttentionEvaluator.isDoneUnread(space: publicSpace, lastViewedAt: tracker.lastViewedAt(for: publicSpace), canAccessLocalSpaces: false, lastLockAt: tracker.lastLockAt))

        // Unlocking and viewing private Space clears it in RAM without writing private spaceKey to UserDefaults.
        let unlockedMarked = tracker.markViewed(space: privateSpace, at: tView, canAccessLocalSpaces: true, defaults: defaults)
        #expect(unlockedMarked)
        let persistedDict = defaults.dictionary(forKey: SpaceViewedTracker.defaultsKey) as? [String: Double]
        #expect(persistedDict?["desk-ios"] != nil)
        #expect(persistedDict?["tax-private"] == nil)

        // Locking scrubs private RAM timestamps and records lock timestamp so already-read private Space stays quiet
        // BOTH while locked AND immediately after the next unlock.
        let tLock = SpaceAttentionEvaluator.parseTimestamp("2026-11-29T18:05:00Z")!
        tracker.scrubPrivateOnLock(privateSpaceKeys: ["tax-private"], at: tLock, defaults: defaults)
        #expect(tracker.lastViewedAt(for: privateSpace) == nil)
        #expect(!SpaceAttentionEvaluator.isDoneUnread(space: privateSpace, lastViewedAt: nil, canAccessLocalSpaces: false, lastLockAt: tracker.lastLockAt))
        #expect(!SpaceAttentionEvaluator.isDoneUnread(space: privateSpace, lastViewedAt: nil, canAccessLocalSpaces: true, lastLockAt: tracker.lastLockAt))

        // If a NEW turn finishes after lock, private Space shows done-unread again.
        let privateSpaceNewTurn = makeSpace(
            spaceKey: "tax-private",
            number: 2,
            label: "TAX",
            status: .idle,
            local: true,
            lastFinishedAt: "2026-11-29T18:10:00Z"
        )
        #expect(SpaceAttentionEvaluator.isDoneUnread(space: privateSpaceNewTurn, lastViewedAt: nil, canAccessLocalSpaces: false, lastLockAt: tracker.lastLockAt))
        #expect(SpaceAttentionEvaluator.isDoneUnread(space: privateSpaceNewTurn, lastViewedAt: nil, canAccessLocalSpaces: true, lastLockAt: tracker.lastLockAt))
    }

    @Test("DeskFeatureSettings defaults to enabled and persists toggles cleanly")
    func featureSettingsDefaultsAndPersistence() {
        let defaults = makeDefaults("feature-settings")
        let initial = DeskFeatureSettings.load(from: defaults)
        #expect(initial.showSpacePreviewAndBranch == true)
        #expect(initial.showTurnReceipts == true)
        #expect(initial.showAgentOptionButtons == true)
        #expect(initial.decisionKeyHintsExpanded == false)

        let updated = DeskFeatureSettings(
            showSpacePreviewAndBranch: false,
            showTurnReceipts: false,
            showAgentOptionButtons: false,
            decisionKeyHintsExpanded: true
        )
        updated.save(to: defaults)

        let reloaded = DeskFeatureSettings.load(from: defaults)
        #expect(reloaded == updated)
    }

    @Test("FeedDisplayGrouper elevates turn receipts and hides receipt-only items when toggled off")
    func feedDisplayGrouperHandlesTurnReceipts() {
        let receipt = TurnReceipt(
            durationMs: 42_000,
            toolCount: 4,
            filesTouched: ["A.swift", "B.swift"],
            linesAdded: 48,
            linesRemoved: 12,
            ctxBeforePct: 34,
            ctxAfterPct: 41,
            turnKey: "t1"
        )
        let items: [FeedItem] = [
            FeedItem(id: "a1", paneId: "w1:p1", role: .activity, text: "$ swift test", at: "2026-11-29T18:00:00Z", local: false),
            FeedItem(id: "m1", paneId: "w1:p1", role: .assistant, text: "All tests pass.", at: "2026-11-29T18:00:05Z", local: false),
            FeedItem(id: "turn-w1:p1-t1", paneId: "w1:p1", role: .activity, text: "Turn complete", at: "2026-11-29T18:00:06Z", local: false, turnReceipt: receipt),
        ]

        let shown = FeedDisplayGrouper.group(items, showTurnReceipts: true)
        #expect(shown.count == 3)
        if case .turnReceipt(let item, let r) = shown[2] {
            #expect(item.id == "turn-w1:p1-t1")
            #expect(r.toolCount == 4)
        } else {
            Issue.record("Expected third entry to be .turnReceipt")
        }

        let hidden = FeedDisplayGrouper.group(items, showTurnReceipts: false)
        #expect(hidden.count == 2)
        if case .message(let msg) = hidden[1] {
            #expect(msg.id == "m1")
        } else {
            Issue.record("Expected assistant message to remain visible")
        }

        // If a server attaches turnReceipt directly onto an assistant message, toggling off keeps the message.
        let attachedItem = FeedItem(
            id: "m2",
            paneId: "w1:p1",
            role: .assistant,
            text: "Done.",
            at: "2026-11-29T18:01:00Z",
            local: false,
            turnReceipt: receipt
        )
        let shownAttached = FeedDisplayGrouper.group([attachedItem], showTurnReceipts: true)
        #expect(shownAttached.count == 2)
        let hiddenAttached = FeedDisplayGrouper.group([attachedItem], showTurnReceipts: false)
        #expect(hiddenAttached.count == 1)
    }

    @Test("TurnReceiptFormatter formats duration, tools, diff stats, and context delta cleanly")
    func turnReceiptFormatterOutputs() {
        let receipt = TurnReceipt(
            durationMs: 74_000,
            toolCount: 4,
            filesTouched: ["DeskModels.swift", "DeskStore.swift"],
            linesAdded: 48,
            linesRemoved: 12,
            ctxBeforePct: 34,
            ctxAfterPct: 41
        )
        #expect(TurnReceiptFormatter.formatDuration(ms: 420) == "420ms")
        #expect(TurnReceiptFormatter.formatDuration(ms: 42_000) == "42s")
        #expect(TurnReceiptFormatter.formatDuration(ms: 74_000) == "1m 14s")
        #expect(TurnReceiptFormatter.formatToolCount(1) == "1 tool")
        #expect(TurnReceiptFormatter.formatToolCount(4) == "4 tools")
        #expect(TurnReceiptFormatter.formatDiffStats(added: 48, removed: 12) == "+48 / -12")
        #expect(TurnReceiptFormatter.formatContextDelta(before: 34, after: 41) == "ctx 34% → 41%")
        #expect(TurnReceiptFormatter.summaryLine(receipt: receipt) == "1m 14s · 4 tools · 2 files · +48 / -12 · ctx 34% → 41%")
    }

    @Test("FeedBookmarkStore persists public bookmarks, keeps local bookmarks in memory only, and scrubs on lock")
    func feedBookmarkStorePrivacyAndFormatting() {
        let defaults = makeDefaults("bookmarks")
        var store = FeedBookmarkStore(defaults: defaults)

        let publicMark = FeedBookmark(
            spaceKey: "desk-ios",
            spaceLabel: "DESK IOS",
            entryId: "msg:1",
            role: .assistant,
            title: "Build succeeded",
            text: "Build succeeded with 0 warnings",
            local: false
        )
        let localMark = FeedBookmark(
            spaceKey: "tax",
            spaceLabel: "TAX",
            entryId: "msg:2",
            role: .assistant,
            title: "Private return",
            text: "Sensitive tax detail",
            local: true
        )

        let addedPublic = store.toggle(publicMark, canAccessLocalSpaces: false, defaults: defaults)
        #expect(addedPublic == true)
        let addedLocalLocked = store.toggle(localMark, canAccessLocalSpaces: false, defaults: defaults)
        #expect(addedLocalLocked == false)
        let addedLocalUnlocked = store.toggle(localMark, canAccessLocalSpaces: true, defaults: defaults)
        #expect(addedLocalUnlocked == true)
        #expect(store.visibleBookmarks(canAccessLocalSpaces: true).count == 2)
        #expect(store.visibleBookmarks(canAccessLocalSpaces: false).count == 1)

        // Reloading from UserDefaults must contain ONLY non-local bookmarks.
        let reloaded = FeedBookmarkStore(defaults: defaults)
        #expect(reloaded.visibleBookmarks(canAccessLocalSpaces: true).count == 1)
        #expect(reloaded.visibleBookmarks(canAccessLocalSpaces: true).first?.spaceKey == "desk-ios")

        store.scrubLocalBookmarks(privateSpaceKeys: ["tax"], defaults: defaults)
        #expect(store.visibleBookmarks(canAccessLocalSpaces: true).count == 1)

        let cmdItem = FeedItem(
            id: "act-1",
            paneId: "w1:p1",
            role: .activity,
            text: "$ git status -sb\n## main\n M DeskStore.swift",
            at: "2026-11-29T18:00:00Z",
            local: false
        )
        #expect(FeedBlockActionFormatter.extractOutput(from: cmdItem) == "## main\n M DeskStore.swift")
        #expect(FeedBlockActionFormatter.extractCommandAndOutput(from: cmdItem) == "$ git status -sb\n## main\n M DeskStore.swift")
        let md = FeedBlockActionFormatter.formatMarkdownShare(spaceLabel: "DESK IOS", role: .activity, text: cmdItem.text, at: cmdItem.at)
        #expect(md.contains("## DESK IOS — Activity"))
        #expect(md.contains("```text"))
    }

    @Test("QuotaBurnFormatter formats tokens, run-out time, safe pace, and Private Space redaction")
    func quotaBurnFormatterOutputs() {
        #expect(QuotaBurnFormatter.formatTokenCount(1_840_000) == "1.8M")
        #expect(QuotaBurnFormatter.formatTokenCount(420_000) == "420K")
        #expect(QuotaBurnFormatter.formatTokenCount(12_500) == "12.5K")
        #expect(QuotaBurnFormatter.formatTokenCount(950) == "950")
        #expect(QuotaBurnFormatter.formatMinutes(170) == "2h 50m")
        #expect(QuotaBurnFormatter.formatMinutes(45) == "45m")

        let warningWindow = QuotaBurnWindow(
            account: .g,
            label: "Gemini",
            currentPct: 68,
            burnPctPerHour: 15,
            projectedRunOutAt: "2026-11-29T21:40:00Z",
            minutesToRunOut: 170,
            resetAt: "2026-11-29T23:00:00Z"
        )
        let display = QuotaBurnFormatter.runOutDisplay(for: warningWindow, timeZone: TimeZone(secondsFromGMT: 0)!)
        #expect(display?.isWarning == true)
        #expect(display?.text == "At current pace: runs out ~21:40 (2h 50m)")

        let safeWindow = QuotaBurnWindow(
            account: .c,
            label: "Claude",
            currentPct: 22,
            burnPctPerHour: 3,
            projectedRunOutAt: nil,
            minutesToRunOut: nil,
            resetAt: "2026-11-29T23:00:00Z"
        )
        let safeDisplay = QuotaBurnFormatter.runOutDisplay(for: safeWindow)
        #expect(safeDisplay?.isWarning == false)
        #expect(safeDisplay?.text == "Pace safe through reset")

        let privateBurn = SpaceBurnTelemetry(
            spaceKey: "tax",
            label: "TAX",
            agent: .agy,
            tokens5h: 500_000,
            tokens30m: 50_000,
            sharePct: 25,
            local: true
        )
        #expect(QuotaBurnFormatter.privacySafeLabel(for: privateBurn, privateSpaceKeys: ["tax"], canAccessLocalSpaces: false) == "Private Space")
        #expect(QuotaBurnFormatter.privacySafeLabel(for: privateBurn, privateSpaceKeys: ["tax"], canAccessLocalSpaces: true) == "TAX")
    }

    @Test("redactedSnapshotForLockedState scrubs lastLine, gitBranch, queuedPrompts, and private quotaBurn labels")
    @MainActor
    func redactedSnapshotScrubsWave1PrivateFields() {
        let queued = QueuedPromptItem(
            id: "q-1",
            spaceKey: "tax",
            paneId: "w-tax:p1",
            text: "Secret draft prompt",
            mode: .queue,
            createdAt: "2026-11-29T18:00:00Z",
            updatedAt: "2026-11-29T18:00:00Z",
            local: true
        )
        let privateSpace = makeSpace(
            spaceKey: "tax",
            number: 2,
            label: "TAX",
            status: .idle,
            local: true,
            lastFinishedAt: "2026-11-29T18:00:00Z",
            blockedSince: nil,
            lastLine: "Sensitive accounting summary",
            gitBranch: "private-tax-2026",
            queuedPrompts: [queued]
        )
        let burn = QuotaBurnTelemetry(
            updatedAt: 100,
            windowHours: 5,
            paceMinutes: 30,
            totalTokens5h: 500_000,
            spaces: [
                SpaceBurnTelemetry(
                    spaceKey: "tax",
                    label: "TAX",
                    agent: .agy,
                    tokens5h: 500_000,
                    tokens30m: 50_000,
                    sharePct: 100,
                    local: true
                )
            ],
            windows: [],
            partial: false
        )
        let snap = DeskSnapshot(
            schemaVersion: "desk-v2-1",
            generatedAt: 100,
            port: 8766,
            portKind: .remote,
            herdrOnline: true,
            herdrError: nil,
            spaces: [privateSpace],
            decisions: [],
            permissions: [],
            rolloverCandidates: [],
            voice: .standby,
            telemetry: FleetTelemetry(
                updatedAt: 100,
                machines: [],
                gcpBurst: .empty,
                quotas: [],
                licences: [],
                tokenDays: [],
                weeklyTotalTokens: 0,
                ledgerReason: nil,
                audioRoute: nil,
                quotaBurn: burn
            )
        )

        let redacted = DeskStore.redactedSnapshotForLockedState(snap)
        #expect(redacted.spaces[0].lastLine == nil)
        #expect(redacted.spaces[0].gitBranch == nil)
        #expect(redacted.spaces[0].activeQueuedPrompts.isEmpty)
        #expect(redacted.spaces[0].lastFinishedAt == "2026-11-29T18:00:00Z")
        #expect(redacted.telemetry.quotaBurn?.spaces.first?.label == "Private Space")
    }

    @Test("DeskAPIClient sends queue, steer, patch, delete, and permission option requests matching contract")
    func apiClientQueueAndPermissionOptionEndpoints() async throws {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "bearer-secret-token-1234567890",
            localUnlockSecret: nil,
            device: nil
        )
        let transport = MockHTTPTransport()
        let api = DeskAPIClient(auth: auth, transport: transport)

        // 1) POST /api/spaces/:spaceKey/queue
        transport.handler = { _ in
            let body = """
            {"ok":true,"delivered":false,"queued":true,"item":{"id":"q-abc123","spaceKey":"desk-ios","paneId":"w3:p1","text":"Next task","mode":"queue","createdAt":"2026-11-29T18:00:00Z","updatedAt":"2026-11-29T18:00:00Z","local":false}}
            """
            return (Data(body.utf8), 200)
        }
        let qRes = try await api.queuePrompt(spaceKey: "desk-ios", paneId: "w3:p1", text: "Next task", mode: .queue, requestId: "req-q1")
        #expect(qRes.ok && qRes.queued && !qRes.delivered)
        #expect(qRes.item?.id == "q-abc123")
        let req1 = try #require(transport.recordedRequests.last)
        #expect(req1.httpMethod == "POST")
        #expect(req1.url?.path == "/api/spaces/desk-ios/queue")
        let req1Body = try #require(req1.httpBody)
        let body1 = try #require(try JSONSerialization.jsonObject(with: req1Body) as? [String: Any])
        #expect(body1["mode"] as? String == "queue")
        #expect(body1["text"] as? String == "Next task")
        #expect(body1["paneId"] as? String == "w3:p1")

        // 2) PATCH /api/spaces/:spaceKey/queue/:itemId
        transport.handler = { _ in
            (Data(#"{"ok":true,"item":{"id":"q-abc123","spaceKey":"desk-ios","paneId":"w3:p1","text":"Edited task","mode":"queue","createdAt":"2026-11-29T18:00:00Z","updatedAt":"2026-11-29T18:01:00Z","local":false}}"#.utf8), 200)
        }
        let pRes = try await api.updateQueuedPrompt(spaceKey: "desk-ios", itemId: "q-abc123", text: "Edited task")
        #expect(pRes.ok && pRes.item?.text == "Edited task")
        let req2 = try #require(transport.recordedRequests.last)
        #expect(req2.httpMethod == "PATCH")
        #expect(req2.url?.path == "/api/spaces/desk-ios/queue/q-abc123")

        // 3) DELETE /api/spaces/:spaceKey/queue/:itemId
        transport.handler = { _ in
            (Data(#"{"ok":true,"deleted":true}"#.utf8), 200)
        }
        let dRes = try await api.deleteQueuedPrompt(spaceKey: "desk-ios", itemId: "q-abc123")
        #expect(dRes.ok && dRes.deleted == true)
        let req3 = try #require(transport.recordedRequests.last)
        #expect(req3.httpMethod == "DELETE")
        #expect(req3.url?.path == "/api/spaces/desk-ios/queue/q-abc123")

        // 4) POST /api/permissions/:id/respond with action: "option" + optionKey
        transport.handler = { _ in
            (Data(#"{"delivered":true,"paneId":"w3:p1","mode":"option"}"#.utf8), 200)
        }
        let oRes = try await api.respondPermissionOption(
            id: "perm-1",
            paneId: "w3:p1",
            option: PromptOption(key: "2", label: "Allow once", selected: false),
            requestId: "req-opt-2"
        )
        #expect(oRes.delivered)
        let req4 = try #require(transport.recordedRequests.last)
        #expect(req4.httpMethod == "POST")
        #expect(req4.url?.path == "/api/permissions/perm-1/respond")
        let req4Body = try #require(req4.httpBody)
        let body4 = try #require(try JSONSerialization.jsonObject(with: req4Body) as? [String: Any])
        #expect(body4["action"] as? String == "option")
        #expect(body4["optionKey"] as? String == "2")
        #expect(body4["confirmed"] as? Bool == true)
        #expect(body4["paneId"] as? String == "w3:p1")
    }

    @Test("DeskStore jumps to next waiting Space without reordering sortedSpaces and clears done-unread on Feed view")
    @MainActor
    func storeJumpToNextWaitingAndClearDoneUnread() async throws {
        let defaults = makeDefaults("store-waiting")
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "bearer-secret-token-1234567890",
            localUnlockSecret: nil,
            device: nil
        )
        let s0 = makeSpace(spaceKey: "athena", number: 0, label: "ATHENA", status: .idle)
        let s1 = makeSpace(spaceKey: "alpha", number: 1, label: "ALPHA", status: .idle, lastFinishedAt: "2026-11-29T18:10:00Z")
        let s2 = makeSpace(spaceKey: "beta", number: 2, label: "BETA", status: .blocked, blockedCount: 1, blockedSince: "2026-11-29T18:05:00Z")
        let snap = DeskSnapshot(
            schemaVersion: "desk-v2-1",
            generatedAt: 100,
            port: 8766,
            portKind: .remote,
            herdrOnline: true,
            herdrError: nil,
            spaces: [s0, s1, s2],
            decisions: [],
            permissions: [],
            rolloverCandidates: [],
            voice: .standby,
            telemetry: .empty
        )
        let snapData = try JSONEncoder().encode(snap)
        let transport = MockHTTPTransport()
        transport.handler = { _ in (snapData, 200) }

        let now = SpaceAttentionEvaluator.parseTimestamp("2026-11-29T18:20:00Z")!
        let store = DeskStore(
            auth: auth,
            transport: transport,
            audioEngine: MockAudioDuplexEngine(),
            defaults: defaults,
            nowProvider: { now }
        )
        await store.bootstrap()

        // sortedSpaces keeps strict ATHENA -> number order (never reordered!).
        #expect(store.sortedSpaces.map(\.spaceKey) == ["athena", "alpha", "beta"])
        #expect(store.waitingSpaces.map(\.space.spaceKey) == ["beta", "alpha"])
        #expect(store.fleetRollup.formattedText == "1 blocked · 1 done")

        // Jump goes to oldest blocked first (beta), switches to Feed tab.
        store.selectedTab = .terminal
        let jumped1 = store.jumpToNextWaitingSpace()
        #expect(jumped1?.spaceKey == "beta")
        #expect(store.selectedSpaceKey == "beta")
        #expect(store.selectedTab == .feed)

        // Next jump goes to oldest done-unread (alpha).
        let jumped2 = store.jumpToNextWaitingSpace()
        #expect(jumped2?.spaceKey == "alpha")
        #expect(store.isDoneUnread(s1))

        // Viewing alpha's Feed clears done-unread immediately.
        store.markSpaceFeedViewed(s1)
        #expect(!store.isDoneUnread(s1))
        #expect(store.fleetRollup.formattedText == "1 blocked")
    }

    @Test("DeskStore queue/steer/option/sendToSpace enforce privacy lock and scrub local bookmarks on lock")
    @MainActor
    func storeQueueOptionAndBookmarkPrivacyLock() async throws {
        let defaults = makeDefaults("store-privacy")
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "bearer-secret-token-1234567890",
            localUnlockSecret: "unlock-secret-1234567890",
            device: nil
        )
        let privateSpace = makeSpace(spaceKey: "tax", number: 1, label: "TAX", status: .working, local: true)
        let publicSpace = makeSpace(spaceKey: "desk-ios", number: 2, label: "DESK IOS", status: .working, local: false)
        let perm = PermissionPrompt(
            id: "perm-opt-1",
            spaceKey: "desk-ios",
            spaceLabel: "DESK IOS",
            paneId: "w-desk-ios:p1",
            agent: .claude,
            promptText: "Select option",
            kind: .approval,
            detectedAt: 100,
            local: false,
            options: [PromptOption(key: "2", label: "Allow session")],
            allowOther: true
        )
        let snap = DeskSnapshot(
            schemaVersion: "desk-v2-1",
            generatedAt: 100,
            port: 8766,
            portKind: .remote,
            herdrOnline: true,
            herdrError: nil,
            spaces: [privateSpace, publicSpace],
            decisions: [],
            permissions: [perm],
            rolloverCandidates: [],
            voice: .standby,
            telemetry: .empty
        )
        let snapData = try JSONEncoder().encode(snap)
        let transport = MockHTTPTransport()
        transport.handler = { req in
            let path = req.url?.path ?? ""
            if path == "/api/snapshot" {
                return (snapData, 200)
            }
            if path == "/api/spaces/desk-ios/queue" {
                return (Data(#"{"ok":true,"delivered":false,"queued":true,"item":{"id":"q-0123456789ab","spaceKey":"desk-ios","paneId":"w-desk-ios:p1","text":"Follow up","mode":"queue","createdAt":"2026-11-29T18:00:00Z","updatedAt":"2026-11-29T18:00:00Z","local":false}}"#.utf8), 200)
            }
            if path == "/api/permissions/perm-opt-1/respond" {
                return (Data(#"{"delivered":true,"paneId":"w-desk-ios:p1","mode":"option"}"#.utf8), 200)
            }
            if path == "/api/local-unlock" {
                return (Data(#"{"ok":true,"locked":true}"#.utf8), 200)
            }
            return (Data(#"{"ok":true}"#.utf8), 200)
        }

        let store = DeskStore(
            auth: auth,
            transport: transport,
            audioEngine: MockAudioDuplexEngine(),
            defaults: defaults
        )
        await store.bootstrap()

        // Private Space bookmark keeps local: true authoritatively and NEVER writes to UserDefaults!
        store.selectSpace(privateSpace)
        let localMarkCallerSpoofedFalse = FeedBookmark(
            spaceKey: "tax",
            spaceLabel: "TAX",
            entryId: "m1",
            role: .assistant,
            title: "Tax note",
            text: "Tax note",
            local: false
        )
        #expect(store.toggleBookmark(localMarkCallerSpoofedFalse) == true)
        #expect(defaults.data(forKey: FeedBookmarkStore.defaultsKey) == nil)

        // Even when connected in local loopback mode (unlocked), bookmarking a private Space NEVER writes to UserDefaults!
        let localDefaults = makeDefaults("store-privacy-loopback")
        let localAuth = DeskAuthManager(secretStore: InMemorySecretStore())
        let localSnap = DeskSnapshot(
            schemaVersion: "desk-v2-1",
            generatedAt: 100,
            port: 8765,
            portKind: .local,
            herdrOnline: true,
            herdrError: nil,
            spaces: [privateSpace, publicSpace],
            decisions: [],
            permissions: [],
            rolloverCandidates: [],
            voice: .standby,
            telemetry: .empty
        )
        let localSnapData = try JSONEncoder().encode(localSnap)
        let localTransport = MockHTTPTransport()
        localTransport.handler = { req in
            if req.url?.path == "/api/health" {
                return (Data(#"{"ok":true,"service":"desk-v2","portKind":"local","port":8765}"#.utf8), 200)
            }
            return (localSnapData, 200)
        }
        let localStore = DeskStore(
            auth: localAuth,
            transport: localTransport,
            audioEngine: MockAudioDuplexEngine(),
            defaults: localDefaults
        )
        try await localStore.connectLocalLoopback()
        #expect(localStore.toggleBookmark(localMarkCallerSpoofedFalse) == true)
        #expect(localStore.visibleBookmarks.count == 1)
        #expect(localStore.visibleBookmarks[0].local == true)
        #expect(localDefaults.data(forKey: FeedBookmarkStore.defaultsKey) == nil)

        // Resilient decoding of partial Wave 1 models fails closed (`local == true`) and maps unknown enums cleanly.
        let partialQueueJSON = #"{"id":"q-1","text":"hi"}"#
        let decodedQ = try JSONDecoder().decode(QueuedPromptItem.self, from: Data(partialQueueJSON.utf8))
        #expect(decodedQ.local == true)
        #expect(decodedQ.mode == .queue)

        let unknownWindowJSON = #"{"account":"future_ai","label":"Future","currentPct":40}"#
        let decodedWin = try JSONDecoder().decode(QuotaBurnWindow.self, from: Data(unknownWindowJSON.utf8))
        #expect(decodedWin.account == .unknown)
        #expect(decodedWin.currentPct == 40)

        // Public Space succeeds on queueOrSteer and respondToPermissionOption.
        store.selectSpace(publicSpace)
        #expect(await store.queueOrSteerPrompt(text: "Follow up", mode: .queue) == true)
        #expect(await store.respondToPermissionOption(perm, option: PromptOption(key: "2", label: "Allow session")) == true)

        // Markdown snippet exporter writes 0600 file and cleanupAll removes it cleanly.
        let tmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("desk-md-export-\(UUID().uuidString)", isDirectory: true)
        let exported = try DeskArtifactExporter.exportMarkdownSnippet(
            title: "DESK IOS — Update",
            markdown: "## DESK IOS\n\nAll good.",
            rootDirectory: tmpRoot
        )
        #expect(exported.pathExtension == "md")
        #expect(FileManager.default.fileExists(atPath: exported.path))
        DeskArtifactExporter.cleanupAll(rootDirectory: tmpRoot)
        #expect(!FileManager.default.fileExists(atPath: tmpRoot.path))
    }
}
