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
        let parsed: NSAttributedString
        if let markdown = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .full)) {
            parsed = NSAttributedString(markdown)
        } else {
            parsed = NSAttributedString(string: text)
        }
        let result = NSMutableAttributedString(attributedString: parsed)
        let range = NSRange(location: 0, length: result.length)
        result.addAttribute(.font, value: UIFont.systemFont(ofSize: fontSize), range: range)
        result.addAttribute(.foregroundColor, value: foregroundColor, range: range)
        return result
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        let isLocal: Bool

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
