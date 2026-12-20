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
        let isLocal: Bool
        let onCopied: (String) -> Void

        init(isLocal: Bool, onCopied: @escaping (String) -> Void) {
            self.isLocal = isLocal
            self.onCopied = onCopied
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(isLocal: isLocal) { selected in
            guard let clean = VoiceSelectionSanitizer.text(selected) else { return }
            DeskMacClipboard.copy(clean, isLocal: isLocal)
            self.onCopied?()
        }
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
            coordinator?.onCopied(selected)
        }
        return view
    }

    func updateNSView(_ nsView: AutoCopyTextView, context: Context) {
        let attributed = makeAttributedString()
        if !nsView.attributedString().isEqual(to: attributed) {
            nsView.textStorage?.setAttributedString(attributed)
        }
        nsView.font = NSFont.systemFont(ofSize: fontSize)
        nsView.onSelectionReleased = { [weak coordinator = context.coordinator] selected in
            coordinator?.onCopied(selected)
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
        let parsed: NSAttributedString
        if let markdown = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .full)) {
            parsed = NSAttributedString(markdown)
        } else {
            parsed = NSAttributedString(string: text)
        }
        let base = NSMutableAttributedString(attributedString: parsed)
        let range = NSRange(location: 0, length: base.length)
        base.addAttribute(.font, value: NSFont.systemFont(ofSize: fontSize), range: range)
        base.addAttribute(.foregroundColor, value: foregroundColor, range: range)
        return base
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
