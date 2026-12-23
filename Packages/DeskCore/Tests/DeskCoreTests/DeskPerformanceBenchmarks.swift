import Foundation
import Testing
@testable import DeskCore

/// DeskCore micro-benchmarks for JND-113 (roadmap item 1). Pure logic, no UI, so they run on the
/// office minis with `swift test`.
///
/// Each benchmark prints one parseable line:
///
///     BENCH <name> median_us=<n> p95_us=<n> iters=<n> [extra=...]
///
/// For numbers worth comparing, run optimised and only this suite, on the same mini for both refs:
///
///     swift test -c release -Xswiftc -enable-testing --filter DeskPerformanceBenchmarks
///
/// The assertions are deliberately loose sanity checks (the work happened, results are sane); timing
/// budgets are not asserted because a loaded mini would make them flaky. Compare the printed numbers.
@Suite("DeskCore performance micro-benchmarks (JND-113)", .serialized)
struct DeskPerformanceBenchmarks {
    // MARK: - Measurement

    struct Measurement {
        let name: String
        let samplesNs: [Int64]

        var medianUs: Double { Self.percentile(samplesNs, 0.5) / 1_000 }
        var p95Us: Double { Self.percentile(samplesNs, 0.95) / 1_000 }

        static func percentile(_ samples: [Int64], _ p: Double) -> Double {
            guard !samples.isEmpty else { return 0 }
            let sorted = samples.sorted()
            let rank = min(sorted.count - 1, max(0, Int((Double(sorted.count - 1) * p).rounded())))
            return Double(sorted[rank])
        }

        func report(extra: String = "") {
            let line = String(
                format: "BENCH %@ median_us=%.1f p95_us=%.1f iters=%d",
                name, medianUs, p95Us, samplesNs.count
            )
            print(extra.isEmpty ? line : "\(line) \(extra)")
        }
    }

    static var iterations: Int {
        if let raw = ProcessInfo.processInfo.environment["DESK_BENCH_ITERATIONS"], let n = Int(raw), n > 0 {
            return n
        }
        return 25
    }

    static func nanoseconds(_ d: Duration) -> Int64 {
        let c = d.components
        return c.seconds * 1_000_000_000 + c.attoseconds / 1_000_000_000
    }

    /// Times `body` `iterations` times after `warmup` untimed runs.
    static func measure(_ name: String, iterations: Int = iterations, warmup: Int = 3, _ body: () -> Void) -> Measurement {
        let clock = ContinuousClock()
        for _ in 0..<warmup { body() }
        var samples: [Int64] = []
        samples.reserveCapacity(iterations)
        for _ in 0..<iterations {
            let elapsed = clock.measure(body)
            samples.append(nanoseconds(elapsed))
        }
        return Measurement(name: name, samplesNs: samples)
    }

    // MARK: - Fixtures

    /// A ~20 KB agent reply shaped like real Desk output: headings, paragraphs with inline spans,
    /// nested lists, fenced code and quotes.
    static let reply20KB: String = {
        var out = ""
        var section = 0
        while out.utf8.count < 20 * 1024 {
            section += 1
            out += "## Section \(section): what changed\n\n"
            out += "The store now applies **delta snapshots** off the main thread and hands the `SpaceFeedSlice` "
            out += "only the tail that changed. See `DeskStore.swift:2484` and [the audit](file:///tmp/audit.md) for detail.\n"
            out += "A second line of the same paragraph keeps going so wrapping is exercised in the parser.\n\n"
            out += "- First point about `snapshot` reads\n"
            out += "  - Nested detail with *emphasis* and a path `/Users/Jake/Code/desk-os`\n"
            out += "  - Another nested detail\n"
            out += "- Second point\n"
            out += "1. Ordered step one\n"
            out += "2. Ordered step two\n\n"
            out += "> Quoted note from the reviewer about the change.\n\n"
            out += "```swift\n"
            out += "func apply(_ snap: DeskSnapshot) {\n"
            out += "    guard snap != current else { return }\n"
            out += "    current = snap\n"
            out += "}\n"
            out += "```\n\n"
            out += "---\n\n"
        }
        return out
    }()

