/// The colours and text attributes in effect at one point of a terminal frame.
///
/// It holds the effect of the SGR sequences (`ESC [ … m`) read so far, not the sequences, so its size does
/// not grow with the frame: a mirrored pane may change colour on every line and never send a reset.
struct TerminalSGRStyle: Sendable, Equatable {
    /// More parameters than this in one sequence is nothing an agent sends, and emulators cut them off.
    private static let maxParameters = 32

    private enum Color: Sendable, Equatable {
        /// The code itself: 30-37 and 90-97 for text, 40-47 and 100-107 for the background.
        case basic(UInt8)
        case indexed(UInt8)
        case rgb(UInt8, UInt8, UInt8)
    }

    private struct Flags: OptionSet, Sendable {
        let rawValue: UInt16
        static let bold = Flags(rawValue: 1 << 0)
        static let dim = Flags(rawValue: 1 << 1)
        static let italic = Flags(rawValue: 1 << 2)
        static let blink = Flags(rawValue: 1 << 3)
        static let rapidBlink = Flags(rawValue: 1 << 4)
        static let inverse = Flags(rawValue: 1 << 5)
        static let hidden = Flags(rawValue: 1 << 6)
        static let strike = Flags(rawValue: 1 << 7)
        static let overline = Flags(rawValue: 1 << 8)

        static let codes: [(Flags, Int)] = [
            (.bold, 1), (.dim, 2), (.italic, 3), (.blink, 5), (.rapidBlink, 6),
            (.inverse, 7), (.hidden, 8), (.strike, 9), (.overline, 53),
        ]
    }

    private var foreground: Color?
    private var background: Color?
    private var underlineColor: Color?
    private var flags: Flags = []
    /// 0: none, 1: single, 2: double, 3: curly, 4: dotted, 5: dashed.
    private var underline: UInt8 = 0
    /// False from a parameter this type does not know up to the next reset. What the emulator shows then is
    /// not known here, so such a style can be neither restored nor compared.
    private(set) var isCertain = true

    var hasBackground: Bool { background != nil }

    /// Sequences that turn the default style into this one, or nil when it is not certain. At most one
    /// short sequence per attribute.
    var restoringSequences: String? {
        guard isCertain else { return nil }
        var codes = Flags.codes.compactMap { flags.contains($0.0) ? String($0.1) : nil }
        if underline > 0 { codes.append(underline == 1 ? "4" : "4:\(underline)") }
        if let foreground { codes.append(Self.code(for: foreground, extended: 38)) }
        if let background { codes.append(Self.code(for: background, extended: 48)) }
        if let underlineColor { codes.append(Self.code(for: underlineColor, extended: 58)) }
        return codes.map { "\u{1B}[\($0)m" }.joined()
    }

    private static func code(for color: Color, extended: Int) -> String {
        switch color {
        case .basic(let code): "\(code)"
        case .indexed(let index): "\(extended);5;\(index)"
        case .rgb(let red, let green, let blue): "\(extended);2;\(red);\(green);\(blue)"
        }
    }

    /// Applies the parameters of one SGR sequence (what stands between `ESC [` and `m`).
    mutating func apply(_ parameters: Substring) {
        var codes = parameters.split(separator: ";", omittingEmptySubsequences: false)[...]
        guard codes.count <= Self.maxParameters else {
            isCertain = false
            return
        }
        while let code = codes.popFirst() {
            if code.contains(":") {
                applyColonForm(code)
            } else if code.isEmpty {
                self = Self()
            } else if let number = Int(code) {
                apply(number, rest: &codes)
            } else {
                isCertain = false
            }
        }
    }

    private mutating func apply(_ number: Int, rest: inout ArraySlice<Substring>) {
        switch number {
        case 0: self = Self()
        case 1: flags.insert(.bold)
        case 2: flags.insert(.dim)
        case 3: flags.insert(.italic)
        case 4: underline = 1
        case 5: flags.insert(.blink)
        case 6: flags.insert(.rapidBlink)
        case 7: flags.insert(.inverse)
        case 8: flags.insert(.hidden)
        case 9: flags.insert(.strike)
        case 21: underline = 2
        case 22: flags.subtract([.bold, .dim])
        case 23: flags.remove(.italic)
        case 24: underline = 0
        case 25: flags.subtract([.blink, .rapidBlink])
        case 27: flags.remove(.inverse)
        case 28: flags.remove(.hidden)
        case 29: flags.remove(.strike)
        case 30...37, 90...97: foreground = .basic(UInt8(number))
        case 39: foreground = nil
        case 40...47, 100...107: background = .basic(UInt8(number))
        case 49: background = nil
        case 53: flags.insert(.overline)
        case 55: flags.remove(.overline)
        case 59: underlineColor = nil
        case 38, 48, 58:
            // `38;5;n` and `38;2;r;g;b`: the numbers of a colour are not codes of their own.
            let count = rest.first == "5" ? 2 : rest.first == "2" ? 4 : 0
            if count == 0 {
                isCertain = false
                rest.removeAll()
                return
            }
            setExtendedColor(number, Self.color(rest.prefix(count)))
            rest = rest.dropFirst(count)
        default: isCertain = false
        }
    }

    /// `4:3` (curly underline), `38:5:n`, `38:2:r:g:b` and `38:2:<colour space>:r:g:b`.
    private mutating func applyColonForm(_ code: Substring) {
        var parts = code.split(separator: ":", omittingEmptySubsequences: false)
        let number = Int(parts.removeFirst())
        switch number {
        case 4:
            guard parts.count == 1, let style = UInt8(parts[0]), style <= 5 else { break }
            underline = style
            return
        case 38, 48, 58:
            if parts.first == "2", parts.count == 5 { parts.remove(at: 1) }
            setExtendedColor(number!, Self.color(parts[...]))
            return
        default: break
        }
        isCertain = false
    }

    private mutating func setExtendedColor(_ target: Int, _ color: Color?) {
        guard let color else {
            isCertain = false
            return
        }
        switch target {
        case 38: foreground = color
        case 48: background = color
        default: underlineColor = color
        }
    }

    /// `5, n` or `2, r, g, b`; nil for anything else.
    private static func color(_ parts: ArraySlice<Substring>) -> Color? {
        let values = parts.dropFirst().compactMap { UInt8($0) }
        guard values.count == parts.count - 1 else { return nil }
        return switch (parts.first, values.count) {
        case ("5", 1): .indexed(values[0])
        case ("2", 3): .rgb(values[0], values[1], values[2])
        default: nil
        }
    }
}
