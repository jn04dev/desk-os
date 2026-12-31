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
///
/// A table cell is this same view showing text its table already styled and measured (`prebuilt`), so
/// links, selection, copy and reference codes work in a cell exactly as in a message. Cells stay out of
/// the shared store, whose room is counted in whole messages.
struct IOSSelectableRichTextView: UIViewRepresentable {
    let text: String
    let isLocal: Bool
    let fontSize: CGFloat
    let foregroundColor: UIColor
    /// The palette `foregroundColor` comes from. Styled texts are shared per palette, not per colour.
    let isDark: Bool
    var linkColor: UIColor = .link
    var onReferenceCodeTapped: ((String) -> Void)? = nil
    /// Shown instead of building `text`.
    var prebuilt: FeedFinishedText? = nil

    func makeUIView(context: Context) -> SelectableTextView {
        let view = Self.makeTextView()
        view.delegate = context.coordinator
        view.onCopied = context.coordinator.onCopied
        view.onReferenceCodeTapped = { [weak coordinator = context.coordinator] code in
            coordinator?.onReferenceCodeTapped?(code)
        }
        return view
    }

    /// A text view that lays text out as the Feed's do. A table measures its cells in one, so a cell's
    /// row is exactly as tall as the text view that shows it needs.
    static func makeTextView() -> SelectableTextView {
        let view = SelectableTextView()
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        return view
    }

    func updateUIView(_ uiView: SelectableTextView, context: Context) {
        let coordinator = context.coordinator
        coordinator.isLocal = isLocal
        coordinator.openURL = context.environment.openURL
        coordinator.onReferenceCodeTapped = onReferenceCodeTapped
        if coordinator.appliedLinkColor != linkColor {
            coordinator.appliedLinkColor = linkColor
            uiView.linkTextAttributes = [
                .foregroundColor: linkColor,
                .underlineStyle: NSUnderlineStyle.single.rawValue,
            ]
        }
        if let attributed = newContent(for: coordinator, isBoldText: context.environment.legibilityWeight == .bold) {
            let selected = uiView.selectedRange
            uiView.attributedText = attributed
            uiView.selectedRange = NSRange(location: min(selected.location, attributed.length), length: 0)
            uiView.invalidateIntrinsicContentSize()
        }
        uiView.onCopied = coordinator.onCopied
        uiView.onReferenceCodeTapped = { [weak coordinator] code in
            coordinator?.onReferenceCodeTapped?(code)
        }
    }

    private func newContent(for coordinator: Coordinator, isBoldText: Bool) -> NSAttributedString? {
        if let prebuilt { return coordinator.content(prebuilt: prebuilt) }
        // Every input the attributed string depends on; the text is replaced only when one changes.
        let key = FeedTextKey(text: text, fontSize: Double(fontSize), isDark: isDark, isBoldText: isBoldText)
        return coordinator.content(for: key, build: makeAttributedString)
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
        var excludedRanges: [NSRange] = []
        let blocks = MarkdownBlockParser.parse(text)
        for (index, block) in blocks.enumerated() {
            append(block, to: result, excludedRanges: &excludedRanges)
            if index + 1 < blocks.count { result.append(NSAttributedString(string: "\n\n")) }
        }
        if result.length == 0 { result.append(NSAttributedString(string: text)) }
        applyColors(to: result, excludedRanges: excludedRanges)
        return result
    }

