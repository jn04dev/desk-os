import Foundation
import Observation

/// What a feed row draws for its Markdown at one moment.
public struct StreamingMarkdownFrame: Equatable, Sendable {
    public let blocks: [MarkdownBlock]
    /// `nil` when nothing animates.
    public let reveal: MarkdownStreamRevealState?

    public init(blocks: [MarkdownBlock], reveal: MarkdownStreamRevealState?) {
        self.blocks = blocks
        self.reveal = reveal
    }
}

/// Markdown source of a **live** feed row whose text grows, the reply an agent is streaming (JND-113,
/// audit B-01, B-02, D-04, A-08). Every other row draws a native text view from
/// `FeedFinishedTextStore` instead; `growingFrame(for:isLive:)` decides.
///
/// The text on screen when it first grows is parsed synchronously (no blank flash); after that each
/// new text (`submit(_:)`) is parsed incrementally by a `StreamingMarkdownDocument` off the main
/// actor, latest wins: while a parse runs, only the newest pending text is kept. Results are published
/// on the main actor together with the reveal state for the ~150 ms chunk reveal.
///
/// Only `revision` is observable, and only the live path reads it, so a settled row never
/// subscribes to anything here.
@MainActor
@Observable
public final class StreamingMarkdownRenderer {
    /// Bumped each time new blocks are published for the live row.
    public private(set) var revision: UInt64 = 0

    @ObservationIgnored private var document = StreamingMarkdownDocument()
    @ObservationIgnored private var isLive = false
    @ObservationIgnored private var reveal = MarkdownStreamRevealState(fullyRevealed: [])
    @ObservationIgnored private var parseTask: Task<Void, Never>?
    /// The last parse task started, kept after `settle()` lets go of it so tests can await it.
    @ObservationIgnored private var lastStartedTask: Task<Void, Never>?
    /// The newest text this live row asked for (parsed, running or waiting).
    @ObservationIgnored private var latestRequestedText: String?
    @ObservationIgnored private var pendingText: String?
    @ObservationIgnored private var generation: UInt64 = 0
    /// The text the row's native text view last showed.
    @ObservationIgnored private var shownWhole: String?
    @ObservationIgnored private let now: @MainActor () -> TimeInterval

    public init(now: @escaping @MainActor () -> TimeInterval = { Date().timeIntervalSinceReferenceDate }) {
        self.now = now
    }

    /// The blocks to draw for a reply that grows in place, or nil while the row's native text view
    /// shows `text` whole. Called from the row's `body`.
    ///
    /// Blocks look different from the native view, so a row changes height when it goes from one to
    /// the other. Most replies arrive whole: those keep the native view from the moment they appear,
    /// and nothing changes when they settle. Only new text appended to the text on screen needs
    /// blocks, to reveal it. (An empty reply has nothing on screen yet, so it starts with them.)
    public func growingFrame(for text: String, isLive live: Bool) -> StreamingMarkdownFrame? {
        if !live {
            settle()
        } else if isLive || text.isEmpty {
            return liveFrame(for: text)
        } else if let shown = shownWhole, text.utf8.count > shown.utf8.count, text.utf8.starts(with: shown.utf8) {
            // Start from the text on screen, so only the new part is revealed.
            _ = liveFrame(for: shown)
            return liveFrame(for: text)
        }
        shownWhole = text
        return nil
    }

    /// Frame for the live row. The first call parses `text` synchronously; later calls return the
    /// latest published blocks and, when `text` is newer than anything requested so far, start its
    /// background parse. Driving this from `body` rather than a view's `onChange` means no text is
    /// ever missed, whatever the view tree looked like when it arrived (an empty reply, or a switch
    /// from plain text to blocks).
    func liveFrame(for text: String) -> StreamingMarkdownFrame {
        _ = revision
        if !isLive {
            isLive = true
            generation &+= 1
            document = StreamingMarkdownDocument(text: text)
            latestRequestedText = text
            reveal = MarkdownStreamRevealState(fullyRevealed: document.blocks, duration: reveal.duration)
        } else if text != latestRequestedText {
            submit(text)
        }
        return StreamingMarkdownFrame(blocks: document.blocks, reveal: reveal)
    }

    /// New text for the live row. Parsed off the main actor; if a parse is already running, the text
    /// waits and replaces any older waiting text.
    public func submit(_ text: String) {
        guard isLive else { return }
        latestRequestedText = text
        if parseTask != nil {
            pendingText = text
            return
        }
        guard text != document.text else { return }
        startParse(text)
    }

    /// Whether a background parse is running or waiting.
    public var isParsing: Bool {
        parseTask != nil || pendingText != nil
    }

    /// Waits until no parse is running or waiting, including one dropped by a settle (tests).
    public func waitUntilIdle() async {
        while let task = parseTask {
            await task.value
        }
        await lastStartedTask?.value
    }

    private func startParse(_ text: String) {
        let base = document
        let token = generation
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            var next = base
            let kind = next.update(to: text)
            await self?.publish(next, kind: kind, generation: token)
        }
        parseTask = task
        lastStartedTask = task
    }

    private func publish(_ next: StreamingMarkdownDocument, kind: StreamingMarkdownDocument.UpdateKind, generation token: UInt64) {
        // A stale result (the row settled, or settled and went live again) is dropped; `settle()`
        // already let go of its task.
        guard token == generation, isLive else { return }
        parseTask = nil
        if kind != .unchanged {
            document = next
            reveal.update(blocks: next.blocks, at: now(), animated: kind == .appended)
            revision &+= 1
        }
        if let pending = pendingText {
            pendingText = nil
            if pending != document.text {
                startParse(pending)
            }
        }
    }

    /// The row settled: lets go of its parsed text and drops any result still on its way.
    func settle() {
        guard isLive else { return }
        isLive = false
        generation &+= 1
        pendingText = nil
        parseTask = nil
        latestRequestedText = nil
        document = StreamingMarkdownDocument()
    }
}
