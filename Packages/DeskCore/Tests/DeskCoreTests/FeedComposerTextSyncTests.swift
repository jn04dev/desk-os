@testable import DeskCore
import Testing

@Suite("Composer text view follows the draft without breaking a composition")
struct FeedComposerTextSyncTests {
    private func step(
        draft: String,
        last: String,
        view: String,
        composing: Bool,
        command: Bool = false
    ) -> FeedComposerTextSync.Step {
        FeedComposerTextSync.step(
            draft: draft,
            lastSyncedDraft: last,
            viewText: view,
            isComposing: composing,
            isUserCommand: command
        )
    }

    @Test("A re-render with the same draft never writes, even when the view is ahead of it")
    func unchangedDraftKeeps() {
        #expect(step(draft: "hello", last: "hello", view: "hello", composing: false) == .keep)
        #expect(step(draft: "hello", last: "hello", view: "hello wor", composing: false) == .keep)
        #expect(step(draft: "hello", last: "hello", view: "helloにほ", composing: true) == .keep)
    }

    @Test("The view's own edit coming back is not written")
    func echoKeeps() {
        #expect(step(draft: "abc", last: "ab", view: "abc", composing: false) == .keep)
        #expect(step(draft: "abにほ", last: "ab", view: "abにほ", composing: true) == .keep)
    }

    @Test("A changed draft replaces the text when nothing is being composed")
    func changedDraftReplaces() {
        #expect(step(draft: "restored", last: "", view: "", composing: false) == .replace(endingComposition: false))
        #expect(step(draft: "", last: "sent", view: "sent", composing: false) == .replace(endingComposition: false))
    }

    @Test("A send or scrub during composition ends it and clears")
    func emptiedDraftEndsComposition() {
        #expect(step(draft: "", last: "にほ", view: "にほ", composing: true) == .replace(endingComposition: true))
    }

    @Test("A Space switch or reference insert ends a composition, even when the text matches")
    func userCommand() {
        #expect(step(draft: "other", last: "にほ", view: "にほ", composing: true, command: true)
            == .replace(endingComposition: true))
        #expect(step(draft: "にほ", last: "x", view: "にほ", composing: true, command: true)
            == .replace(endingComposition: true))
        #expect(step(draft: "other", last: "a", view: "a", composing: false, command: true)
            == .replace(endingComposition: false))
        #expect(step(draft: "same", last: "same", view: "same", composing: false, command: true) == .keep)
    }

    @Test("A failed send restored above composed text is held, not written")
    func restoreAboveCompositionIsHeld() {
        let held = step(draft: "failed\nにほ", last: "にほ", view: "にほ", composing: true)
        #expect(held == .hold(FeedComposerHeldText(prefix: "failed\n")))
        #expect(FeedComposerHeldText(prefix: "failed\n").merged(with: "日本") == "failed\n日本")
    }

    @Test("Text added after composed text is held too")
    func appendIsHeld() {
        #expect(step(draft: "にほ JND-1: ", last: "にほ", view: "にほ", composing: true)
            == .hold(FeedComposerHeldText(suffix: " JND-1: ")))
    }

    @Test("A draft unrelated to the composed text loses to it")
    func unrelatedDraftLoses() {
        let held = step(draft: "elsewhere", last: "にほ", view: "にほ", composing: true)
        #expect(held == .hold(FeedComposerHeldText()))
        #expect(FeedComposerHeldText().merged(with: "にほ") == "にほ")
    }
}
