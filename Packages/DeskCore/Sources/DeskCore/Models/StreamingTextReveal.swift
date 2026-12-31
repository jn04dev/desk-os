import Foundation

/// Linear reveal of a growing run of text over a short fixed duration (JND-113, Jake's streamed
/// text ruling: each newly arrived chunk appears over about 150 ms instead of popping in).
///
/// Pure timing: lengths are abstract units (the Markdown reveal uses characters), times are
/// seconds on any monotonic clock. The views only draw `revealedLength(at:)`.
public struct StreamingTextReveal: Equatable, Sendable {
    public static let defaultDuration: TimeInterval = 0.15
    /// Time between redraws while text is revealed, about 5 steps per reveal. On the Mac each redraw
    /// renders the whole window, and a reply updated several times a second is revealing most of the
    /// time, so redrawing at the display's 60 or 120 Hz would keep the main thread busy.
    public static let frameInterval: TimeInterval = 1.0 / 30.0

    /// Revealed length when the current reveal started.
    public private(set) var fromLength: Int
    /// Length the current reveal ends at.
    public private(set) var toLength: Int
    /// When the current reveal started.
    public private(set) var startTime: TimeInterval
    public let duration: TimeInterval

    /// A reveal with `length` units already fully shown.
    public init(revealed length: Int = 0, duration: TimeInterval = defaultDuration) {
        fromLength = max(0, length)
        toLength = max(0, length)
        startTime = 0
        self.duration = duration
    }

    public var endTime: TimeInterval { startTime + duration }

    /// Units visible at time `t`: `fromLength` at the start, `toLength` from `endTime` on, linear in
    /// between.
    public func revealedLength(at t: TimeInterval) -> Int {
        guard toLength > fromLength, duration > 0 else { return toLength }
        let progress = (t - startTime) / duration
        if progress <= 0 { return fromLength }
        if progress >= 1 { return toLength }
        return fromLength + Int((Double(toLength - fromLength) * progress).rounded(.down))
    }

    /// Whether more units will appear after `t` without another `retarget`.
    public func isAnimating(at t: TimeInterval) -> Bool {
        toLength > fromLength && duration > 0 && t < endTime
    }

    /// New text arrived: continue from what is visible at `t` to `newLength`, over a fresh `duration`.
    /// A length that does not grow past what is visible shows at once.
    public mutating func retarget(to newLength: Int, at t: TimeInterval) {
        let target = max(0, newLength)
        let current = revealedLength(at: t)
        fromLength = min(current, target)
        toLength = target
        startTime = t
    }

    /// Shows everything now.
    public mutating func finish() {
        fromLength = toLength
    }
}

public extension MarkdownBlock {
    /// Reveal units of each text piece of the block, in drawing order: one piece for a heading,
    /// paragraph or code block, one per item for a list, one per row (header first) for a table, and one
    /// atomic unit for a draft message, a blockquote or a thematic break (shown whole once the reveal reaches it). Every
    /// piece counts at least 1 so an empty list item's marker appears when the reveal reaches it.
    var revealPieceLengths: [Int] {
        switch self {
        case .heading(_, let text), .paragraph(let text):
            return [max(1, text.count)]
        case .codeBlock(_, let code):
            return [max(1, code.count)]
        case .list(let items):
            return items.map { max(1, $0.text.count) }
        case .table(let table):
            return table.revealRowLengths
        case .draftMessage, .blockquote, .thematicBreak:
            return [1]
        }
    }
}

/// What one Markdown block of a streaming reply shows at a given time.
public struct MarkdownBlockReveal: Equatable, Sendable {
    public let reveal: StreamingTextReveal
    /// Units of the reveal run that come before this block.
    public let offset: Int
    /// `MarkdownBlock.revealPieceLengths` of this block.
    public let pieceLengths: [Int]

    public init(reveal: StreamingTextReveal, offset: Int, pieceLengths: [Int]) {
        self.reveal = reveal
        self.offset = offset
        self.pieceLengths = pieceLengths
    }

    public var length: Int { pieceLengths.reduce(0, +) }

    public func isAnimating(at t: TimeInterval) -> Bool {
        reveal.isAnimating(at: t)
    }

    /// How long a revealing view should wait before it re-checks `isAnimating` and pauses its
    /// frame-rate timeline, or `nil` when it never animates (Reduce Motion, nothing new to show).
    /// Never negative: a deadline that already passed (between the view's body and its task)
    /// still asks for the re-check, so the timeline cannot stay unpaused.
    public func settleDelay(at t: TimeInterval, reduceMotion: Bool) -> TimeInterval? {
        guard !reduceMotion, reveal.toLength > reveal.fromLength, reveal.duration > 0 else { return nil }
        return max(0, reveal.endTime - t) + Self.settleMargin
    }

