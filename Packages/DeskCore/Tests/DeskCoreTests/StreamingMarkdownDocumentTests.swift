import Foundation
import Testing
@testable import DeskCore

/// Incremental Markdown parsing for streamed replies (JND-113, audit B-01, D-04, A-08).
///
/// The core property: however a reply is chunked, the incremental document's blocks after every
/// update equal `MarkdownBlockParser.parse` of the same text.
@Suite("StreamingMarkdownDocument")
struct StreamingMarkdownDocumentTests {
    // MARK: - Fixtures

    static let fencesListsQuotes = """
    # Plan for the store

    The store applies **delta snapshots** off the main thread. See `DeskStore.swift:2484`.
    A second line keeps the paragraph going.

    ## Steps
    - First point about `snapshot` reads
      - Nested detail with *emphasis*
      - Another nested detail
        continued on an indented line
    - Second point
    1. Ordered one
    2. Ordered two
    Paragraph straight after a list.

    ```swift
    func apply(_ snap: DeskSnapshot) {

        guard snap != current else { return }

        current = snap
    }
    ```

    > Quoted note from the reviewer.
    > > Nested quote line
    >
    > - a list inside the quote
    Prose right after the quote.

    ---

    ~~~
    tilde fence with ``` inside

    ~~~~
    After the long closer.
    ### Heading straight after prose ###
    * * *
    Final line without newline
    """

    static let unclosedAndTricky = """
    Inline ```not a fence``` in prose
    ````markdown
    ```
    inner fence is just code
    ```

    ````
       ```indented fence
       keeps three spaces stripped
       ```
    #NotAHeading and ####### seven
        # four spaces is prose
    - item
    \t- tab nested item
    + plus item
    • unicode bullet
    10. ten
    -not a list
    ___
    > quote then blank

    ```
    open fence that never closes

    still code
    """

    static let unicodeAndCodeHeavy = """
    Résumé of the run: café ☕️, naïve, 日本語, emoji 👩🏽‍💻 and flags 🇬🇧.

    ```json
    {"a": 1,

     "b": [1, 2, 3]}
    ```
    - ✅ done
    - ❌ failed: `swift test`

    > 引用 with **bold**
    """

    static let tables = """
    Intro line
    | Space | Status |
    | :--- | ---: |
    | **DESK** | `a | b` \\| c |
    | short |
    | [x|y](file:///Users/demo/a b.md) | 1 | extra |
    # Heading ends it
    - item
      | in | list |
      |---|---|
      | 1 | 2 |
    - next

    a | b
    --- | ---
    row without pipes
    > | q | r |
    > |---|---|
    > | 1 | 2 |
    | mismatch | header |
    |---|
    """

    static var documents: [String] {
        [
            fencesListsQuotes,
            fencesListsQuotes.replacingOccurrences(of: "\n", with: "\r\n"),
            fencesListsQuotes.replacingOccurrences(of: "\n", with: "\r"),
            unclosedAndTricky,
            unclosedAndTricky.replacingOccurrences(of: "\n", with: "\r\n"),
            unicodeAndCodeHeavy,
            unicodeAndCodeHeavy.replacingOccurrences(of: "\n", with: "\r\n") + "\r\n\r\n",
            tables,
            tables.replacingOccurrences(of: "\n", with: "\r\n"),
        ]
    }

    /// Prefixes of `text` cut every `size` Unicode scalars (so a `\r\n` pair can be split).
    static func scalarPrefixes(of text: String, size: Int) -> [String] {
        let scalars = Array(text.unicodeScalars)
        var out: [String] = []
        var end = 0
        while end < scalars.count {
            end = min(scalars.count, end + size)
            var view = String.UnicodeScalarView()
            view.append(contentsOf: scalars[0..<end])
            out.append(String(view))
        }
        return out
    }

