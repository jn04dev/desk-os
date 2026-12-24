import AppKit
import SwiftUI

/// Dedicated AppKit `NSTextView` composer for macOS:
/// - Bare `Return` / `Enter` sends (or queues) immediately with ZERO select-all / highlight bug.
/// - `Shift+Return` and `Option+Return` insert a literal newline cleanly.
/// - `Cmd+Return` sends/queues; `Cmd+Shift+Return` steers when the Space is working.
/// - Guards IME composition (`hasMarkedText()`).
/// - Auto-grows smoothly from 1 line (`minHeight`) up to `maxHeight` (up to ~320pt / 42% pane height),
///   then scrolls internally and shrinks back to 1 line immediately on Send.
struct MacComposerTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var measuredHeight: CGFloat
    @Binding var isFocused: Bool
    let isEnabled: Bool
    let isDark: Bool
    let textColor: NSColor
    let minHeight: CGFloat
    let maxHeight: CGFloat
    let onSubmit: () -> Void
    let onSteer: () -> Void
    var onFileDropTargetedChanged: ((Bool) -> Void)? = nil
    var onFileURLsDropped: (([URL]) -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay

        let textView = ComposerNSTextView(usingTextLayoutManager: false)
        textView.delegate = context.coordinator
        textView.drawsBackground = false
        textView.isRichText = false
        textView.importsGraphics = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isContinuousSpellCheckingEnabled = true
        textView.allowsUndo = true
        textView.font = NSFont.systemFont(ofSize: 13.5)
        textView.isEditable = isEnabled
        textView.isSelectable = isEnabled
        textView.textColor = textColor
        textView.insertionPointColor = textColor
        textView.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        textView.textContainerInset = NSSize(width: 9, height: 9)
        textView.textContainer?.lineFragmentPadding = 4
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.minSize = NSSize(width: 0, height: minHeight)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.autoresizingMask = [.width]
        textView.registerForDraggedTypes(textView.acceptableDragTypes + [.fileURL])

        let coordinator = context.coordinator
        coordinator.lastIsEnabled = isEnabled
        coordinator.lastIsDark = isDark
        coordinator.lastTextColor = textColor
        coordinator.lastMaxHeight = maxHeight
        coordinator.lastBoundText = text

        textView.onSubmit = { [weak coordinator] in
            coordinator?.parent.onSubmit()
        }
        textView.onSteer = { [weak coordinator] in
            coordinator?.parent.onSteer()
        }
        textView.onFocusChanged = { [weak coordinator] focused in
            guard let coordinator else { return }
            if coordinator.parent.isFocused != focused {
                DispatchQueue.main.async {
                    coordinator.parent.isFocused = focused
                }
            }
        }
        textView.onBoundsWidthChanged = { [weak coordinator] in
            coordinator?.scheduleRecalculateHeight()
        }
        textView.onFileDropTargetedChanged = { [weak coordinator] targeted in
            coordinator?.parent.onFileDropTargetedChanged?(targeted)
        }
        textView.onFileURLsDropped = { [weak coordinator] urls in
            coordinator?.parent.onFileURLsDropped?(urls)
        }

        scrollView.documentView = textView
        coordinator.textView = textView
        coordinator.scrollView = scrollView

        textView.string = text
        coordinator.scheduleRecalculateHeight()
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        guard let textView = scrollView.documentView as? ComposerNSTextView else { return }

        if coordinator.lastIsEnabled != isEnabled {
            coordinator.lastIsEnabled = isEnabled
            textView.isEditable = isEnabled
            textView.isSelectable = isEnabled
        }
        if coordinator.lastTextColor != textColor {
            coordinator.lastTextColor = textColor
            textView.textColor = textColor
            textView.insertionPointColor = textColor
        }
        if coordinator.lastIsDark != isDark {
            coordinator.lastIsDark = isDark
            textView.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        }

        if !isEnabled, textView.window?.firstResponder === textView {
            textView.window?.makeFirstResponder(nil)
        } else if isEnabled {
            if isFocused, textView.window?.firstResponder !== textView {
                DispatchQueue.main.async { [weak coordinator, weak textView] in
                    guard let coordinator, let textView,
                          coordinator.parent.isEnabled,
                          coordinator.parent.isFocused,
                          textView.window?.firstResponder !== textView
                    else { return }
                    textView.window?.makeFirstResponder(textView)
                }
            } else if !isFocused, textView.window?.firstResponder === textView {
                DispatchQueue.main.async { [weak coordinator, weak textView] in
                    guard let coordinator, let textView,
                          !coordinator.parent.isFocused,
                          textView.window?.firstResponder === textView
                    else { return }
                    textView.window?.makeFirstResponder(nil)
                }
            }
        }

        let bindingChanged = text != coordinator.lastBoundText
        coordinator.lastBoundText = text

        if textView.string != text && (bindingChanged || !textView.hasMarkedText()) {
            coordinator.isUpdatingProgrammatically = true
            if textView.hasMarkedText() {
                textView.unmarkText()
            }
            textView.string = text
            let endLocation = (text as NSString).length
            let endRange = NSRange(location: endLocation, length: 0)
            textView.setSelectedRange(endRange)
            textView.scrollRangeToVisible(endRange)
            coordinator.isUpdatingProgrammatically = false
            coordinator.scheduleRecalculateHeight()
        } else if abs(coordinator.lastMaxHeight - maxHeight) > 0.5 {
            coordinator.lastMaxHeight = maxHeight
            coordinator.scheduleRecalculateHeight()
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MacComposerTextView
        weak var textView: ComposerNSTextView?
        weak var scrollView: NSScrollView?
        var isUpdatingProgrammatically = false
        var lastIsEnabled: Bool?
        var lastIsDark: Bool?
        var lastTextColor: NSColor?
        var lastMaxHeight: CGFloat = 0
        var lastBoundText: String = ""
        private var isHeightRecalcScheduled = false
        private var isRecalculatingHeight = false

        init(_ parent: MacComposerTextView) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard !isUpdatingProgrammatically,
                  let textView = notification.object as? ComposerNSTextView
            else { return }
            let next = textView.string
            lastBoundText = next
            if parent.text != next {
                parent.text = next
            }
            scheduleRecalculateHeight()
        }

        func scheduleRecalculateHeight() {
            guard !isHeightRecalcScheduled else { return }
            isHeightRecalcScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isHeightRecalcScheduled = false
                self.performRecalculateHeight()
            }
        }

        private func performRecalculateHeight() {
            guard !isRecalculatingHeight,
                  let textView,
                  let scrollView,
                  let layoutManager = textView.layoutManager,
                  let textContainer = textView.textContainer
            else { return }

            isRecalculatingHeight = true
            defer { isRecalculatingHeight = false }

            lastMaxHeight = parent.maxHeight

            let clamped: CGFloat
            let needsScroll: Bool

            if textView.string.isEmpty {
                clamped = parent.minHeight
                needsScroll = false
            } else {
                // Keep widthTracksTextView in control; wait for AppKit to assign a real width before measuring.
                guard textView.bounds.width > 1, textContainer.containerSize.width > 1 else { return }
                layoutManager.ensureLayout(for: textContainer)
                let usedRect = layoutManager.usedRect(for: textContainer)
                let rawHeight = ceil(usedRect.height + (textView.textContainerInset.height * 2))
                clamped = min(parent.maxHeight, max(parent.minHeight, rawHeight))
                needsScroll = rawHeight > parent.maxHeight + 1
            }

            if scrollView.hasVerticalScroller != needsScroll {
                scrollView.hasVerticalScroller = needsScroll
            }

            if abs(parent.measuredHeight - clamped) > 0.5 {
                parent.measuredHeight = clamped
            }
        }
    }
}

