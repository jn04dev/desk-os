import Foundation
import Testing
@testable import DeskCore

/// Pins what `prepareInlineMarkdown` returns for a varied set of pieces. The expected texts were
/// recorded from the version that compiled its patterns on every call, so a faster version must
/// give exactly the same links.
@Suite("Inline markdown link preparation")
struct FileLinkPreparationTests {
    /// Input and prepared text; nil when the input comes back unchanged.
    static let corpus: [(input: String, prepared: String?)] = [
        ("", nil),
        ("Plain words with a / slash and an https://example.com/docs link.", nil),
        ("Wrote /Users/demo/scratch/plan.md today", "Wrote [plan.md](file:///Users/demo/scratch/plan.md) today"),
        ("/Users/demo/a.md and /Users/demo/b.html, then (/Users/demo/OLD.HTML).",
         "[a.md](file:///Users/demo/a.md) and [b.html](file:///Users/demo/b.html), then ([OLD.HTML](file:///Users/demo/OLD.HTML))."),
        ("Failing at /Users/demo/Code/app/Feed.swift:42 and /Users/demo/Code/app/Feed.swift:42:7.",
         "Failing at [Feed.swift](file:///Users/demo/Code/app/Feed.swift#L42) and [Feed.swift](file:///Users/demo/Code/app/Feed.swift#L42)."),
        ("Section /Users/demo/notes.md#L3-L9 here", "Section [notes.md](file:///Users/demo/notes.md#L3-L9) here"),
        ("Not a file: /Users/demo/folder/ or /Users/ or /Users/demo", nil),
        ("Not at a word start: a/Users/demo/q.md or x:/Users/demo/q.md", nil),
        ("Code `/Users/demo/code.swift` stays, /Users/demo/real.swift links",
         "Code `/Users/demo/code.swift` stays, [real.swift](file:///Users/demo/real.swift) links"),
        ("Open [the report](file:///Users/demo/Demo Notes/report.html) now",
         "Open [the report](file:///Users/demo/Demo%20Notes/report.html) now"),
        ("Two [a](file:///Users/demo/a b/c.md) and [b](file:///Users/demo/d%20e.md#L1) links",
         "Two [a](file:///Users/demo/a%20b/c.md) and [b](file:///Users/demo/d%20e.md#L1) links"),
        ("[label](/Users/demo/inside.md) and https://example.com/Users/demo/x.md", nil),
        ("Bare file:///Users/demo/f.md and file:///tmp/no users.txt", nil),
        ("file:// alone and ](file:// broken", nil),
        ("Emoji 👩‍👩‍👧 before /Users/demo/é/x.md and after /Users/demo/日本/y.md", nil),
        ("Accents e\u{301} then /Users/demo/z_1-2~3+4@5.txt!",
         "Accents e\u{301} then [z_1-2~3+4@5.txt](file:///Users/demo/z_1-2~3+4@5.txt)!"),
        ("Line one /Users/demo/one.md\r\nline two /Users/demo/two.md\n`code",
         "Line one [one.md](file:///Users/demo/one.md)\r\nline two [two.md](file:///Users/demo/two.md)\n`code"),
        ("Percent /Users/demo/100%/a.md and /Users/demo/My%20Notes/b.md", nil),
        ("**/Users/demo/bold.md** and _/Users/demo/under.md_",
         "**[bold.md](file:///Users/demo/bold.md)** and _/Users/demo/under.md_"),
        ("lowercase /users/demo/a.md and FILE:///Users/demo/up.md", nil),
        ("Unclosed [x](file:///Users/demo/a b.md and `tick /Users/demo/c.md",
         "Unclosed [x](file:///Users/demo/a b.md and `tick [c.md](file:///Users/demo/c.md)"),
    ]

    @Test("Every piece is prepared exactly as before")
    func corpusIsUnchanged() {
        // Twice: the patterns are shared between calls.
        for _ in 1...2 {
            for (input, prepared) in Self.corpus {
                #expect(FileLinkParser.prepareInlineMarkdown(input) == prepared ?? input)
            }
        }
    }

    @Test("Preparing the same pieces from many threads gives the same links")
    func sharedPatternsAreThreadSafe() async {
        await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    (0..<50).allSatisfy { _ in
                        Self.corpus.allSatisfy { FileLinkParser.prepareInlineMarkdown($0.input) == $0.prepared ?? $0.input }
                    }
                }
            }
            for await same in group { #expect(same) }
        }
    }
}
