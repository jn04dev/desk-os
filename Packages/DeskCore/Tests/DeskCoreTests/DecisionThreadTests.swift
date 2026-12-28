import Foundation
import Testing
@testable import DeskCore

/// Threaded decision cards (JND-145): facts, talk, what changed since the last look, and one draft that
/// all devices share.
@Suite("Decision threads (JND-145)")
@MainActor
struct DecisionThreadTests {
    typealias F = DeskChromeStateTests

    // MARK: - Fixtures

    static func thread(ci: String = "14 checks passed", messages: [DecisionMessage] = [], draft: DecisionDraft? = nil) -> DecisionThread {
        DecisionThread(
            decisionId: "d1",
            facts: [DecisionFact(key: "ci", label: "CI", value: ci, tone: .good)],
            factsCheckedAt: 1,
            messages: messages,
            draft: draft
        )
    }

    static func message(_ id: String, _ from: DecisionMessage.Author = .agent) -> DecisionMessage {
        DecisionMessage(id: id, from: from, text: "Text \(id)", at: "2026-12-16T10:00:00Z", local: false)
    }

    static func fleet(_ thread: DecisionThread?, spaceLocal: Bool = false, locks: Bool = false, generatedAt: Double = 1_000) -> DeskSnapshot {
        let base = F.snapshot(
            [F.space("alpha", number: 1, feed: [], openDecisionCount: 1, local: spaceLocal)],
            decisions: [F.decision("d1", spaceKey: "alpha")],
            generatedAt: generatedAt,
            security: locks ? SpaceInboxTests.lockPolicy : .defaultPolicy
        )
        return thread.map { base.replacing(decisionThreads: DecisionThreads([$0])) } ?? base
    }

    // MARK: - Reading

    @Test("Reads the server's thread, and unknown parts cost only themselves")
    func decodes() throws {
        let json = """
        [{"decisionId":"d1","factsCheckedAt":5,"awaitingReply":true,"draft":{"text":"Hi","revision":3,"clientId":"c","local":false},
          "facts":[{"key":"pr","label":"PR","value":"#7","tone":"sparkling"},{"key":"broken"}],
          "messages":[{"id":"m1","from":"person","text":"Why?","at":"2026-12-16T10:00:00Z","local":false},{"id":"m2","from":"robot","text":"","at":"","local":false}]},
         {"facts":[]}]
        """
        let threads = try JSONDecoder().decode(DecisionThreads.self, from: Data(json.utf8))
        #expect(threads.items.count == 1)
        let thread = try #require(threads["d1"])
        #expect(thread.facts == [DecisionFact(key: "pr", label: "PR", value: "#7", tone: .neutral)])
        #expect(thread.messages.map(\.id) == ["m1"] && thread.awaitingReply && thread.draft?.revision == 3)
    }

    @Test("A lock takes the thread of a decision in a private Space away")
    func lock() async throws {
        let store = try await SpaceInboxTests.store(Self.fleet(Self.thread(), locks: true))
        store.installLocalUnlockForTesting()
        store.handleSnapshotEvent(.snapshot(Self.fleet(Self.thread(), spaceLocal: true, locks: true, generatedAt: 1_100)))
        #expect(store.chrome.decisionThreads?["d1"] != nil)
        await store.lockLocalSpaces(notifyServer: false, showFeedback: false)
        #expect(store.chrome.decisionThreads?["d1"] == nil && store.snapshot.decisionThreads?["d1"] == nil)
        await store.snapshotStream.stop()
    }

    @Test("A lock hides what was written while a decision, public now, was private")
    func privatePastOfPublicDecision() {
        let secret = DecisionMessage(id: "m1", from: .agent, text: "secret", at: "2026-12-16T10:00:00Z", local: true)
        let draft = DecisionDraft(text: "secret", revision: 1, clientId: "mac", local: true)
        let thread = Self.thread(messages: [secret, Self.message("m2")], draft: draft)
        let locked = DeskStore.redactedSnapshotForLockedState(Self.fleet(thread)).decisionThreads?["d1"]
        #expect(locked?.messages.map(\.id) == ["m2"])
        #expect(locked != nil && locked?.draft == nil)
    }

    // MARK: - Since you looked

