import Foundation
import Testing
@testable import DeskCore

/// Groups in the left rail (JND-182): where a grouped Space stands, what dragging does, what a locked device
/// sees, and that every change is one request whose result arrives with the next snapshot.
@Suite("Space groups (JND-182)")
@MainActor
struct SpaceGroupTests {
    typealias I = SpaceInboxTests

    // MARK: - Fixtures

    static func group(_ name: String, _ privacy: SpaceGroupPrivacy = .members, by: SpaceGroupActor = .user) -> SpaceGroup {
        SpaceGroup(id: "g-\(name)", name: name, createdBy: by, privacy: privacy)
    }

    static func place(_ key: String, _ group: String?, by: SpaceGroupActor = .user) -> SpaceGroupAssignment {
        SpaceGroupAssignment(workspaceId: "w-\(key)", spaceKey: key, groupId: group.map { "g-\($0)" }, assignedBy: by)
    }

    /// beta is blocked, omega has an open decision, gamma works, alpha and delta are done.
    static let standard = SpaceGroupsSummary(
        groups: [group("One"), group("Two"), group("Empty")],
        assignments: [place("delta", "One"), place("alpha", "One", by: .agent), place("gamma", "Two"), place("beta", "Two")]
    )

    static func fleet(
        _ groups: SpaceGroupsSummary? = standard,
        inbox: SpaceInboxSummary = I.inbox(pinned: ["athena"]),
        alphaLocal: Bool = false,
        locks: Bool = false,
        generatedAt: Double = 1_000
    ) -> DeskSnapshot {
        let base = I.fleet(inbox, alphaLocal: alphaLocal, locks: locks, generatedAt: generatedAt)
        return groups.map { base.replacing(spaceGroups: $0) } ?? base
    }

    private static func bodies(_ transport: MockHTTPTransport, _ method: String, _ path: String) throws -> [NSDictionary] {
        try transport.recordedRequests.filter { $0.url?.path == path && $0.httpMethod == method }.map {
            try #require(try JSONSerialization.jsonObject(with: $0.httpBody ?? Data("{}".utf8)) as? NSDictionary)
        }
    }

    // MARK: - Reading

    @Test("Reads the server's groups, and what it does not know counts as private or costs only itself")
    func decodes() throws {
        let json = """
        {"version":1,"groups":[
          {"id":"g1","name":"One","createdBy":"user","privacy":"members"},
          {"id":"g2","name":"Two","createdBy":"robot","privacy":"friends"},{"id":"g3"}],
         "assignments":[{"workspaceId":"w1","spaceKey":"a","groupId":null,"assignedBy":"user"},{"spaceKey":"b"}]}
        """
        let groups = try JSONDecoder().decode(SpaceGroupsSummary.self, from: Data(json.utf8))
        #expect(groups.groups.map(\.id) == ["g1", "g2"])
        #expect(groups.groups[1].privacy == .private && groups.groups[1].createdBy == .agent)
        #expect(groups.assignments == [SpaceGroupAssignment(workspaceId: "w1", spaceKey: "a", groupId: nil, assignedBy: .user)])
    }

    @Test("A delta changes, keeps and clears the groups, and survives encoding")
    func delta() throws {
        let base = Self.fleet(nil)
        let delta = SnapshotDelta(baseSeq: 1, seq: 2, generatedAt: 2, spaceGroups: .value(Self.standard))
        let decoded = try JSONDecoder().decode(SnapshotDelta.self, from: JSONEncoder().encode(delta))
        #expect(decoded == delta)
        let next = base.applying(delta: decoded)
        #expect(next.spaceGroups == Self.standard)
        #expect(!base.isTopLevelSemanticallyEqualIgnoringSpacesAndVolatileMetadata(to: next))
        #expect(next.applying(delta: SnapshotDelta(baseSeq: 2, seq: 3, generatedAt: 3)).spaceGroups == Self.standard)
        #expect(next.applying(delta: SnapshotDelta(baseSeq: 2, seq: 3, generatedAt: 3, spaceGroups: .value(nil))).spaceGroups == nil)
        #expect(next.replacingFeed(forSpaceKey: "alpha", feed: []).spaceGroups == Self.standard)
        let snapshot = try JSONDecoder().decode(DeskSnapshot.self, from: JSONEncoder().encode(next))
        #expect(snapshot.spaceGroups == Self.standard)
    }

