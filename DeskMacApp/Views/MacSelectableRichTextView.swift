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
///
/// A table cell is this same view showing text its table already styled and measured (`prebuilt`), so
/// links, selection, auto-copy and reference codes work in a cell exactly as in a message. Cells stay out
/// of the shared store, whose room is counted in whole messages.
struct MacSelectableRichTextView: NSViewRepresentable {
    let text: String
    let isLocal: Bool
    let fontSize: CGFloat
    let foregroundColor: NSColor
    /// The palette `foregroundColor` comes from. Styled texts are shared per palette, not per colour.
    let isDark: Bool
    var linkColor: NSColor = .linkColor
    var onCopied: (() -> Void)? = nil
    var onReferenceCodeTapped: ((String) -> Void)? = nil
    /// Shown instead of building `text`.
    var prebuilt: FeedFinishedText? = nil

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
        var onReferenceCodeTapped: ((String) -> Void)?
        var openURL: OpenURLAction?
        var appliedLinkColor: NSColor?
        private var contentKey: FeedTextKey?
        private var finished: FeedFinishedText?
        /// Made when a width has to be measured; a row whose size is already known never lays out twice.
        private(set) var measurer: MeasuringTextLayout?

        init(isLocal: Bool) {
            self.isLocal = isLocal
        }