    @Test("Names every fact and answer that is new since the last look, and nothing on the first")
    func changes() {
        let before = Self.thread(ci: "2 checks still running", messages: [Self.message("m1", .person)])
        #expect(DecisionChange.since(nil, in: before).isEmpty)
        let look = DecisionLook(before)
        #expect(DecisionChange.since(look, in: before).isEmpty)
        let after = Self.thread(messages: [Self.message("m1", .person), Self.message("m2"), Self.message("m3", .person)])
        #expect(DecisionChange.since(look, in: after).map(\.text) == ["CI: 2 checks still running, now 14 checks passed", "1 new answer from the agent"])
        // The server keeps a limited number of messages. The one seen last is gone.
        let full = Self.thread(messages: [Self.message("m8"), Self.message("m9")])
        #expect(DecisionChange.since(look, in: full).last?.text == "2 new answers from the agent")
    }

    @Test("Looks survive a restart, but looks at private decisions stay in memory and go with the lock")
    func looks() async throws {
        let name = "desk.test.looks.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = try await SpaceInboxTests.store(Self.fleet(Self.thread(), locks: true), defaults: defaults)
        store.recordLook(at: Self.thread())
        #expect(try await SpaceInboxTests.store(Self.fleet(nil), defaults: defaults).lastLook(atDecision: "d1") == DecisionLook(Self.thread()))

        // The same decision, now in a private Space.
        store.installLocalUnlockForTesting()
        store.handleSnapshotEvent(.snapshot(Self.fleet(Self.thread(ci: "secret"), spaceLocal: true, locks: true, generatedAt: 1_100)))
        store.recordLook(at: Self.thread(ci: "secret"))
        #expect(store.lastLook(atDecision: "d1")?.facts["ci"] == "secret")
        #expect(try await SpaceInboxTests.store(Self.fleet(nil), defaults: defaults).lastLook(atDecision: "d1") == nil)
        // Public again: the public look counts, not the older private one.
        store.handleSnapshotEvent(.snapshot(Self.fleet(Self.thread(), locks: true, generatedAt: 1_200)))
        store.recordLook(at: Self.thread())
        #expect(store.lastLook(atDecision: "d1") == DecisionLook(Self.thread()))
        store.handleSnapshotEvent(.snapshot(Self.fleet(Self.thread(ci: "secret"), spaceLocal: true, locks: true, generatedAt: 1_300)))
        store.recordLook(at: Self.thread(ci: "secret"))
        await store.lockLocalSpaces(notifyServer: false, showFeedback: false)
        #expect(store.lastLook(atDecision: "d1") == nil)
        await store.snapshotStream.stop()
    }

    @Test("A decision that reaches a private Space, or that no live Space has, is private")
    func privateOwner() {
        let card = F.decision("d1", spaceKey: "old-name", paneId: "w-alpha:p2")
        func isPublic(_ spaces: [Space]) -> Bool { F.snapshot(spaces, decisions: [card]).publicDecisionIds == ["d1"] }
        #expect(isPublic([F.space("alpha", number: 1, feed: [])]))
        #expect(!isPublic([F.space("alpha", number: 1, feed: [], local: true)]))
        #expect(!isPublic([F.space("beta", number: 1, feed: [])]))
    }

    // MARK: - The card itself

    /// The card names the public Space BETA. The agent that asked works in ALPHA.
    private static func cardFleet(alphaLocal: Bool, closed: Bool = false) -> DeskSnapshot {
        let card = closed
            ? F.decision("d1", spaceKey: "gone", paneId: "w-gone:p1")
            : F.decision("d1", spaceKey: "beta", paneId: "w-alpha:p1")
        let quote = ChecklistItem(id: "c1", text: "Decision d1: Ship?", status: .blocked, source: .live)
        return F.snapshot(
            [F.space("alpha", number: 1, feed: [], local: alphaLocal), F.space("beta", number: 2, feed: [], checklist: [quote])],
            decisions: [card]
        )
    }

    /// What the floating panel of the Mac says about the card, when it comes up and one snapshot later.
    private static func panel(_ snapshot: DeskSnapshot) -> [String] {
        var overlay = NeedsYouOverlay()
        var tracker = DeskAlertTracker()
        overlay.setDeskInFront(false)
        return (0..<2).flatMap { _ in
            let batch = tracker.ingest(snapshot)
            overlay.ingest(batch, snapshot: snapshot, tracker: tracker)
            return overlay.items.map { "\($0.title): \($0.detail)" }
        }
    }