    /// Splits `text` into the growing prefixes a streaming reply would show, one per ~180 ms server
    /// window. A ~20 KB reply in ~180-byte chunks is ~114 updates.
    static func streamingPrefixes(of text: String, chunkBytes: Int = 180) -> [String] {
        var prefixes: [String] = []
        var idx = text.startIndex
        while idx < text.endIndex {
            idx = text.index(idx, offsetBy: chunkBytes, limitedBy: text.endIndex) ?? text.endIndex
            prefixes.append(String(text[..<idx]))
        }
        return prefixes
    }

    static func makeFeedItem(id: String, text: String, role: FeedRole, at: String) -> FeedItem {
        FeedItem(id: id, paneId: "w1:p1", role: role, text: text, at: at, local: false)
    }

    static func makeFeed(spaceKey: String, count: Int, tailText: String = "Tail") -> [FeedItem] {
        (0..<count).map { n in
            let role: FeedRole
            switch n % 5 {
            case 0: role = .user
            case 1, 2: role = .activity
            default: role = .assistant
            }
            let text = n == count - 1 ? tailText : "Message \(n) in \(spaceKey): ran `swift test` and **updated** the slice."
            let minute = n % 60
            return makeFeedItem(
                id: "\(spaceKey)-m-\(n)",
                text: text,
                role: role,
                at: String(format: "2026-12-16T10:%02d:%02d.123Z", minute, n % 60)
            )
        }
    }

    static func makeSpace(key: String, number: Int, feed: [FeedItem], status: PaneStatus = .working, updatedAt: Double) -> Space {
        Space(
            spaceKey: key,
            workspaceId: "w-\(key)",
            number: number,
            label: key.uppercased(),
            isAthena: number == 0,
            focused: number == 0,
            status: status,
            summary: "Summary \(key)",
            checklist: [],
            checklistSource: .live,
            ctxPct: 30,
            activeOffload: nil,
            paneCount: 1,
            tabCount: 1,
            openDecisionCount: 0,
            blockedCount: 0,
            local: false,
            primaryPaneId: "w-\(key):p1",
            panes: [
                Pane(
                    paneId: "w-\(key):p1",
                    workspaceId: "w-\(key)",
                    tabId: "t-\(key)",
                    title: "\(key) lead",
                    agent: .agy,
                    status: status,
                    role: .coordinator,
                    cwd: "/tmp/\(key)",
                    model: "gemini-4",
                    local: false,
                    focused: number == 0,
                    updatedAt: updatedAt
                ),
            ],
            feed: feed,
            artifacts: [],
            updatedAt: updatedAt
        )
    }

    static func makeSnapshot(spaces: [Space], generatedAt: Double) -> DeskSnapshot {
        DeskSnapshot(
            schemaVersion: "desk-v2-2",
            generatedAt: generatedAt,
            port: 8766,
            portKind: .remote,
            herdrOnline: true,
            herdrError: nil,
            spaces: spaces,
            decisions: [],
            permissions: [],
            rolloverCandidates: [],
            voice: .standby,
            telemetry: .empty,
            reviewQueue: .empty,
            security: .defaultPolicy
        )
    }

    // MARK: - 1. Markdown

    @Test("Markdown: parse a 20 KB reply once")
    func markdownParse20KB() {
        let text = Self.reply20KB
        var blockCount = 0
        let m = Self.measure("markdown.parse.20KB") {
            blockCount = MarkdownBlockParser.parse(text).count
        }
        m.report(extra: "bytes=\(text.utf8.count) blocks=\(blockCount)")
        #expect(blockCount > 50)
    }

    /// The per-update Markdown cost of a streaming reply, through the exact path the feed rows use.
    /// Before JND-113 that path re-parsed the whole growing text on every update, so the cost grew
    /// with the reply's length; `late` (the last 10 updates) against `early` (the first 10) shows it.
    /// Now the live row parses only the open tail, so `late` should stay close to `early`.
    @Test("Markdown: per-update cost while a 20 KB reply streams in 180-byte chunks")
    func markdownStreamingPerUpdate() {
        Self.runStreamingBenchmark(name: "markdown.stream.20KB") { StreamingMarkdownBenchSession() }
    }

    /// The pre-JND-113 per-update path, kept for comparison: a full re-parse (and cache insert) of the
    /// whole growing text on every update.
    @Test("Markdown: legacy full re-parse per update while a 20 KB reply streams")
    func markdownStreamingPerUpdateLegacy() {
        Self.runStreamingBenchmark(name: "markdown.stream.20KB", variant: ".legacyFullReparse") {
            LegacyStreamingMarkdownBenchSession()
        }
    }

