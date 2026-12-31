/// Whether a permission request is too long to be read beside Allow in the Agenda rail (JND-194).
///
/// This counts characters, so it only ever says "too long". A request it passes must still fit the
/// layout itself before the row offers Allow, since word wrapping can take more lines than counted.
public enum PermissionPreviewBudget {
    public static let lineLimit = 3

    /// The row's font size, unless the Agenda is set to a larger one.
    public static let standardFontSize = 11.0

    /// The average advance of a character in the row's medium system font, for each point of its size.
    private static let characterWidthPerPoint = 6.0 / standardFontSize

    /// True when `text` needs more than `lineLimit` lines at `width` points, counting its own line breaks
    /// and the wrapping of long lines. An unknown width counts as too long.
    public static func exceeds(_ text: String, width: Double, fontSize: Double = standardFontSize) -> Bool {
        let characterWidth = characterWidthPerPoint * fontSize
        guard width.isFinite, characterWidth > 0, width >= characterWidth else { return true }
        let perLine = Int(width / characterWidth)
        var lines = 0
        for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let units = line.reduce(0) { $0 + advance($1) }
            lines += max(1, (units + perLine - 1) / perLine)
            if lines > lineLimit { return true }
        }
        return false
    }

    /// How many average characters wide one character is.
    private static func advance(_ character: Character) -> Int {
        if character == "\t" { return 4 }
        guard let scalar = character.unicodeScalars.first else { return 1 }
        return scalar.properties.isIdeographic || scalar.properties.isEmojiPresentation ? 2 : 1
    }
}
