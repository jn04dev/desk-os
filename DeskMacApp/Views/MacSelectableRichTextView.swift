import AppKit
import DeskCore
import SwiftUI

/// A single native text surface for settled Feed messages. NSTextView keeps selection continuous
/// across lines and lets AppKit provide its normal copy menu and keyboard shortcuts.
struct MacSelectableRichTextView: NSViewRepresentable {
    let text: String
    let isLocal: Bool
    let fontSize: CGFloat
    let foregroundColor: NSColor
    var onCopied: (() -> Void)? = nil

    @MainActor
    final class Coordinator {
        var isLocal: Bool
        let onCopied: () -> Void

        init(isLocal: Bool, onCopied: @escaping () -> Void) {
            self.isLocal = isLocal
            self.onCopied = onCopied
        }

        func copy(_ selected: String) {
            guard let clean = VoiceSelectionSanitizer.text(selected) else { return }
            DeskMacClipboard.copy(clean, isLocal: isLocal)
            onCopied()
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(isLocal: isLocal) { self.onCopied?() }
    }

    func makeNSView(context: Context) -> AutoCopyTextView {
        let view = AutoCopyTextView()
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = true
        view.drawsBackground = false
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.usesFontPanel = false
        view.usesFindPanel = true
        view.onSelectionReleased = { [weak coordinator = context.coordinator] selected in
            coordinator?.copy(selected)
        }
        return view
    }

    func updateNSView(_ nsView: AutoCopyTextView, context: Context) {
        context.coordinator.isLocal = isLocal
        let attributed = makeAttributedString()
        if !nsView.attributedString().isEqual(to: attributed) {
            nsView.textStorage?.setAttributedString(attributed)
        }
        nsView.onSelectionReleased = { [weak coordinator = context.coordinator] selected in
            coordinator?.copy(selected)
        }
        nsView.invalidateIntrinsicContentSize()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: AutoCopyTextView, context: Context) -> CGSize? {
        guard let width = proposal.width else { return nil }
        guard let container = nsView.textContainer, let layout = nsView.layoutManager else { return nil }
        container.containerSize = NSSize(width: max(1, width), height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        let height = layout.usedRect(for: container).height
        return NSSize(width: width, height: ceil(height))
    }

    private func makeAttributedString() -> NSAttributedString {
        let output = NSMutableAttributedString()
        let blocks = MarkdownBlockParser.parse(text)
        for (index, block) in blocks.enumerated() {
            append(block, to: output)
            if index + 1 < blocks.count { output.append(NSAttributedString(string: "\n\n")) }
        }
        if output.length == 0 { output.append(NSAttributedString(string: text)) }
        let range = NSRange(location: 0, length: output.length)
        output.addAttribute(.foregroundColor, value: foregroundColor, range: range)
        return output
    }

    private func append(_ block: MarkdownBlock, to output: NSMutableAttributedString, quoteDepth: Int = 0) {
        switch block {
        case .heading(let level, let value):
            appendInline(value, to: output, font: NSFont.boldSystemFont(ofSize: max(14, fontSize + CGFloat(7 - level))))
        case .paragraph(let value):
            appendInline(value, to: output, font: NSFont.systemFont(ofSize: fontSize))
        case .list(let items):
            for (index, item) in items.enumerated() {
                let marker: String
                switch item.marker {
                case .bullet: marker = "• "
                case .ordered(let number): marker = "\(number). "
                }
                appendInline(String(repeating: "  ", count: item.indentLevel) + marker + item.text, to: output, font: NSFont.systemFont(ofSize: fontSize))
                if index + 1 < items.count { output.append(NSAttributedString(string: "\n")) }
            }
        case .blockquote(let inner):
            let start = output.length
            for (index, nested) in inner.enumerated() {
                output.append(NSAttributedString(string: "> "))
                append(nested, to: output, quoteDepth: quoteDepth + 1)
                if index + 1 < inner.count { output.append(NSAttributedString(string: "\n")) }
            }
            output.addAttribute(.foregroundColor, value: foregroundColor.withAlphaComponent(0.78), range: NSRange(location: start, length: output.length - start))
        case .codeBlock(_, let code):
            output.append(NSAttributedString(
                string: code,
                attributes: [.font: NSFont.monospacedSystemFont(ofSize: fontSize - 0.5, weight: .regular)]
            ))
        case .thematicBreak:
            appendInline("────────", to: output, font: NSFont.systemFont(ofSize: fontSize))
        }
    }

    private func appendInline(_ value: String, to output: NSMutableAttributedString, font: NSFont) {
        guard let parsed = try? AttributedString(markdown: value, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else {
            let piece = NSMutableAttributedString(string: value, attributes: [.font: font])
            output.append(piece)
            return
        }
        for run in parsed.runs {
            let runText = String(parsed[run.range].characters)
            guard !runText.isEmpty else { continue }
            let intent = run.inlinePresentationIntent
            let runFont: NSFont
            if intent?.contains(.code) == true {
                runFont = NSFont.monospacedSystemFont(ofSize: font.pointSize - 0.5, weight: .regular)
            } else if intent?.contains(.stronglyEmphasized) == true {
                runFont = NSFont.boldSystemFont(ofSize: font.pointSize)
            } else if intent?.contains(.emphasized) == true {
                runFont = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
            } else {
                runFont = font
            }
            let piece = NSMutableAttributedString(string: runText, attributes: [.font: runFont])
            if intent?.contains(.code) == true {
                piece.addAttribute(.backgroundColor, value: NSColor.controlBackgroundColor, range: NSRange(location: 0, length: piece.length))
            }
            if let link = run.link {
                piece.addAttribute(.link, value: link, range: NSRange(location: 0, length: piece.length))
            }
            output.append(piece)
        }
    }

    final class AutoCopyTextView: NSTextView {
        var onSelectionReleased: ((String) -> Void)?

        override func copy(_ sender: Any?) {
            let range = selectedRange()
            guard range.length > 0,
                  let value = textStorage?.attributedSubstring(from: range).string,
                  VoiceSelectionSanitizer.text(value) != nil
            else { return }
            onSelectionReleased?(value)
        }

        override func mouseUp(with event: NSEvent) {
            super.mouseUp(with: event)
            let range = selectedRange()
            guard range.length > 0,
                  let value = textStorage?.attributedSubstring(from: range).string
            else { return }
            onSelectionReleased?(value)
        }

        override var intrinsicContentSize: NSSize {
            guard let container = textContainer, let layout = layoutManager else {
                return NSSize(width: NSView.noIntrinsicMetric, height: 22)
            }
            let width = max(1, bounds.width)
            container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
            layout.ensureLayout(for: container)
            let used = layout.usedRect(for: container)
            return NSSize(width: NSView.noIntrinsicMetric, height: ceil(used.height))
        }
    }
}