    /// `text` styled as one table cell: inline Markdown only (a cell never holds a heading or a list),
    /// with digits of equal width so numbers line up from row to row.
    func makeTableCellText(isHeader: Bool) -> NSAttributedString {
        let result = NSMutableAttributedString()
        appendInline(
            text,
            to: result,
            font: UIFont.monospacedDigitSystemFont(ofSize: fontSize, weight: isHeader ? .semibold : .regular),
            boldFont: UIFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .bold)
        )
        applyColors(to: result, excludedRanges: [])
        return result
    }

    /// Colours the text and styles its reference codes, leaving links and `excludedRanges` alone.
    private func applyColors(to result: NSMutableAttributedString, excludedRanges: [NSRange]) {
        var excludedRanges = excludedRanges
        let fullRange = NSRange(location: 0, length: result.length)
        result.addAttribute(.foregroundColor, value: foregroundColor, range: fullRange)
        result.enumerateAttribute(.link, in: fullRange) { value, linkRange, _ in
            if value != nil {
                excludedRanges.append(linkRange)
            }
        }
        applyReferenceCodeStyling(to: result, excludingRanges: excludedRanges)
    }

    private func applyReferenceCodeStyling(
        to result: NSMutableAttributedString,
        excludingRanges: [NSRange]
    ) {
        let matches = FeedReferenceCodeRules.matches(in: result.string, excludingRanges: excludingRanges)
        guard !matches.isEmpty else { return }
        let accent = Self.referenceCodeColor(isDark: isDark)
        let background = accent.withAlphaComponent(0.12)
        let chipFont = UIFont.monospacedSystemFont(ofSize: max(10, fontSize - 0.5), weight: .medium)
        for match in matches {
            result.addAttributes([
                .font: chipFont,
                .foregroundColor: accent,
                .backgroundColor: background,
                SelectableTextView.referenceCodeAttributeKey: match.code,
            ], range: match.utf16Range)
            result.removeAttribute(.underlineStyle, range: match.utf16Range)
        }
    }

    private static func referenceCodeColor(isDark: Bool) -> UIColor {
        if isDark {
            return UIColor(red: 94.0 / 255.0, green: 234.0 / 255.0, blue: 212.0 / 255.0, alpha: 1.0)
        }
        return UIColor(red: 14.0 / 255.0, green: 116.0 / 255.0, blue: 144.0 / 255.0, alpha: 1.0)
    }

    private func append(
        _ block: MarkdownBlock,
        to result: NSMutableAttributedString,
        excludedRanges: inout [NSRange]
    ) {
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
                append(nested, to: result, excludedRanges: &excludedRanges)
                if index + 1 < inner.count { result.append(NSAttributedString(string: "\n")) }
            }
        case .codeBlock(_, let code):
            let start = result.length
            result.append(NSAttributedString(
                string: code,
                attributes: [.font: UIFont.monospacedSystemFont(ofSize: fontSize - 0.5, weight: .regular)]
            ))
            excludedRanges.append(NSRange(location: start, length: result.length - start))
        case .draftMessage(let draft):
            // Messages with a draft are split first (`MarkdownFeedSegment`), so this only keeps the text.
            result.append(NSAttributedString(string: draft.text, attributes: [.font: UIFont.systemFont(ofSize: fontSize)]))
        case .table(let table):
            // Messages with a table are split first (`MarkdownFeedSegment`), so this only keeps the text.
            let font = UIFont.systemFont(ofSize: fontSize)
            appendInline(table.header.joined(separator: " | "), to: result, font: font)
            for row in table.rows {
                result.append(NSAttributedString(string: "\n"))
                appendInline(row.joined(separator: " | "), to: result, font: font)
            }
        case .thematicBreak:
            appendInline("────────", to: result, font: UIFont.systemFont(ofSize: fontSize))
        }
    }

    private func appendInline(_ value: String, to result: NSMutableAttributedString, font: UIFont, boldFont: UIFont? = nil) {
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
                runFont = boldFont ?? UIFont.boldSystemFont(ofSize: font.pointSize)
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
        var onReferenceCodeTapped: ((String) -> Void)?
        var appliedLinkColor: UIColor?
        /// The text view whose link menu was last asked for, so Copy Link's pill appears over it.
        private weak var linkMenuSource: UIView?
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

        /// The attributed string of `prebuilt` when it is not the one shown, else nil.
        func content(prebuilt: FeedFinishedText) -> NSAttributedString? {
            guard prebuilt !== finished else { return nil }
            contentKey = nil
            finished = prebuilt
            return prebuilt.attributed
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

        var onCopied: (String, UIView) -> Void {
            { selected, view in
                guard let clean = VoiceSelectionSanitizer.text(selected) else { return }
                DeskIOSClipboard.copy(clean, isLocal: self.isLocal)
                IOSCopiedPill.shared.show(from: view)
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
            linkMenuSource = textView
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
                IOSCopiedPill.shared.show(from: self.linkMenuSource)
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

    final class SelectableTextView: UITextView, UIGestureRecognizerDelegate {
        static let referenceCodeAttributeKey = NSAttributedString.Key(FeedReferenceCodeRules.attributeKeyName)

        var onCopied: ((String, UIView) -> Void)?
        var onReferenceCodeTapped: ((String) -> Void)?
        private lazy var referenceCodeTapRecognizer: UITapGestureRecognizer = {
            let tap = UITapGestureRecognizer(target: self, action: #selector(handleReferenceCodeTapGesture(_:)))
            tap.cancelsTouchesInView = false
            tap.delaysTouchesBegan = false
            tap.delaysTouchesEnded = false
            tap.delegate = self
            return tap
        }()

        override init(frame: CGRect, textContainer: NSTextContainer?) {
            super.init(frame: frame, textContainer: textContainer)
            addGestureRecognizer(referenceCodeTapRecognizer)
        }

        required init?(coder: NSCoder) {
            super.init(coder: coder)
            addGestureRecognizer(referenceCodeTapRecognizer)
        }

        override func copy(_ sender: Any?) {
            let range = selectedRange
            guard range.length > 0 else { return }
            let selected = (text as NSString).substring(with: range)
            onCopied?(selected, self)
        }

        override var canBecomeFirstResponder: Bool { true }

        override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            if gestureRecognizer === referenceCodeTapRecognizer {
                guard selectedRange.length == 0 else { return false }
                return referenceCode(at: gestureRecognizer.location(in: self)) != nil
            }
            return super.gestureRecognizerShouldBegin(gestureRecognizer)
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            gestureRecognizer === referenceCodeTapRecognizer
        }

        @objc private func handleReferenceCodeTapGesture(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended else { return }
            _ = handleReferenceCodeTap(at: recognizer.location(in: self))
        }

        /// Handles a single tap at `point` inside this text view if it lands on a reference code
        /// and no text is selected. Returns `true` when a code was activated.
        @discardableResult
        func handleReferenceCodeTap(at point: CGPoint) -> Bool {
            guard selectedRange.length == 0, let code = referenceCode(at: point) else {
                return false
            }
            onReferenceCodeTapped?(code)
            return true
        }

        func referenceCode(at point: CGPoint) -> String? {
            guard let attributed = attributedText, attributed.length > 0 else { return nil }
            guard let position = closestPosition(to: point) else { return nil }
            let baseOffset = offset(from: beginningOfDocument, to: position)
            for candidateOffset in [baseOffset, baseOffset - 1] {
                guard candidateOffset >= 0, candidateOffset < attributed.length else { continue }
                guard let start = self.position(from: beginningOfDocument, offset: candidateOffset),
                      let end = self.position(from: start, offset: 1),
                      let textRange = textRange(from: start, to: end)
                else { continue }
                let rect = firstRect(for: textRange)
                guard !rect.isNull, !rect.isEmpty, rect.insetBy(dx: -4, dy: -4).contains(point) else {
                    continue
                }
                if let code = attributed.attribute(Self.referenceCodeAttributeKey, at: candidateOffset, effectiveRange: nil) as? String {
                    return code
                }
            }
            return nil
        }
    }
}
