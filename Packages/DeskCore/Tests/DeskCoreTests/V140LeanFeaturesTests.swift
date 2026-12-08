import Foundation
import Testing
@testable import DeskCore

@Suite("Desk OS v1.4.0 Lean UI: Local Pairing, Unified Queue & 3-Section Fleet Summary")
struct V140LeanFeaturesTests {
    // MARK: - 1. Native Mac Local Device Pairing API & Store

    @Test("Decodes /api/devices, /api/devices/pair, and /api/devices/:id/forget contracts and runs DeskStore management lifecycle")
    @MainActor
    func localDevicePairingEndpointsAndStoreLifecycle() async throws {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore(), hardwareKeyStore: InMemoryHardwareKeyStore())
        let transport = MockHTTPTransport()

        final class MockDevicesState: @unchecked Sendable {
            let lock = NSLock()
            var devices: [[String: Any]] = [
                [
                    "id": "dev-iphone-1",
                    "label": "My iPhone",
                    "pairedAt": 1_796_000_000_000.0,
                    "lastUsedAt": 1_796_400_000_000.0,
                    "expiresAt": 1_896_400_000_000.0,
                    "hasDeviceKey": false,
                    "hasBiometricKey": false,
                ],
                [
                    "id": "dev-mbp-2",
                    "label": "Intel MacBook Pro",
                    "pairedAt": 1_796_100_000_000.0,
                    "lastUsedAt": 1_796_300_000_000.0,
                    "expiresAt": 1_896_300_000_000.0,
                ],
            ]
            var lastPairLabel: String?
            var forgottenIds: [String] = []
        }
        let mockState = MockDevicesState()