    /// The line split `MarkdownBlockParser.parse` used before JND-113.
    static func legacyLines(_ text: String) -> [String] {
        text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)
    }

    // MARK: - Line splitting

    @Test("Source lines equal the old normalise-then-split lines, with correct offsets")
    func sourceLinesMatchLegacySplit() {
        let samples = Self.documents + [
            "a", "\n", "\r", "\r\n", "a\n", "a\r", "a\r\n", "a\n\nb", "a\r\rb", "a\r\n\r\nb",
            "\n\n\n", "x\r\ny\rz\nw", "trailing spaces   \n   ", "é\r\nü\r",
        ]
        for text in samples {
            let source = MarkdownBlockParser.sourceLines(text[...])
            #expect(source.lines == Self.legacyLines(text), "lines differ for \(text.debugDescription)")
            #expect(source.lineStartOffsets.count == source.lines.count)
            let bytes = Array(text.utf8)
            for (index, start) in source.lineStartOffsets.enumerated() {
                let lineBytes = Array(source.lines[index].utf8)
                #expect(Array(bytes[start..<min(bytes.count, start + lineBytes.count)]) == lineBytes)
            }
        }
    }

    @Test("A line is complete only once a later chunk can no longer change it")
    func completeLineCount() {
        #expect(MarkdownBlockParser.sourceLines("abc"[...]).completeLineCount == 0)
        #expect(MarkdownBlockParser.sourceLines("abc\n"[...]).completeLineCount == 1)
        #expect(MarkdownBlockParser.sourceLines("abc\r\n"[...]).completeLineCount == 1)
        // A trailing lone CR may still become CRLF.
        #expect(MarkdownBlockParser.sourceLines("abc\r"[...]).completeLineCount == 0)
        #expect(MarkdownBlockParser.sourceLines("abc\rdef"[...]).completeLineCount == 1)
        #expect(MarkdownBlockParser.sourceLines("a\n\nb"[...]).completeLineCount == 2)
    }

    // MARK: - Incremental equals full parse

    /// Every scalar-length prefix of a document with its full parse, computed once and shared by the
    /// chunking tests (keeps the suite light so it does not slow timing-sensitive suites running
    /// beside it).
    struct PrefixOracle: Sendable {
        let prefixes: [String]
        let expected: [[MarkdownBlock]]

        init(_ text: String) {
            var prefixes: [String] = []
            var view = String.UnicodeScalarView()
            for scalar in text.unicodeScalars {
                view.append(scalar)
                prefixes.append(String(view))
            }
            self.prefixes = prefixes
            expected = prefixes.map(MarkdownBlockParser.parse)
        }

        /// Streams prefixes ending at the given scalar counts and checks every update.
        func check(ends: [Int], label: String) -> Bool {
            var document = StreamingMarkdownDocument()
            for end in ends {
                document.update(to: prefixes[end - 1])
                if document.blocks != expected[end - 1] {
                    Issue.record("\(label) differs at \(end) scalars")
                    return false
                }
            }
            return document.text == prefixes.last
        }
    }

    static let oracles: [PrefixOracle] = documents.map(PrefixOracle.init)

    @Test("Every chunking at many chunk sizes gives exactly the full parse after every update")
    func incrementalEqualsFullParseForEveryChunking() {
        let sizes = [1, 2, 3, 4, 5, 7, 8, 11, 13, 16, 17, 31, 64, 97, 180, 256, 1_000]
        for (docIndex, oracle) in Self.oracles.enumerated() {
            let count = oracle.prefixes.count
            for size in sizes {
                let ends = Array(stride(from: size, to: count, by: size)) + [count]
                #expect(oracle.check(ends: ends, label: "doc \(docIndex) chunk \(size)"))
            }
        }
    }

    @Test("Random chunkings give exactly the full parse after every update")
    func incrementalEqualsFullParseForRandomChunkings() {
        for (docIndex, oracle) in Self.oracles.enumerated() {
            let count = oracle.prefixes.count
            for seed in UInt64(1)...UInt64(12) {
                var state = seed
                var ends: [Int] = []
                var end = 0
                while end < count {
                    state = state &* 6364136223846793005 &+ 1442695040888963407
                    end = min(count, end + Int(truncatingIfNeeded: (state >> 33) % 40) + 1)
                    ends.append(end)
                }
                #expect(oracle.check(ends: ends, label: "doc \(docIndex) seed \(seed)"))
            }
        }
    }

    @Test("Settled blocks are reused: the open tail stays small while a long reply streams")
    func settledPrefixAdvances() {
        var text = ""
        for n in 0..<60 {
            text += "## Section \(n)\n\nParagraph \(n) with **bold** and `code`.\n\n- a\n- b\n\n```\ncode \(n)\n\nmore\n```\n\n"
        }
        var document = StreamingMarkdownDocument()
        var kinds: [StreamingMarkdownDocument.UpdateKind] = []
        for prefix in Self.scalarPrefixes(of: text, size: 180) {
            kinds.append(document.update(to: prefix))
        }
        #expect(document.blocks == MarkdownBlockParser.parse(text))
        #expect(kinds.allSatisfy { $0 == .appended })
        #expect(document.settledBlockCount > 200)
        // Only the end of the last section is open.
        #expect(text.utf8.count - document.settledUTF8Count < 64)
    }

    @Test("A rewritten tail or rewritten history still equals the full parse")
    func rewritesFallBackCorrectly() throws {
        let base = Self.fencesListsQuotes
        // Cut mid-line so the open tail is not empty.
        let cut = try #require(base.range(of: "Paragraph straight after")).lowerBound
        var document = StreamingMarkdownDocument(text: String(base[..<base.index(cut, offsetBy: 5)]))
        #expect(document.settledBlockCount > 0)

        // Tail rewrite: keep the settled source, change what follows.
        let settled = String(decoding: Array(base.utf8)[0..<document.settledUTF8Count], as: UTF8.self)
        let rewrittenTail = settled + "Rewritten tail\n\n```\nnew code"
        #expect(document.update(to: rewrittenTail) == .tailRewritten)
        #expect(document.blocks == MarkdownBlockParser.parse(rewrittenTail))

        // Shorter text that drops part of the settled source.
        let truncated = String(base.prefix(40))
        #expect(document.update(to: truncated) == .replaced)
        #expect(document.blocks == MarkdownBlockParser.parse(truncated))

        // History rewrite: same length, different first byte.
        let history = "X" + String(base.dropFirst().prefix(700))
        document.update(to: String(base.prefix(701)))
        #expect(document.update(to: history) == .replaced)
        #expect(document.blocks == MarkdownBlockParser.parse(history))

        #expect(document.update(to: history) == .unchanged)
        #expect(document.update(to: "") == .replaced)
        #expect(document.blocks.isEmpty)
    }

    @Test("Random rewrites interleaved with appends always equal the full parse")
    func randomRewritesEqualFullParse() {
        let text = Self.fencesListsQuotes
        let scalars = Array(text.unicodeScalars)
        var state: UInt64 = 99
        func next(_ bound: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int(truncatingIfNeeded: (state >> 33) % UInt64(max(1, bound)))
        }
        var document = StreamingMarkdownDocument()
        var end = 0
        for _ in 0..<400 {
            if next(5) == 0, end > 0 {
                end = max(0, end - next(80))
            } else {
                end = min(scalars.count, end + next(60) + 1)
            }
            var view = String.UnicodeScalarView()
            view.append(contentsOf: scalars[0..<end])
            var current = String(view)
            if next(7) == 0 {
                current += "\n> injected **tail**"
            }
            document.update(to: current)
            if document.blocks != MarkdownBlockParser.parse(current) {
                Issue.record("differs at \(current.utf8.count) bytes")
                return
            }
        }
    }
}