    private static func queue(_ snapshot: DeskSnapshot, unlocked: Bool) -> [String] {
        let privateKeys = Set(snapshot.spaces.filter(\.isPrivateLocal).map(\.spaceKey))
        return DeskAgendaQueue.make(snapshot: snapshot, privateSpaceKeys: privateKeys, canAccessLocalSpaces: unlocked).decisions.map(\.id)
    }

    @Test("A lock hides the card of an agent in a private Space, whatever Space the card names")
    func cardOfPrivateAgent() throws {
        let fleet = Self.cardFleet(alphaLocal: true)
        let lockedFleet = DeskStore.redactedSnapshotForLockedState(fleet)
        #expect(lockedFleet.spaces.flatMap(\.checklist) == [], "BETA quotes the question in its checklist")
        #expect(lockedFleet.spaces.last?.summary == "Summary beta")
        let locked = try #require(lockedFleet.decisions.first)
        #expect(locked.local && locked.question != "Ship?" && locked.text != "Ship?" && locked.yesDefault == nil)
        #expect(Self.queue(fleet, unlocked: false).isEmpty)
        #expect(Self.queue(fleet, unlocked: true) == ["d1"])

        var tracker = DeskAlertTracker()
        let alert = try #require(tracker.ingest(fleet).newDecisions.first)
        #expect(alert.local && alert.space == "Private Space" && alert.question != "Ship?")
        let general = "Private Space: \(CrossSpaceBlockerEvaluator.privateNotificationBody)"
        #expect(Self.panel(fleet) == [general, general])
    }

    @Test("The card of an agent in a public Space, or of a closed Space, stays visible while locked")
    func cardStaysVisible() throws {
        for fleet in [Self.cardFleet(alphaLocal: false), Self.cardFleet(alphaLocal: true, closed: true)] {
            let locked = DeskStore.redactedSnapshotForLockedState(fleet)
            #expect(locked.decisions == fleet.decisions && locked.spaces.last == fleet.spaces.last)
            #expect(Self.queue(fleet, unlocked: false) == ["d1"])
            var tracker = DeskAlertTracker()
            #expect(tracker.ingest(fleet).newDecisions == fleet.decisions)
            let line = "\(fleet.decisions[0].space): Ship?"
            #expect(Self.panel(fleet) == [line, line])
        }
    }

    // MARK: - The shared draft

    @MainActor private final class Saves {
        var texts: [String] = []
        var works = true
        func composer(delay: Duration = .seconds(60)) -> DecisionComposer {
            DecisionComposer(saveDelay: delay) { text in
                self.texts.append(text)
                return self.works ? self.texts.count : nil
            }
        }
    }

    @Test("Saves a moment after typing, once for a burst of letters")
    func savesTyping() async {
        let saves = Saves()
        let composer = saves.composer(delay: .milliseconds(30))
        composer.edit("H")
        composer.edit("Hello")
        #expect(await F.waitUntil { saves.texts == ["Hello"] })
        await composer.saveNow()
        #expect(saves.texts == ["Hello"], "nothing new to save")
    }

    @Test("Saves run one after the other and are not cancelled by the typing pause, and a failed clear blocks nothing")
    func saveOrder() async {
        var log: [String] = []
        var works = true
        let composer = DecisionComposer(saveDelay: .milliseconds(10)) { text in
            log.append("start \(text)")
            for _ in 0..<5 { await Task.yield() }
            log.append(Task.isCancelled ? "cancelled \(text)" : "end \(text)")
            return works ? log.count : nil
        }
        composer.edit("Hi")
        #expect(await F.waitUntil { log.first == "start Hi" })
        works = false
        #expect(await composer.send { _ in true })
        #expect(log == ["start Hi", "end Hi", "start ", "end "])
        composer.receive(DecisionDraft(text: "From the phone", revision: 99, clientId: "phone"))
        #expect(composer.text == "From the phone")
    }

    @Test("Shows the draft of another device, but never over letters that are not saved")
    func receivesDrafts() async {
        let saves = Saves()
        let composer = saves.composer()
        composer.receive(DecisionDraft(text: "From the phone", revision: 4, clientId: "phone"))
        #expect(composer.text == "From the phone")
        composer.receive(DecisionDraft(text: "Older", revision: 3, clientId: "phone"))
        #expect(composer.text == "From the phone")
        composer.edit("Typed here")
        composer.receive(DecisionDraft(text: "Phone again", revision: 5, clientId: "phone"))
        #expect(composer.text == "Typed here")
        composer.edit(String(repeating: "x", count: 3000))
        #expect(composer.text.count == DecisionComposer.maxCharacters)
    }