    static func runStreamingBenchmark(
        name: String,
        variant: String = "",
        makeSession: () -> any StreamingMarkdownBenchSessionProtocol
    ) {
        let prefixes = Self.streamingPrefixes(of: Self.reply20KB)
        let clock = ContinuousClock()
        var totals: [Int64] = []
        var perUpdate: [Int64] = []
        var early: [Int64] = []
        var late: [Int64] = []
        let runs = max(3, Self.iterations / 5)
        for run in 0..<(runs + 1) {
            let session = makeSession()
            var runTotal: Int64 = 0
            for (i, prefix) in prefixes.enumerated() {
                let ns = Self.nanoseconds(clock.measure { session.update(prefix) })
                guard run > 0 else { continue } // first run is warm-up
                runTotal += ns
                perUpdate.append(ns)
                if i < 10 { early.append(ns) }
                if i >= prefixes.count - 10 { late.append(ns) }
            }
            if run > 0 { totals.append(runTotal) }
            #expect(session.blockCount > 50)
            #expect(session.blocks == MarkdownBlockParser.parse(Self.reply20KB))
        }
        Measurement(name: "\(name).perUpdate\(variant)", samplesNs: perUpdate).report(
            extra: String(
                format: "updates=%d early_median_us=%.1f late_median_us=%.1f",
                prefixes.count,
                Measurement.percentile(early, 0.5) / 1_000,
                Measurement.percentile(late, 0.5) / 1_000
            )
        )
        Measurement(name: "\(name).wholeReply\(variant)", samplesNs: totals).report(
            extra: "updates=\(prefixes.count)"
        )
    }

    // MARK: - 2. Feed regroup and slice update

    @Test("Feed: filter and regroup 150 items")
    func feedRegroup150() {
        let feed = Self.makeFeed(spaceKey: "alpha", count: 150)
        var entries = 0
        let m = Self.measure("feed.regroup.150") {
            let visible = FeedDisplayGrouper.visibleItems(from: feed, isSpaceLocked: false, canAccessLocalSpaces: true)
            entries = FeedDisplayGrouper.group(visible).count
        }
        m.report(extra: "entries=\(entries)")
        #expect(entries > 0)
    }

    @Test("Feed: SpaceFeedSlice update when only the streaming tail of 150 items changed")
    @MainActor
    func feedSliceTailUpdate150() {
        let slice = SpaceFeedSlice(spaceKey: "alpha")
        var tick = 0
        func nextSpace() -> Space {
            tick += 1
            return Self.makeSpace(
                key: "alpha",
                number: 0,
                feed: Self.makeFeed(spaceKey: "alpha", count: 150, tailText: "Streaming tail update \(tick)"),
                updatedAt: Double(tick)
            )
        }
        // Build the inputs outside the timed region so only the slice's own work is measured.
        let inputs = (0..<(Self.iterations + 3)).map { _ in nextSpace() }
        var idx = 0
        let m = Self.measure("feed.slice.tailUpdate.150") {
            slice.update(space: inputs[idx], optimisticSends: [], canAccessLocalSpaces: true, showTurnReceipts: true)
            idx += 1
        }
        m.report(extra: "entries=\(slice.groupedEntries.count)")
        #expect(slice.items.count == 150)
    }

    // MARK: - 3. Store snapshot apply