@Suite("Streaming text reveal (JND-113 chunk reveal)")
struct StreamingTextRevealTests {
    // Binary-exact times and a 0.25 s duration keep the arithmetic exact; the app uses 0.15 s.

    @Test("Reveal is linear over its duration and clamped at both ends")
    func linearReveal() {
        #expect(StreamingTextReveal.defaultDuration == 0.15)
        #expect(StreamingTextReveal().duration == 0.15)
        var reveal = StreamingTextReveal(revealed: 10, duration: 0.25)
        #expect(reveal.revealedLength(at: 0) == 10)
        #expect(!reveal.isAnimating(at: 0))
        reveal.retarget(to: 110, at: 100)
        #expect(reveal.revealedLength(at: 99) == 10)
        #expect(reveal.revealedLength(at: 100) == 10)
        #expect(reveal.revealedLength(at: 100.125) == 60)
        #expect(reveal.revealedLength(at: 100.25) == 110)
        #expect(reveal.revealedLength(at: 200) == 110)
        #expect(reveal.isAnimating(at: 100.125))
        #expect(!reveal.isAnimating(at: 100.25))
    }

    @Test("A chunk arriving mid-reveal continues from the visible position to the new end")
    func retargetMidReveal() {
        var reveal = StreamingTextReveal(revealed: 0, duration: 0.25)
        reveal.retarget(to: 100, at: 0)
        let visible = reveal.revealedLength(at: 0.125)
        #expect(visible == 50)
        reveal.retarget(to: 300, at: 0.125)
        #expect(reveal.fromLength == 50)
        #expect(reveal.revealedLength(at: 0.125) == 50)
        #expect(reveal.revealedLength(at: 0.25) == 175)
        #expect(reveal.revealedLength(at: 0.375) == 300)
    }