    @Test("A card that opens again gets its own saved draft back")
    func ownDraft() {
        let composer = Saves().composer()
        composer.receive(DecisionDraft(text: "Half a thought", revision: 2, clientId: "me"))
        #expect(composer.text == "Half a thought")
    }

    @Test("Sending empties the field and the shared draft. A failed send keeps the text")
    func sending() async {
        let saves = Saves()
        let composer = saves.composer()
        composer.edit("  Why now?  ")
        #expect(await composer.send { _ in false } == false)
        #expect(composer.text == "  Why now?  " && composer.canSend)
        var sent: [String] = []
        #expect(await composer.send { sent.append($0); return true })
        #expect(sent == ["Why now?"] && composer.text.isEmpty && !composer.canSend)
        #expect(saves.texts == [""])
    }

    @Test("A lock empties the field of a private decision, and leaves a public one alone")
    func lockedDraft() async throws {
        let draft = DecisionDraft(text: "Secret", revision: 3, clientId: "phone", local: true)
        let store = try await SpaceInboxTests.store(Self.fleet(Self.thread(), locks: true))
        store.installLocalUnlockForTesting()
        let card = F.decision("d1", spaceKey: "alpha")
        let open = store.makeDecisionComposer(for: card)
        open.edit("Public words")
        store.handleSnapshotEvent(.snapshot(Self.fleet(Self.thread(draft: draft), spaceLocal: true, locks: true, generatedAt: 1_100)))
        let received = store.makeDecisionComposer(for: card)
        received.receive(draft)
        let typed = store.makeDecisionComposer(for: card)
        typed.edit("Typed secret")
        await store.lockLocalSpaces(notifyServer: false, showFeedback: false)
        #expect(open.text == "Public words" && received.text.isEmpty && typed.text.isEmpty)
        received.receive(draft)
        #expect(received.text == "Secret", "the same draft, shown again after the unlock")
        await store.snapshotStream.stop()
    }

    // MARK: - Requests

