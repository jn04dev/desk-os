import AppKit
import DeskCore
import SwiftUI

/// A single native text surface for settled Feed messages. NSTextView keeps selection continuous
/// across lines and lets AppKit provide its normal copy menu and keyboard shortcuts.
///
/// Desk 1.5.3 (JND-132):
/// - Links are built with `FeedSelectableLinkRules` (Desk's `file://` and bare-path preparation, as
///   the pre-1.5.2 `Text` path did), and a clicked link goes to the SwiftUI `openURL` action in the
///   environment: the Feed's and the preview pane's actions route it through
///   `DeskStore.openFileLink` into Desk's split-screen viewer. AppKit never opens it itself.
/// - Sizing measures on a private layout copy at the width SwiftUI proposes and never touches the
///   visible layout; the visible text is laid out at the frame width SwiftUI sets and clipped to
///   it, so a Feed column that widens or narrows (Agenda rail closed or opened) reflows cleanly.
///
/// The styled text and its measured sizes come from `FeedFinishedTextStore`, which outlives the view,
/// so a row mounted again after a Space switch neither parses nor measures. A private message (`isLocal`) is
/// not kept there and is built again.
struct MacSelectableRichTextView: NSViewRepresentable {
    let text: String
    let isLocal: Bool
    let fontSize: CGFloat
    let foregroundColor: NSColor
    /// The palette `foregroundColor` comes from. Styled texts are shared per palette, not per colour.
    let isDark: Bool
    var linkColor: NSColor = .linkColor
    var onCopied: (() -> Void)? = nil

    /// Every input the attributed string depends on; the text is replaced only when one changes.
    private var contentKey: FeedTextKey {
        FeedTextKey(text: text, fontSize: Double(fontSize), isDark: isDark)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        /// Whether the text shown is private: its copies are concealed and it never enters the shared store.
        var isLocal: Bool {
            didSet {
                if isLocal, !oldValue, let contentKey { FeedFinishedTextStore.shared.remove(contentKey) }
            }
        }
        var onCopied: (() -> Void)?
        var openURL: OpenURLAction?
        var appliedLinkColor: NSColor?
        private var contentKey: FeedTextKey?
        private var finished: FeedFinishedText?
        /// Made when a width has to be measured; a row whose size is already known never lays out twice.
        private(set) var measurer: MeasuringTextLayout?

        init(isLocal: Bool) {
            self.isLocal = isLocal
        }

        func copy(_ selected: String) {
            guard let clean = VoiceSelectionSanitizer.text(selected) else { return }
            DeskMacClipboard.copy(clean, isLocal: isLocal)
            onCopied?()
        }

        /// The new attributed string when `key` differs from the one shown, else nil.
        func content(for key: FeedTextKey, build: () -> NSAttributedString) -> NSAttributedString? {
            guard key != contentKey else { return nil }
            contentKey = key
            measurer = nil
            let finished = FeedFinishedTextStore.shared.text(for: key, isPrivate: isLocal, build: build)
            self.finished = finished
            return finished.attributed
        }

        func size(atLayoutWidth width: Double?) -> FeedTextSize {
            guard let finished else { return FeedTextSize(width: 0, height: 0) }
            return finished.size(width: width) { width in
                let measurer = self.measurer ?? MeasuringTextLayout(finished.attributed)
                self.measurer = measurer
                return measurer.measure(width: width)
            }
        }

        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            (textView as? AutoCopyTextView)?.noteLinkActivated()
            if let url = FeedSelectableLinkRules.routableURL(fromLinkAttribute: link) {
                openURL?(url)
            }
            // Handled here in every case, so AppKit never hands the link to another app; schemes
            // Desk does not route (`javascript:`, custom apps) are dropped.
            return true
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(isLocal: isLocal)
    }

    func makeNSView(context: Context) -> AutoCopyTextView {
        // TextKit 1, the same engine `MeasuringTextLayout` measures with, so both agree on line breaks.
        let view = AutoCopyTextView(usingTextLayoutManager: false)
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = true
        view.drawsBackground = false
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.usesFontPanel = false
        view.usesFindPanel = true
        // SwiftUI owns the frame: the text view never resizes itself, and never draws outside it.
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.autoresizingMask = []
        view.minSize = .zero
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.clipsToBounds = true
        if let container = view.textContainer {
            container.lineFragmentPadding = 0
            container.widthTracksTextView = false
            container.heightTracksTextView = false
            container.containerSize = NSSize(width: 1, height: CGFloat.greatestFiniteMagnitude)
        }
        view.delegate = context.coordinator
        view.onSelectionReleased = { [weak coordinator = context.coordinator] selected in
            coordinator?.copy(selected)
        }
        // Text is in place (and measurable) before SwiftUI first asks for a size.
        if let attributed = context.coordinator.content(for: contentKey, build: makeAttributedString) {
            view.textStorage?.setAttributedString(attributed)
        }
        return view
    }