        transport.handler = { req in
            let path = req.url?.path ?? ""
            let method = req.httpMethod ?? "GET"

            if path == "/api/health" {
                return (Data(#"{"ok":true,"service":"desk-v2","portKind":"local","port":8765,"herdrOnline":true}"#.utf8), 200)
            }
            if path == "/api/snapshot" {
                let snap = DeskSnapshot(
                    schemaVersion: "desk-v2-2",
                    generatedAt: 1_796_400_000_000,
                    port: 8765,
                    portKind: .local,
                    herdrOnline: true,
                    herdrError: nil,
                    spaces: [],
                    decisions: [],
                    permissions: [],
                    rolloverCandidates: [],
                    voice: .standby,
                    telemetry: .empty
                )
                return (try JSONEncoder().encode(snap), 200)
            }
            if path == "/api/devices" && method == "GET" {
                let payload: [String: Any] = [
                    "ok": true,
                    "tailnet": [
                        "enabled": true,
                        "host": "desk.example.ts.net",
                        "https": true,
                        "remoteUrl": "https://desk.example.ts.net/",
                    ],
                    "devices": mockState.lock.withLock { mockState.devices },
                ]
                return (try JSONSerialization.data(withJSONObject: payload), 200)
            }
            if path == "/api/devices/pair" && method == "POST" {
                if let body = req.httpBody,
                   let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
                {
                    mockState.lock.withLock { mockState.lastPairLabel = obj["label"] as? String }
                }
                let json = """
                {
                  "ok": true,
                  "code": "PAIR-CODE-9876543210",
                  "label": "My iPhone 16",
                  "expiresAt": 1796400300000,
                  "pairUrl": "https://desk.example.ts.net/?pair=PAIR-CODE-9876543210"
                }
                """
                return (Data(json.utf8), 200)
            }
            if path == "/api/devices/dev-mbp-2/forget" && method == "POST" {
                mockState.lock.withLock {
                    mockState.forgottenIds.append("dev-mbp-2")
                    mockState.devices.removeAll { ($0["id"] as? String) == "dev-mbp-2" }
                }
                return (Data(#"{"ok":true,"removed":true}"#.utf8), 200)
            }
            return (Data(#"{"ok":true}"#.utf8), 200)
        }

        let store = DeskStore(
            auth: auth,
            transport: transport,
            wsFactory: MockWebSocketFactory(),
            audioEngine: MockAudioDuplexEngine(),
            defaults: UserDefaults(suiteName: "V140PairingTests-\(UUID().uuidString)")!
        )

        try await store.connectLocalLoopback(serverURLText: "http://127.0.0.1:8765", deviceLabel: "Office Mini")
        #expect(store.isLocalLoopbackSession)

        await store.loadPairedDevices()
        #expect(store.tailnetInfo?.remoteUrl == "https://desk.example.ts.net/")
        #expect(store.pairedDevices.count == 2)
        #expect(store.pairedDevices.map(\.id) == ["dev-iphone-1", "dev-mbp-2"])

        let generated = await store.generatePairingCode(label: "My iPhone 16")
        #expect(generated?.ok == true)
        #expect(generated?.code == "PAIR-CODE-9876543210")
        #expect(generated?.qrPayload == "https://desk.example.ts.net/?pair=PAIR-CODE-9876543210")
        #expect(mockState.lock.withLock { mockState.lastPairLabel } == "My iPhone 16")
        #expect(store.generatedPairingCode?.code == "PAIR-CODE-9876543210")

        // Fallback qrPayload when pairUrl is absent
        let codeOnly = PairingCodeResponse(ok: true, code: "RAW-CODE-1234", label: "iPad", expiresAt: 1000, pairUrl: nil)
        #expect(codeOnly.qrPayload == "RAW-CODE-1234")

        let forgot = await store.forgetPairedDevice(id: "dev-mbp-2")
        #expect(forgot)
        #expect(mockState.lock.withLock { mockState.forgottenIds } == ["dev-mbp-2"])
        #expect(store.pairedDevices.map(\.id) == ["dev-iphone-1"])

        await store.unpair()
        #expect(store.pairedDevices.isEmpty)
        #expect(store.generatedPairingCode == nil)
        #expect(store.tailnetInfo == nil)
    }

    // MARK: - 2. Unified Queue Deduplication & Badge Counts

    @Test("Unified Queue deduplicates auto_decision and auto-blk-* while preserving auto-agy-* alerts and manual/artifact/linear items")
    @MainActor
    func unifiedQueueDeduplicationAndBadgeMath() async throws {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "tok-queue",
            localUnlockSecret: nil,
            device: nil
        )

        let openDecision = DecisionCard(
            id: "D-1",
            space: "DESK-OS",
            spaceKey: "desk-os",
            boundary: nil,
            paneId: "w1:p1",
            question: "Ship v1.4.0?",
            text: "Ship v1.4.0?",
            ifYes: "Publish release",
            ifNo: "Hold",
            recommendation: "Yes",
            reason: "Tests green",
            yesDefault: "Yes",
            group: 1,
            groupLabel: "Release",
            status: .open,
            local: false,
            since: nil,
            answeredBy: nil,
            answer: nil,
            answeredAt: nil
        )
        let answeredDecision = DecisionCard(
            id: "D-0",
            space: "ATHENA",
            spaceKey: "athena",
            boundary: nil,
            paneId: nil,
            question: "Old question",
            text: "Old question",
            ifYes: nil,
            ifNo: nil,
            recommendation: nil,
            reason: nil,
            yesDefault: nil,
            group: 1,
            groupLabel: "Old",
            status: .answered,
            local: false,
            since: nil,
            answeredBy: "jake",
            answer: "Yes",
            answeredAt: "2026-12-05T10:00:00Z"
        )
        let perm = PermissionPrompt(
            id: "perm-w1:p1",
            spaceKey: "desk-os",
            spaceLabel: "DESK-OS",
            paneId: "w1:p1",
            agent: .claude,
            promptText: "Run git push?",
            kind: .approval,
            detectedAt: 1_796_400_000_000,
            local: false
        )
        let reviewItems = [
            ReviewQueueItem(id: "auto-dec-D-1", title: "Ship v1.4.0?", kind: .decision, source: "auto_decision", status: .open, priority: .high, local: false),
            ReviewQueueItem(id: "auto-blk-perm-w1:p1", title: "Run git push?", kind: .blocker, source: "auto_blocker", status: .open, priority: .high, local: false),
            ReviewQueueItem(id: "auto-agy-stale-1", title: "Update stale agy binary on mini-cg", kind: .blocker, source: "auto_blocker", status: .open, priority: .high, local: false),
            ReviewQueueItem(id: "auto-art-weekly", title: "Weekly Fleet Report", kind: .review, source: "auto_artifact", status: .open, priority: .normal, linkPath: "/tmp/report.html", local: false),
            ReviewQueueItem(id: "manual-1", title: "Review pricing deck", kind: .task, source: "manual", status: .open, priority: .normal, local: false),
            ReviewQueueItem(id: "manual-done", title: "Completed task", kind: .task, source: "manual", status: .done, priority: .normal, local: false),
        ]
        let snap = DeskSnapshot(
            schemaVersion: "desk-v2-2",
            generatedAt: 1_796_400_000_000,
            port: 8766,
            portKind: .remote,
            herdrOnline: true,
            herdrError: nil,
            spaces: [],
            decisions: [openDecision, answeredDecision],
            permissions: [perm],
            rolloverCandidates: [],
            voice: .standby,
            telemetry: .empty,
            reviewQueue: ReviewQueueSummary.recomputed(items: reviewItems)
        )

        let transport = MockHTTPTransport()
        transport.handler = { req in
            if req.url?.path == "/api/snapshot" {
                return (try JSONEncoder().encode(snap), 200)
            }
            return (Data(#"{"ok":true}"#.utf8), 200)
        }

        let store = DeskStore(
            auth: auth,
            transport: transport,
            wsFactory: MockWebSocketFactory(),
            audioEngine: MockAudioDuplexEngine(),
            defaults: UserDefaults(suiteName: "V140QueueTests-\(UUID().uuidString)")!
        )
        await store.bootstrap()

        #expect(store.openDecisions.map(\.id) == ["D-1"])
        #expect(store.resolvedDecisions.map(\.id) == ["D-0"])
        #expect(store.visiblePermissions.map(\.id) == ["perm-w1:p1"])
        #expect(store.unifiedQueueNeedsApprovalCount == 2)

        // Duplicate auto_decision + auto-blk-* stripped, while auto-agy-*, auto_artifact, manual preserved
        let dedupedIds = Set(store.deduplicatedOpenReviewQueueItems.map(\.id))
        #expect(dedupedIds == Set(["auto-agy-stale-1", "auto-art-weekly", "manual-1"]))
        #expect(store.deduplicatedCompletedReviewQueueItems.map(\.id) == ["manual-done"])
        #expect(store.unifiedQueueBadgeCount == 5) // 2 needs approval + 3 deduped review queue items

        await store.snapshotStream.stop()
    }

    // MARK: - 3. Redesigned 3-Section Fleet Summary Formatter

    @Test("FleetDashboardFormatter computes 4-pill Top Health Strip, 3-group Space Review, and provider cards with 409/degraded flags and 7d/30d tokens")
    func fleetSummaryThreeSectionFormatter() {
        let now = Date(timeIntervalSince1970: 1_796_400_000)

        let machines = [
            MachineTelemetry(label: "build-node-a1", isLocal: true, reachable: true, health: .ok, mode: .day, memFreeGb: 10.2, diskFreeGb: 180, floorGb: 4, load1m: 1.4, cpus: 10, jobs: 0, suites: 0, containers: 0, agents: nil, runningWork: [], error: nil, ageS: 5),
            MachineTelemetry(label: "build-node-b2", isLocal: false, reachable: true, health: .ok, mode: .day, memFreeGb: 9.4, diskFreeGb: 143, floorGb: 4, load1m: 1.7, cpus: 10, jobs: 1, suites: 0, containers: 0, agents: nil, runningWork: ["desk-core"], error: nil, ageS: 8),
            MachineTelemetry(label: "build-node-c3", isLocal: false, reachable: true, health: .ok, mode: .day, memFreeGb: 11.0, diskFreeGb: 160, floorGb: 4, load1m: 0.9, cpus: 10, jobs: 0, suites: 0, containers: 0, agents: nil, runningWork: [], error: nil, ageS: 8),
        ]

        let blockedSpace = Space(
            spaceKey: "webapp",
            workspaceId: "w2",
            number: 2,
            label: "WEBAPP",
            isAthena: false,
            focused: false,
            status: .blocked,
            summary: "Waiting for approval",
            checklist: [],
            checklistSource: .live,
            ctxPct: 68,
            activeOffload: nil,
            paneCount: 1,
            tabCount: 1,
            openDecisionCount: 1,
            blockedCount: 1,
            local: false,
            primaryPaneId: "w2:p1",
            panes: [
                Pane(paneId: "w2:p1", workspaceId: "w2", tabId: "t1", title: "Web Lead", agent: .claude, status: .blocked, model: "claude-opus-5-5", effort: "high", ctxPct: 68, updatedAt: (now.timeIntervalSince1970 - 300) * 1000),
            ],
            feed: [],
            artifacts: [],
            updatedAt: (now.timeIntervalSince1970 - 300) * 1000
        )
        let workingSpace = Space(
            spaceKey: "desk-os",
            workspaceId: "w3",
            number: 3,
            label: "DESK-OS",
            isAthena: false,
            focused: true,
            status: .working,
            summary: "Building v1.4.0",
            checklist: [],
            checklistSource: .live,
            ctxPct: 42,
            activeOffload: nil,
            paneCount: 1,
            tabCount: 1,
            openDecisionCount: 0,
            blockedCount: 0,
            local: false,
            primaryPaneId: "w3:p1",
            panes: [
                Pane(paneId: "w3:p1", workspaceId: "w3", tabId: "t1", title: "Desk Lead", agent: .agy, status: .working, model: "gemini-4-neon", effort: "xhigh", ctxPct: 42, updatedAt: now.timeIntervalSince1970 * 1000),
            ],
            feed: [],
            artifacts: [],
            updatedAt: now.timeIntervalSince1970 * 1000,
            lastLine: "Editing FleetSummary views"
        )
        let staleSpace = Space(
            spaceKey: "ops",
            workspaceId: "w4",
            number: 4,
            label: "OPS",
            isAthena: false,
            focused: false,
            status: .idle,
            summary: "Ready for handover",
            checklist: [],
            checklistSource: .live,
            ctxPct: 81,
            activeOffload: nil,
            paneCount: 1,
            tabCount: 1,
            openDecisionCount: 0,
            blockedCount: 0,
            local: false,
            primaryPaneId: "w4:p1",
            panes: [
                Pane(paneId: "w4:p1", workspaceId: "w4", tabId: "t1", title: "Ops Lead", agent: .codex, status: .idle, model: "gpt-6.2-astra", ctxPct: 81, updatedAt: (now.timeIntervalSince1970 - 7200) * 1000),
            ],
            feed: [],
            artifacts: [],
            updatedAt: (now.timeIntervalSince1970 - 7200) * 1000
        )

        let rollover = RolloverCandidate(
            spaceKey: "ops",
            workspaceId: "w4",
            label: "OPS",
            paneId: "w4:p1",
            ctxPct: 81,
            staleMinutes: 120,
            reason: "Context above 75%",
            handoverPath: "/tmp/HANDOVER.md",
            hasHandoverFile: true,
            suggestedLabel: "OPS"
        )

        let pool = LicensePoolTelemetry(
            updatedAt: now.timeIntervalSince1970 * 1000,
            providers: [
                LicensePoolProviderTelemetry(
                    provider: "google",
                    displayName: "Antigravity",
                    accounts: [
                        LicensePoolAccountTelemetry(accountId: "g1", label: "Owner AGY", ready: true, fiveHourPct: 22, weeklyPct: 40),
                    ]
                ),
                LicensePoolProviderTelemetry(
                    provider: "anthropic",
                    displayName: "Claude",
                    accounts: [
                        LicensePoolAccountTelemetry(accountId: "c1", label: "Seat 1", ready: true, fiveHourPct: 35, weeklyPct: 50),
                        LicensePoolAccountTelemetry(accountId: "c2", label: "Seat 2", ready: false, reason: "HTTP 409 exhausted", fiveHourPct: 100, weeklyPct: 92),
                    ]
                ),
                LicensePoolProviderTelemetry(
                    provider: "openai",
                    displayName: "Codex",
                    accounts: [
                        LicensePoolAccountTelemetry(accountId: "x1", label: "Codex 1", ready: true, fiveHourPct: 10, weeklyPct: 18),
                    ]
                ),
            ]
        )

        let tokenDays: [TokenDayTelemetry] = [
            TokenDayTelemetry(day: "2026-12-01", claudeTokens: 200_000, codexTokens: 100_000, agyTokens: 500_000, totalTokens: 800_000, partial: false),
            TokenDayTelemetry(day: "2026-12-05", claudeTokens: 300_000, codexTokens: 150_000, agyTokens: 700_000, totalTokens: 1_150_000, partial: false),
        ]
        let summary30d = TokenSummary30dTelemetry(
            windowDays: 30,
            totalTokens: 5_000_000,
            claudeTokens: 1_200_000,
            codexTokens: 800_000,
            agyTokens: 3_000_000,
            activeDays: 12,
            avgDailyTokens: 416_666,
            days: tokenDays
        )

        let telemetry = FleetTelemetry(
            updatedAt: now.timeIntervalSince1970 * 1000,
            machines: machines,
            gcpBurst: GcpBurstTelemetry(configured: true, running: 0, stopped: 1, hourlyUsd: 0, mtdUsd: 18, capUsd: 226, error: nil, ageS: 10),
            quotas: [],
            licences: [],
            tokenDays: tokenDays,
            weeklyTotalTokens: 1_950_000,
            ledgerReason: nil,
            audioRoute: MacAudioRoute(input: "BlackHole 2ch", output: "BlackHole 2ch", blackholeActive: true, updatedAt: now.timeIntervalSince1970 * 1000),
            quotaBurn: nil,
            tokenSummary30d: summary30d,
            licensePool: pool,
            techStats: TechStatsTelemetry(serverUptimeS: 15_120, serverGitSha: "d36ea53999", herdrOnline: true)
        )

        let snap = DeskSnapshot(
            schemaVersion: "desk-v2-2",
            generatedAt: now.timeIntervalSince1970 * 1000,
            port: 8766,
            portKind: .remote,
            herdrOnline: true,
            herdrError: nil,
            spaces: [blockedSpace, workingSpace, staleSpace],
            decisions: [],
            permissions: [],
            rolloverCandidates: [rollover],
            voice: VoiceEngineStatus(engine: .nativeCli, label: "Native CLI", ready: true, isCloud: false, audioOut: .pcm16, hint: "Ready"),
            telemetry: telemetry
        )

        // 1. Health strip
        let strip = FleetDashboardFormatter.healthStrip(snapshot: snap)
        #expect(strip.minisTitle == "3/3 Online: A1, B2, C3")
        #expect(strip.minisTone == .ok)
        #expect(strip.voiceTitle == "Voice: BlackHole")
        #expect(strip.voiceTone == .ok)
        #expect(strip.serverTitle == "Server d36ea53 · 4h 12m")
        #expect(strip.serverTone == .ok)
        #expect(strip.gcpIsQuiet)
        #expect(strip.gcpTitle == "GCP Spot: 0 VMs")
        #expect(strip.overallTone == .ok)

        // 2. Space review groups
        let groups = FleetDashboardFormatter.reviewGroups(snapshot: snap, now: now)
        #expect(groups.map(\.kind) == [.needsYou, .working, .idleStale])
        #expect(groups[0].rows.map(\.id) == ["webapp"])
        #expect(groups[1].rows.map(\.id) == ["desk-os"])
        #expect(groups[1].rows.first?.latestUpdate == "Editing FleetSummary views")
        #expect(groups[2].rows.map(\.id) == ["ops"])
        #expect(groups[2].rows.first?.showsRolloverButton == true)
        #expect(groups[2].rows.first?.idleAgeText == "2h")

        // 3. Provider cards
        let cards = FleetDashboardFormatter.providerReviewCards(from: telemetry)
        #expect(cards.map(\.summary.displayName) == ["Antigravity", "Claude", "Codex"])

        let agyCard = cards[0]
        #expect(agyCard.statusHeadline == "1/1 Ready")
        #expect(agyCard.statusTone == .ok)
        #expect(agyCard.tokens7d == 1_200_000)
        #expect(agyCard.tokens30d == 3_000_000)

        let claudeCard = cards[1]
        #expect(claudeCard.statusHeadline == "1/2 Ready")
        #expect(claudeCard.statusTone == .warn)
        #expect(claudeCard.degradedSeatCount == 1)
        #expect(claudeCard.has409OrExhaustedIssue == true)
        #expect(claudeCard.tokens7d == 500_000)
        #expect(claudeCard.tokens30d == 1_200_000)
    }
}
