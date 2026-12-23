import Foundation
import Testing
@testable import DeskCore

/// A send that fails gives its text back to the composer, but not private text that a lock or an unpair has
/// cleared while the send was on its way.
@Suite("Failed sends and their drafts", .timeLimit(.minutes(1)))
@MainActor
struct FailedDraftRestoreTests {
    typealias Privacy = HiddenModePrivacyTests

    enum Action: String, CaseIterable, Sendable { case send, queue, steer }
    enum Meanwhile: String, CaseIterable, Sendable { case nothing, lock, serverLock, unpair, pairedAgain, spaceClosed }

    @Test("The draft comes back only where it still belongs", arguments: Action.allCases, Meanwhile.allCases)
    func restoresOnlyWhereAllowed(action: Action, meanwhile: Meanwhile) async throws {
        for spaceKey in ["vault", "alpha"] {
            let (store, transport) = try await HeldTransport.makeStore(
                applying: Privacy.fleet(tag: "0", policy: .timeout15m, generatedAt: 1_000, vaultPreview: false)
            )
            store.installLocalUnlockForTesting(expiresAt: .now.addingTimeInterval(900))
            store.selectSpace(try #require(store.liveSpace(forKey: spaceKey)))
            store.setComposerDraft("my words", for: spaceKey)
            let path = action == .send ? "/api/prompt" : "/api/spaces/\(spaceKey)/queue"
            transport.holdNext(path)

            // What both Feed views do.
            let draft = try #require(store.takeComposerDraftForSend(spaceKey: spaceKey))
            #expect(store.composerDraft(for: spaceKey).isEmpty)
            let send = Task {
                let ok = switch action {
                case .send: await store.sendPrompt(text: draft.text)
                case .queue: await store.queueOrSteerPrompt(text: draft.text, mode: .queue)
                case .steer: await store.queueOrSteerPrompt(text: draft.text, mode: .steer)
                }
                if !ok { store.restoreFailedComposerDraft(draft) }
                return ok
            }
            #expect(await transport.waitForHeld(path))

            switch meanwhile {
            case .nothing:
                break
            case .lock:
                await store.lockLocalSpaces(notifyServer: false, showFeedback: false)
            case .serverLock:
                store.handleSnapshotEvent(.snapshot(try LockScrubTests.hiddenByServer(
                    Privacy.fleet(tag: "1", policy: .timeout15m, generatedAt: 2_000, vaultPreview: false)
                )))
            case .unpair:
                await store.unpair()
            case .pairedAgain:
                await store.unpair()
                store.setPairedForTesting(true)
                store.handleSnapshotEvent(.snapshot(Privacy.fleet(tag: "2", policy: .off, generatedAt: 3_000, vaultPreview: false)))
            case .spaceClosed:
                let fleet = Privacy.fleet(tag: "3", policy: .timeout15m, generatedAt: 4_000, vaultPreview: false)
                store.handleSnapshotEvent(.snapshot(DeskChromeStateTests.snapshot(
                    fleet.spaces.filter { $0.spaceKey != spaceKey },
                    generatedAt: 4_000,
                    security: fleet.resolvedSecurity
                )))
            }
            transport.release(path, with: nil)
            #expect(await send.value == false)

            let isRestored = switch meanwhile {
            case .nothing: true
            case .lock, .serverLock: spaceKey == "alpha"
            case .unpair, .pairedAgain, .spaceClosed: false
            }
            #expect(store.composerDraft(for: spaceKey) == (isRestored ? "my words" : ""), "\(spaceKey)")
            await store.snapshotStream.stop()
        }
    }

    @Test("Words typed since are kept below the restored ones")
    func keepsNewerWords() async throws {
        let (store, _) = try await HeldTransport.makeStore(
            applying: Privacy.fleet(tag: "0", policy: .off, generatedAt: 1_000, vaultPreview: false)
        )
        store.setComposerDraft("first", for: "alpha")
        let draft = try #require(store.takeComposerDraftForSend(spaceKey: "alpha"))
        store.setComposerDraft("second", for: "alpha")
        store.restoreFailedComposerDraft(draft)
        #expect(store.composerDraft(for: "alpha") == "first\nsecond")
        await store.snapshotStream.stop()
    }

    @Test("A failed draft is dropped when its Space closes and another Space reuses the key")
    func doesNotRestoreIntoReplacedSpaceWithSameKey() async throws {
        let fleet = Privacy.fleet(tag: "0", policy: .off, generatedAt: 1_000, vaultPreview: false)
        let (store, _) = try await HeldTransport.makeStore(applying: fleet)
        store.setComposerDraft("old space words", for: "alpha")
        let draft = try #require(store.takeComposerDraftForSend(spaceKey: "alpha"))

        // Close alpha, then reopen a new Space with the same key.
        store.handleSnapshotEvent(.snapshot(DeskChromeStateTests.snapshot(
            fleet.spaces.filter { $0.spaceKey != "alpha" },
            generatedAt: 2_000,
            security: fleet.resolvedSecurity
        )))
        store.handleSnapshotEvent(.snapshot(Privacy.fleet(tag: "1", policy: .off, generatedAt: 3_000, vaultPreview: false)))

        store.restoreFailedComposerDraft(draft)
        #expect(store.composerDraft(for: "alpha").isEmpty)
        await store.snapshotStream.stop()
    }
}