    // MARK: - Sections

    @Test("A grouped Space stands in its group, in the fixed order, unless it needs the person")
    func sections() async throws {
        let store = try await I.store(Self.fleet())
        let sections = try #require(store.chrome.inboxSections)
        #expect(sections.pinned == ["athena"])
        #expect(sections.needsYou == ["beta", "omega"])
        #expect(sections.groups?.map(\.name) == ["One", "Two", "Empty"])
        #expect(sections.groups?.map(\.spaceKeys) == [["alpha", "delta"], ["gamma"], []])
        #expect(sections.working.isEmpty)
        // Only the row that stands somewhere else says where it belongs.
        #expect(store.chrome.summary(for: "beta")?.awayFromGroup == "Two")
        #expect(store.chrome.summary(for: "gamma")?.awayFromGroup == nil)
        #expect(store.chrome.summary(for: "gamma")?.groupId == "g-Two")
        #expect(store.chrome.summary(for: "alpha")?.isPlacedByPerson == false)
        #expect(store.chrome.summary(for: "delta")?.isPlacedByPerson == true)
    }

    @Test("Every Space is in exactly one section, whatever the groups say")
    func nothingIsLost() async throws {
        let odd = SpaceGroupsSummary(
            groups: [Self.group("One")],
            assignments: [Self.place("alpha", "Gone"), Self.place("gamma", nil), Self.place("athena", "One"), Self.place("delta", "One")]
        )
        let store = try await I.store(Self.fleet(odd, inbox: I.inbox(pinned: ["athena"], settled: [I.settled("delta")])))
        let sections = try #require(store.chrome.inboxSections)
        let all = sections.pinned + sections.needsYou + sections.working + (sections.groups ?? []).flatMap(\.spaceKeys) + sections.settled.map(\.spaceKey)
        #expect(all.sorted() == store.chrome.sortedSpaces.map(\.spaceKey).sorted())
        #expect(sections.needsYou.contains("alpha") && sections.working == ["gamma"])
        #expect(store.chrome.summary(for: "delta")?.awayFromGroup == "One")
    }

    @Test("The order behind ⌘1 to ⌘9 does not depend on the groups")
    func shortcutOrder() async throws {
        let plain = try await I.store(Self.fleet(nil))
        let grouped = try await I.store(Self.fleet())
        #expect(plain.chrome.sortedSpaces.map(\.spaceKey) == grouped.chrome.sortedSpaces.map(\.spaceKey))
        #expect(plain.chrome.inboxSections?.groups == nil && !plain.hasSpaceGroups && grouped.hasSpaceGroups)
    }

    @Test("A snapshot that moves no Space does not run the rail again, and a renamed group does")
    func quietUpdates() async throws {
        let store = try await I.store(Self.fleet())
        let probe = ObservationProbe()
        probe.track("sections") { _ = store.chrome.inboxSections }
        store.handleSnapshotEvent(.snapshot(Self.fleet(generatedAt: 1_100)))
        #expect(probe.firedNames.isEmpty)
        let renamed = SpaceGroupsSummary(
            groups: [SpaceGroup(id: "g-One", name: "First", createdBy: .user, privacy: .members)],
            assignments: Self.standard.assignments
        )
        store.handleSnapshotEvent(.snapshot(Self.fleet(renamed, generatedAt: 1_200)))
        #expect(probe.firedNames == ["sections"])
    }

    // MARK: - Privacy

