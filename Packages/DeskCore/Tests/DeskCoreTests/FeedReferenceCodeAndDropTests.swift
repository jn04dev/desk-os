import Foundation
import Testing
@testable import DeskCore

@Suite("Feed reference code detection and composer insertion (JND-144)")
struct FeedReferenceCodeAndDropTests {
    // MARK: - Reference code matching

    @Test("Matches known Linear and ask-jake reference codes in plain text and inline backticks")
    func matchesKnownPrefixes() {
        let text = "Track JND-143, `PAT-42`, (OD-12), BI-5: review FMR-9, MGH-101, VG-7, FLR-33 and `J-029`."
        let matches = FeedReferenceCodeRules.matches(in: text)
        #expect(matches.map(\.code) == [
            "JND-143",
            "PAT-42",
            "OD-12",
            "BI-5",
            "FMR-9",
            "MGH-101",
            "VG-7",
            "FLR-33",
            "J-029",
        ])

        let nsText = text as NSString
        for match in matches {
            #expect(nsText.substring(with: match.utf16Range) == match.code)
        }
    }

    @Test("Matches reference codes at sentence end and before colons or punctuation")
    func matchesWithPunctuation() {
        let text = "Fixed JND-144. Also see J-12: ready! [PAT-8] and **BI-12**."
        let matches = FeedReferenceCodeRules.matches(in: text)
        #expect(matches.map(\.code) == ["JND-144", "J-12", "PAT-8", "BI-12"])
    }

    @Test("Zero false positives on technical identifiers, dates, versions, lowercase, or unknown prefixes")
    func rejectsFalsePositives() {
        let text = [
            "UTF-8",
            "SHA-256",
            "HTTP-2",
            "2026-12-24",
            "v0.2.0",
            "macOS-15",
            "jnd-143",
            "J-1",
            "J-123456",
            "JND-123456",
            "PROJ-123",
            "ABC-99",
            "XJND-143",
            "JND-143X",
            "foo_JND-143",
            "JND-143_bar",
            "feat-JND-143",
            "JND-143-fix",
            "JND-143.md",
            "JND-143.1",
            "file:///Users/Jake/JND-131/notes.md",
            "https://linear.app/team/issue/JND-131",
            "https://example.com?id=PAT-42#J-029",
            "desk/JND-143/branch",
        ].joined(separator: " ")

        let matches = FeedReferenceCodeRules.matches(in: text)
        #expect(matches.isEmpty, "unexpected matches: \(matches.map(\.code))")
    }

    @Test("Skips codes that overlap existing link or excluded ranges")
    func skipsExcludedLinkRanges() {
        let text = "See JND-143 for link and JND-144 standalone."
        let nsText = text as NSString
        let linkRange = nsText.range(of: "JND-143")
        let matches = FeedReferenceCodeRules.matches(in: text, excludingRanges: [linkRange])
        #expect(matches.map(\.code) == ["JND-144"])
    }

    @Test("UTF-16 ranges remain accurate around multi-byte unicode characters")
    func utf16RangesWithUnicode() {
        let text = "Caf\u{00E9} \u{2022} JND-143 and \u{65E5}\u{672C}\u{8A9E} `J-029`"
        let matches = FeedReferenceCodeRules.matches(in: text)
        #expect(matches.map(\.code) == ["JND-143", "J-029"])
        let nsText = text as NSString
        for match in matches {
            #expect(nsText.substring(with: match.utf16Range) == match.code)
        }
    }

    // MARK: - Reference code draft insertion

    @Test("Appends reference codes cleanly to empty, trailing-whitespace, and non-empty drafts")
    func appendReferenceCodeFormatsCleanly() {
        #expect(FeedComposerDraftInsertion.appendReferenceCode("JND-143", to: "") == "JND-143: ")
        #expect(FeedComposerDraftInsertion.appendReferenceCode("  JND-143 \n", to: "") == "JND-143: ")
        #expect(FeedComposerDraftInsertion.appendReferenceCode("   ", to: "keep") == "keep")

        let first = FeedComposerDraftInsertion.appendReferenceCode("JND-143", to: "")
        let withDictation = first + "ship this today"
        let second = FeedComposerDraftInsertion.appendReferenceCode("PAT-42", to: withDictation)
        #expect(second == "JND-143: ship this today PAT-42: ")

        let third = FeedComposerDraftInsertion.appendReferenceCode("J-029", to: second)
        #expect(third == "JND-143: ship this today PAT-42: J-029: ")

        let afterNewline = FeedComposerDraftInsertion.appendReferenceCode("OD-12", to: "Line 1\n")
        #expect(afterNewline == "Line 1\nOD-12: ")
    }

    // MARK: - File path draft insertion

    @Test("Appends single and multiple local file paths cleanly without reading files")
    func appendFilePathsFormatsCleanly() throws {
        let spaced = URL(fileURLWithPath: "/Users/Jake/01 JN VAULT/Notes/Plan 1.md")
        let second = URL(fileURLWithPath: "/Users/Jake/Code/desk-os/AGENTS.md")
        let web = try #require(URL(string: "https://example.com/not-a-file"))

        #expect(FeedComposerDraftInsertion.appendFilePaths([], to: "draft") == "draft")
        #expect(FeedComposerDraftInsertion.appendFilePaths([web], to: "draft") == "draft")

        #expect(
            FeedComposerDraftInsertion.appendFilePaths([spaced], to: "")
                == "/Users/Jake/01 JN VAULT/Notes/Plan 1.md"
        )
        #expect(
            FeedComposerDraftInsertion.appendFilePaths([spaced], to: "JND-143: ")
                == "JND-143: /Users/Jake/01 JN VAULT/Notes/Plan 1.md"
        )
        #expect(
            FeedComposerDraftInsertion.appendFilePaths([spaced], to: "Review")
                == "Review /Users/Jake/01 JN VAULT/Notes/Plan 1.md"
        )
        #expect(
            FeedComposerDraftInsertion.appendFilePaths([spaced, second, web], to: "")
                == "/Users/Jake/01 JN VAULT/Notes/Plan 1.md\n/Users/Jake/Code/desk-os/AGENTS.md"
        )
        #expect(
            FeedComposerDraftInsertion.appendFilePaths([spaced, second], to: "Check these:")
                == "Check these:\n/Users/Jake/01 JN VAULT/Notes/Plan 1.md\n/Users/Jake/Code/desk-os/AGENTS.md"
        )
        #expect(
            FeedComposerDraftInsertion.appendFilePaths([spaced, second], to: "Files:\n")
                == "Files:\n/Users/Jake/01 JN VAULT/Notes/Plan 1.md\n/Users/Jake/Code/desk-os/AGENTS.md"
        )
    }
}
