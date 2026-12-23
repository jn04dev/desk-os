import Foundation

/// Text to feed a terminal view so that it shows the next captured frame.
public enum TerminalScreenUpdate: Sendable, Equatable {
    case fullRedraw(String)
    case rowPatch(String)

    public var text: String {
        switch self {
        case .fullRedraw(let text), .rowPatch(let text): text
        }
    }
}

/// Repaints only the rows of a mirrored terminal that changed since the last frame, leaving the screen as a
/// full redraw of the new frame would.
///
/// A frame longer than the screen scrolls its top away, so rows are counted from the bottom. That needs the
/// height of every line. When a height is not certain, the size changed, or a changed line is not fully on
/// screen, the whole frame is redrawn, as it is every few seconds in any case.
public struct TerminalRowPatcher: Sendable {
    static let maxPatchesBeforeRedraw = 24
    static let maxIntervalBeforeRedraw: Duration = .seconds(3)

    private var lines: [Line] = []
    private var columns = 0
    private var rows = 0
    private var patchesSinceRedraw = 0
    private var lastRedraw: ContinuousClock.Instant?

    public init() {}

    /// - Parameter normalize: Applied to each line that is new or changed. Its result must only depend on the
    ///   line and `columns`.
    public mutating func render(
        _ sources: [String],
        columns: Int,
        rows: Int,
        redrawAll: Bool = false,
        now: ContinuousClock.Instant = .now,
        normalize: (String) -> String
    ) -> TerminalScreenUpdate {
        let previous = columns == self.columns ? lines : []
        var next: [Line] = []
        next.reserveCapacity(sources.count)
        var changed: [Int] = []
        for (index, source) in sources.enumerated() {
            let style = next.last?.endStyle ?? Style()
            if index < previous.count, previous[index].source == source, previous[index].startStyle == style {
                next.append(previous[index])
            } else {
                next.append(Line(source: source, text: normalize(source), startStyle: style, columns: columns))
                changed.append(index)
            }
        }

        let mayPatch = !redrawAll
            && rows > 0 && rows == self.rows
            && !changed.isEmpty
            && next.count == previous.count
            && patchesSinceRedraw < Self.maxPatchesBeforeRedraw
            && lastRedraw.map { now - $0 < Self.maxIntervalBeforeRedraw } == true
        lines = next
        self.columns = columns
        self.rows = rows

        if mayPatch, let patch = Self.patch(from: previous, to: next, changed: changed, rows: rows) {
            patchesSinceRedraw += 1
            return .rowPatch(patch)
        }
        patchesSinceRedraw = 0
        lastRedraw = now
        // The reset comes first, or the erase would fill the screen with a background the last frame left open.
        return .fullRedraw("\u{1B}[0m\u{1B}[2J\u{1B}[H" + next.map(\.text).joined(separator: "\r\n"))
    }

    private static func patch(from previous: [Line], to next: [Line], changed: [Int], rows: Int) -> String? {
        var heights: [Int] = []
        heights.reserveCapacity(next.count)
        for (old, new) in zip(previous, next) {
            guard let height = new.height, height == old.height else { return nil }
            heights.append(height)
        }
        let scrolledAway = max(0, heights.reduce(0, +) - rows)

        var patch = ""
        var top = -scrolledAway
        var remaining = changed[...]
        for index in next.indices {
            guard remaining.first == index else {
                top += heights[index]
                continue
            }
            remaining.removeFirst()
            let line = next[index]
            let end = top + heights[index]
            guard top >= 0 else { return nil }
            // A row that scrolls in is filled with the background active at that moment, a patched row is not.
            let scrolledIn = end + scrolledAway > rows
            if scrolledIn, line.startStyle.hasBackground || (line.usesBackground && heights[index] > 1) { return nil }
            for row in top..<end {
                patch += "\u{1B}[\(row + 1);1H\u{1B}[0m\u{1B}[2K"
            }
            patch += "\u{1B}[\(top + 1);1H\(line.startStyle.sequences)\(line.text)"
            top = end
        }
        // The cursor belongs at the end of the last line. Writing that line leaves it there.
        return changed.last == next.count - 1 ? patch : "\u{1B}7\(patch)\u{1B}8"
    }

