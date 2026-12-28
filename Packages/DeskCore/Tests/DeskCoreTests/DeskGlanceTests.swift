import Foundation
import Testing
@testable import DeskCore

/// What the iPhone widget gets to see (JND-146).
@Suite("Widget glance (JND-146)")
@MainActor
struct DeskGlanceTests {
    typealias A = AttendanceAlertTests
    typealias F = DeskChromeStateTests

    static let now = A.start

    @Test("Counts blocked Spaces and open decisions, with the blocked Space on top")
    func counts() throws {
        let glance = try #require(DeskGlance(A.fleet(macActive: nil), now: Self.now))
        #expect(glance.needsYou == 2)
        #expect(glance.top?.kind == .blocked && glance.top?.space == "BETA")
        #expect(glance.top?.detail.contains("Deploy the secret thing?") == true)

        let onlyDecision = try #require(DeskGlance(A.fleet(macActive: nil, prompt: nil, betaBlocked: false), now: Self.now))
        #expect(onlyDecision.needsYou == 1 && onlyDecision.top == .init(kind: .decision, space: "OMEGA", detail: "Ship?"))

        let calm = try #require(DeskGlance(A.fleet(macActive: nil, prompt: nil, decision: false, betaBlocked: false), now: Self.now))
        #expect(calm.needsYou == 0 && calm.top == nil)
        #expect(DeskGlance(.empty, now: Self.now) == nil)
    }

    @Test("The Space that waits longest is on top, and a settled one does not count")
    func order() throws {
        let spaces = [("late", "2026-12-16T09:50:00Z"), ("early", "2026-12-16T09:10:00Z"), ("gone", "2026-12-16T08:00:00Z")].enumerated().map {
            F.space($1.0, number: $0 + 1, status: .blocked, feed: [], blockedCount: 1, blockedSince: $1.1)
        }
        let settled = [SettledSpace(workspaceId: "w-gone", spaceKey: "gone", outcome: .paused, settledAt: "2026-12-16T10:00:00Z", entryId: "e")]
        let snap = F.snapshot(spaces).replacing(inbox: SpaceInboxSummary(pinnedWorkspaceIds: [], settled: settled, calendarRevision: 1))
        let glance = try #require(DeskGlance(snap, now: Self.now))
        #expect(glance.needsYou == 2 && glance.top?.space == "EARLY")
    }

    @Test("No word of a private Space reaches the file, also while the app is unlocked")
    func privacy() throws {
        let secret = F.space("tax-2026", number: 2, status: .blocked, feed: [], lastLine: "secret line", blockedCount: 1, local: true)
        let prompt = PermissionPrompt(
            id: "p", spaceKey: "tax-2026", spaceLabel: "TAX-2026", paneId: "w-tax-2026:p1", agent: .claude,
            promptText: "Upload secret return?", kind: .approval, detectedAt: 1, local: false, options: nil, allowOther: true
        )
        // The card itself does not say that it is private. Its Space does.
        let snap = F.snapshot([secret], decisions: [F.decision("secret-id", spaceKey: "tax-2026")], permissions: [prompt])
        let glance = try #require(DeskGlance(snap, now: Self.now))
        #expect(glance.needsYou == 2 && glance.top?.space == "Private Space")

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("glance-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = DeskGlanceFile(folder: folder)
        file.write(glance)
        #expect(file.read() == glance)
        func hasNoPrivateWord() throws -> Bool {
            let raw = try String(contentsOf: folder.appendingPathComponent("glance.json"), encoding: .utf8).lowercased()
            return !["tax", "secret", "upload", "ship"].contains { raw.contains($0) }
        }
        #expect(try hasNoPrivateWord())

        // A blocked Space goes first, so only without one the decision itself is on top.
        let calm = F.space("tax-2026", number: 2, feed: [], lastLine: "secret line", local: true)
        let decision = try #require(DeskGlance(F.snapshot([calm], decisions: [F.decision("secret-id", spaceKey: "tax-2026")]), now: Self.now))
        #expect(decision.needsYou == 1 && decision.top?.kind == .decision && decision.top?.space == "Private Space")
        file.write(decision)
        #expect(try hasNoPrivateWord())
        file.write(nil)
        #expect(file.read() == nil)
    }

    @Test("The widget is drawn again for news, and otherwise only every ten minutes")
    func redraws() {
        let first = DeskGlance(needsYou: 1, top: nil, updatedAt: Self.now)
        #expect(first.isWorthShowing(after: nil))
        #expect(!DeskGlance(needsYou: 1, top: nil, updatedAt: Self.now + 599).isWorthShowing(after: first))
        #expect(DeskGlance(needsYou: 1, top: nil, updatedAt: Self.now + 600).isWorthShowing(after: first))
        #expect(DeskGlance(needsYou: 2, top: nil, updatedAt: Self.now + 1).isWorthShowing(after: first))
    }

    @Test("Finds the shared folder under the name that a sideloading store gave it")
    func group() {
        let own = "group.dev.jn04.desk"
        #expect(DeskGlanceFile.appGroup(info: [:]) == nil)
        #expect(DeskGlanceFile.appGroup(info: ["DeskAppGroup": own]) == own)
        #expect(DeskGlanceFile.appGroup(info: ["DeskAppGroup": own, "ALTAppGroups": ["group.other", "\(own).TEAM"]]) == "\(own).TEAM")
    }

    @Test("The widget loses a Space at once when it turns private or closes; a server that says nothing changes nothing")
    func storeClears() async throws {
        let store = try await SpaceInboxTests.store(.empty)
        var seen: [DeskGlance?] = []
        store.onGlance = { seen.append($0) }
        func show(_ spaces: [Space], herdrOnline: Bool = true, at time: Double) {
            store.handleSnapshotEvent(.snapshot(F.snapshot(spaces, generatedAt: time, herdrOnline: herdrOnline)))
        }
        func tax(local: Bool) -> Space { F.space("tax", number: 1, status: .blocked, feed: [], blockedCount: 1, local: local) }
        show([tax(local: false)], at: 1_100)
        #expect(seen.last??.top?.space == "TAX")
        show([tax(local: true)], at: 1_200)
        #expect(seen.last??.needsYou == 1 && seen.last??.top?.space == "Private Space")
        show([], at: 1_300)
        #expect(seen.last??.needsYou == 0 && seen.last??.top == nil && seen.count == 3)
        show([], herdrOnline: false, at: 1_400)
        #expect(seen.count == 3)
    }

    @Test("The store hands on each new glance, and nil once the phone is unpaired")
    func store() async throws {
        let store = try await SpaceInboxTests.store(.empty)
        var seen: [Int?] = []
        store.onGlance = { seen.append($0?.needsYou) }
        store.handleSnapshotEvent(.snapshot(A.fleet(macActive: true, generatedAt: 1_100)))
        store.handleSnapshotEvent(.snapshot(A.fleet(macActive: true, generatedAt: 1_150)))
        store.handleSnapshotEvent(.snapshot(A.fleet(macActive: true, decision: false, generatedAt: 1_200)))
        await store.unpair()
        #expect(seen == [2, 1, nil])
    }
}