    @Test("Shrinking text shows at once; finish shows everything")
    func shrinkAndFinish() {
        var reveal = StreamingTextReveal(revealed: 0, duration: 0.25)
        reveal.retarget(to: 100, at: 0)
        reveal.retarget(to: 20, at: 0.125)
        #expect(reveal.revealedLength(at: 0.125) == 20)
        #expect(!reveal.isAnimating(at: 0.125))
        reveal.retarget(to: 80, at: 1)
        reveal.finish()
        #expect(reveal.revealedLength(at: 1) == 80)
        #expect(!reveal.isAnimating(at: 1))
    }

    @Test("Settle delay: always a re-check while a reveal can animate, never under Reduce Motion")
    func settleDelay() {
        var timing = StreamingTextReveal(revealed: 0, duration: 0.25)
        timing.retarget(to: 100, at: 10)
        let reveal = MarkdownBlockReveal(reveal: timing, offset: 0, pieceLengths: [100])
        let margin = MarkdownBlockReveal.settleMargin
        #expect(reveal.settleDelay(at: 10, reduceMotion: false) == 0.25 + margin)
        // The deadline passed between body and the task: still wake (at once) so the timeline pauses.
        #expect(reveal.settleDelay(at: 11, reduceMotion: false) == margin)
        #expect(reveal.settleDelay(at: 10, reduceMotion: true) == nil)
        // Nothing new to reveal: the timeline never ran, nothing to wake for.
        let still = MarkdownBlockReveal(reveal: StreamingTextReveal(revealed: 40), offset: 0, pieceLengths: [40])
        #expect(still.settleDelay(at: 10, reduceMotion: false) == nil)
    }

    @Test("Piece lengths per block kind")
    func pieceLengths() {
        #expect(MarkdownBlock.paragraph("hello").revealPieceLengths == [5])
        #expect(MarkdownBlock.heading(level: 2, text: "").revealPieceLengths == [1])
        #expect(MarkdownBlock.codeBlock(language: "", code: "a\nb").revealPieceLengths == [3])
        #expect(MarkdownBlock.thematicBreak.revealPieceLengths == [1])
        #expect(MarkdownBlock.blockquote([.paragraph("long text")]).revealPieceLengths == [1])
        let list = MarkdownBlock.list([
            MarkdownListItem(marker: .bullet, indentLevel: 0, text: "abc"),
            MarkdownListItem(marker: .bullet, indentLevel: 1, text: ""),
            MarkdownListItem(marker: .ordered(2), indentLevel: 0, text: "de"),
        ])
        #expect(list.revealPieceLengths == [3, 1, 2])
        let reveal = MarkdownBlockReveal(reveal: StreamingTextReveal(revealed: 4), offset: 0, pieceLengths: [3, 1, 2])
        let visible = reveal.visibleUnits(at: 0)
        #expect(visible == 4)
        #expect(reveal.visibleUnits(ofPiece: 0, blockVisibleUnits: visible) == 3)
        #expect(reveal.visibleUnits(ofPiece: 1, blockVisibleUnits: visible) == 1)
        #expect(reveal.visibleUnits(ofPiece: 2, blockVisibleUnits: visible) == 0)
    }

