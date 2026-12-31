import Foundation

/// Markdown as plain text that pastes cleanly into WhatsApp or an email (JND-225).
///
/// Paragraphs, line breaks, bullets and numbers stay. Emphasis, code marks, heading marks and quote marks
/// go, and a link becomes "text (address)".
public enum MarkdownPlainText {
    public static func text(from source: String) -> String {
        var output: [String] = []
        // Lines whose inline Markdown is read together, because emphasis can run over a line break.
        var pending: [Line] = []
        var openFence: MarkdownBlockParser.CodeFenceOpener?

        func flush() {
            output += strippingInline(pending)
            pending.removeAll()
        }

        for sourceLine in MarkdownBlockParser.sourceLines(source[...]).lines {
            let line = trimmingEnd(removingQuoteMarks(sourceLine))
            if let fence = openFence {
                if MarkdownBlockParser.isCodeFenceCloser(line, fenceChar: fence.char, minLength: fence.length) {
                    openFence = nil
                } else {
                    output.append(line)
                }
            } else if let fence = MarkdownBlockParser.parseCodeFenceOpener(line) {
                flush()
                openFence = fence
            } else if line.isEmpty || MarkdownBlockParser.isThematicBreak(line) {
                flush()
                output.append(line)
            } else if let heading = MarkdownBlockParser.parseATXHeading(line) {
                flush()
                output += strippingInline([Line(prefix: "", content: heading.text)])
            } else {
                let next = Line(line)
                if next.startsItem { flush() }
                pending.append(next)
            }
        }
        flush()

        guard let first = output.firstIndex(where: { !$0.isEmpty }),
              let last = output.lastIndex(where: { !$0.isEmpty })
        else { return "" }
        return output[first...last].joined(separator: "\n")
    }

    // MARK: - Lines

    private struct Line {
        /// The indentation and the list marker, which are not inline Markdown.
        let prefix: String
        let content: String
        var startsItem = false

        init(prefix: String, content: String) {
            self.prefix = prefix
            self.content = content
        }

        init(_ line: String) {
            let indentation = line.prefix(while: \.isWhitespace)
            let rest = line[indentation.endIndex...]
            let marker = rest.prefix(while: { !$0.isWhitespace })
            let gap = rest[marker.endIndex...].prefix(while: \.isWhitespace)
            let isNumber = (marker.last == "." || marker.last == ")") && marker.count > 1
                && marker.dropLast().allSatisfy { $0.isASCII && $0.isNumber }
            startsItem = !gap.isEmpty && (["-", "*", "+", "\u{2022}"].contains(marker) || isNumber)
            if startsItem {
                prefix = String(indentation) + (marker == "*" || marker == "+" ? "-" : String(marker)) + String(gap)
                content = String(rest[gap.endIndex...])
            } else {
                prefix = String(indentation)
                content = String(rest)
            }
        }
    }

    /// `line` without the `>` marks it starts with. A mark needs a space, another mark or nothing after it,
    /// so ">50 guests" keeps its sign.
    private static func removingQuoteMarks(_ line: String) -> String {
        var line = line[...]
        while true {
            let rest = line.drop(while: { $0 == " " })
            guard rest.first == ">" else { return String(line) }
            let after = rest.dropFirst()
            guard let next = after.first else { return "" }
            guard next == " " || next == ">" else { return String(line) }
            line = next == " " ? after.dropFirst() : after
        }
    }

    private static func trimmingEnd(_ line: String) -> String {
        var line = line[...]
        while let last = line.last, last.isWhitespace { line.removeLast() }
        return String(line)
    }

    // MARK: - Inline Markdown

    private static func strippingInline(_ lines: [Line]) -> [String] {
        guard !lines.isEmpty else { return [] }
        let together = strippingInline(lines.map(\.content).joined(separator: "\n"))
            .split(separator: "\n", omittingEmptySubsequences: false)
        let contents = together.count == lines.count
            ? together.map(String.init)
            : lines.map { strippingInline($0.content).replacingOccurrences(of: "\n", with: " ") }
        return zip(lines, contents).map { trimmingEnd($0.prefix + $1) }
    }

    private static func strippingInline(_ text: String) -> String {
        guard text.contains(where: { "*_`~[<\\&".contains($0) }),
              let parsed = try? AttributedString(
                  markdown: hidingSigns(in: text),
                  options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
              )
        else { return text }
        var output = ""
        for (link, range) in parsed.runs[\.link] {
            let label = String(parsed[range].characters)
            output += label
            guard let link else { continue }
            let address = readableAddress(link)
            if bare(address) != bare(label) { output += " (\(address))" }
        }
        return showingSigns(in: output)
    }

    private static func readableAddress(_ link: URL) -> String {
        let address = link.absoluteString
        for scheme in ["mailto:", "tel:"] where address.lowercased().hasPrefix(scheme) {
            return String(address.dropFirst(scheme.count))
        }
        return address
    }

    /// An address as people write it, to tell whether a link's text already is its address.
    private static func bare(_ address: String) -> String {
        var address = address.lowercased()[...]
        for scheme in ["https://", "http://"] where address.hasPrefix(scheme) { address = address.dropFirst(scheme.count) }
        if address.hasSuffix("/") { address = address.dropLast() }
        return String(address)
    }

    /// Signs between two digits, as in "5*6" and "10~15", are arithmetic and ranges. Markdown would read a
    /// pair of them as emphasis and drop them, so characters nobody types stand in for them meanwhile.
    private static let signs: [(sign: Character, standIn: Character, encoded: String)] = [
        ("*", "\u{E000}", "%EE%80%80"), ("~", "\u{E001}", "%EE%80%81"),
    ]

    private static func hidingSigns(in text: String) -> String {
        var characters = Array(text)
        guard characters.count > 2 else { return text }
        for index in 1..<(characters.count - 1) where characters[index - 1].isNumber && characters[index + 1].isNumber {
            if let match = signs.first(where: { $0.sign == characters[index] }) { characters[index] = match.standIn }
        }
        return String(characters)
    }

    private static func showingSigns(in text: String) -> String {
        signs.reduce(text) { text, entry in
            text.replacingOccurrences(of: String(entry.standIn), with: String(entry.sign))
                .replacingOccurrences(of: entry.encoded, with: String(entry.sign))
        }
    }
}