    /// One server update in a fleet of 10 working Spaces with 150 feed items each: the viewed Space's
    /// streaming tail grows and one background Space's tail grows, through the store's real
    /// `handleSnapshotEvent` path (decoded snapshot in, observable state out).
    @Test("Store: apply one snapshot update across 10 Spaces x 150 items")
    @MainActor
    func storeSnapshotApply() async throws {
        let store = DeskStore(
            audioEngine: MockAudioDuplexEngine(),
            defaults: UserDefaults(suiteName: "DeskPerfBench-\(UUID().uuidString)")!
        )
        let keys = (0..<10).map { "space\($0)" }
        let baseFeeds = Dictionary(uniqueKeysWithValues: keys.map { ($0, Self.makeFeed(spaceKey: $0, count: 150)) })

        func snapshot(tick: Int) -> DeskSnapshot {
            let spaces = keys.enumerated().map { number, key -> Space in
                var feed = baseFeeds[key]!
                if number == 0 || number == 5 {
                    let last = feed[feed.count - 1]
                    feed[feed.count - 1] = Self.makeFeedItem(
                        id: last.id,
                        text: "Streaming tail update \(tick) for \(key)",
                        role: .assistant,
                        at: last.at
                    )
                }
                return Self.makeSpace(key: key, number: number, feed: feed, updatedAt: Double(1_000 + tick))
            }
            return Self.makeSnapshot(spaces: spaces, generatedAt: Double(1_000 + tick))
        }

        store.handleSnapshotEvent(.snapshot(snapshot(tick: 0)))
        store.selectedSpaceKey = "space0"
        _ = store.feedSlice(for: "space0")
        store.handleSnapshotEvent(.snapshot(snapshot(tick: 1)))

        let inputs = (2..<(Self.iterations + 6)).map { snapshot(tick: $0) }
        var idx = 0
        let m = Self.measure("store.snapshotApply.10x150") {
            store.handleSnapshotEvent(.snapshot(inputs[idx]))
            idx += 1
        }
        m.report(extra: "spaces=\(keys.count) feed=150")
        #expect(store.currentFeedSlice?.items.last?.text.hasPrefix("Streaming tail update") == true)
    }

    /// How many chrome bodies one background Space's streaming tail update would re-run. Each chrome
    /// surface's store reads are tracked (`ChromeReaders`) and every fired tracker counts once per
    /// update. `count` is the current chrome; `legacy_count` replays the same reads the chrome made
    /// through `store.snapshot` before JND-113 A-01/A-02, for comparison.
    @Test("Store: chrome invalidations per background Space tail update")
    @MainActor
    func chromeInvalidationsBackgroundUpdate() async {
        let store = DeskStore(
            audioEngine: MockAudioDuplexEngine(),
            defaults: UserDefaults(suiteName: "DeskPerfBench-\(UUID().uuidString)")!
        )
        let keys = (0..<10).map { "space\($0)" }
        let baseFeeds = Dictionary(uniqueKeysWithValues: keys.map { ($0, Self.makeFeed(spaceKey: $0, count: 150)) })

        func snapshot(tick: Int) -> DeskSnapshot {
            let spaces = keys.enumerated().map { number, key -> Space in
                var feed = baseFeeds[key]!
                if number == 5 {
                    let last = feed[feed.count - 1]
                    feed[feed.count - 1] = Self.makeFeedItem(id: last.id, text: "Background tail \(tick)", role: .assistant, at: last.at)
                }
                return Self.makeSpace(key: key, number: number, feed: feed, updatedAt: Double(1_000 + tick))
            }
            return Self.makeSnapshot(spaces: spaces, generatedAt: Double(1_000 + tick))
        }

        store.handleSnapshotEvent(.snapshot(snapshot(tick: 0)))
        store.selectedSpaceKey = "space0"
        _ = store.feedSlice(for: "space0")
        store.handleSnapshotEvent(.snapshot(snapshot(tick: 1)))

        let updates = 20
        var count = 0
        var legacyCount = 0
        for tick in 2..<(2 + updates) {
            let probe = ObservationProbe()
            ChromeReaders.trackAll(ChromeReaders.readers(store), on: probe)
            let legacy = ObservationProbe()
            ChromeReaders.trackAll(ChromeReaders.legacyReaders(store), on: legacy)
            store.handleSnapshotEvent(.snapshot(snapshot(tick: tick)))
            count += probe.count
            legacyCount += legacy.count
            // Let other main-actor tests run between updates (timing-sensitive tests share the actor).
            await Task.yield()
        }
        let readerCount = ChromeReaders.readers(store).count
        print("BENCH chrome.invalidations.backgroundUpdate count=\(count) legacy_count=\(legacyCount) updates=\(updates) readers=\(readerCount)")
        #expect(store.snapshot.spaces[5].feed.last?.text == "Background tail \(updates + 1)")
        #expect(legacyCount > 0, "the legacy reads must see the update, or the comparison means nothing")
    }

    // MARK: - 4. Terminal frame normalise

