@testable import DeskCore
import Foundation
import Testing

@Suite("Draft message blocks (JND-225)")
struct DraftMessageTests {
    private func draft(_ source: String) throws -> MarkdownDraftMessage {
        let blocks = MarkdownBlockParser.parse(source)
        try #require(blocks.count == 1)
        guard case .draftMessage(let draft) = blocks[0] else {
            throw Unexpected(block: blocks[0])
        }
        return draft
    }

    private struct Unexpected: Error { let block: MarkdownBlock }

    @Test("All six tags make a draft, in any case and with either fence", arguments: [
        ("message", "Draft message"), ("draft", "Draft message"), ("whatsapp", "WhatsApp draft"),
        ("email", "Email draft"), ("sms", "SMS draft"), ("teams", "Teams draft"),
    ])
    func tags(tag: String, title: String) throws {
        for spelling in [tag, tag.uppercased(), tag.capitalized] {
            for fence in ["```", "~~~", "`````"] {
                let plain = try draft("\(fence)\(spelling)\nHi there\n\(fence)")
                #expect(plain.title == title)
                #expect(plain.recipient == nil)
                #expect(plain.text == "Hi there")
                let named = try draft("\(fence) \(spelling) \t Baja Legal Group  \nHi there\n\(fence)")
                #expect(named.title == "\(title) · Baja Legal Group")
                #expect(named.recipient == "Baja Legal Group")
            }
        }
    }

    @Test("Every other fence stays a code block", arguments: [
        "", "swift", "python", "bash", "json", "text", "messages", "drafts", "email.txt", "whatsapp:Caroline", "js message", "smsx",
    ])
    func codeFences(info: String) {
        let source = "```\(info)\n**a** = 1\n\n> b\n```"
        #expect(MarkdownBlockParser.parse(source) == [.codeBlock(language: info, code: "**a** = 1\n\n> b")])
        #expect(MarkdownFeedSegment.segments(of: source) == nil)
    }

    @Test("An empty draft has a title and no text")
    func empty() throws {
        for body in ["", "\n", "\n   \n\t\n"] {
            let empty = try draft("```whatsapp Caroline\n\(body)```")
            #expect(empty.text == "")
            #expect(empty.title == "WhatsApp draft · Caroline")
        }
        #expect(try draft("```sms").text == "")
    }

    @Test("A draft keeps its place between other blocks and ends at its own fence")
    func amongOtherBlocks() {
        let source = "Send this:\n```email Ana\nHola\n\n- uno\n```\n```swift\nlet a = 1\n```\nDone."
        let blocks = MarkdownBlockParser.parse(source)
        #expect(blocks.count == 4)
        #expect(blocks[0] == .paragraph("Send this:"))
        #expect(blocks[2] == .codeBlock(language: "swift", code: "let a = 1"))
        #expect(blocks[3] == .paragraph("Done."))
    }

    @Test("A draft that streams in ends as the same blocks as a whole parse")
    func streaming() {
        let source = "Send this:\n\n```whatsapp Caroline\nHi **Caroline**,\n\n- one\n- two\n```\n\nThen stop."
        var document = StreamingMarkdownDocument()
        var text = ""
        for character in source {
            text.append(character)
            document.update(to: text)
            #expect(document.blocks == MarkdownBlockParser.parse(text))
        }
        #expect(MarkdownBlockParser.parse(source)[1].revealPieceLengths == [1])
    }
}

@Suite("Plain text for a paste (JND-225)")
struct MarkdownPlainTextTests {
    @Test("Markdown marks go, the words stay", arguments: [
        ("**bold** and __bold__", "bold and bold"),
        ("*italic* and _italic_", "italic and italic"),
        ("***both***", "both"),
        ("Run `npm **test**` now", "Run npm **test** now"),
        ("~~old~~ new", "old new"),
        ("See [the plan](https://example.com/a?b=1&c=2).", "See the plan (https://example.com/a?b=1&c=2)."),
        ("See [the **bold** plan](https://example.com/a).", "See the bold plan (https://example.com/a)."),
        ("[https://example.com](https://example.com)", "https://example.com"),
        ("[example.com](https://example.com/)", "example.com"),
        ("<https://example.com/a>", "https://example.com/a"),
        ("https://example.com/a_b_c", "https://example.com/a_b_c"),
        ("[Ana](mailto:ana@example.com)", "Ana (ana@example.com)"),
        ("## Subject", "Subject"),
        ("> quoted", "quoted"),
        (">> **twice**", "twice"),
        ("> > spaced", "spaced"),
        ("\\*not italic\\*", "*not italic*"),
    ])
    func strips(source: String, expected: String) {
        #expect(MarkdownPlainText.text(from: source) == expected)
    }

    @Test("Text that only looks like Markdown is left alone", arguments: [
        "Rooms 5*6 and 7*8", "10~15 people, 3~5 cars", "snake_case_name and other_name", "Hi [Name], see you", "Hi <name>, see you",
        "#1 on the list, #hashtag", ">50 guests", "2 * 3 * 4", "AT&T, R&D", "a -> b", "Path C:\\Users\\Jake", "--\nJake", "¿Qué tal? 👋🏽 ñ",
        "---", "* * *", "1. one\n2. two", "3) three",
    ])
    func leaves(source: String) {
        #expect(MarkdownPlainText.text(from: source) == source)
    }