    /// The SGR sequences in effect at some point of the frame.
    private struct Style: Sendable, Equatable {
        var sequences = ""
        var hasBackground = false

        mutating func apply(_ parameters: Substring) {
            var codes = parameters.split(separator: ";", omittingEmptySubsequences: false)[...]
            if (codes.first ?? "0").allSatisfy({ $0 == "0" }) {
                self = Style()
                if codes.count <= 1 { return }
            }
            sequences += "\u{1B}[\(parameters)m"
            while let code = codes.popFirst() {
                let number = Int(code.prefix { $0 != ":" }) ?? 0
                switch number {
                case 0, 49: hasBackground = false
                case 40...47, 48, 100...107: hasBackground = true
                default: break
                }
                // `38;5;n` and `38;2;r;g;b`: the numbers of a colour are not codes of their own.
                if [38, 48, 58].contains(number), !code.contains(":") {
                    codes = codes.dropFirst(codes.first == "2" ? 4 : 2)
                }
            }
        }
    }

    private struct Line: Sendable {
        let source: String
        let text: String
        let startStyle: Style
        let endStyle: Style
        let usesBackground: Bool
        /// Screen rows the line takes, or nil when that is not certain.
        let height: Int?

        init(source: String, text: String, startStyle: Style, columns: Int) {
            self.source = source
            self.text = text
            self.startStyle = startStyle

            var style = startStyle
            var usesBackground = false
            var isReadable = true
            var isErased = false
            var certainCells = 0
            var otherScalars = 0
            var followsJoiner = false
            var scalars = Substring(text).unicodeScalars
            while isReadable, let scalar = scalars.popFirst() {
                switch scalar.value {
                case 0x1B:
                    guard scalars.popFirst() == "[" else {
                        isReadable = false
                        break
                    }
                    let parameters = Substring(scalars.prefix { ("0"..."9").contains($0) || $0 == ";" || $0 == ":" })
                    scalars = scalars.dropFirst(parameters.unicodeScalars.count)
                    let final = scalars.popFirst()
                    if final == "m" {
                        style.apply(parameters)
                        usesBackground = usesBackground || style.hasBackground
                    } else if final == "K", parameters.allSatisfy({ $0 == "0" }) {
                        isErased = true
                    } else {
                        isReadable = false
                    }
                case 0x00..<0x20, 0x7F..<0xA0:
                    isReadable = false
                case _ where isErased:
                    // Text after an erase to the end of the row may not wrap where it otherwise would.
                    isReadable = false
                default:
                    if Self.isAlwaysOneCell(scalar), !followsJoiner {
                        certainCells += 1
                    } else {
                        otherScalars += 1
                    }
                }
                followsJoiner = scalar.value == 0x200D
            }
            endStyle = style
            self.usesBackground = usesBackground

            // Two cells at most for any other scalar, and one left empty when it does not fit at the row's end.
            let least = Self.rows(cells: certainCells, columns: columns)
            let most = Self.rows(cells: certainCells + 3 * otherScalars, columns: columns)
            height = isReadable && least == most ? least : nil
        }

        private static func rows(cells: Int, columns: Int) -> Int {
            max(1, (cells + columns - 1) / max(1, columns))
        }

        /// What agent screens are made of. Only blocks where the terminal emulator's width table has no doubt.
        private static func isAlwaysOneCell(_ scalar: Unicode.Scalar) -> Bool {
            switch scalar.value {
            case 0x20...0x7E, 0xA1...0xAC, 0xAE...0x2FF, 0x2010...0x2027: true
            // Arrows, mathematical and technical symbols, box drawing, blocks, shapes, braille spinners.
            case 0x2190...0x2319, 0x23A0...0x23E8, 0x23F4...0x23FA, 0x2500...0x25FC, 0x2800...0x28FF: true
            // Dingbats, without the emoji among them.
            case 0x2700...0x27BF: !scalar.properties.isEmojiPresentation
            default: false
            }
        }
    }
}
