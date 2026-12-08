import Foundation
import Testing
@testable import DeskCore

@Suite("MarkdownBlockParser")
struct MarkdownBlockParserTests {
    @Test("Empty and whitespace-only inputs produce zero blocks")
    func emptyInputs() {
        #expect(MarkdownBlockParser.parse("") == [])
        #expect(MarkdownBlockParser.parse("   \n\t\n  ") == [])
    }

    @Test("Parses ATX headings H1 through H6, strips optional closing hashes, and preserves inline Markdown")
    func parsesATXHeadings() {
        let md = """
        # Title **Bold**
        ## Subtitle with `code` ##
        ### Section Three ###   
         #### Indented H4
          ##### H5 [Link](https://example.com)
           ###### H6 C#
        ##
        """

        let blocks = MarkdownBlockParser.parse(md)
        #expect(blocks == [
            .heading(level: 1, text: "Title **Bold**"),
            .heading(level: 2, text: "Subtitle with `code`"),
            .heading(level: 3, text: "Section Three"),
            .heading(level: 4, text: "Indented H4"),
            .heading(level: 5, text: "H5 [Link](https://example.com)"),
            .heading(level: 6, text: "H6 C#"),
            .heading(level: 2, text: ""),
        ])
    }

    @Test("Never misparses issue numbers, hashtags, 7+ hashes, or 4-space indented hashes as headings")
    func doesNotMisparsedNonHeadings() {
        let md = """
        #123 fixed the updater hang
        #hashtag stays prose
        ####### Seven hashes is prose
            # Four spaces indented is prose
        """

        let blocks = MarkdownBlockParser.parse(md)
        #expect(blocks == [
            .paragraph(
                """
                #123 fixed the updater hang
                #hashtag stays prose
                ####### Seven hashes is prose
                    # Four spaces indented is prose
                """
            ),
        ])
    }

    @Test("Parses unordered bullet lists with -, *, +, and Unicode bullets plus nested indentation")
    func parsesUnorderedListsWithNesting() {
        let md = """
        - First **bold** item
          - Nested child A
            * Deep child B
          • Unicode bullet child
        + Second top-level item
          continued line
        """

        let blocks = MarkdownBlockParser.parse(md)
        #expect(blocks == [
            .list([
                MarkdownListItem(marker: .bullet, indentLevel: 0, text: "First **bold** item"),
                MarkdownListItem(marker: .bullet, indentLevel: 1, text: "Nested child A"),
                MarkdownListItem(marker: .bullet, indentLevel: 2, text: "Deep child B"),
                MarkdownListItem(marker: .bullet, indentLevel: 1, text: "Unicode bullet child"),
                MarkdownListItem(marker: .bullet, indentLevel: 0, text: "Second top-level item\ncontinued line"),
            ]),
        ])
    }

    @Test("Parses ordered lists with explicit numbering and mixed nested bullets")
    func parsesOrderedListsAndMixedNesting() {
        let md = """
        1. Build `DeskCore` parser
           - Support headings
           - Support lists
        2. Fix macOS updater hang
           1. Dismiss modal sheets
           2. Detach swap helper
        """

        let blocks = MarkdownBlockParser.parse(md)
        #expect(blocks == [
            .list([
                MarkdownListItem(marker: .ordered(1), indentLevel: 0, text: "Build `DeskCore` parser"),
                MarkdownListItem(marker: .bullet, indentLevel: 1, text: "Support headings"),
                MarkdownListItem(marker: .bullet, indentLevel: 1, text: "Support lists"),
                MarkdownListItem(marker: .ordered(2), indentLevel: 0, text: "Fix macOS updater hang"),
                MarkdownListItem(marker: .ordered(1), indentLevel: 1, text: "Dismiss modal sheets"),
                MarkdownListItem(marker: .ordered(2), indentLevel: 1, text: "Detach swap helper"),
            ]),
        ])
    }

    @Test("Splits top-level unordered and ordered lists cleanly while preserving non-1 start numbers")
    func splitsTopLevelListFamilies() {
        let md = """
        - Bullet A
        - Bullet B
        3. Step three
        4. Step four
        """

        let blocks = MarkdownBlockParser.parse(md)
        #expect(blocks == [
            .list([
                MarkdownListItem(marker: .bullet, indentLevel: 0, text: "Bullet A"),
                MarkdownListItem(marker: .bullet, indentLevel: 0, text: "Bullet B"),
            ]),
            .list([
                MarkdownListItem(marker: .ordered(3), indentLevel: 0, text: "Step three"),
                MarkdownListItem(marker: .ordered(4), indentLevel: 0, text: "Step four"),
            ]),
        ])
    }

    @Test("Parses thematic breaks before bullet lists without false positives")
    func parsesThematicBreaks() {
        let md = """
        Above
        ---
        ***
        ___
        * * *
        -- not a break
        Below
        """

        let blocks = MarkdownBlockParser.parse(md)
        #expect(blocks == [
            .paragraph("Above"),
            .thematicBreak,
            .thematicBreak,
            .thematicBreak,
            .thematicBreak,
            .paragraph("-- not a break\nBelow"),
        ])
    }

    @Test("Parses multi-line and nested blockquotes recursively with depth cap")
    func parsesBlockquotes() {
        let md = """
        > **Note:** Key caveat
        >
        > - Point one
        > - Point two
        > > Nested callout
        """

        let blocks = MarkdownBlockParser.parse(md)
        #expect(blocks == [
            .blockquote([
                .paragraph("**Note:** Key caveat"),
                .list([
                    MarkdownListItem(marker: .bullet, indentLevel: 0, text: "Point one"),
                    MarkdownListItem(marker: .bullet, indentLevel: 0, text: "Point two"),
                ]),
                .blockquote([
                    .paragraph("Nested callout"),
                ]),
            ]),
        ])

        // Pathological deep nesting must never crash or blow stack; caps cleanly at depth 4.
        let deep = String(repeating: "> ", count: 25) + "deep text"
        let deepBlocks = MarkdownBlockParser.parse(deep)
        #expect(deepBlocks.count == 1)
    }

    @Test("Parses fenced code blocks with backticks, tildes, unclosed EOF, and rejects inline triple backticks")
    func parsesFencedCodeBlocks() {
        let md = """
        Inline ```not a fence``` stays prose.

        ```swift
        # Not a heading inside code
        - Not a bullet
        let x = 1
        ```

        ~~~bash
        echo "hi"
        ~~~

        ```json
        {"unclosed": true}
        """

        let blocks = MarkdownBlockParser.parse(md)
        #expect(blocks == [
            .paragraph("Inline ```not a fence``` stays prose."),
            .codeBlock(language: "swift", code: "# Not a heading inside code\n- Not a bullet\nlet x = 1"),
            .codeBlock(language: "bash", code: "echo \"hi\""),
            .codeBlock(language: "json", code: "{\"unclosed\": true}"),
        ])
    }

    @Test("Normalizes CRLF line endings and handles realistic CLI response with mixed blocks and no blank lines")
    func handlesRealisticCLIResponseAndCRLF() {
        let md = "# Release Summary\r\nHere is what shipped:\r\n## Highlights\r\n- **Bold**, *italic*, ~~strike~~, `code`, [link](https://example.com)\r\n- Fixed #42\r\n---\r\n> Verified on `build-node-b`\r\n```sh\r\nmini-run status\r\n```\r\nDone."

        let blocks = MarkdownBlockParser.parse(md)
        #expect(blocks == [
            .heading(level: 1, text: "Release Summary"),
            .paragraph("Here is what shipped:"),
            .heading(level: 2, text: "Highlights"),
            .list([
                MarkdownListItem(marker: .bullet, indentLevel: 0, text: "**Bold**, *italic*, ~~strike~~, `code`, [link](https://example.com)"),
                MarkdownListItem(marker: .bullet, indentLevel: 0, text: "Fixed #42"),
            ]),
            .thematicBreak,
            .blockquote([
                .paragraph("Verified on `build-node-b`"),
            ]),
            .codeBlock(language: "sh", code: "mini-run status"),
            .paragraph("Done."),
        ])
    }

    @Test("Preserves multi-line paragraphs and does not treat plain asterisks or numbers as lists")
    func preservesParagraphsAndAvoidsListFalsePositives() {
        let md = """
        Line one with *italic* text
        *still italic* on line two
        1.5x faster than before
        -flag value
        """

        let blocks = MarkdownBlockParser.parse(md)
        #expect(blocks == [
            .paragraph(
                """
                Line one with *italic* text
                *still italic* on line two
                1.5x faster than before
                -flag value
                """
            ),
        ])
    }
}