        func copy(_ selected: String, from view: NSView?) {
            guard let clean = VoiceSelectionSanitizer.text(selected) else { return }
            DeskMacClipboard.copy(clean, isLocal: isLocal)
            MacCopiedPill.shared.show(from: view)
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

        /// The attributed string of `prebuilt` when it is not the one shown, else nil.
        func content(prebuilt: FeedFinishedText) -> NSAttributedString? {
            guard prebuilt !== finished else { return nil }
            contentKey = nil
            measurer = nil
            finished = prebuilt
            return prebuilt.attributed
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
        view.onSelectionReleased = { [weak coordinator = context.coordinator, weak view] selected in
            coordinator?.copy(selected, from: view)
        }
        view.onReferenceCodeTapped = { [weak coordinator = context.coordinator] code in
            coordinator?.onReferenceCodeTapped?(code)
        }
        // Text is in place (and measurable) before SwiftUI first asks for a size.
        if let attributed = newContent(for: context.coordinator) {
            view.textStorage?.setAttributedString(attributed)
        }
        return view
    }

    func updateNSView(_ nsView: AutoCopyTextView, context: Context) {
        let coordinator = context.coordinator
        coordinator.isLocal = isLocal
        coordinator.onCopied = onCopied
        coordinator.onReferenceCodeTapped = onReferenceCodeTapped
        coordinator.openURL = context.environment.openURL
        if coordinator.appliedLinkColor != linkColor {
            coordinator.appliedLinkColor = linkColor
            nsView.linkTextAttributes = Self.linkAttributes(color: linkColor)
        }
        if let attributed = newContent(for: coordinator) {
            nsView.setSelectedRange(NSRange(location: 0, length: 0))
            nsView.textStorage?.setAttributedString(attributed)
            nsView.invalidateIntrinsicContentSize()
        }
    }

    private func newContent(for coordinator: Coordinator) -> NSAttributedString? {
        if let prebuilt { return coordinator.content(prebuilt: prebuilt) }
        return coordinator.content(for: contentKey, build: makeAttributedString)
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
        var excludedRanges: [NSRange] = []
        let blocks = MarkdownBlockParser.parse(text)
        for (index, block) in blocks.enumerated() {
            append(block, to: output, excludedRanges: &excludedRanges)
            if index + 1 < blocks.count { output.append(NSAttributedString(string: "\n\n")) }
        }
        if output.length == 0 { output.append(NSAttributedString(string: text)) }
        applyColors(to: output, excludedRanges: excludedRanges)
        return output
    }

    /// `text` styled as one table cell: inline Markdown only (a cell never holds a heading or a list),
    /// with digits of equal width so numbers line up from row to row.
    func makeTableCellText(isHeader: Bool) -> NSAttributedString {
        let output = NSMutableAttributedString()
        appendInline(
            text,
            to: output,
            font: NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: isHeader ? .semibold : .regular),
            boldFont: NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .bold),
            // Shows on a plain and on a tinted row, and never follows the system's appearance.
            codeBackground: foregroundColor.withAlphaComponent(0.07)
        )
        applyColors(to: output, excludedRanges: [])
        return output
    }

    /// Colours the text and styles its reference codes, leaving links and `excludedRanges` alone.
    private func applyColors(to output: NSMutableAttributedString, excludedRanges: [NSRange]) {
        var excludedRanges = excludedRanges
        let range = NSRange(location: 0, length: output.length)
        output.addAttribute(.foregroundColor, value: foregroundColor, range: range)
        output.enumerateAttribute(.link, in: range) { value, linkRange, _ in
            if value != nil {
                excludedRanges.append(linkRange)
            }
        }
        applyReferenceCodeStyling(to: output, excludingRanges: excludedRanges)
    }

    private func applyReferenceCodeStyling(
        to output: NSMutableAttributedString,
        excludingRanges: [NSRange]
    ) {
        let matches = FeedReferenceCodeRules.matches(in: output.string, excludingRanges: excludingRanges)
        guard !matches.isEmpty else { return }
        let accent = Self.referenceCodeColor(isDark: isDark)
        let background = accent.withAlphaComponent(0.12)
        let chipFont = NSFont.monospacedSystemFont(ofSize: max(10, fontSize - 0.5), weight: .medium)
        for match in matches {
            output.addAttributes([
                .font: chipFont,
                .foregroundColor: accent,
                .backgroundColor: background,
                .cursor: NSCursor.pointingHand,
                AutoCopyTextView.referenceCodeAttributeKey: match.code,
            ], range: match.utf16Range)
            output.removeAttribute(.underlineStyle, range: match.utf16Range)
        }
    }

    private static func referenceCodeColor(isDark: Bool) -> NSColor {
        if isDark {
            return NSColor(srgbRed: 94.0 / 255.0, green: 234.0 / 255.0, blue: 212.0 / 255.0, alpha: 1.0)
        }
        return NSColor(srgbRed: 14.0 / 255.0, green: 116.0 / 255.0, blue: 144.0 / 255.0, alpha: 1.0)
    }

    private func append(
        _ block: MarkdownBlock,
        to output: NSMutableAttributedString,
        excludedRanges: inout [NSRange],
        quoteDepth: Int = 0
    ) {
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
                append(nested, to: output, excludedRanges: &excludedRanges, quoteDepth: quoteDepth + 1)
                if index + 1 < inner.count { output.append(NSAttributedString(string: "\n")) }
            }
            output.addAttribute(.foregroundColor, value: foregroundColor.withAlphaComponent(0.78), range: NSRange(location: start, length: output.length - start))
        case .codeBlock(_, let code):
            let start = output.length
            output.append(NSAttributedString(
                string: code,
                attributes: [.font: NSFont.monospacedSystemFont(ofSize: fontSize - 0.5, weight: .regular)]
            ))
            excludedRanges.append(NSRange(location: start, length: output.length - start))
        case .draftMessage(let draft):
            // Messages with a draft are split first (`MarkdownFeedSegment`), so this only keeps the text.
            output.append(NSAttributedString(string: draft.text, attributes: [.font: NSFont.systemFont(ofSize: fontSize)]))
        case .table(let table):
            // Messages with a table are split first (`MarkdownFeedSegment`), so this only keeps the text.
            let font = NSFont.systemFont(ofSize: fontSize)
            appendInline(table.header.joined(separator: " | "), to: output, font: font)
            for row in table.rows {
                output.append(NSAttributedString(string: "\n"))
                appendInline(row.joined(separator: " | "), to: output, font: font)
            }
        case .thematicBreak:
            appendInline("────────", to: output, font: NSFont.systemFont(ofSize: fontSize))
        }
    }

    private func appendInline(
        _ value: String,
        to output: NSMutableAttributedString,
        font: NSFont,
        boldFont: NSFont? = nil,
        codeBackground: NSColor = .controlBackgroundColor
    ) {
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
                runFont = boldFont ?? NSFont.boldSystemFont(ofSize: font.pointSize)
            } else if intent?.contains(.emphasized) == true {
                runFont = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
            } else {
                runFont = font
            }
            let piece = NSMutableAttributedString(string: runText, attributes: [.font: runFont])
            if intent?.contains(.code) == true {
                piece.addAttribute(.backgroundColor, value: codeBackground, range: NSRange(location: 0, length: piece.length))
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

        /// Draws the text at the top of `frame`, wrapped at its width, into the current flipped context.
        func draw(in frame: CGRect) {
            _ = measure(width: Double(frame.width))
            let glyphs = layoutManager.glyphRange(for: container)
            layoutManager.drawBackground(forGlyphRange: glyphs, at: frame.origin)
            layoutManager.drawGlyphs(forGlyphRange: glyphs, at: frame.origin)
        }
    }

    final class AutoCopyTextView: NSTextView {
        static let referenceCodeAttributeKey = NSAttributedString.Key(FeedReferenceCodeRules.attributeKeyName)
        static let linkDragThreshold: CGFloat = 4.0

        var onSelectionReleased: ((String) -> Void)?
        var onReferenceCodeTapped: ((String) -> Void)?
        /// Harness seam: production starts a real AppKit `NSDraggingSession`; tests can observe the
        /// exact `URL` and `NSDraggingItem` without entering WindowServer's modal drag loop.
        var beginLinkDragHandler: ((URL, [NSDraggingItem], NSEvent) -> Bool)?

        private var gesture = FeedSelectionGesture()
        private var isDraggingLink = false
        private var pendingReferenceCode: String?
        private var pendingReferenceCodeDownPoint: NSPoint?
        private var pendingReferenceCodeTimestamp: TimeInterval = 0

        /// Called by the coordinator when this gesture clicked a link, so its release never copies.
        func noteLinkActivated() {
            gesture.noteLinkActivated()
        }

        static func linkDragOperationMask(for context: NSDraggingContext) -> NSDragOperation {
            context == .outsideApplication ? .copy : []
        }

        override func draggingSession(
            _ session: NSDraggingSession,
            sourceOperationMaskFor context: NSDraggingContext
        ) -> NSDragOperation {
            if isDraggingLink {
                return Self.linkDragOperationMask(for: context)
            }
            return super.draggingSession(session, sourceOperationMaskFor: context)
        }

        override func draggingSession(
            _ session: NSDraggingSession,
            endedAt screenPoint: NSPoint,
            operation: NSDragOperation
        ) {
            if isDraggingLink {
                isDraggingLink = false
                return
            }
            super.draggingSession(session, endedAt: screenPoint, operation: operation)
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
            isDraggingLink = false
            pendingReferenceCode = nil
            pendingReferenceCodeDownPoint = nil
            gesture.begin(selection: currentSelection)

            let hasSelectionOrContextModifier = !event.modifierFlags.intersection([.shift, .control]).isEmpty

            if event.clickCount == 1, !hasSelectionOrContextModifier, let hit = linkHit(at: event.locationInWindow) {
                trackLinkMouseDown(event: event, hit: hit)
                return
            }

            if event.clickCount == 1, !hasSelectionOrContextModifier, let code = referenceCode(at: event.locationInWindow) {
                pendingReferenceCode = code
                pendingReferenceCodeDownPoint = event.locationInWindow
                pendingReferenceCodeTimestamp = event.timestamp
            }

            super.mouseDown(with: event)
            // NSTextView tracks a click or drag inside `mouseDown` and returns once the button is up;
            // if it returned with the button still held, `mouseUp` ends the gesture instead.
            if NSEvent.pressedMouseButtons & 1 == 0 {
                finishGesture(upEvent: nil)
            }
        }

        override func mouseUp(with event: NSEvent) {
            super.mouseUp(with: event)
            finishGesture(upEvent: event)
        }

        private func finishGesture(upEvent: NSEvent?) {
            let candidateCode = pendingReferenceCode
            let downPoint = pendingReferenceCodeDownPoint
            let downTimestamp = pendingReferenceCodeTimestamp
            pendingReferenceCode = nil
            pendingReferenceCodeDownPoint = nil

            let range = selectedRange()
            if gesture.end(selection: currentSelection),
               let value = textStorage?.attributedSubstring(from: range).string {
                onSelectionReleased?(value)
                return
            }

            guard let candidateCode, range.length == 0 else { return }
            if let downPoint,
               let releaseEvent = matchingReleaseEvent(explicit: upEvent, since: downTimestamp) {
                let distance = hypot(
                    releaseEvent.locationInWindow.x - downPoint.x,
                    releaseEvent.locationInWindow.y - downPoint.y
                )
                guard distance < Self.linkDragThreshold else { return }
            }
            onReferenceCodeTapped?(candidateCode)
        }

        private func matchingReleaseEvent(explicit: NSEvent?, since timestamp: TimeInterval) -> NSEvent? {
            if let explicit, explicit.type == .leftMouseUp {
                return explicit
            }
            if let current = NSApp.currentEvent,
               current.type == .leftMouseUp,
               current.timestamp >= timestamp,
               current.windowNumber == window?.windowNumber {
                return current
            }
            return nil
        }

        private struct LinkHit {
            let linkValue: Any
            let charIndex: Int
            let range: NSRange
            let routableURL: URL?
        }

        private func trackLinkMouseDown(event: NSEvent, hit: LinkHit) {
            guard let window else {
                _ = delegate?.textView?(self, clickedOnLink: hit.linkValue, at: hit.charIndex)
                return
            }
            let downPoint = event.locationInWindow
            let mask: NSEvent.EventTypeMask = [.leftMouseUp, .leftMouseDragged, .keyDown, .rightMouseDown]
            while let nextEvent = window.nextEvent(
                matching: mask,
                until: .distantFuture,
                inMode: .eventTracking,
                dequeue: true
            ) {
                switch nextEvent.type {
                case .leftMouseDragged:
                    let distance = hypot(
                        nextEvent.locationInWindow.x - downPoint.x,
                        nextEvent.locationInWindow.y - downPoint.y
                    )
                    if distance >= Self.linkDragThreshold {
                        gesture.noteLinkActivated()
                        if let url = hit.routableURL {
                            startLinkDrag(url: url, range: hit.range, event: nextEvent)
                        }
                        return
                    }
                case .leftMouseUp:
                    _ = delegate?.textView?(self, clickedOnLink: hit.linkValue, at: hit.charIndex)
                    return
                case .keyDown, .rightMouseDown:
                    gesture.noteLinkActivated()
                    return
                default:
                    break
                }
            }
        }

        private func startLinkDrag(url: URL, range: NSRange, event: NSEvent) {
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            let rawLabel = (textStorage?.string as NSString?)?.substring(with: range) ?? ""
            let label = Self.dragPillLabel(rawLabel: rawLabel, url: url)
            let image = Self.makeLinkDragImage(label: label)
            let localPoint = convert(event.locationInWindow, from: nil)
            let frame = NSRect(
                x: localPoint.x - image.size.width / 2,
                y: localPoint.y - image.size.height / 2,
                width: max(1, image.size.width),
                height: max(1, image.size.height)
            )
            item.setDraggingFrame(frame, contents: image)

            if let beginLinkDragHandler {
                _ = beginLinkDragHandler(url, [item], event)
                return
            }
            isDraggingLink = true
            beginDraggingSession(with: [item], event: event, source: self)
        }

        private static func dragPillLabel(rawLabel: String, url: URL) -> String {
            let trimmed = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            let base: String
            if !trimmed.isEmpty {
                base = trimmed
            } else if let host = url.host, !host.isEmpty {
                base = host
            } else {
                base = url.lastPathComponent.isEmpty ? url.absoluteString : url.lastPathComponent
            }
            if base.count > 44 {
                return String(base.prefix(43)) + "..."
            }
            return base
        }

        private static func makeLinkDragImage(label: String) -> NSImage {
            let font = NSFont.systemFont(ofSize: 12, weight: .medium)
            let measuredSize = (label as NSString).size(withAttributes: [.font: font])
            let width = min(280, max(48, ceil(measuredSize.width) + 22))
            let height: CGFloat = 24
            let textHeight = measuredSize.height
            let size = NSSize(width: width, height: height)

            return NSImage(size: size, flipped: false) { rect in
                let pillRect = rect.insetBy(dx: 0.5, dy: 0.5)
                let path = NSBezierPath(roundedRect: pillRect, xRadius: 8, yRadius: 8)
                NSColor.windowBackgroundColor.withAlphaComponent(0.92).setFill()
                path.fill()
                NSColor.separatorColor.setStroke()
                path.lineWidth = 1
                path.stroke()

                let drawAttrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                    .foregroundColor: NSColor.labelColor,
                ]
                let drawRect = NSRect(
                    x: 11,
                    y: (height - textHeight) / 2,
                    width: width - 22,
                    height: textHeight
                )
                (label as NSString).draw(in: drawRect, withAttributes: drawAttrs)
                return true
            }
        }

        private func linkHit(at windowPoint: NSPoint) -> LinkHit? {
            guard let charIndex = characterIndex(at: windowPoint),
                  let textStorage
            else { return nil }
            var effectiveRange = NSRange(location: 0, length: 0)
            guard let linkValue = textStorage.attribute(.link, at: charIndex, effectiveRange: &effectiveRange) else {
                return nil
            }
            let routable = FeedSelectableLinkRules.routableURL(fromLinkAttribute: linkValue)
            return LinkHit(
                linkValue: linkValue,
                charIndex: charIndex,
                range: effectiveRange,
                routableURL: routable
            )
        }

        private func referenceCode(at windowPoint: NSPoint) -> String? {
            guard let charIndex = characterIndex(at: windowPoint),
                  let textStorage
            else { return nil }
            return textStorage.attribute(Self.referenceCodeAttributeKey, at: charIndex, effectiveRange: nil) as? String
        }

        private func characterIndex(at windowPoint: NSPoint) -> Int? {
            guard let layoutManager, let textContainer, let textStorage, textStorage.length > 0 else {
                return nil
            }
            layoutManager.ensureLayout(for: textContainer)
            let localPoint = convert(windowPoint, from: nil)
            let containerPoint = NSPoint(
                x: localPoint.x - textContainerOrigin.x,
                y: localPoint.y - textContainerOrigin.y
            )
            guard containerPoint.x >= 0, containerPoint.y >= 0 else { return nil }
            var fraction: CGFloat = 0
            let glyphIndex = layoutManager.glyphIndex(
                for: containerPoint,
                in: textContainer,
                fractionOfDistanceThroughGlyph: &fraction
            )
            guard glyphIndex < layoutManager.numberOfGlyphs else { return nil }
            let glyphRect = layoutManager.boundingRect(
                forGlyphRange: NSRange(location: glyphIndex, length: 1),
                in: textContainer
            )
            guard glyphRect.insetBy(dx: -1, dy: -1).contains(containerPoint) else { return nil }
            let charIndex = layoutManager.characterIndexForGlyph(at: glyphIndex)
            guard charIndex < textStorage.length else { return nil }
            return charIndex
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
