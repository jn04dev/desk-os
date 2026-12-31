import Foundation

/// What the person typed or pasted and Desk has not sent yet, in order (JND-218).
struct TerminalInputQueue: Sendable {
    struct Piece: Sendable, Equatable {
        var text = ""
        var keys: [TerminalAllowedKey] = []
        /// Holds text from a paste, of which no part may go missing in the middle.
        var isPaste = false
    }

    /// The limits of Desk Server for one message. It counts text as UTF-16, as JavaScript does.
    static let textLimit = 4000
    static let keyLimit = 32

    private var pieces: [Piece] = []

    var isEmpty: Bool { pieces.isEmpty }
    var holdsPaste: Bool { pieces.contains(where: \.isPaste) }

    mutating func append(text: String?, keys: [TerminalAllowedKey] = [], isPaste: Bool = false) {
        for part in Self.parts(of: text ?? "") { pieces.append(Piece(text: part, isPaste: isPaste)) }
        for start in stride(from: 0, to: keys.count, by: Self.keyLimit) {
            pieces.append(Piece(keys: Array(keys[start..<min(start + Self.keyLimit, keys.count)])))
        }
    }

    /// Everything that fits into one message. The server types the text of a message first and then its keys, so text
    /// that follows a key waits for the next one.
    mutating func next() -> Piece? {
        guard !pieces.isEmpty else { return nil }
        var piece = pieces.removeFirst()
        while let following = pieces.first {
            let fitsText = following.text.isEmpty
                || piece.keys.isEmpty && piece.text.utf16.count + following.text.utf16.count <= Self.textLimit
            guard fitsText, piece.keys.count + following.keys.count <= Self.keyLimit else { break }
            piece.text += following.text
            piece.keys += following.keys
            piece.isPaste = piece.isPaste || following.isPaste
            pieces.removeFirst()
        }
        return piece
    }

    mutating func putBack(_ piece: Piece) { pieces.insert(piece, at: 0) }
    mutating func removeAll() { pieces.removeAll() }

    private static func parts(of text: String) -> [String] {
        guard text.utf16.count > textLimit else { return text.isEmpty ? [] : [text] }
        var parts: [String] = [], part = "", length = 0
        // Never inside a character: half of one would arrive as two broken signs.
        for character in text {
            let size = character.utf16.count
            if length + size > textLimit, !part.isEmpty {
                parts.append(part)
                part = ""
                length = 0
            }
            part.append(character)
            length += size
        }
        parts.append(part)
        return parts
    }
}

/// The clipboard as text that a terminal can take.
enum TerminalPaste {
    /// Line breaks become `\n` and stay part of the text, so that a program that takes a paste gets it in one piece.
    /// Desk Server refuses a text with any other control character except tab, so those are left out, and colour codes
    /// with them.
    static func text(from clipboard: String) -> String {
        let lines = clipboard
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{1B}\\[[0-?]*[ -/]*[@-~]", with: "", options: .regularExpression)
        return String(String.UnicodeScalarView(lines.unicodeScalars.filter {
            $0 == "\n" || $0 == "\t" || $0.properties.generalCategory != .control
        }))
    }
}
