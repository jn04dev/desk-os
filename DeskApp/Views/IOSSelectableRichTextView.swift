import DeskCore
import SwiftUI
import UIKit

/// Native iOS text selection for Feed messages. A single UITextView gives users word and sentence
/// handles, the loupe, and the standard Copy action without a bubble-wide long-press menu.
struct IOSSelectableRichTextView: UIViewRepresentable {
    let text: String
    let isLocal: Bool
    let fontSize: CGFloat
    let foregroundColor: UIColor

    func makeUIView(context: Context) -> SelectableTextView {
        let view = SelectableTextView()
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.delegate = context.coordinator
        view.onCopied = context.coordinator.onCopied
        return view
    }

    func updateUIView(_ uiView: SelectableTextView, context: Context) {
        context.coordinator.isLocal = isLocal
        let attributed = makeAttributedString()
        if !uiView.attributedText.isEqual(to: attributed) {
            let selected = uiView.selectedRange
            uiView.attributedText = attributed
            uiView.selectedRange = NSRange(location: min(selected.location, attributed.length), length: 0)
        }
        uiView.onCopied = context.coordinator.onCopied
        uiView.invalidateIntrinsicContentSize()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(isLocal: isLocal)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: SelectableTextView, context: Context) -> CGSize? {
        let width = max(1, proposal.width ?? uiView.bounds.width)
        let fitting = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: proposal.width ?? fitting.width, height: ceil(fitting.height))
    }

    private func makeAttributedString() -> NSAttributedString {
        let result = NSMutableAttributedString()
        let blocks = MarkdownBlockParser.parse(text)
        for (index, block) in blocks.enumerated() {
            append(block, to: result)
            if index + 1 < blocks.count { result.append(NSAttributedString(string: "\n\n")) }
        }
        if result.length == 0 { result.append(NSAttributedString(string: text)) }
        result.addAttribute(.foregroundColor, value: foregroundColor, range: NSRange(location: 0, length: result.length))
        return result
    }

    private func append(_ block: MarkdownBlock, to result: NSMutableAttributedString) {
        switch block {
        case .heading(let level, let value):
            appendInline(value, to: result, font: UIFont.boldSystemFont(ofSize: max(15, fontSize + CGFloat(7 - level))))
        case .paragraph(let value):
            appendInline(value, to: result, font: UIFont.systemFont(ofSize: fontSize))
        case .list(let items):
            for (index, item) in items.enumerated() {
                let marker: String
                switch item.marker {
                case .bullet: marker = "• "
                case .ordered(let number): marker = "\(number). "
                }
                appendInline(String(repeating: "  ", count: item.indentLevel) + marker + item.text, to: result, font: UIFont.systemFont(ofSize: fontSize))
                if index + 1 < items.count { result.append(NSAttributedString(string: "\n")) }
            }
        case .blockquote(let inner):
            for (index, nested) in inner.enumerated() {
                result.append(NSAttributedString(string: "> "))
                append(nested, to: result)
                if index + 1 < inner.count { result.append(NSAttributedString(string: "\n")) }
            }
        case .codeBlock(_, let code):
            result.append(NSAttributedString(
                string: code,
                attributes: [.font: UIFont.monospacedSystemFont(ofSize: fontSize - 0.5, weight: .regular)]
            ))
        case .thematicBreak:
            appendInline("────────", to: result, font: UIFont.systemFont(ofSize: fontSize))
        }
    }

    private func appendInline(_ value: String, to result: NSMutableAttributedString, font: UIFont) {
        guard let parsed = try? AttributedString(markdown: value, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else {
            result.append(NSAttributedString(string: value, attributes: [.font: font]))
            return
        }
        for run in parsed.runs {
            let runText = String(parsed[run.range].characters)
            guard !runText.isEmpty else { continue }
            let intent = run.inlinePresentationIntent
            let runFont: UIFont
            if intent?.contains(.code) == true {
                runFont = UIFont.monospacedSystemFont(ofSize: font.pointSize - 0.5, weight: .regular)
            } else if intent?.contains(.stronglyEmphasized) == true {
                runFont = UIFont.boldSystemFont(ofSize: font.pointSize)
            } else if intent?.contains(.emphasized) == true {
                runFont = UIFont.italicSystemFont(ofSize: font.pointSize)
            } else {
                runFont = font
            }
            let piece = NSMutableAttributedString(string: runText, attributes: [.font: runFont])
            if let link = run.link {
                piece.addAttribute(.link, value: link, range: NSRange(location: 0, length: piece.length))
            }
            result.append(piece)
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var isLocal: Bool

        init(isLocal: Bool) { self.isLocal = isLocal }

        var onCopied: (String) -> Void {
            { selected in
                guard let clean = VoiceSelectionSanitizer.text(selected) else { return }
                DeskIOSClipboard.copy(clean, isLocal: self.isLocal)
            }
        }
    }

    final class SelectableTextView: UITextView {
        var onCopied: ((String) -> Void)?

        override func copy(_ sender: Any?) {
            let range = selectedRange
            guard range.length > 0 else { return }
            let selected = (text as NSString).substring(with: range)
            onCopied?(selected)
        }

        override var canBecomeFirstResponder: Bool { true }
    }
}