    @Test("Settled blocks never animate; only the open tail reveals, continuing across blocks")
    func blockLevelReveal() throws {
        let first = MarkdownBlockParser.parse("# Title\n\nFirst para")
        var state = MarkdownStreamRevealState(fullyRevealed: first, duration: 0.25)
        // First appearance: nothing animates, earlier blocks are frozen, the last block is the leaf.
        #expect(state.blockReveal(at: 0) == nil)
        #expect(state.blockReveal(at: 1) != nil)
        #expect(state.blockReveal(at: 1)?.isAnimating(at: 0) == false)
        #expect(state.blockReveal(at: 1)?.visibleUnits(at: 0) == "First para".count)

        // The paragraph grows and a list starts in the same chunk.
        let second = MarkdownBlockParser.parse("# Title\n\nFirst paragraph done.\n\n- item one")
        state.update(blocks: second, at: 10, animated: true)
        #expect(state.anchorBlockIndex == 1)
        #expect(state.blockReveal(at: 0) == nil)
        let para = try #require(state.blockReveal(at: 1))
        let list = try #require(state.blockReveal(at: 2))
        // Nothing new is visible at the start; the old text still is.
        #expect(para.visibleUnits(at: 10) == 10)
        #expect(list.visibleUnits(at: 10) == 0)
        #expect(para.isAnimating(at: 10.125))
        // At the end, everything is visible.
        #expect(para.visibleUnits(at: 10.25) == 21)
        #expect(list.visibleUnits(at: 10.25) == 8)

        // A new chunk mid-reveal (19 of 29 units visible) continues from there, not from the start.
        #expect(state.reveal.revealedLength(at: 10.125) == 19)
        let third = MarkdownBlockParser.parse("# Title\n\nFirst paragraph done.\n\n- item one\n- item two")
        state.update(blocks: third, at: 10.125, animated: true)
        #expect(state.anchorBlockIndex == 1)
        #expect(state.reveal.revealedLength(at: 10.125) == 19)
        #expect(state.reveal.revealedLength(at: 10.375) == 21 + 16)
        #expect(state.blockReveal(at: 2)?.pieceLengths == [8, 8])
        #expect(state.isAnimating(at: 10.25))
        #expect(!state.isAnimating(at: 10.5))

        // Once the paragraph is fully shown, the next update moves the anchor past it.
        let fourth = MarkdownBlockParser.parse("# Title\n\nFirst paragraph done.\n\n- item one\n- item two\n- three")
        state.update(blocks: fourth, at: 11, animated: true)
        #expect(state.anchorBlockIndex == 2)
        #expect(state.blockReveal(at: 1) == nil)
        #expect(state.blockReveal(at: 2)?.visibleUnits(at: 11) == 16)

        // A non-append update shows everything at once.
        state.update(blocks: MarkdownBlockParser.parse("Rewritten"), at: 11, animated: false)
        #expect(!state.isAnimating(at: 11))
        #expect(state.blockReveal(at: 0)?.visibleUnits(at: 11) == "Rewritten".count)
    }

