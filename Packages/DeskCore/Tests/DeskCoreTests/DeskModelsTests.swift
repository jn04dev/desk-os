import Foundation
import Testing
@testable import DeskCore

@Suite("DeskModels")
struct DeskModelsTests {
    @Test("Decodes full DeskSnapshot matching @desk-v2/schema")
    func decodeFullDeskSnapshotMatchesV2Schema() throws {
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
              "spaceKey": "athena",
              "workspaceId": "w1",
              "number": 0,
              "label": "ATHENA",
              "isAthena": true,
              "focused": true,
              "status": "waiting",
              "summary": "Standing by for instructions",
              "checklist": [
                { "id": "c1", "text": "Review Phase 3", "status": "in_progress", "source": "live" }
              ],
              "checklistSource": "live",
              "ctxPct": 42,
              "activeOffload": "worker-node-b",
              "paneCount": 1,
              "tabCount": 1,
              "openDecisionCount": 1,
              "blockedCount": 0,
              "local": false,
              "primaryPaneId": "w1:p1",
              "panes": [
                {
                  "paneId": "w1:p1",
                  "workspaceId": "w1",
                  "tabId": "t1",
                  "title": "ATHENA Lead",
                  "agent": "agy",
                  "status": "waiting",
                  "role": "coordinator",
                  "cwd": "/Users/demo/Code",
                  "model": "gemini-4-neon-xhigh",
                  "ctxPct": 42,
                  "quota5h": 18,
                  "quotaWk": 35,
                  "local": false,
                  "focused": true,
                  "updatedAt": 1795840000000
                }
              ],
              "feed": [
                {
                  "id": "f1",
                  "paneId": "w1:p1",
                  "role": "assistant",
                  "text": "All systems green.",
                  "at": "2026-11-27T22:55:00Z",
                  "local": false
                }
              ],
              "artifacts": [
                {
                  "id": "art-1",
                  "spaceKey": "athena",
                  "kind": "html",
                  "title": "System Map v8",
                  "relativePath": "docs/system-map-v8.html",
                  "sizeBytes": 42100,
                  "updatedAt": 1795840000000,
                  "local": false
                }
              ],
              "updatedAt": 1795840000000
            }
          ],
          "decisions": [
            {
              "id": "D-42",
              "space": "DESK IOS",
              "spaceKey": "desk-ios",
              "boundary": "github_repo",
              "paneId": "w9:p1",
              "question": "Create private repo jn04dev/desk-ios?",
              "text": "Create private repo jn04dev/desk-ios?",
              "ifYes": "Push local main branch",
              "ifNo": "Keep commits local",
              "recommendation": "Yes",
              "reason": "Back up work off-machine",
              "yesDefault": "Yes, create private repo",
              "group": 1,
              "groupLabel": "Git & Remotes",
              "status": "open",
              "local": false,
              "since": "2026-11-27T22:50:00Z",
              "answeredBy": null,
              "answer": null,
              "answeredAt": null
            }
          ],
          "permissions": [],
          "rolloverCandidates": [],
          "voice": {
            "engine": "native_cli",
            "label": "Native CLI Voice",
            "ready": true,
            "isCloud": true,
            "audioOut": "pcm16",
            "hint": "Connected via BlackHole"
          },
          "telemetry": {
            "updatedAt": 1795840000000,
            "machines": [
              {
                "label": "host-node-a",
                "isLocal": true,
                "reachable": true,
                "health": "ok",
                "mode": "night",
                "memFreeGb": 9.4,
                "diskFreeGb": 210.5,
                "floorGb": 30,
                "load1m": 2.1,
                "cpus": 10,
                "jobs": 0,
                "suites": 0,
                "containers": 0,
                "agents": {
                  "total": 4,
                  "working": 2,
                  "waiting": 2,
                  "blocked": 0,
                  "idle": 0,
                  "byKind": { "agy": 4, "claude": 0, "codex": 0, "other": 0 }
                },
                "runningWork": ["desk-ios-lead"],
                "error": null,
                "ageS": 1
              }
            ],
            "gcpBurst": {
              "configured": true,
              "running": 0,
              "stopped": 1,
              "hourlyUsd": 0,
              "mtdUsd": 14.2,
              "capUsd": 226,
              "error": null,
              "ageS": 5
            },
            "quotas": [
              {
                "account": "g",
                "label": "Gemini",
                "state": "ok",
                "sessionPct": 14,
                "sessionResetAt": "2026-11-28T03:00:00Z",
                "weekPct": 28,
                "weekResetAt": "2026-12-01T00:00:00Z",
                "ageS": 12,
                "stale": false,
                "reason": null
              }
            ],
            "licences": [],
            "tokenDays": [],
            "weeklyTotalTokens": 12500000,
            "ledgerReason": null,
            "audioRoute": {
              "input": "BlackHole 2ch",
              "output": "BlackHole 16ch",
              "blackholeActive": true,
              "updatedAt": 1795840000000
            }
          }
        }
        """

        let snapshot = try JSONDecoder().decode(DeskSnapshot.self, from: Data(json.utf8))
        #expect(snapshot.schemaVersion == "desk-v2-1")
        #expect(snapshot.portKind == .remote)
        #expect(snapshot.spaces.count == 1)
        #expect(snapshot.spaces[0].primaryPane?.role == .coordinator)
        #expect(snapshot.spaces[0].supportsNativeCliVoice)
        #expect(!snapshot.spaces[0].isPrivateLocal)
        #expect(snapshot.voice.engine == .nativeCli)
        #expect(snapshot.telemetry.audioRoute?.blackholeActive == true)
        #expect(snapshot.telemetry.audioRoute?.input == "BlackHole 2ch")
        #expect(snapshot.openDecisions.count == 1)
    }

    @Test("Decodes VoiceServerEvent and TerminalWsServerMessage")
    func decodeVoiceServerEventsAndPushMessages() throws {
        let readyJSON = """
        {
          "type": "ready",
          "sessionId": "s123",
          "mode": "live",
          "muted": false,
          "speakReplies": true,
          "targetSpaceKey": "athena",
          "targetLabel": "ATHENA",
          "targetPaneId": "w1:p1",
          "engine": { "engine": "native_cli", "label": "Native CLI", "ready": true, "isCloud": true, "audioOut": "pcm16", "hint": "" },
          "idleResetS": 300
        }
        """
        let readyEvent = try JSONDecoder().decode(VoiceServerEvent.self, from: Data(readyJSON.utf8))
        if case .ready(let sessionId, let mode, let muted, _, let key, let label, let paneId, let engine, let idle, let capabilities) = readyEvent {
            #expect(sessionId == "s123")
            #expect(mode == .live)
            #expect(!muted)
            #expect(key == "athena")
            #expect(label == "ATHENA")
            #expect(paneId == "w1:p1")
            #expect(engine.engine == .nativeCli)
            #expect(idle == 300)
            #expect(capabilities.isEmpty)
        } else {
            Issue.record("Expected ready event")
        }

        let termJSON = """
        {"type":"terminal","paneId":"w1:p1","format":"ansi","source":"visible","lines":"\\u001b[32mOK\\u001b[0m","at":12345}
        """
        let termMsg = try JSONDecoder().decode(TerminalWsServerMessage.self, from: Data(termJSON.utf8))
        #expect(termMsg == .terminal(paneId: "w1:p1", format: .ansi, source: .visible, lines: "\u{1B}[32mOK\u{1B}[0m", at: 12345))

        let echoGuardOff = try JSONDecoder().decode(
            VoiceServerEvent.self,
            from: Data(#"{"type":"echo_guard","enabled":false}"#.utf8)
        )
        #expect(echoGuardOff == .echoGuard(enabled: false))

        let echoGuardCmdData = try VoiceCommand.setEchoGuard(false).encodeJSON()
        let echoGuardCmdJSON = try #require(
            try JSONSerialization.jsonObject(with: echoGuardCmdData) as? [String: Any]
        )
        #expect(echoGuardCmdJSON["type"] as? String == "set_echo_guard")
        #expect(echoGuardCmdJSON["enabled"] as? Bool == false)
    }

    @Test("Space is private local if any pane or feed entry is local")
    func spaceIsPrivateLocalIfAnyPaneOrFeedIsLocal() {
        let localPane = Pane(paneId: "w2:p1", workspaceId: "w2", tabId: "t1", title: "Tax", agent: .agy, status: .idle, local: true)
        let space = Space(
            spaceKey: "tax",
            workspaceId: "w2",
            number: 2,
            label: "TAX",
            isAthena: false,
            focused: false,
            status: .idle,
            summary: "",
            checklist: [],
            checklistSource: .live,
            ctxPct: nil,
            activeOffload: nil,
            paneCount: 1,
            tabCount: 1,
            openDecisionCount: 0,
            blockedCount: 0,
            local: false,
            primaryPaneId: "w2:p1",
            panes: [localPane],
            feed: [],
            artifacts: [],
            updatedAt: 0
        )
        #expect(space.isPrivateLocal)
        #expect(!space.supportsNativeCliVoice)
    }

    @Test("Decodes v1.1.5 Technical Dashboard telemetry fields (tokenSummary30d, licensePool, techStats)")
    func decodeTechnicalDashboardTelemetryFields() throws {
        let json = """
        {
          "updatedAt": 1795900000000,
          "machines": [],
          "gcpBurst": {
            "configured": true,
            "running": 1,
            "stopped": 0,
            "hourlyUsd": 0.14,
            "mtdUsd": 45.5,
            "capUsd": 226,
            "error": null,
            "ageS": 4
          },
          "quotas": [],
          "licences": [],
          "tokenDays": [],
          "weeklyTotalTokens": 25000000,
          "ledgerReason": null,
          "tokenSummary30d": {
            "windowDays": 30,
            "totalTokens": 182500000,
            "claudeTokens": 92500000,
            "codexTokens": 50000000,
            "agyTokens": 40000000,
            "activeDays": 22,
            "avgDailyTokens": 8295454.5,
            "peakDay": { "day": "2026-11-28", "totalTokens": 18400000 },
            "days": [
              { "day": "2026-11-28", "claudeTokens": 10400000, "codexTokens": 4000000, "agyTokens": 4000000, "totalTokens": 18400000, "partial": false },
              { "day": "2026-11-29", "claudeTokens": 6000000, "codexTokens": 3000000, "agyTokens": 2000000, "totalTokens": 11000000, "partial": false },
              { "day": "2026-11-30", "claudeTokens": 2000000, "codexTokens": 1000000, "agyTokens": 1500000, "totalTokens": 4500000, "partial": true }
            ],
            "reason": null
          },
          "licensePool": {
            "updatedAt": 1795900000000,
            "error": null,
            "providers": [
              {
                "provider": "anthropic",
                "displayName": "Claude Pool",
                "mode": "pool",
                "readyCount": 2,
                "totalCount": 3,
                "accounts": [
                  {
                    "accountId": "cld-1",
                    "label": "pool-cld-1",
                    "planLabel": "Max 20x",
                    "ready": true,
                    "reason": null,
                    "subscriptionState": "active",
                    "subscriptionExpiresAt": null,
                    "fiveHourPct": 24,
                    "fiveHourResetsAt": "2026-11-30T23:00:00Z",
                    "weeklyPct": 41,
                    "weeklyResetsAt": "2026-12-05T00:00:00Z",
                    "modelPct": 12,
                    "modelResetsAt": null,
                    "bankedResetCount": 2,
                    "cappedModels": [],
                    "observedAt": "2026-11-30T19:00:00Z",
                    "stale": false
                  },
                  {
                    "accountId": "cld-2",
                    "label": "pool-cld-2",
                    "planLabel": "Max 5x",
                    "ready": false,
                    "reason": "Opus 5h limit reached",
                    "subscriptionState": "active",
                    "subscriptionExpiresAt": null,
                    "fiveHourPct": 100,
                    "fiveHourResetsAt": "2026-11-30T21:15:00Z",
                    "weeklyPct": 65,
                    "weeklyResetsAt": null,
                    "modelPct": null,
                    "modelResetsAt": null,
                    "bankedResetCount": 0,
                    "cappedModels": ["opus-5.5"],
                    "observedAt": "2026-11-30T19:00:00Z",
                    "stale": false
                  }
                ]
              },
              {
                "provider": "google",
                "displayName": "Antigravity",
                "mode": "router",
                "readyCount": 1,
                "totalCount": 1,
                "accounts": [
                  {
                    "accountId": "atg-1",
                    "label": "pool-atg-1",
                    "planLabel": "Ultra",
                    "ready": true,
                    "reason": null,
                    "subscriptionState": "expiring",
                    "subscriptionExpiresAt": "2026-12-02T00:00:00Z",
                    "fiveHourPct": 15,
                    "fiveHourResetsAt": null,
                    "weeklyPct": 30,
                    "weeklyResetsAt": null,
                    "modelPct": null,
                    "modelResetsAt": null,
                    "bankedResetCount": null,
                    "cappedModels": [],
                    "observedAt": "2026-11-30T19:00:00Z",
                    "stale": false
                  }
                ]
              }
            ]
          },
          "techStats": {
            "serverUptimeS": 93660,
            "serverGitSha": "dec6ce299999",
            "nodeVersion": "v22.14.0",
            "serverRssMb": 148.6,
            "localWsClients": 2,
            "remoteWsClients": 1,
            "pairedDeviceCount": 3,
            "snapshotRefreshMs": 24.4,
            "spacesTotal": 8,
            "panesByAgent": { "agy": 6, "claude": 2, "codex": 1, "shell": 1, "unknown": 0 },
            "panesByStatus": { "working": 3, "blocked": 1, "waiting": 4, "idle": 2, "stopped": 0, "unknown": 0 },
            "herdrOnline": true,
            "voiceEngine": "native_cli",
            "activeVoiceSessions": 1
          }
        }
        """

        let telemetry = try JSONDecoder().decode(FleetTelemetry.self, from: Data(json.utf8))
        let summary = try #require(telemetry.tokenSummary30d)
        #expect(summary.windowDays == 30)
        #expect(summary.totalTokens == 182_500_000)
        #expect(summary.activeDays == 22)
        #expect(summary.peakDay == TokenPeakDayTelemetry(day: "2026-11-28", totalTokens: 18_400_000))
        #expect(summary.days.count == 3)

        let pool = try #require(telemetry.licensePool)
        #expect(pool.providers.count == 2)
        #expect(pool.totalReadyCount == 3)
        #expect(pool.totalAccountCount == 4)
        #expect(pool.providers[0].provider == "anthropic")
        #expect(pool.providers[0].displayName == "Claude Pool")
        #expect(pool.providers[0].mode == "pool")
        #expect(pool.providers[0].accounts[0].bankedResetCount == 2)
        #expect(pool.providers[0].accounts[1].cappedModels == ["opus-5.5"])
        #expect(pool.providers[1].accounts[0].subscriptionExpiresAt == "2026-12-02T00:00:00Z")

        let stats = try #require(telemetry.techStats)
        #expect(stats.serverUptimeS == 93660)
        #expect(stats.serverGitSha == "dec6ce299999")
        #expect(stats.totalWsClients == 3)
        #expect(stats.pairedDeviceCount == 3)
        #expect(stats.spacesTotal == 8)
        #expect(stats.panesByAgent["agy"] == 6)
        #expect(stats.panesByStatus["working"] == 3)
        #expect(stats.herdrOnline)
        #expect(stats.voiceEngine == "native_cli")
        #expect(stats.activeVoiceSessions == 1)

        // Window switching: 30d uses summary; 7d computes from daily series
        let m30 = FleetDashboardFormatter.tokenWindowMetrics(from: telemetry, windowDays: 30)
        #expect(m30.totalTokens == 182_500_000)
        #expect(m30.peakDay?.day == "2026-11-28")

        let m7 = FleetDashboardFormatter.tokenWindowMetrics(from: telemetry, windowDays: 7)
        #expect(m7.windowDays == 7)
        #expect(m7.totalTokens == 33_900_000)
        #expect(m7.claudeTokens == 18_400_000)
        #expect(m7.codexTokens == 8_000_000)
        #expect(m7.agyTokens == 7_500_000)
        #expect(m7.activeDays == 3)
        #expect(m7.peakDay?.day == "2026-11-28")
    }

    @Test("FleetDashboardFormatter formats version badges, uptime, countdowns, badges, and fallback breakdowns")
    func fleetDashboardFormatterHelpers() {
        #expect(FleetDashboardFormatter.appVersionBadge(shortVersion: "1.1.5") == "v1.1.5")
        #expect(FleetDashboardFormatter.appVersionBadge(shortVersion: "v1.1.5") == "v1.1.5")
        #expect(FleetDashboardFormatter.appVersionBadge(shortVersion: "  ") == nil)
        #expect(FleetDashboardFormatter.appVersionBadge(shortVersion: nil) == nil)

        #expect(FleetDashboardFormatter.formatUptime(45) == "45s")
        #expect(FleetDashboardFormatter.formatUptime(125) == "2m")
        #expect(FleetDashboardFormatter.formatUptime(3900) == "1h 5m")
        #expect(FleetDashboardFormatter.formatUptime(93660) == "1d 2h")

        #expect(FleetDashboardFormatter.formatShortSha("dec6ce299999") == "dec6ce2")
        #expect(FleetDashboardFormatter.formatShortSha(nil) == "--")
        #expect(FleetDashboardFormatter.formatMemoryMb(148.6) == "149 MB")
        #expect(FleetDashboardFormatter.formatMemoryMb(1536) == "1.5 GB")
        #expect(FleetDashboardFormatter.formatLatencyMs(24.4) == "24 ms")
        #expect(FleetDashboardFormatter.formatLatencyMs(1400) == "1.4s")
        #expect(FleetDashboardFormatter.formatVoiceEngine("native_cli") == "Native CLI")
        #expect(FleetDashboardFormatter.formatShortDayLabel("2026-11-30") == "Nov 30")

        let now = Date(timeIntervalSince1970: 1_795_900_000)
        let in45m = ISO8601DateFormatter().string(from: now.addingTimeInterval(45 * 60))
        let in3h15m = ISO8601DateFormatter().string(from: now.addingTimeInterval((3 * 60 + 15) * 60))
        let in2d5h = ISO8601DateFormatter().string(from: now.addingTimeInterval((53 * 60) * 60))
        #expect(FleetDashboardFormatter.formatResetCountdown(isoString: in45m, now: now) == "in 45m")
        #expect(FleetDashboardFormatter.formatResetCountdown(isoString: in3h15m, now: now) == "in 3h 15m")
        #expect(FleetDashboardFormatter.formatResetCountdown(isoString: in2d5h, now: now) == "in 2d 5h")

        let readyAcc = LicensePoolAccountTelemetry(label: "a1", ready: true)
        #expect(FleetDashboardFormatter.accountBadge(for: readyAcc) == LicenseAccountBadge(label: "READY", tone: .ready))

        let cappedAcc = LicensePoolAccountTelemetry(label: "a2", ready: false, fiveHourPct: 100, cappedModels: ["opus"])
        #expect(FleetDashboardFormatter.accountBadge(for: cappedAcc) == LicenseAccountBadge(label: "CAPPED", tone: .capped))

        let expiringAcc = LicensePoolAccountTelemetry(label: "a3", ready: true, subscriptionState: "expiring")
        #expect(FleetDashboardFormatter.accountBadge(for: expiringAcc) == LicenseAccountBadge(label: "EXPIRING", tone: .expiring))

        let expiredAcc = LicensePoolAccountTelemetry(label: "a4", ready: false, subscriptionState: "expired")
        #expect(FleetDashboardFormatter.accountBadge(for: expiredAcc) == LicenseAccountBadge(label: "EXPIRED", tone: .expired))

        let staleAcc = LicensePoolAccountTelemetry(label: "a5", ready: true, stale: true)
        #expect(FleetDashboardFormatter.accountBadge(for: staleAcc) == LicenseAccountBadge(label: "STALE", tone: .stale))

        let pane1 = Pane(paneId: "w1:p1", workspaceId: "w1", tabId: "t1", title: "Lead", agent: .agy, status: .working)
        let pane2 = Pane(paneId: "w1:p2", workspaceId: "w1", tabId: "t2", title: "Sub", agent: .claude, status: .waiting)
        let fallbackSpace = Space(
            spaceKey: "s1",
            workspaceId: "w1",
            number: 1,
            label: "S1",
            isAthena: false,
            focused: true,
            status: .working,
            summary: "",
            checklist: [],
            checklistSource: .live,
            ctxPct: nil,
            activeOffload: nil,
            paneCount: 2,
            tabCount: 2,
            openDecisionCount: 0,
            blockedCount: 0,
            local: false,
            primaryPaneId: "w1:p1",
            panes: [pane1, pane2],
            feed: [],
            artifacts: [],
            updatedAt: 0
        )
        let fallbackSnapshot = DeskSnapshot(
            schemaVersion: "desk-v2-1",
            generatedAt: 0,
            port: 8766,
            portKind: .remote,
            herdrOnline: true,
            herdrError: nil,
            spaces: [fallbackSpace],
            decisions: [],
            permissions: [],
            rolloverCandidates: [],
            voice: .standby,
            telemetry: .empty
        )
        let fb = FleetDashboardFormatter.effectivePaneBreakdowns(snapshot: fallbackSnapshot)
        #expect(fb.spacesTotal == 1)
        #expect(fb.byAgent["agy"] == 1)
        #expect(fb.byAgent["claude"] == 1)
        #expect(fb.byStatus["working"] == 1)
        #expect(fb.byStatus["waiting"] == 1)
    }

    @Test("DeskStore.redactedSnapshotForLockedState preserves tokenSummary30d, licensePool, and techStats")
    @MainActor
    func lockedRedactionPreservesTechnicalDashboardTelemetry() {
        let summary = TokenSummary30dTelemetry(windowDays: 30, totalTokens: 50_000_000, activeDays: 10, avgDailyTokens: 5_000_000)
        let pool = LicensePoolTelemetry(
            updatedAt: 100,
            providers: [
                LicensePoolProviderTelemetry(
                    provider: "anthropic",
                    displayName: "Claude",
                    accounts: [LicensePoolAccountTelemetry(accountId: "c1", label: "pool-c1", ready: true)]
                )
            ]
        )
        let stats = TechStatsTelemetry(
            serverUptimeS: 420,
            serverGitSha: "abc1234",
            spacesTotal: 5,
            panesByAgent: ["agy": 3, "claude": 2],
            panesByStatus: ["working": 2, "waiting": 3],
            herdrOnline: true
        )
        let snap = DeskSnapshot(
            schemaVersion: "desk-v2-1",
            generatedAt: 100,
            port: 8766,
            portKind: .remote,
            herdrOnline: true,
            herdrError: nil,
            spaces: [],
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
                quotaBurn: nil,
                tokenSummary30d: summary,
                licensePool: pool,
                techStats: stats
            )
        )
        let redacted = DeskStore.redactedSnapshotForLockedState(snap)
        #expect(redacted.telemetry.tokenSummary30d == summary)
        #expect(redacted.telemetry.licensePool == pool)
        #expect(redacted.telemetry.techStats?.serverUptimeS == 420)
        #expect(redacted.telemetry.techStats?.serverGitSha == "abc1234")
        #expect(redacted.telemetry.techStats?.herdrOnline == true)
        // Server-wide Space/pane counts are scrubbed while locked so hidden local:true Spaces are never counted
        #expect(redacted.telemetry.techStats?.spacesTotal == 0)
        #expect(redacted.telemetry.techStats?.panesByAgent.isEmpty == true)
        #expect(redacted.telemetry.techStats?.panesByStatus.isEmpty == true)
    }

    @Test("Malformed optional telemetry blocks degrade to nil without failing FleetTelemetry decode")
    func malformedOptionalTelemetryBlocksDegradeGracefully() throws {
        let json = """
        {
          "updatedAt": 1795900000000,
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
          "tokenDays": [
            { "day": "2026-11-10", "claudeTokens": 1000, "codexTokens": 0, "agyTokens": 0, "totalTokens": 1000, "partial": false },
            { "day": "2026-11-29", "claudeTokens": 5000, "codexTokens": 0, "agyTokens": 0, "totalTokens": 5000, "partial": false },
            { "day": "2026-11-30", "claudeTokens": 2000, "codexTokens": 0, "agyTokens": 0, "totalTokens": 2000, "partial": true }
          ],
          "weeklyTotalTokens": 7000,
          "ledgerReason": null,
          "tokenSummary30d": { "windowDays": "bad-string" },
          "licensePool": { "updatedAt": "not-a-number" },
          "techStats": { "panesByAgent": { "agy": "bad-int" } }
        }
        """

        let telemetry = try JSONDecoder().decode(FleetTelemetry.self, from: Data(json.utf8))
        #expect(telemetry.tokenSummary30d == nil)
        #expect(telemetry.licensePool == nil)
        #expect(telemetry.techStats == nil)

        // Legacy fallback filters by calendar date (excluding Nov 10 from 7D window ending Nov 30) and reports 7D
        let m = FleetDashboardFormatter.tokenWindowMetrics(from: telemetry, windowDays: 30)
        #expect(m.windowDays == 7)
        #expect(m.totalTokens == 7000)
        #expect(m.days.count == 2)
        #expect(m.days.first?.day == "2026-11-29")

        // Ready account with informational "limit" text in reason stays READY (not CAPPED)
        let infoAcc = LicensePoolAccountTelemetry(label: "a-info", ready: true, reason: "weekly limit at 40%")
        #expect(FleetDashboardFormatter.accountBadge(for: infoAcc) == LicenseAccountBadge(label: "READY", tone: .ready))
    }

    @Test("Decodes DeskSnapshot.reviewQueue with ISO updatedAt, fault tolerance, and locked redaction")
    @MainActor
    func reviewQueueDecodingFaultToleranceAndRedaction() throws {
        let json = """
        {
          "schemaVersion": "desk-v2-1",
          "generatedAt": 1795900000000,
          "port": 8766,
          "portKind": "remote",
          "herdrOnline": true,
          "herdrError": null,
          "spaces": [
            {
              "spaceKey": "tax",
              "workspaceId": "w-tax",
              "number": 1,
              "label": "TAX",
              "isAthena": false,
              "focused": false,
              "status": "idle",
              "summary": "",
              "checklist": [],
              "checklistSource": "live",
              "ctxPct": null,
              "activeOffload": null,
              "paneCount": 0,
              "tabCount": 1,
              "openDecisionCount": 0,
              "blockedCount": 0,
              "local": true,
              "primaryPaneId": null,
              "panes": [],
              "feed": [],
              "artifacts": [],
              "updatedAt": 1795900000000
            }
          ],
          "decisions": [],
          "permissions": [],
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
            "updatedAt": 0,
            "machines": [],
            "gcpBurst": { "configured": false, "running": 0, "stopped": 0, "hourlyUsd": 0, "mtdUsd": 0, "capUsd": 0, "error": null, "ageS": null },
            "quotas": [],
            "licences": [],
            "tokenDays": [],
            "weeklyTotalTokens": 0,
            "ledgerReason": null
          },
          "reviewQueue": {
            "openCount": 4,
            "highPriorityCount": 2,
            "items": [
              {
                "id": "rq-1",
                "title": "Review design render sheet",
                "subtitle": "v2 west elevation",
                "kind": "decision",
                "source": "auto_decision",
                "status": "open",
                "priority": "high",
                "spaceId": "demo-pilot",
                "spaceLabel": "DEMO PILOT",
                "updatedAt": "2026-11-30T20:00:00Z",
                "local": false
              },
              {
                "id": "rq-2",
                "title": "Secret tax task",
                "kind": "task",
                "source": "manual",
                "status": "open",
                "priority": "high",
                "spaceId": "w-tax",
                "updatedAt": "2026-11-30T20:05:00Z",
                "local": false
              },
              {
                "id": "rq-3",
                "title": "Private local note",
                "kind": "review",
                "source": "manual",
                "status": "open",
                "priority": "normal",
                "updatedAt": "2026-11-30T20:10:00Z",
                "local": true
              },
              {
                "id": "rq-4",
                "title": "Local filesystem review sheet",
                "kind": "review",
                "source": "auto_artifact",
                "status": "open",
                "priority": "normal",
                "spaceId": "demo-pilot",
                "linkPath": "/Users/demo/scratch/report.html",
                "updatedAt": "2026-11-30T20:12:00Z",
                "local": false
              },
              {
                "id": "rq-5",
                "title": "Label-keyed private Space item",
                "kind": "task",
                "source": "manual",
                "status": "open",
                "priority": "high",
                "spaceLabel": "TAX",
                "updatedAt": "2026-11-30T20:13:00Z",
                "local": false
              },
              {
                "id": "rq-6",
                "title": "Future snoozed status item",
                "kind": "task",
                "source": "manual",
                "status": "snoozed",
                "priority": "normal",
                "updatedAt": "2026-11-30T20:14:00Z",
                "local": false
              }
            ]
          }
        }
        """

        let snapshot = try JSONDecoder().decode(DeskSnapshot.self, from: Data(json.utf8))
        let queue = try #require(snapshot.reviewQueue)
        #expect(queue.openCount == 4)
        #expect(queue.highPriorityCount == 2)
        #expect(queue.items.count == 6)
        #expect(queue.items[0].kind == .decision)
        #expect(queue.items[0].updatedAt > 0)
        #expect(queue.items[3].linkPath == "/Users/demo/scratch/report.html")
        #expect(queue.items[5].status == .dismissed)

        // Locked redaction strips local:true, private workspaceId/spaceKey/spaceLabel, AND local linkPath items
        let redacted = DeskStore.redactedSnapshotForLockedState(snapshot)
        let redactedQueue = try #require(redacted.reviewQueue)
        #expect(redactedQueue.items.map(\.id) == ["rq-1", "rq-6"])
        #expect(redactedQueue.openCount == 1)
        #expect(redactedQueue.highPriorityCount == 1)

        // Malformed reviewQueue degrades to nil without failing DeskSnapshot decode
        let malformedJSON = json.replacingOccurrences(of: "\"openCount\": 4", with: "\"openCount\": \"bad\"")
        let degraded = try JSONDecoder().decode(DeskSnapshot.self, from: Data(malformedJSON.utf8))
        #expect(degraded.reviewQueue == nil)
    }

    @Test("Consolidated license providers handle absent google, router_unexposed google, live google pool, expired separation, and personal-only fallback")
    func consolidatedLicenseProvidersCases() throws {
        let neonQuota = QuotaAccountTelemetry(
            account: .g,
            label: "Neon",
            state: .ok,
            sessionPct: 12,
            sessionResetAt: nil,
            weekPct: 24,
            weekResetAt: nil,
            ageS: 10,
            stale: false,
            reason: nil
        )
        let claudeQuota = QuotaAccountTelemetry(
            account: .c,
            label: "Claude (c)",
            state: .ok,
            sessionPct: nil,
            sessionResetAt: nil,
            weekPct: 38,
            weekResetAt: "2026-12-03T02:00:00Z",
            ageS: 60,
            stale: true,
            reason: nil
        )
        let codexQuota = QuotaAccountTelemetry(
            account: .cx,
            label: "Codex (cx)",
            state: .ok,
            sessionPct: nil,
            sessionResetAt: nil,
            weekPct: 0,
            weekResetAt: "2026-12-02T00:00:00Z",
            ageS: 90,
            stale: false,
            reason: nil
        )
        let neonBurn = QuotaBurnWindow(account: .g, label: "Neon", currentPct: 12, burnPctPerHour: 1.5)

        let claudeReadyHigh = LicensePoolAccountTelemetry(
            accountId: "c-high",
            label: "sistema5",
            planLabel: "Max",
            ready: true,
            subscriptionState: "active",
            weeklyPct: 80
        )
        let claudeReadyLow = LicensePoolAccountTelemetry(
            accountId: "c-low",
            label: "alpha",
            planLabel: "Max",
            ready: true,
            subscriptionState: "expiring",
            weeklyPct: 20
        )
        let claudeExpired = LicensePoolAccountTelemetry(
            accountId: "c-exp",
            label: "it2",
            planLabel: "Max",
            ready: false,
            reason: "subscription_expired",
            subscriptionState: "expired",
            weeklyPct: 99
        )
        let codexReady = LicensePoolAccountTelemetry(
            accountId: "x-1",
            label: "seat-1",
            planLabel: "Pro",
            ready: true,
            subscriptionState: "active",
            weeklyPct: 10,
            bankedResetCount: 3
        )

        // Case 1: Legacy router response (anthropic + openai only, no google entry)
        let legacyPool = LicensePoolTelemetry(
            updatedAt: 1_796_160_000_000,
            error: nil,
            providers: [
                LicensePoolProviderTelemetry(
                    provider: "anthropic",
                    displayName: "Claude",
                    mode: "automatic",
                    readyCount: 2,
                    totalCount: 3,
                    accounts: [claudeReadyLow, claudeExpired, claudeReadyHigh]
                ),
                LicensePoolProviderTelemetry(
                    provider: "openai",
                    displayName: "Codex",
                    mode: "automatic",
                    readyCount: 1,
                    totalCount: 1,
                    accounts: [codexReady]
                ),
            ]
        )
        let legacyTelemetry = FleetTelemetry(
            updatedAt: 100,
            machines: [],
            gcpBurst: .empty,
            quotas: [neonQuota, claudeQuota, codexQuota],
            licences: [],
            tokenDays: [],
            weeklyTotalTokens: 0,
            ledgerReason: nil,
            audioRoute: nil,
            quotaBurn: QuotaBurnTelemetry(
                updatedAt: 100,
                windowHours: 5,
                paceMinutes: 30,
                totalTokens5h: 1000,
                spaces: [],
                windows: [neonBurn],
                partial: false
            ),
            tokenSummary30d: nil,
            licensePool: legacyPool,
            techStats: nil
        )

        let legacyRows = FleetDashboardFormatter.consolidatedLicenseProviders(from: legacyTelemetry)
        #expect(legacyRows.map(\.providerKey) == ["google", "anthropic", "openai"])

        let atgLegacy = try #require(legacyRows.first)
        #expect(atgLegacy.displayName == "Antigravity")
        #expect(atgLegacy.isPoolAwaitingRouter)
        #expect(atgLegacy.poolStatusNote == FleetDashboardFormatter.antigravityRouterPendingNote)
        #expect(atgLegacy.personalQuota == neonQuota)
        #expect(atgLegacy.personalBurnWindow == neonBurn)
        #expect(atgLegacy.totalCount == 0)
        #expect(!atgLegacy.hasExpandableAccounts)

        let claudeRow = legacyRows[1]
        #expect(claudeRow.readyCount == 2)
        #expect(claudeRow.totalCount == 3)
        #expect(claudeRow.activeAccounts.map(\.label) == ["sistema5", "alpha"])
        #expect(claudeRow.expiredAccounts.map(\.label) == ["it2"])
        #expect(claudeRow.expiredCount == 1)
        #expect(claudeRow.unavailableActiveCount == 0)
        // Aggregate usage averages active accounts only (80 + 20) / 2 = 50, excluding expired 99% account
        #expect(claudeRow.aggregateUsagePct == 50)
        #expect(claudeRow.maxUsagePct == 80)
        #expect(claudeRow.aggregateMetricLabel == "Wk avg")
        #expect(claudeRow.personalQuota == claudeQuota)

        let codexRow = legacyRows[2]
        #expect(codexRow.readyCount == 1)
        #expect(codexRow.totalCount == 1)
        #expect(codexRow.aggregateUsagePct == 10)
        #expect(codexRow.personalQuota == codexQuota)

        // Case 2: Updated desk-v2 server (google present with mode: "router_unexposed", totalCount: 0)
        let unexposedGoogle = LicensePoolProviderTelemetry(
            provider: "google",
            displayName: "Antigravity",
            mode: "router_unexposed",
            readyCount: 0,
            totalCount: 0,
            accounts: []
        )
        let v2Telemetry = FleetTelemetry(
            updatedAt: 100,
            machines: [],
            gcpBurst: .empty,
            quotas: [neonQuota],
            licences: [],
            tokenDays: [],
            weeklyTotalTokens: 0,
            ledgerReason: nil,
            audioRoute: nil,
            quotaBurn: nil,
            tokenSummary30d: nil,
            licensePool: LicensePoolTelemetry(updatedAt: 100, providers: [legacyPool.providers[0], legacyPool.providers[1], unexposedGoogle]),
            techStats: nil
        )
        let v2Rows = FleetDashboardFormatter.consolidatedLicenseProviders(from: v2Telemetry)
        #expect(v2Rows.first?.isPoolAwaitingRouter == true)
        #expect(v2Rows.first?.mode == nil)
        #expect(v2Rows.first?.poolStatusNote == FleetDashboardFormatter.antigravityRouterPendingNote)

        // Case 3: Live Antigravity pool accounts exposed by router
        let atgAcc1 = LicensePoolAccountTelemetry(accountId: "g-1", label: "neon-pool-1", ready: true, fiveHourPct: 30)
        let atgAcc2 = LicensePoolAccountTelemetry(accountId: "g-2", label: "neon-pool-2", ready: true, fiveHourPct: 50)
        let liveGoogle = LicensePoolProviderTelemetry(
            provider: "google",
            displayName: "Antigravity",
            mode: "automatic",
            readyCount: 2,
            totalCount: 2,
            accounts: [atgAcc1, atgAcc2]
        )
        let liveGoogleTelemetry = FleetTelemetry(
            updatedAt: 100,
            machines: [],
            gcpBurst: .empty,
            quotas: [neonQuota],
            licences: [],
            tokenDays: [],
            weeklyTotalTokens: 0,
            ledgerReason: nil,
            audioRoute: nil,
            quotaBurn: nil,
            tokenSummary30d: nil,
            licensePool: LicensePoolTelemetry(updatedAt: 100, providers: [liveGoogle]),
            techStats: nil
        )
        let liveAtg = try #require(FleetDashboardFormatter.consolidatedLicenseProviders(from: liveGoogleTelemetry).first)
        #expect(!liveAtg.isPoolAwaitingRouter)
        #expect(liveAtg.poolStatusNote == nil)
        #expect(liveAtg.readyCount == 2)
        #expect(liveAtg.totalCount == 2)
        #expect(liveAtg.aggregateUsagePct == 40)
        #expect(liveAtg.aggregateMetricLabel == "5h avg")
        #expect(liveAtg.hasExpandableAccounts)
        #expect(liveAtg.personalQuota == neonQuota)

        // Case 4: No licensePool (personal quotas only) & router error with empty providers
        let personalOnlyTelemetry = FleetTelemetry(
            updatedAt: 100,
            machines: [],
            gcpBurst: .empty,
            quotas: [neonQuota, claudeQuota],
            licences: [],
            tokenDays: [],
            weeklyTotalTokens: 0,
            ledgerReason: nil,
            audioRoute: nil
        )
        let personalRows = FleetDashboardFormatter.consolidatedLicenseProviders(from: personalOnlyTelemetry)
        #expect(personalRows.map(\.providerKey) == ["google", "anthropic"])
        #expect(personalRows.first?.isPoolAwaitingRouter == false)

        // Case 5: Empty telemetry yields empty summaries
        #expect(FleetDashboardFormatter.consolidatedLicenseProviders(from: .empty).isEmpty)

        // Case 6: Provider alias merging, unknown extra provider dedupe, all-expired aggregate nil,
        // unmatched personal quotas (unknown + duplicate canonical), and google automatic with 0 accounts
        let dupNeonQuota = QuotaAccountTelemetry(
            account: .g,
            label: "Neon Secondary",
            state: .ok,
            sessionPct: 5,
            sessionResetAt: nil,
            weekPct: 10,
            weekResetAt: nil,
            ageS: 20,
            stale: false,
            reason: nil
        )
        let unknownQuota = QuotaAccountTelemetry(
            account: .unknown,
            label: "Custom Quota",
            state: .ok,
            sessionPct: 20,
            sessionResetAt: nil,
            weekPct: 40,
            weekResetAt: nil,
            ageS: 5,
            stale: false,
            reason: nil
        )
        let edgePool = LicensePoolTelemetry(
            updatedAt: 200,
            providers: [
                LicensePoolProviderTelemetry(
                    provider: "anthropic",
                    displayName: "Claude",
                    mode: "automatic",
                    accounts: [claudeReadyHigh, claudeExpired]
                ),
                LicensePoolProviderTelemetry(
                    provider: "claude",
                    displayName: "Claude Alias",
                    mode: "automatic",
                    accounts: [claudeReadyHigh, claudeReadyLow]
                ),
                LicensePoolProviderTelemetry(
                    provider: "openai",
                    displayName: "Codex",
                    mode: "automatic",
                    accounts: [
                        LicensePoolAccountTelemetry(
                            accountId: "x-exp",
                            label: "old-codex",
                            ready: false,
                            subscriptionState: "expired",
                            weeklyPct: 95
                        )
                    ]
                ),
                LicensePoolProviderTelemetry(
                    provider: "google",
                    displayName: "Antigravity",
                    mode: "automatic",
                    readyCount: 0,
                    totalCount: 0,
                    accounts: []
                ),
                LicensePoolProviderTelemetry(
                    provider: "CustomVendor",
                    displayName: "Custom Vendor",
                    accounts: [LicensePoolAccountTelemetry(accountId: "v-1", label: "v1", ready: true)]
                ),
                LicensePoolProviderTelemetry(
                    provider: " customvendor ",
                    displayName: "Custom Vendor Dup",
                    accounts: [
                        LicensePoolAccountTelemetry(accountId: "v-1", label: "v1", ready: true),
                        LicensePoolAccountTelemetry(accountId: "v-2", label: "v2", ready: false),
                    ]
                ),
            ]
        )
        let edgeTelemetry = FleetTelemetry(
            updatedAt: 200,
            machines: [],
            gcpBurst: .empty,
            quotas: [neonQuota, dupNeonQuota, unknownQuota],
            licences: [],
            tokenDays: [],
            weeklyTotalTokens: 0,
            ledgerReason: nil,
            audioRoute: nil,
            quotaBurn: nil,
            tokenSummary30d: nil,
            licensePool: edgePool,
            techStats: nil
        )
        let edgeRows = FleetDashboardFormatter.consolidatedLicenseProviders(from: edgeTelemetry)
        #expect(edgeRows.map(\.providerKey) == ["google", "anthropic", "openai", "customvendor"])
        // Explicit google with mode "automatic" and 0 accounts does NOT falsely show pending router note
        #expect(edgeRows[0].isPoolAwaitingRouter == false)
        #expect(edgeRows[0].poolStatusNote == nil)
        // Merged anthropic + claude deduped claudeReadyHigh (3 unique accounts total, 2 ready)
        #expect(edgeRows[1].totalCount == 3)
        #expect(edgeRows[1].readyCount == 2)
        // All-expired codex pool has nil aggregate usage (never computes live average from expired accounts)
        #expect(edgeRows[2].activeAccounts.isEmpty)
        #expect(edgeRows[2].expiredAccounts.count == 1)
        #expect(edgeRows[2].aggregateUsagePct == nil)
        // Duplicate unknown extra providers merged cleanly into a single unique ID
        #expect(edgeRows[3].totalCount == 2)
        #expect(edgeRows[3].readyCount == 1)
        // Unmatched personal quotas preserve both duplicate .g and .unknown quotas
        let unmatched = FleetDashboardFormatter.unmatchedPersonalQuotas(from: edgeTelemetry)
        #expect(unmatched == [dupNeonQuota, unknownQuota])
    }
}