    @Test("A lock takes private Spaces, their groups and their names away at once")
    func lock() async throws {
        let groups = SpaceGroupsSummary(
            groups: [Self.group("Shared"), Self.group("Clinic"), Self.group("Named", .private), Self.group("Typed Here", .public)],
            assignments: [Self.place("alpha", "Clinic"), Self.place("gamma", "Shared"), Self.place("delta", "Named")]
        )
        let store = try await I.store(Self.fleet(groups, locks: true))
        store.installLocalUnlockForTesting()
        store.handleSnapshotEvent(.snapshot(Self.fleet(groups, alphaLocal: true, locks: true, generatedAt: 1_100)))
        #expect(store.chrome.inboxSections?.groups?.count == 4)
        await store.lockLocalSpaces(notifyServer: false, showFeedback: false)
        #expect(store.chrome.inboxSections?.groups?.map(\.name) == ["Shared", "Typed Here"])
        #expect(store.chrome.summary(for: "alpha")?.groupId == nil)
        #expect(store.chrome.inboxSections?.needsYou.contains("delta") == true, "it does not tell that it is in a hidden group")
        #expect(store.snapshot.spaceGroups?.groups.map(\.name) == ["Shared", "Typed Here"])
        await store.snapshotStream.stop()
    }

    // MARK: - Drag and drop

    @Test("What is dragged survives as text, and other text is no Space and no group")
    func payload() {
        for item in [RailDragItem.space(workspaceId: "w1A"), .group(id: "g-One")] {
            #expect(RailDragItem(payload: item.payload) == item)
        }
        // The flat list has always sent the bare workspace id.
        #expect(RailDragItem.space(workspaceId: "w1A").payload == "w1A")
    }

    @Test("Dropping a Space puts it into the group or takes it out, and does nothing where nothing would change")
    func dropSpace() async throws {
        let store = try await I.store(Self.fleet())
        func plan(_ key: String, _ target: RailDropTarget) -> RailDropAction? {
            store.railDropAction(for: .space(workspaceId: "w-\(key)"), on: target)
        }
        #expect(plan("gamma", .group(id: "g-One")) == .assign(spaceKey: "gamma", groupId: "g-One"))
        #expect(plan("omega", .group(id: "g-Empty")) == .assign(spaceKey: "omega", groupId: "g-Empty"))
        #expect(plan("gamma", .working) == .assign(spaceKey: "gamma", groupId: nil))
        #expect(plan("gamma", .needsYou) == .assign(spaceKey: "gamma", groupId: nil))
        #expect(plan("gamma", .group(id: "g-Two")) == nil)
        #expect(plan("omega", .working) == nil)
        #expect(plan("gamma", .group(id: "g-Gone")) == nil)
        #expect(plan("nobody", .group(id: "g-One")) == nil)
        // It stands there already: letting go a little lower must not take it out of its group.
        #expect(plan("beta", .needsYou) == nil)
    }

    @Test("Dropping a group on another one gives it that place")
    func dropGroup() async throws {
        let store = try await I.store(Self.fleet())
        func plan(_ id: String, _ target: RailDropTarget) -> RailDropAction? { store.railDropAction(for: .group(id: id), on: target) }
        #expect(plan("g-Empty", .group(id: "g-One")) == .moveGroup(id: "g-Empty", beforeId: "g-One"))
        #expect(plan("g-One", .group(id: "g-Two")) == .moveGroup(id: "g-One", beforeId: "g-Empty"))
        #expect(plan("g-One", .group(id: "g-Empty")) == .moveGroup(id: "g-One", beforeId: nil))
        #expect(plan("g-One", .group(id: "g-One")) == nil)
        #expect(plan("g-One", .needsYou) == nil && plan("g-Gone", .group(id: "g-One")) == nil)
    }

    // MARK: - Actions