    @Test("Live entry is the last entry of a working Space when it is an assistant message")
    func liveEntryID() throws {
        func item(_ id: String, _ role: FeedRole) -> FeedItem {
            FeedItem(id: id, paneId: "w1:p1", role: role, text: "t", at: "2026-12-16T10:00:00Z", local: false)
        }
        let assistant = FeedDisplayEntry.message(item("a1", .assistant))
        let user = FeedDisplayEntry.message(item("u1", .user))
        #expect(FeedStreamingTail.liveEntryID(in: [user, assistant], isWorking: true) == "msg:a1")
        #expect(FeedStreamingTail.liveEntryID(in: [user, assistant], isWorking: false) == nil)
        #expect(FeedStreamingTail.liveEntryID(in: [assistant, user], isWorking: true) == nil)
        #expect(FeedStreamingTail.liveEntryID(in: [], isWorking: true) == nil)
        let group = try #require(FeedActivityGroup(items: [item("s1", .activity)]))
        #expect(FeedStreamingTail.liveEntryID(in: [assistant, .activityGroup(group)], isWorking: true) == nil)
    }
}

@Suite("StreamingMarkdownRenderer (live row parse off the main actor)")
@MainActor
struct StreamingMarkdownRendererTests {
    final class Clock {
        var now: TimeInterval = 1_000
    }

    static let reply = StreamingMarkdownDocumentTests.fencesListsQuotes

    @Test("First appearance parses synchronously; later texts publish off the main actor")
    func firstAppearanceIsSynchronous() async {
        let renderer = StreamingMarkdownRenderer()
        let first = String(Self.reply.prefix(200))
        let frame = renderer.liveFrame(for: first)
        #expect(frame.blocks == MarkdownBlockParser.parse(first))
        #expect(frame.reveal?.isAnimating(at: Date().timeIntervalSinceReferenceDate) == false)

        let second = String(Self.reply.prefix(400))
        renderer.submit(second)
        // Until the background parse publishes, the row keeps showing the previous blocks.
        #expect(renderer.liveFrame(for: second).blocks == MarkdownBlockParser.parse(first))
        await renderer.waitUntilIdle()
        #expect(renderer.liveFrame(for: second).blocks == MarkdownBlockParser.parse(second))
        #expect(renderer.revision == 1)
    }

    @Test("Latest wins: a burst of updates ends on the newest text")
    func latestWins() async {
        let renderer = StreamingMarkdownRenderer()
        let prefixes = StreamingMarkdownDocumentTests.scalarPrefixes(of: Self.reply, size: 23)
        _ = renderer.liveFrame(for: prefixes[0])
        for prefix in prefixes.dropFirst() {
            renderer.submit(prefix)
        }
        await renderer.waitUntilIdle()
        #expect(!renderer.isParsing)
        #expect(renderer.liveFrame(for: Self.reply).blocks == MarkdownBlockParser.parse(Self.reply))
        // Far fewer publishes than updates: intermediate texts were skipped.
        #expect(renderer.revision < UInt64(prefixes.count - 1))
    }

    @Test("Appended text reveals over 150 ms; a rewritten tail shows at once")
    func revealOnlyForAppends() async throws {
        let clock = Clock()
        let renderer = StreamingMarkdownRenderer(now: { clock.now })
        _ = renderer.liveFrame(for: "Hello")
        renderer.submit("Hello world, more text")
        await renderer.waitUntilIdle()
        let reveal = try #require(renderer.liveFrame(for: "Hello world, more text").reveal)
        #expect(reveal.isAnimating(at: clock.now))
        #expect(reveal.reveal.revealedLength(at: clock.now) == "Hello".count)
        #expect(reveal.reveal.revealedLength(at: clock.now + 1) == "Hello world, more text".count)

        clock.now += 1
        renderer.submit("Goodbye")
        await renderer.waitUntilIdle()
        let rewritten = try #require(renderer.liveFrame(for: "Goodbye").reveal)
        #expect(!rewritten.isAnimating(at: clock.now))
    }

    @Test("Results arriving after the row settled are dropped; going live again re-seeds")
    func staleResultsDropped() async {
        let renderer = StreamingMarkdownRenderer()
        _ = renderer.liveFrame(for: "One")
        renderer.submit("One two three")
        #expect(renderer.isParsing)
        renderer.settle()
        // The dropped parse is still running; wait for it to really finish and publish (or not).
        await renderer.waitUntilIdle()
        #expect(renderer.revision == 0)
        #expect(!renderer.isParsing)
        let frame = renderer.liveFrame(for: "Fresh text")
        #expect(frame.blocks == MarkdownBlockParser.parse("Fresh text"))
        await renderer.waitUntilIdle()
        #expect(renderer.revision == 0)
    }