    @Test("Paragraphs, line breaks, bullets and their nesting survive")
    func structure() {
        let source = """


        Hi **Caroline**,

        First line
        second line\u{20}\u{20}

        - one
        * two
          + *three*
        • four
        1. five

        **Thanks,
        Athena**

          \t
        """
        #expect(MarkdownPlainText.text(from: source) == """
        Hi Caroline,

        First line
        second line

        - one
        - two
          - three
        • four
        1. five

        Thanks,
        Athena
        """)
    }

    @Test("Every line ending gives the same text")
    func lineEndings() {
        let source = "Hi,\n\n> **one\n> two**\n\n- a\n"
        for ending in ["\r\n", "\r"] {
            #expect(MarkdownPlainText.text(from: source.replacingOccurrences(of: "\n", with: ending)) == "Hi,\n\none\ntwo\n\n- a")
        }
    }

    @Test("Code inside keeps its characters and loses its fences")
    func fencedCode() {
        #expect(MarkdownPlainText.text(from: "Run:\n```bash\nls *a* *b*  \n# note\n```\n**done**") == "Run:\nls *a* *b*\n# note\ndone")
    }

    @Test("Nothing in, nothing out")
    func empty() {
        for source in ["", " ", "\n\n", "> \n>"] {
            #expect(MarkdownPlainText.text(from: source) == "")
        }
    }

    @Test("Hostile text stays fast")
    func hostile() {
        let start = ContinuousClock.now
        for unit in ["[", "*", "`", "[a](", "> ", "**a", "_a "] {
            _ = MarkdownPlainText.text(from: String(repeating: unit, count: 20_000))
        }
        #expect(ContinuousClock.now - start < .seconds(10))
    }
}

@Suite("Drafts and quotes in a finished message (JND-225)")
struct DraftMessageSegmentTests {
    @Test("A message is split at its drafts")
    func drafts() throws {
        let source = "Here it is:\n\n```whatsapp Caroline\nHi **Caroline**\n```\n\n```swift\nlet a = 1\n```\n\nSend it?"
        for ending in ["\n", "\r\n", "\r"] {
            let segments = try #require(MarkdownFeedSegment.segments(of: source.replacingOccurrences(of: "\n", with: ending)))
            try #require(segments.count == 3)
            guard case .text = segments[0], case .draft(let draft) = segments[1], case .text(let rest) = segments[2] else {
                Issue.record("expected text, a draft and text, got \(segments)")
                return
            }
            #expect(draft.text == "Hi Caroline")
            #expect(MarkdownBlockParser.parse(rest) == [.codeBlock(language: "swift", code: "let a = 1"), .paragraph("Send it?")])
        }
        #expect(MarkdownFeedSegment.previewText(of: source).hasPrefix("Here it is:\nHi Caroline\n"))
    }

    @Test("The check before the parse finds every draft")
    func fastPath() {
        for source in ["```draft", "text\n  ~~~~ TEAMS Ops\nhi", "a\r```Sms\rhi", "> ```email\n> hi"] {
            #expect(MarkdownFeedSegment.mayContainDraftOrQuote(source), "\(source)")
            #expect(MarkdownFeedSegment.segments(of: source) != nil, "\(source)")
        }
        for source in ["", "message", "``message", "a ```message", "a > b", "```", "```\n"] {
            #expect(!MarkdownFeedSegment.mayContainDraftOrQuote(source), "\(source)")
        }
    }

    @Test("A quote of two lines or 120 characters can be copied without its marks")
    func longQuotes() throws {
        let long = String(repeating: "a", count: 120)
        for (source, expected) in [
            ("> Hi **Caroline**,\n>\n> - one\n> * two", "Hi Caroline,\n\n- one\n- two"),
            ("> one\n> two", "one\ntwo"),
            ("> " + long, long),
        ] {
            let segments = try #require(MarkdownFeedSegment.segments(of: "Draft:\n\n" + source + "\n\nOk?"))
            try #require(segments.count == 3)
            guard case .quote(_, let plainText) = segments[1] else {
                Issue.record("expected a quote, got \(segments[1])")
                return
            }
            #expect(plainText == expected)
        }
    }

    @Test("A short quote stays in the message's single text view", arguments: [
        "> one line", "> one\n>\n>", "> " + String(repeating: "a", count: 119), "Text\n\n> short\n\nmore",
    ])
    func shortQuotes(source: String) {
        #expect(MarkdownFeedSegment.segments(of: source) == nil)
    }

    @Test("A quote around a table or a draft leaves the copying to them")
    func quotedCards() throws {
        for source in ["> Look:\n>\n> | a | b |\n> |---|---|\n> | 1 | 2 |", "> Send:\n>\n> ```sms\n> hi\n> ```"] {
            let segments = try #require(MarkdownFeedSegment.segments(of: source))
            guard case .quote(let inner, let plainText) = segments.first else {
                Issue.record("expected a quote")
                return
            }
            #expect(plainText == nil)
            #expect(inner.count == 2)
        }
    }
}