    @Test("A message to the agent leaves the decision open, and an unsure delivery says so")
    func steering() async throws {
        let transport = MockHTTPTransport()
        let store = try await SpaceInboxTests.store(Self.fleet(Self.thread()), transport: transport)
        transport.handler = { _ in (Data(#"{"ok":true,"uncertain":true}"#.utf8), 200) }
        let card = try #require(store.chrome.agenda.decisions.first)
        #expect(await store.steerDecision(card, text: "Why?"))
        let request = try #require(transport.recordedRequests.first { $0.url?.path == "/api/decisions/d1/steer" })
        let body = try #require(try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: String])
        #expect(body["text"] == "Why?" && body["requestId"]?.isEmpty == false)
        #expect(store.toast?.isError == true)
        #expect(store.chrome.agenda.decisions.count == 1)
    }

    @Test("Drafts go to the server, quietly also when that fails, and never to a server without threads")
    func draftRequests() async throws {
        let transport = MockHTTPTransport()
        transport.handler = { _ in (Data(#"{"ok":true,"thread":{"decisionId":"d1","draft":{"text":"Hi","revision":9,"clientId":"me","local":false}}}"#.utf8), 200) }
        let store = try await SpaceInboxTests.store(Self.fleet(Self.thread()), transport: transport)
        let card = try #require(store.chrome.agenda.decisions.first)
        let composer = store.makeDecisionComposer(for: card)
        composer.edit("Hi")
        await composer.saveNow()
        #expect(SpaceInboxTests.requests(transport, "/api/decisions/d1/draft").count == 1)
        composer.receive(DecisionDraft(text: "Older", revision: 8, clientId: "phone"))
        #expect(composer.text == "Hi")
        transport.handler = { _ in (Data(#"{"ok":false,"error":"Nope"}"#.utf8), 500) }
        composer.edit("Hi there")
        await composer.saveNow()
        #expect(composer.text == "Hi there" && store.toast == nil)

        store.handleSnapshotEvent(.snapshot(Self.fleet(nil, generatedAt: 1_100)))
        let old = store.makeDecisionComposer(for: card)
        let count = transport.recordedRequests.count
        old.edit("Hi")
        await old.saveNow()
        #expect(transport.recordedRequests.count == count)
    }

    // MARK: - The floating panel

    @Test("The panel collects what comes up while Desk is behind, and forgets what was dismissed or seen")
    func overlay() async throws {
        func fleet(_ at: Double, prompts: [String], decisions: [String] = []) -> DeskSnapshot {
            F.snapshot(
                [F.space("alpha", number: 1, status: prompts.isEmpty ? .working : .blocked, feed: [], blockedCount: prompts.count)],
                decisions: decisions.map { F.decision($0, spaceKey: "alpha") },
                permissions: prompts.map { F.permission($0, spaceKey: "alpha") },
                generatedAt: at
            )
        }
        let store = try await SpaceInboxTests.store(fleet(1_000, prompts: ["p1"]))
        #expect(store.needsYouOverlay.items.isEmpty, "Desk is in front")
        store.setDeskInFront(false)
        store.handleSnapshotEvent(.snapshot(fleet(1_100, prompts: ["p1"], decisions: ["d1"])))
        #expect(store.needsYouOverlay.items.map(\.id) == ["d1"], "p1 was there before")
        store.handleSnapshotEvent(.snapshot(fleet(1_200, prompts: ["p2"], decisions: ["d1"])))
        #expect(store.needsYouOverlay.items.map(\.id) == ["space:alpha", "d1"])
        #expect(store.needsYouOverlay.items.first?.title == "ALPHA")

        store.dismissNeedsYou("d1")
        store.handleSnapshotEvent(.snapshot(fleet(1_300, prompts: ["p2"], decisions: ["d1"])))
        #expect(store.needsYouOverlay.items.map(\.id) == ["space:alpha"])
        store.handleSnapshotEvent(.snapshot(fleet(1_400, prompts: [], decisions: ["d1"])))
        #expect(store.needsYouOverlay.items.isEmpty, "it was answered elsewhere")

        store.handleSnapshotEvent(.snapshot(fleet(1_500, prompts: ["p3"], decisions: ["d1"])))
        #expect(store.needsYouOverlay.items.count == 1)
        store.setDeskInFront(true)
        store.setDeskInFront(false)
        #expect(store.needsYouOverlay.items.isEmpty, "it was seen in Desk")
    }

    @Test("The panel names private Spaces only in general words, also when a Space turns private later")
    func overlayPrivacy() async throws {
        func fleet(_ at: Double, blocked: Bool, local: Bool) -> DeskSnapshot {
            F.snapshot(
                [F.space("alpha", number: 1, feed: [], blockedCount: blocked ? 1 : 0, local: local)],
                decisions: blocked ? [F.decision("d1", spaceKey: "alpha")] : [],
                permissions: blocked ? [F.permission("p1", spaceKey: "alpha")] : [],
                generatedAt: at
            )
        }
        let store = try await SpaceInboxTests.store(fleet(1_000, blocked: false, local: false))
        store.setDeskInFront(false)
        store.handleSnapshotEvent(.snapshot(fleet(1_100, blocked: true, local: false)))
        #expect(store.needsYouOverlay.items.map(\.detail).contains("Ship?"))
        store.handleSnapshotEvent(.snapshot(fleet(1_200, blocked: true, local: true)))
        #expect(store.needsYouOverlay.items.count == 2)
        for item in store.needsYouOverlay.items {
            #expect(item.title == "Private Space" && item.detail == CrossSpaceBlockerEvaluator.privateNotificationBody)
        }
    }

    @Test("The panel hides the first line of a decision in a private Space, and has one line for two prompts")
    func overlayNewItems() async throws {
        func fleet(_ at: Double, prompts: [String], decisions: [DecisionCard]) -> DeskSnapshot {
            F.snapshot(
                [F.space("alpha", number: 1, feed: [], blockedCount: prompts.count), F.space("beta", number: 2, feed: [], local: true)],
                decisions: decisions,
                permissions: prompts.map { F.permission($0, spaceKey: "alpha") },
                generatedAt: at
            )
        }
        let store = try await SpaceInboxTests.store(fleet(1_000, prompts: [], decisions: []))
        store.setDeskInFront(false)
        let named = F.decision("d1", spaceKey: "beta"), asked = F.decision("d2", spaceKey: "old-name", paneId: "w-beta:p2")
        store.handleSnapshotEvent(.snapshot(fleet(1_100, prompts: ["p1", "p2"], decisions: [named, asked])))
        #expect(store.needsYouOverlay.items.map(\.id).sorted() == ["d1", "d2", "space:alpha"])
        for item in store.needsYouOverlay.items where item.kind == .decision {
            #expect(item.title == "Private Space" && item.detail == CrossSpaceBlockerEvaluator.privateNotificationBody)
        }
    }
}