    @Test("Each change is one request, in the name of the person")
    func actions() async throws {
        let transport = MockHTTPTransport()
        let store = try await I.store(Self.fleet(), transport: transport)
        transport.handler = { _ in (Data(#"{"ok":true}"#.utf8), 200) }
        let gamma = try #require(store.chrome.summary(for: "gamma"))
        #expect(await store.createGroup(named: "New"))
        #expect(await store.createGroup(named: "For Gamma", with: gamma))
        #expect(await store.renameGroup(id: "g-One", to: "First"))
        #expect(await store.moveGroup(id: "g-One", by: 1))
        #expect(await store.moveGroup(id: "g-Two", by: 1))
        #expect(await store.moveGroup(id: "g-One", by: -1) == false, "it is the first one already")
        #expect(await store.deleteGroup(id: "g-Two"))
        #expect(await store.moveSpace(gamma, toGroup: "g-One"))
        #expect(await store.moveSpace(gamma, toGroup: nil))
        #expect(await store.resetGroup(of: gamma))

        #expect(try Self.bodies(transport, "POST", "/api/space-groups") == [["name": "New"], ["name": "For Gamma", "spaceKey": "gamma"]])
        #expect(try Self.bodies(transport, "PATCH", "/api/space-groups/g-One") == [["name": "First"], ["beforeId": "g-Empty"]])
        #expect(try Self.bodies(transport, "PATCH", "/api/space-groups/g-Two") == [["beforeId": NSNull()]])
        #expect(try Self.bodies(transport, "DELETE", "/api/space-groups/g-Two").count == 1)
        #expect(try Self.bodies(transport, "POST", "/api/spaces/gamma/group") == [
            ["groupId": "g-One", "source": "user"],
            ["groupId": NSNull(), "source": "user"],
            ["auto": true, "source": "user"],
        ])
        #expect(store.toast == nil && store.inboxInFlight.isEmpty)
    }

    @Test("A refusal shows the server's reason and moves nothing")
    func refusal() async throws {
        let transport = MockHTTPTransport()
        let store = try await I.store(Self.fleet(), transport: transport)
        transport.handler = { _ in (Data(#"{"ok":false,"error":"There is already one."}"#.utf8), 409) }
        #expect(await store.createGroup(named: "One") == false)
        #expect(store.toast?.message == "There is already one." && store.toast?.isError == true)
        #expect(store.chrome.inboxSections?.groups?.count == 3)
    }

    @Test("A private Space cannot be moved without access to it")
    func privateMove() async throws {
        let transport = MockHTTPTransport()
        let store = try await I.store(Self.fleet(alphaLocal: true), transport: transport)
        let alpha = try #require(store.chrome.summary(for: "alpha"))
        store.setPairedForTesting(false)
        #expect(await store.moveSpace(alpha, toGroup: "g-Two") == false)
        #expect(await store.createGroup(named: "Secret", with: alpha) == false)
        #expect(try Self.bodies(transport, "POST", "/api/spaces/alpha/group").isEmpty)
        #expect(try Self.bodies(transport, "POST", "/api/space-groups").isEmpty)
    }

    // MARK: - Collapsing

    @Test("Each device remembers which groups it folded, by id, so a rename changes nothing")
    func collapse() async throws {
        let name = "desk.test.groups.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = try await I.store(Self.fleet(), defaults: defaults)
        #expect(store.railPreferences.collapsedGroupIds.isEmpty)
        store.setRailPreferences(store.railPreferences.togglingGroup("g-One"))
        store.setRailPreferences(store.railPreferences.togglingGroup("g-Two"))
        store.setRailPreferences(store.railPreferences.togglingGroup("g-Two"))
        let again = try await I.store(Self.fleet(), defaults: defaults)
        #expect(again.railPreferences.collapsedGroupIds == ["g-One"])
    }

    @Test("A group says how many of its Spaces finished unseen, for when it is folded")
    func unread() async throws {
        let store = try await I.store(Self.fleet())
        let one = try #require(store.chrome.inboxSections?.groups?.first)
        let expected = one.spaceKeys.filter { store.chrome.summary(for: $0)?.attention == .doneUnread }.count
        #expect(expected > 0 && one.unreadCount == expected)
        #expect(store.chrome.inboxSections?.groups?[1].unreadCount == 0)
    }
}
