import DeskCore
import SwiftUI
import UIKit

/// Native iOS text selection for Feed messages. A single UITextView gives users word and sentence
/// handles, the loupe, and the standard Copy action without a bubble-wide long-press menu.
///
/// Desk 1.5.3 (JND-132): links are built with `FeedSelectableLinkRules` (Desk's `file://` and
/// bare-path preparation, as the pre-1.5.2 `Text` path did), and a tapped link goes to the SwiftUI
/// `openURL` action in the environment, which routes it through `DeskStore.openFileLink` into Desk's
/// document viewer. UIKit's own link handling cannot open `file://` URLs, so it never runs.
///
/// The styled text and its measured sizes come from `FeedFinishedTextStore`, which outlives the view,
/// so a row mounted again after a Space switch neither parses nor measures. A private message (`isLocal`) is
/// not kept there and is built again.
struct IOSSelectableRichTextView: UIViewRepresentable {
    let text: String
    let isLocal: Bool
    let fontSize: CGFloat
    let foregroundColor: UIColor
    /// The palette `foregroundColor` comes from. Styled texts are shared per palette, not per colour.
    let isDark: Bool
    var linkColor: UIColor = .link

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
        let coordinator = context.coordinator
        coordinator.isLocal = isLocal
        coordinator.openURL = context.environment.openURL
        if coordinator.appliedLinkColor != linkColor {
            coordinator.appliedLinkColor = linkColor
            uiView.linkTextAttributes = [
                .foregroundColor: linkColor,
                .underlineStyle: NSUnderlineStyle.single.rawValue,
            ]
        }
        // Every input the attributed string depends on; the text is replaced only when one changes.
        let key = FeedTextKey(
            text: text,
            fontSize: Double(fontSize),
            isDark: isDark,
            isBoldText: context.environment.legibilityWeight == .bold
        )
        if let attributed = coordinator.content(for: key, build: makeAttributedString) {
            let selected = uiView.selectedRange
            uiView.attributedText = attributed
            uiView.selectedRange = NSRange(location: min(selected.location, attributed.length), length: 0)
            uiView.invalidateIntrinsicContentSize()
        }
        uiView.onCopied = coordinator.onCopied
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(isLocal: isLocal)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: SelectableTextView, context: Context) -> CGSize? {
        let width = max(1, proposal.width ?? uiView.bounds.width)
        let fitting = context.coordinator.size(atWidth: width) {
            uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        }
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
                result.append(NSAttributedString(
                    string: String(repeating: "  ", count: item.indentLevel) + marker,
                    attributes: [.font: UIFont.systemFont(ofSize: fontSize)]
                ))
                appendInline(item.text, to: result, font: UIFont.systemFont(ofSize: fontSize))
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
        guard let parsed = FeedSelectableLinkRules.inlineAttributedString(value) else {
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

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        /// Whether the text shown is private: its copies are concealed and it never enters the shared store.
        var isLocal: Bool {
            didSet {
                if isLocal, !oldValue, let contentKey { FeedFinishedTextStore.shared.remove(contentKey) }
            }
        }
        var openURL: OpenURLAction?
        var appliedLinkColor: UIColor?
        private var contentKey: FeedTextKey?
        private var finished: FeedFinishedText?

        init(isLocal: Bool) { self.isLocal = isLocal }

        /// The new attributed string when `key` differs from the one shown, else nil.
        func content(for key: FeedTextKey, build: () -> NSAttributedString) -> NSAttributedString? {
            guard key != contentKey else { return nil }
            contentKey = key
            let finished = FeedFinishedTextStore.shared.text(for: key, isPrivate: isLocal, build: build)
            self.finished = finished
            return finished.attributed
        }

        /// The size of the shown text at `width`, calling `measure` only for a width not known yet.
        func size(atWidth width: CGFloat, measure: () -> CGSize) -> CGSize {
            guard let finished else { return measure() }
            let size = finished.size(width: Double(width)) { _ in
                let measured = measure()
                return FeedTextSize(width: Double(measured.width), height: Double(measured.height))
            }
            return CGSize(width: size.width, height: size.height)
        }

        var onCopied: (String) -> Void {
            { selected in
                guard let clean = VoiceSelectionSanitizer.text(selected) else { return }
                DeskIOSClipboard.copy(clean, isLocal: self.isLocal)
            }
        }

        /// A tap on a link opens it in Desk; taps on anything else keep UIKit's default.
        func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
            guard case .link(let url) = textItem.content else { return defaultAction }
            return linkPrimaryAction(for: url)
        }

        /// A long press on a link offers Open (in Desk) and Copy Link instead of the system menu,
        /// whose Open Link cannot open `file://` links. Other text keeps the default menu.
        func textView(_ textView: UITextView, menuConfigurationFor textItem: UITextItem, defaultMenu: UIMenu) -> UITextItem.MenuConfiguration? {
            guard case .link(let url) = textItem.content else {
                return UITextItem.MenuConfiguration(menu: defaultMenu)
            }
            return UITextItem.MenuConfiguration(preview: nil, menu: linkMenu(for: url))
        }

        /// The action a tap on `url` runs: Desk's link handler, never UIKit's default action.
        /// Separate from the delegate method so the native-view harness can run it (UIKit offers
        /// no public way to build a `UITextItem`).
        func linkPrimaryAction(for url: URL) -> UIAction {
            UIAction { [weak self] _ in
                self?.open(url)
            }
        }

        /// The long-press menu for `url`: Open (only for links Desk routes) and Copy Link.
        func linkMenu(for url: URL) -> UIMenu {
            let copyLink = UIAction(title: "Copy Link", image: UIImage(systemName: "link")) { [weak self] _ in
                guard let self else { return }
                DeskIOSClipboard.copy(url.absoluteString, isLocal: self.isLocal)
            }
            var actions: [UIMenuElement] = [copyLink]
            if FeedSelectableLinkRules.routableURL(fromLinkAttribute: url) != nil {
                let open = UIAction(title: "Open", image: UIImage(systemName: "arrow.up.forward.square")) { [weak self] _ in
                    self?.open(url)
                }
                actions.insert(open, at: 0)
            }
            return UIMenu(children: actions)
        }

        /// Opens only links Desk routes (previewable files, web, mail, phone); other schemes
        /// (`javascript:`, custom apps) are dropped.
        private func open(_ url: URL) {
            guard let routable = FeedSelectableLinkRules.routableURL(fromLinkAttribute: url) else { return }
            openURL?(routable)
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