    func updateNSView(_ nsView: AutoCopyTextView, context: Context) {
        let coordinator = context.coordinator
        coordinator.isLocal = isLocal
        coordinator.onCopied = onCopied
        coordinator.openURL = context.environment.openURL
        if coordinator.appliedLinkColor != linkColor {
            coordinator.appliedLinkColor = linkColor
            nsView.linkTextAttributes = Self.linkAttributes(color: linkColor)
        }
        if let attributed = coordinator.content(for: contentKey, build: makeAttributedString) {
            nsView.setSelectedRange(NSRange(location: 0, length: 0))
            nsView.textStorage?.setAttributedString(attributed)
            nsView.invalidateIntrinsicContentSize()
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: AutoCopyTextView, context: Context) -> CGSize? {
        let proposed = proposal.width.map { Double($0) }
        let used = context.coordinator.size(
            atLayoutWidth: FeedSelectableTextSizing.measurementWidth(forProposedWidth: proposed)
        )
        let size = FeedSelectableTextSizing.reportedSize(proposedWidth: proposed, used: used)
        return CGSize(width: size.width, height: size.height)
    }

    private static func linkAttributes(color: NSColor) -> [NSAttributedString.Key: Any] {
        [
            .foregroundColor: color,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .cursor: NSCursor.pointingHand,
        ]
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
                output.append(NSAttributedString(
                    string: String(repeating: "  ", count: item.indentLevel) + marker,
                    attributes: [.font: NSFont.systemFont(ofSize: fontSize)]
                ))
                appendInline(item.text, to: output, font: NSFont.systemFont(ofSize: fontSize))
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
        guard let parsed = FeedSelectableLinkRules.inlineAttributedString(value) else {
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

    /// A private TextKit 1 layout of the same text, used only to answer `sizeThatFits`, so measuring
    /// at a width SwiftUI is only probing never changes what the visible text view draws.
    @MainActor
    final class MeasuringTextLayout {
        private let storage = NSTextStorage()
        private let layoutManager = NSLayoutManager()
        private let container = NSTextContainer(size: NSSize(width: 1, height: CGFloat.greatestFiniteMagnitude))

        init(_ attributed: NSAttributedString) {
            container.lineFragmentPadding = 0
            layoutManager.addTextContainer(container)
            storage.addLayoutManager(layoutManager)
            storage.setAttributedString(attributed)
        }

        func measure(width: Double?) -> FeedTextSize {
            let layoutWidth = width.map { CGFloat($0) } ?? CGFloat.greatestFiniteMagnitude
            container.containerSize = NSSize(width: layoutWidth, height: CGFloat.greatestFiniteMagnitude)
            layoutManager.ensureLayout(for: container)
            let used = layoutManager.usedRect(for: container)
            return FeedTextSize(width: Double(used.width), height: Double(used.height))
        }
    }

    final class AutoCopyTextView: NSTextView {
        var onSelectionReleased: ((String) -> Void)?
        private var gesture = FeedSelectionGesture()

        /// Called by the coordinator when this gesture clicked a link, so its release never copies.
        func noteLinkActivated() {
            gesture.noteLinkActivated()
        }

        private var currentSelection: FeedTextSelection {
            let range = selectedRange()
            return FeedTextSelection(location: range.location, length: range.length)
        }

        override func copy(_ sender: Any?) {
            let range = selectedRange()
            guard range.length > 0,
                  let value = textStorage?.attributedSubstring(from: range).string,
                  VoiceSelectionSanitizer.text(value) != nil
            else { return }
            onSelectionReleased?(value)
        }

        override func mouseDown(with event: NSEvent) {
            gesture.begin(selection: currentSelection)
            super.mouseDown(with: event)
            // NSTextView tracks a click or drag inside `mouseDown` and returns once the button is up;
            // if it returned with the button still held, `mouseUp` ends the gesture instead.
            if NSEvent.pressedMouseButtons & 1 == 0 {
                finishGesture()
            }
        }

        override func mouseUp(with event: NSEvent) {
            super.mouseUp(with: event)
            finishGesture()
        }

        private func finishGesture() {
            let range = selectedRange()
            guard gesture.end(selection: currentSelection),
                  let value = textStorage?.attributedSubstring(from: range).string
            else { return }
            onSelectionReleased?(value)
        }

        /// Lays the visible text out at exactly the frame width SwiftUI sets.
        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            guard let container = textContainer else { return }
            let width = max(1, newSize.width)
            if container.containerSize.width != width {
                container.containerSize = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
            }
        }

        /// SwiftUI sizes this view through `sizeThatFits`; AppKit gets no competing intrinsic size.
        override var intrinsicContentSize: NSSize {
            NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
        }
    }
}