    /// Slack past the end of a reveal so the re-check sees it finished.
    public static let settleMargin: TimeInterval = 0.01

    /// Units of this block visible at `t`, from 0 (not reached yet) to `length`.
    public func visibleUnits(at t: TimeInterval) -> Int {
        min(max(0, reveal.revealedLength(at: t) - offset), length)
    }

    /// Visible units of piece `index`, given the block's `visibleUnits`.
    public func visibleUnits(ofPiece index: Int, blockVisibleUnits: Int) -> Int {
        guard pieceLengths.indices.contains(index) else { return 0 }
        var before = 0
        for i in 0..<index {
            before += pieceLengths[i]
        }
        return min(max(0, blockVisibleUnits - before), pieceLengths[index])
    }
}

/// Reveal state of a whole streaming reply: which blocks are shown whole and how far the open tail
/// is revealed. Blocks before `anchorBlockIndex` are fully visible and never animate; the reveal run
/// starts at the beginning of the anchor block and covers it and every block after it.
public struct MarkdownStreamRevealState: Equatable, Sendable {
    public private(set) var anchorBlockIndex: Int
    /// `revealPieceLengths` of blocks `anchorBlockIndex...` as of the last update.
    public private(set) var pieceLengths: [[Int]]
    public private(set) var reveal: StreamingTextReveal

    public let duration: TimeInterval

    /// Everything in `blocks` fully shown (a row's first appearance, or a rewrite).
    public init(fullyRevealed blocks: [MarkdownBlock], duration: TimeInterval = StreamingTextReveal.defaultDuration) {
        self.duration = duration
        let anchor = max(0, blocks.count - 1)
        let lengths = blocks.indices.contains(anchor) ? [blocks[anchor].revealPieceLengths] : []
        anchorBlockIndex = anchor
        pieceLengths = lengths
        reveal = StreamingTextReveal(revealed: Self.total(lengths), duration: duration)
    }

    /// The reveal for block `index`, or `nil` when the block is before the anchor (shown whole and
    /// frozen). The last blocks of a streaming reply always get a value, animating or not, so their
    /// views keep one structure while they grow.
    public func blockReveal(at index: Int) -> MarkdownBlockReveal? {
        let relative = index - anchorBlockIndex
        guard relative >= 0, relative < pieceLengths.count else { return nil }
        var offset = 0
        for i in 0..<relative {
            offset += pieceLengths[i].reduce(0, +)
        }
        return MarkdownBlockReveal(reveal: reveal, offset: offset, pieceLengths: pieceLengths[relative])
    }

    public func isAnimating(at t: TimeInterval) -> Bool {
        reveal.isAnimating(at: t)
    }

    /// New blocks were published at time `t`. With `animated`, the reveal continues from what is
    /// visible now to the end of the new blocks; otherwise everything shows at once.
    public mutating func update(blocks: [MarkdownBlock], at t: TimeInterval, animated: Bool) {
        guard animated, !blocks.isEmpty else {
            self = MarkdownStreamRevealState(fullyRevealed: blocks, duration: duration)
            return
        }

        // Where the visible text ends now, as (block index, units into that block), in the old layout.
        var position = reveal.revealedLength(at: t)
        var block = anchorBlockIndex
        var within = 0
        for (relative, lengths) in pieceLengths.enumerated() {
            let length = lengths.reduce(0, +)
            block = anchorBlockIndex + relative
            if position < length || relative == pieceLengths.count - 1 {
                within = min(position, length)
                break
            }
            position -= length
        }

        guard block < blocks.count else {
            // The reply lost blocks (a rewrite): nothing sensible to continue from.
            self = MarkdownStreamRevealState(fullyRevealed: blocks, duration: duration)
            return
        }

        let lengths = blocks[block...].map(\.revealPieceLengths)
        let start = min(within, lengths.first.map { $0.reduce(0, +) } ?? 0)
        anchorBlockIndex = block
        pieceLengths = lengths
        reveal = StreamingTextReveal(revealed: start, duration: duration)
        reveal.retarget(to: Self.total(lengths), at: t)
    }

    /// Shows everything now, keeping the layout.
    public mutating func finish() {
        reveal.finish()
    }

    private static func total(_ lengths: [[Int]]) -> Int {
        lengths.reduce(0) { $0 + $1.reduce(0, +) }
    }
}

/// Which feed entry is the reply an agent is streaming right now: the last entry of a working Space
/// when it is an assistant message. Only that row can grow on screen and reveal new text; every other
/// row is settled.
public enum FeedStreamingTail {
    public static func liveEntryID(in entries: [FeedDisplayEntry], isWorking: Bool) -> String? {
        guard isWorking, let last = entries.last, case .message(let item) = last, item.role == .assistant else {
            return nil
        }
        return last.id
    }
}
