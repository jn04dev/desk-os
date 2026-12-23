import Foundation
import Testing
@testable import DeskCore

/// Private Spaces can be locked from elsewhere (another device, the Mac itself), which this app learns from
/// a snapshot alone. That has to clear as much as locking them here.
@Suite("A lock that arrives with a snapshot clears every private copy", .timeLimit(.minutes(1)))
@MainActor
struct LockScrubTests {
    typealias Privacy = HiddenModePrivacyTests
    private static let securityPath = "/api/settings/security"

    enum Tightening: String, CaseIterable, Sendable {
        /// The policy went from Off to 15 minutes; the snapshot already carries placeholders.
        case policyWithPlaceholders
        /// As above, but the snapshot was put together just before the server began to hide content.
        case policyWithContent
        /// The policy was on and unlocked all along; the server no longer accepts the unlock.
        case unlockRefused
    }

    /// `snapshot` as the server sends it to a device that may not see private content.
    static func hiddenByServer(_ snapshot: DeskSnapshot) throws -> DeskSnapshot {
        var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot)) as? [String: Any])
        json["spaces"] = (json["spaces"] as? [[String: Any]])?.map { space -> [String: Any] in
            guard space["local"] as? Bool == true else { return space }
            var space = space
            space["summary"] = "Private local Space (content hidden on remote view)"
            space["lastLine"] = nil
            space["gitBranch"] = nil
            space["panes"] = (space["panes"] as? [[String: Any]])?.map {
                $0.merging(["title": "[Private local pane]", "cwd": NSNull(), "local": true]) { $1 }
            }
            space["feed"] = (space["feed"] as? [[String: Any]])?.map {
                $0.merging(["text": "[Private local message hidden on remote view]", "local": true]) { $1 }
            }
            return space
        }
        return try JSONDecoder().decode(DeskSnapshot.self, from: JSONSerialization.data(withJSONObject: json))
    }

    @Test("Everything private is gone before the snapshot call returns", arguments: Tightening.allCases)
    func serverTighteningClearsAtOnce(tightening: Tightening) async throws {
        let before: LocalLockMode = tightening == .unlockRefused ? .timeout15m : .off
        let (store, _) = try await HeldTransport.makeStore(
            applying: Privacy.fleet(tag: "0", policy: before, generatedAt: 1_000, vaultPreview: false),
            hiddenInterval: 60
        )
        if tightening == .unlockRefused { store.installLocalUnlockForTesting(expiresAt: .now.addingTimeInterval(900)) }
        store.selectedSpaceKey = "alpha"
        store.setComposerDraft("private draft", for: "vault")
        store.setComposerDraft("open draft", for: "alpha")
        let cache = HiddenContentCache<[String]>()
        _ = cache.content(isShown: true, store: store) { store.feedSlice(for: "vault").items.map(\.text) }
        let key = FeedTextKey(text: "\(Privacy.marker)\(tightening)", fontSize: 14, isDark: true)
        #expect(try !Privacy.leakedText(store).isEmpty)

        // Hidden: one snapshot is applied, the next is held back.
        store.setAppPresentation(.hidden)
        for n in 1...2 {
            store.handleSnapshotEvent(.snapshot(Privacy.fleet(tag: "\(n)", policy: before, generatedAt: 1_000 + Double(n), vaultPreview: true)))
        }
        #expect(store.hasPendingHiddenSnapshot)
        store.setAppPresentation(.visible)
        #expect(store.backgroundMergeMemoCount > 0)

        let revision = store.privateContentRevision
        let unlockGeneration = store.localUnlockGeneration
        _ = FeedFinishedTextStore.shared.text(for: key) { NSAttributedString(string: key.text) }
        #expect(cache.holdsContent)

        let content = Privacy.fleet(tag: "3", policy: .timeout15m, generatedAt: 2_000, vaultPreview: true)
        let incoming = tightening == .policyWithContent ? content : try Self.hiddenByServer(content)
        store.handleSnapshotEvent(.snapshot(incoming))

        // No `await` since: no view body and no task has run.
        #expect(!cache.holdsContent)
        #expect(!FeedFinishedTextStore.shared.holds(key))
        #expect(try Privacy.leakedText(store).isEmpty)
        #expect(store.localLockMode == .timeout15m)
        #expect(!store.isLocalUnlocked)
        #expect(store.privateContentRevision != revision)
        #expect(store.localUnlockGeneration != unlockGeneration)
        #expect(!store.hasPendingHiddenSnapshot)
        #expect(store.composerDraft(for: "vault").isEmpty)
        #expect(store.composerDraft(for: "alpha") == "open draft")

        // The full private feed held from before must not come back with the next three-message preview.
        let lockedRevision = store.privateContentRevision
        store.handleSnapshotEvent(.snapshot(try Self.hiddenByServer(
            Privacy.fleet(tag: "4", policy: .timeout15m, generatedAt: 3_000, vaultPreview: true)
        )))
        #expect(try Privacy.leakedText(store).isEmpty)
        #expect(store.privateContentRevision == lockedRevision, "locked already: nothing more to clear")
        await store.snapshotStream.stop()
    }

    @Test("The snapshot that locks is redacted even when only part of it still shows private content")
    func partlyHiddenSnapshotIsRedacted() async throws {
        typealias F = DeskChromeStateTests
        let (store, _) = try await HeldTransport.makeStore(
            applying: Privacy.fleet(tag: "0", policy: .off, generatedAt: 1_000, vaultPreview: false)
        )
        let hidden = try Self.hiddenByServer(Privacy.fleet(tag: "1", policy: .timeout15m, generatedAt: 2_000, vaultPreview: false))
        let prompt = PermissionPrompt(
            id: "perm", spaceKey: "vault", spaceLabel: "VAULT", paneId: "w-vault:p1", agent: .claude,
            promptText: "\(Privacy.marker)prompt", kind: .approval, detectedAt: 1, local: true
        )
        store.handleSnapshotEvent(.snapshot(F.snapshot(
            hidden.spaces, permissions: [prompt], generatedAt: 2_000, security: hidden.resolvedSecurity
        )))
        #expect(try Privacy.leakedText(store).isEmpty)
        #expect(store.snapshot.permissions.isEmpty)
        await store.snapshotStream.stop()
    }

    @Test("A Space with one hidden message among open ones locks once, not with every snapshot")
    func singleHiddenMessage() async throws {
        typealias F = DeskChromeStateTests
        func fleet(hidden: Bool, generatedAt: Double) -> DeskSnapshot {
            F.snapshot(
                [
                    F.space("athena", number: 0, isAthena: true, feed: F.feed("athena")),
                    F.space("mixed", number: 1, feed: [
                        F.item("m-1", "open message"),
                        F.item("m-2", hidden ? "[Private local message hidden on remote view]" : "\(Privacy.marker)message", local: true),
                    ]),
                ],
                generatedAt: generatedAt,
                security: SnapshotSecurityPolicy(localLockMode: .timeout15m, requireBiometricStepUp: false)
            )
        }
        for startsHidden in [true, false] {
            let (store, _) = try await HeldTransport.makeStore(applying: fleet(hidden: startsHidden, generatedAt: 1_000))
            for n in 1...4 {
                store.handleSnapshotEvent(.snapshot(fleet(hidden: true, generatedAt: 1_000 + Double(n))))
                #expect(store.privateContentRevision == (startsHidden ? 0 : 1), "snapshot \(n)")
                #expect(try Privacy.leakedText(store).isEmpty)
            }
            // The open part is as the server sent it.
            #expect(store.liveSpace(forKey: "mixed")?.summary == "Summary mixed")
            #expect(store.liveSpace(forKey: "mixed")?.feed.first?.text == "open message")
            await store.snapshotStream.stop()
        }
    }

    @Test("A Space that stays hidden does not lock again with every snapshot")
    func hiddenSpaceLocksOnce() async throws {
        let (store, _) = try await HeldTransport.makeStore(
            applying: Privacy.fleet(tag: "0", policy: .off, generatedAt: 1_000, vaultPreview: false)
        )
        for n in 1...4 {
            store.handleSnapshotEvent(.snapshot(try Self.hiddenByServer(
                Privacy.fleet(tag: "\(n)", policy: .timeout15m, generatedAt: 1_000 + Double(n), vaultPreview: false)
            )))
            #expect(store.privateContentRevision == 1, "snapshot \(n)")
        }
        await store.snapshotStream.stop()
    }

    @Test("What the old connection still had to say is dropped, and the stream starts over")
    func oldConnectionIsDropped() async throws {
        let socket = MockWebSocketTask()
        socket.pushIncoming(try Privacy.encodeWsSnapshot(
            Privacy.fleet(tag: "0", policy: .off, generatedAt: 1_000, vaultPreview: false)
        ))
        let factory = CountingSocketFactory(first: socket)
        let store = DeskStore(
            auth: try await Privacy.makePairedAuth(),
            transport: HeldTransport(),
            wsFactory: factory,
            audioEngine: MockAudioDuplexEngine(),
            defaults: UserDefaults(suiteName: "LockScrub-\(UUID().uuidString)")!,
            startupSnapshotFallbackDelay: 0.5
        )
        await store.bootstrap()
        #expect(try !Privacy.leakedText(store).isEmpty)

        socket.pushIncoming(try Privacy.encodeWsSnapshot(
            Privacy.fleet(tag: "1", policy: .timeout15m, generatedAt: 2_000, vaultPreview: false)
        ))
        socket.pushIncoming(try Privacy.encodeWsSnapshot(
            Privacy.fleet(tag: "2", policy: .timeout15m, generatedAt: 3_000, vaultPreview: false)
        ))
        #expect(await pollUntil { factory.count == 2 })
        #expect(store.localLockMode == .timeout15m)
        #expect(try Privacy.leakedText(store).isEmpty)
        await store.snapshotStream.stop()
    }

    @Test("A newer local unlock stops a stale server-tightening Task from tearing down the new stream")
    func staleServerTighteningTaskDoesNotUndoNewUnlock() async throws {
        let socket = MockWebSocketTask()
        socket.pushIncoming(try Privacy.encodeWsSnapshot(
            Privacy.fleet(tag: "0", policy: .off, generatedAt: 1_000, vaultPreview: false)
        ))
        let factory = CountingSocketFactory(first: socket)
        let store = DeskStore(
            auth: try await Privacy.makePairedAuth(),
            transport: HeldTransport(),
            wsFactory: factory,
            audioEngine: MockAudioDuplexEngine(),
            defaults: UserDefaults(suiteName: "LockScrubRace-\(UUID().uuidString)")!,
            startupSnapshotFallbackDelay: 0.5
        )
        await store.bootstrap()
        #expect(factory.count == 1)

        // Policy tightens synchronously and queues the async lock cleanup Task; a newer unlock completes
        // before that Task runs, bumping localUnlockGeneration.
        store.handleSnapshotEvent(.snapshot(try Self.hiddenByServer(
            Privacy.fleet(tag: "1", policy: .timeout15m, generatedAt: 2_000, vaultPreview: false)
        )))
        store.installLocalUnlockForTesting(expiresAt: .now.addingTimeInterval(900))
        try await Task.sleep(for: .milliseconds(80))

        #expect(store.isLocalUnlocked)
        #expect(factory.count == 1, "stale lock Task must not reconnect over the newer unlock")
        await store.snapshotStream.stop()
    }

    @Test("A Space that turns private and is hidden at once leaves nothing of its open content behind")
    func spaceTurnsPrivateWhileLocked() async throws {
        typealias F = DeskChromeStateTests
        func fleet(isPrivate: Bool, generatedAt: Double) -> DeskSnapshot {
            F.snapshot(
                [
                    F.space("athena", number: 0, isAthena: true, feed: F.feed("athena")),
                    F.space(
                        "vault",
                        number: 1,
                        feed: (isPrivate ? 27..<30 : 0..<30).map { F.item("v-\($0)", "\(Privacy.marker)\($0)", local: isPrivate) },
                        local: isPrivate,
                        feedTotalCount: 30,
                        feedTruncated: isPrivate
                    ),
                ],
                generatedAt: generatedAt,
                security: SnapshotSecurityPolicy(localLockMode: .timeout15m, requireBiometricStepUp: false)
            )
        }
        let (store, _) = try await HeldTransport.makeStore(applying: fleet(isPrivate: false, generatedAt: 1_000))
        _ = store.feedSlice(for: "vault")
        store.setComposerDraft("draft", for: "vault")
        store.handleSnapshotEvent(.snapshot(try Self.hiddenByServer(fleet(isPrivate: true, generatedAt: 2_000))))
        #expect(try Privacy.leakedText(store).isEmpty)
        #expect(store.composerDraft(for: "vault").isEmpty)
        await store.snapshotStream.stop()
    }

    @Test("Nothing is cleared by the first snapshot, by an unchanged or loosened policy, or on the Mac Desk runs on")
    func ordinarySnapshotsClearNothing() async throws {
        let (store, _) = try await HeldTransport.makeStore(
            applying: Privacy.fleet(tag: "0", policy: .timeout15m, generatedAt: 1_000, vaultPreview: false)
        )
        #expect(store.privateContentRevision == 0)
        #expect(try !Privacy.leakedText(store).isEmpty)
        for (n, policy) in [LocalLockMode.timeout15m, .background, .off].enumerated() {
            store.handleSnapshotEvent(.snapshot(
                Privacy.fleet(tag: "\(n)", policy: policy, generatedAt: 2_000 + Double(n), vaultPreview: false)
            ))
            #expect(store.privateContentRevision == 0, "\(policy)")
            #expect(try !Privacy.leakedText(store).isEmpty, "\(policy)")
        }
        await store.snapshotStream.stop()
    }

    @Test("The snapshot with the new policy may arrive before the reply to the settings change")
    func snapshotBeforeSettingsReply() async throws {
        let (store, transport) = try await HeldTransport.makeStore(
            applying: Privacy.fleet(tag: "0", policy: .off, generatedAt: 1_000, vaultPreview: false)
        )
        let cache = HiddenContentCache<[String]>()
        _ = cache.content(isShown: true, store: store) { store.feedSlice(for: "vault").items.map(\.text) }

        transport.holdNext(Self.securityPath)
        let change = Task { await store.setLocalLockMode(.timeout15m) }
        #expect(await transport.waitForHeld(Self.securityPath))
        store.handleSnapshotEvent(.snapshot(Privacy.fleet(tag: "1", policy: .timeout15m, generatedAt: 2_000, vaultPreview: false)))
        #expect(!cache.holdsContent)
        #expect(try Privacy.leakedText(store).isEmpty)

        // Another one from before the server began to hide content; the reply has to clear that too.
        store.handleSnapshotEvent(.snapshot(Privacy.fleet(tag: "2", policy: .timeout15m, generatedAt: 2_100, vaultPreview: false)))
        transport.release(Self.securityPath, json: #"{"ok":true,"localLockMode":"timeout_15m","requireBiometricStepUp":false}"#)
        await change.value
        #expect(store.localLockMode == .timeout15m)
        #expect(try Privacy.leakedText(store).isEmpty)
        await store.snapshotStream.stop()
    }

    @Test("A hidden view that never draws again holds nothing after a lock or an unpair, and is not kept alive", arguments: ["lock", "unpair"])
    func hiddenCopyGoesWithoutABodyRun(path: String) async throws {
        let (store, _) = try await HeldTransport.makeStore(
            applying: Privacy.fleet(tag: "0", policy: .timeout15m, generatedAt: 1_000, vaultPreview: false)
        )
        let caches = (0..<3).map { _ in HiddenContentCache<[String]>() }
        var closed: HiddenContentCache<[String]>? = HiddenContentCache()
        weak let closedReference = closed
        for cache in caches + [closed!] {
            _ = cache.content(isShown: true, store: store) { store.feedSlice(for: "vault").items.map(\.text) }
        }
        closed = nil
        #expect(closedReference == nil)
        #expect(caches.map(\.holdsContent) == [true, true, true])

        if path == "lock" {
            await store.lockLocalSpaces(notifyServer: false, showFeedback: false)
        } else {
            await store.unpair()
        }
        #expect(caches.map(\.holdsContent) == [false, false, false])
        await store.snapshotStream.stop()
    }

    @Test("A hidden private row that is restyled after a lock puts nothing back into the shared store")
    func restyledPrivateRowStaysOutOfTheSharedStore() async throws {
        let (store, _) = try await HeldTransport.makeStore(
            applying: Privacy.fleet(tag: "0", policy: .off, generatedAt: 1_000, vaultPreview: false)
        )
        let text = "\(Privacy.marker)restyled"
        func key(isDark: Bool) -> FeedTextKey { FeedTextKey(text: text, fontSize: 14, isDark: isDark) }
        func style(isDark: Bool, isPrivate: Bool) -> String {
            FeedFinishedTextStore.shared.text(for: key(isDark: isDark), isPrivate: isPrivate) {
                NSAttributedString(string: text)
            }.attributed.string
        }
        // Shown while its Space was still open, then again as a private row.
        _ = style(isDark: true, isPrivate: false)
        #expect(FeedFinishedTextStore.shared.holds(key(isDark: true)))
        #expect(style(isDark: true, isPrivate: true) == text)
        #expect(!FeedFinishedTextStore.shared.holds(key(isDark: true)))

        store.handleSnapshotEvent(.snapshot(Privacy.fleet(tag: "1", policy: .timeout15m, generatedAt: 2_000, vaultPreview: false)))
        #expect(style(isDark: false, isPrivate: true) == text)
        #expect(!FeedFinishedTextStore.shared.holds(key(isDark: false)))
        await store.snapshotStream.stop()
    }
}

/// Hands out `first`, then silent sockets.
private final class CountingSocketFactory: DeskWebSocketFactory, @unchecked Sendable {
    private let lock = NSLock()
    private let first: MockWebSocketTask
    private var made = 0

    init(first: MockWebSocketTask) { self.first = first }

    var count: Int { lock.withLock { made } }

    func makeTask(with request: URLRequest) -> DeskWebSocketTaskProtocol {
        lock.withLock {
            made += 1
            return made == 1 ? first : MockWebSocketTask()
        }
    }
}