    @Test("A reply that arrives whole keeps the native view from its first appearance to settled")
    func wholeReplyNeverSwitchesViews() {
        let renderer = StreamingMarkdownRenderer()
        for isLive in [true, true, false, true, false] {
            #expect(renderer.growingFrame(for: Self.reply, isLive: isLive) == nil)
        }
        // A rewritten text (a cut preview replaced by the full reply) is a new whole text.
        #expect(renderer.growingFrame(for: "Cut previ…", isLive: true) == nil)
        #expect(renderer.growingFrame(for: "Cut preview, now complete", isLive: true) == nil)
        #expect(!renderer.isParsing)
    }

    @Test("A reply that grows on screen draws blocks and reveals only the new text, until it settles")
    func growingReplySwitchesToBlocks() async throws {
        let clock = Clock()
        let renderer = StreamingMarkdownRenderer(now: { clock.now })
        #expect(renderer.growingFrame(for: "Hello", isLive: true) == nil)

        // The blocks take over showing exactly what is on screen, then the new text is revealed.
        let grown = "Hello world\n\n- more"
        #expect(renderer.growingFrame(for: grown, isLive: true)?.blocks == MarkdownBlockParser.parse("Hello"))
        await renderer.waitUntilIdle()
        let frame = try #require(renderer.growingFrame(for: grown, isLive: true))
        #expect(frame.blocks == MarkdownBlockParser.parse(grown))
        #expect(frame.reveal?.reveal.revealedLength(at: clock.now) == "Hello".count)
        #expect(frame.reveal?.isAnimating(at: clock.now) == true)

        #expect(renderer.growingFrame(for: grown, isLive: false) == nil)
        // Live again without new text (the next turn starts): still whole. Then it grows again.
        #expect(renderer.growingFrame(for: grown, isLive: true) == nil)
        #expect(renderer.growingFrame(for: grown + " text", isLive: true)?.blocks == MarkdownBlockParser.parse(grown))
    }

    @Test("Growth that arrives together with the live flag is revealed; an empty reply starts with blocks")
    func growthFromSettledAndFromEmpty() {
        let settled = StreamingMarkdownRenderer()
        #expect(settled.growingFrame(for: "One", isLive: false) == nil)
        #expect(settled.growingFrame(for: "One two", isLive: true) != nil)

        let empty = StreamingMarkdownRenderer()
        #expect(empty.growingFrame(for: "", isLive: true)?.blocks.isEmpty == true)
        #expect(empty.growingFrame(for: "First words", isLive: true) != nil)
    }

    @Test("New text reaches the renderer from body alone: an empty first appearance still updates")
    func liveFrameAloneDrivesUpdates() async {
        let renderer = StreamingMarkdownRenderer()
        // The reply row appears before any text has streamed.
        #expect(renderer.liveFrame(for: "").blocks.isEmpty)
        // Body runs again with the first text; no other call is made.
        let first = "# Heading\n\nFirst **para**"
        _ = renderer.liveFrame(for: first)
        #expect(renderer.isParsing)
        await renderer.waitUntilIdle()
        #expect(renderer.liveFrame(for: first).blocks == MarkdownBlockParser.parse(first))
        #expect(renderer.revision == 1)

        // Repeated body runs with the same text start nothing.
        _ = renderer.liveFrame(for: first)
        #expect(!renderer.isParsing)

        // A body run mid-parse with newer text waits as the pending text and wins.
        let second = first + " and more"
        let third = second + "\n\n- item"
        _ = renderer.liveFrame(for: second)
        _ = renderer.liveFrame(for: third)
        await renderer.waitUntilIdle()
        #expect(renderer.liveFrame(for: third).blocks == MarkdownBlockParser.parse(third))
        #expect(!renderer.isParsing)
    }
}