final class ComposerNSTextView: NSTextView {
    var onSubmit: (() -> Void)?
    var onSteer: (() -> Void)?
    var onFocusChanged: ((Bool) -> Void)?
    var onBoundsWidthChanged: (() -> Void)?
    var onFileDropTargetedChanged: ((Bool) -> Void)?
    var onFileURLsDropped: (([URL]) -> Void)?
    private var lastWidth: CGFloat = 0
    private var isTrackingFileDrop = false

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if abs(newSize.width - lastWidth) > 0.5 {
            lastWidth = newSize.width
            onBoundsWidthChanged?()
        }
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok {
            onFocusChanged?(true)
        }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok {
            onFocusChanged?(false)
        }
        return ok
    }

    override func keyDown(with event: NSEvent) {
        let isReturnKey = event.keyCode == 36 || event.keyCode == 76
        if isReturnKey {
            // Never intercept Return during active IME composition (e.g. CJK / accent picker).
            if hasMarkedText() {
                super.keyDown(with: event)
                return
            }

            let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])

            // Shift+Return or Option+Return inserts a literal newline cleanly.
            if flags == .shift || flags == .option {
                insertNewline(nil)
                return
            }

            // Cmd+Shift+Return steers immediately when working.
            if flags == [.command, .shift] {
                onSteer?()
                return
            }

            // Bare Return or Cmd+Return sends/queues immediately with zero select-all behavior.
            if flags.isEmpty || flags == .command {
                onSubmit?()
                return
            }
        }
        super.keyDown(with: event)
    }

    override func paste(_ sender: Any?) {
        // Always paste plain text so copied rich HTML/web text never injects stray fonts or colors.
        pasteAsPlainText(sender)
    }

    /// Forward Finder file URL drops to the shared Feed file-path insertion handler so dropping
    /// anywhere over the composer inserts the path once with no dead zone or duplicate insertion.
    private static func droppedFileURLs(from sender: NSDraggingInfo) -> [URL] {
        guard sender.draggingSourceOperationMask.contains(.copy),
              let objects = sender.draggingPasteboard.readObjects(
                  forClasses: [NSURL.self],
                  options: [.urlReadingFileURLsOnly: true]
              ) as? [URL]
        else {
            return []
        }
        return objects.filter(\.isFileURL)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if onFileURLsDropped != nil, !Self.droppedFileURLs(from: sender).isEmpty {
            if !isTrackingFileDrop {
                isTrackingFileDrop = true
                onFileDropTargetedChanged?(true)
            }
            return .copy
        }
        return super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if isTrackingFileDrop || (onFileURLsDropped != nil && !Self.droppedFileURLs(from: sender).isEmpty) {
            if !isTrackingFileDrop {
                isTrackingFileDrop = true
                onFileDropTargetedChanged?(true)
            }
            return .copy
        }
        return super.draggingUpdated(sender)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        if isTrackingFileDrop {
            isTrackingFileDrop = false
            onFileDropTargetedChanged?(false)
        }
        super.draggingExited(sender)
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        if isTrackingFileDrop {
            isTrackingFileDrop = false
            onFileDropTargetedChanged?(false)
        }
        super.concludeDragOperation(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if let onFileURLsDropped {
            let urls = Self.droppedFileURLs(from: sender)
            if !urls.isEmpty {
                isTrackingFileDrop = false
                onFileDropTargetedChanged?(false)
                onFileURLsDropped(urls)
                return true
            }
        }
        return super.performDragOperation(sender)
    }
}
