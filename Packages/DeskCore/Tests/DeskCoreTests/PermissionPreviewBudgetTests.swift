import DeskCore
import Testing

@Suite("Which permission requests the Agenda rail can show in full (JND-194)")
struct PermissionPreviewBudgetTests {
    /// The request's column in the 305 pt rail.
    private static let rail = 242.0

    private static func exceeds(_ text: String, width: Double = rail) -> Bool {
        PermissionPreviewBudget.exceeds(text, width: width)
    }

    @Test("A short one-line command fits")
    func shortCommand() {
        #expect(!Self.exceeds("Run `git status`?"))
    }

    @Test("Three short lines fit")
    func threeShortLines() {
        #expect(!Self.exceeds("Run these?\ngit fetch\ngit status"))
    }

    @Test(
        "Four lines do not fit, whatever breaks them",
        arguments: ["\n", "\r\n", "\r", "\u{2028}", "\u{2029}", "\u{85}"]
    )
    func fourLines(lineBreak: String) {
        #expect(Self.exceeds(["one", "two", "three", "four"].joined(separator: lineBreak)))
    }

    @Test("Blank lines and a trailing break are lines too")
    func blankLines() {
        #expect(Self.exceeds("ls\n\n\nrm -rf build"))
        #expect(Self.exceeds("one\ntwo\nthree\n"))
    }

    @Test("One long line that wraps past three does not fit")
    func longCommand() {
        #expect(Self.exceeds("rsync -a --delete " + String(repeating: "packages/very-long-folder-name/", count: 6)))
        #expect(Self.exceeds("| Step | Command |" + String(repeating: " | 1 | cat notes.txt |", count: 8)))
    }

    @Test("Wrapped lines and breaks add up")
    func wrappedAndBroken() {
        let wraps = String(repeating: "a", count: 60)
        #expect(!Self.exceeds("Run this?\n\(wraps)"))
        #expect(Self.exceeds("Run this?\n\(wraps)\n\(wraps)"))
    }

    @Test("A narrower column holds less")
    func narrowColumn() {
        let text = "git push --force-with-lease origin main:release-candidate"
        #expect(!Self.exceeds(text))
        #expect(Self.exceeds(text, width: 100))
    }

    @Test("Larger text holds less in the same column (JND-229)")
    func largerText() {
        let text = String(repeating: "a", count: 100)
        #expect(!PermissionPreviewBudget.exceeds(text, width: Self.rail, fontSize: PermissionPreviewBudget.standardFontSize))
        #expect(PermissionPreviewBudget.exceeds(text, width: Self.rail, fontSize: 16))
        #expect(!PermissionPreviewBudget.exceeds(text, width: 440, fontSize: 16))
        for size in [0, -11, Double.nan] { #expect(PermissionPreviewBudget.exceeds("a", width: Self.rail, fontSize: size), "\(size)") }
    }

    @Test("Tabs, ideographs and emoji take more room than letters")
    func wideCharacters() {
        #expect(!Self.exceeds(String(repeating: "a", count: 100)))
        #expect(Self.exceeds(String(repeating: "界", count: 100)))
        #expect(Self.exceeds(String(repeating: "🚀", count: 100)))
        #expect(Self.exceeds(String(repeating: "\t", count: 40)))
    }

    @Test("An unknown width never fits", arguments: [0.0, -1, 3, .nan, .infinity])
    func unknownWidth(width: Double) {
        #expect(Self.exceeds("ls", width: width))
    }
}