    static let terminalFrame: String = {
        var lines: [String] = []
        for row in 0..<50 {
            switch row % 10 {
            case 0:
                lines.append("\u{1B}[2m" + String(repeating: "─", count: 200) + "\u{1B}[0m")
            case 1:
                lines.append("\u{1B}[1;36m╭" + String(repeating: "─", count: 80) + "╮\u{1B}[0m")
            case 2:
                lines.append("│ \u{1B}[32m✓\u{1B}[0m Ran swift test --filter DeskPerformanceBenchmarks (row \(row))" + String(repeating: " ", count: 20) + "│")
            default:
                lines.append("\u{1B}[38;5;245m\(row):\u{1B}[0m agent output line with `code` and unicode • ✻ → ok " + String(repeating: "x", count: row % 40))
            }
        }
        return lines.joined(separator: "\n")
    }()

    @Test("Terminal: normalise a 200x50 agent frame and rebuild the line buffer")
    func terminalFrameNormalize() {
        let frame = Self.terminalFrame
        var buffer = TerminalLineDiffBuffer()
        var seq = 0
        var outputBytes = 0
        let m = Self.measure("terminal.normalize.200x50") {
            let normalized = TerminalOutputNormalizer.normalize(frame, columns: 120)
            outputBytes = normalized.utf8.count
            seq += 1
            _ = buffer.applyFullFrame(paneId: "w1:p1", lines: normalized, at: Double(seq), seq: seq)
        }
        m.report(extra: "input_bytes=\(frame.utf8.count) output_bytes=\(outputBytes)")
        #expect(buffer.lines.count == 50)
    }

    // MARK: - 5. Feed timestamps (A-09)

    @Test("Feed: parse and format 150 row timestamps")
    func feedTimestamps150() {
        let stamps = (0..<150).map { String(format: "2026-12-%02dT10:%02d:%02d.123Z", 10 + $0 % 6, $0 % 60, $0 % 60) }
        let now = Date(timeIntervalSince1970: 1_797_400_000)
        var nonEmpty = 0
        let m = Self.measure("feed.timestamps.150") {
            nonEmpty = 0
            for raw in stamps {
                if let date = FeedTimestampFormatter.parseISO(raw) {
                    let s = FeedTimestampFormatter.format(date: date, now: now)
                    if !s.isEmpty { nonEmpty += 1 }
                }
            }
        }
        m.report()
        #expect(nonEmpty == 150)
    }
}

protocol StreamingMarkdownBenchSessionProtocol: AnyObject {
    var blockCount: Int { get }
    var blocks: [MarkdownBlock] { get }
    func update(_ fullText: String)
}

/// The per-update Markdown work the live feed row does for a streaming reply (JND-113). Kept in one
/// place so the benchmark always measures the path the app actually takes.
///
/// `StreamingMarkdownRenderer` does exactly this per update, minus the hop to a background task and
/// back: copy the document, `StreamingMarkdownDocument.update(to:)` (open-tail parse, off the main
/// actor in the app), then on the main actor adopt it and update the reveal state.
final class StreamingMarkdownBenchSession: StreamingMarkdownBenchSessionProtocol {
    private var document = StreamingMarkdownDocument()
    private var reveal = MarkdownStreamRevealState(fullyRevealed: [])
    private var time: TimeInterval = 0

    var blockCount: Int { document.blocks.count }
    var blocks: [MarkdownBlock] { document.blocks }

    func update(_ fullText: String) {
        var next = document
        let kind = next.update(to: fullText)
        time += 0.18
        document = next
        reveal.update(blocks: next.blocks, at: time, animated: kind == .appended)
    }
}

/// Baseline (origin/main 1f6a083): the row looked `fullText` up in a parse cache in its body on every
/// update, which misses the cache (the key is the whole growing text), re-parses from
/// the first byte and inserts the dead intermediate text.
final class LegacyStreamingMarkdownBenchSession: StreamingMarkdownBenchSessionProtocol {
    private(set) var blocks: [MarkdownBlock] = []
    private let cache = BoundedLRUCache<String, [MarkdownBlock]>(maxEntries: 512, maxTotalCost: 4 * 1024 * 1024)

    var blockCount: Int { blocks.count }

    func update(_ fullText: String) {
        blocks = cache.getOrInsert(fullText, cost: fullText.utf8.count) { MarkdownBlockParser.parse(fullText) }
    }
}
