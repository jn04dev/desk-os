import DeskCore
import SwiftUI
import UIKit

/// Native iOS Feed composer (JND-172): a `UITextView`, so Apple dictation, input methods, inline
/// predictions, undo and the loupe behave as they do everywhere else on the device.
///
/// - The view is never written to while it holds marked text (`FeedComposerTextSync`).
/// - Grows from one line to `maxLines`, then scrolls inside itself.
/// - Touch Return inserts a newline; `Cmd+Return` on a hardware keyboard submits.
struct IOSComposerTextView: UIViewRepresentable {
    @Binding var text: String
    @Binding var isFocused: Bool
    /// The Space whose draft `text` is.
    let spaceKey: String?
    /// Changes each time the caret must move to the end (a reference code was inserted).
    let caretToEndToken: Int
    let placeholder: String
    let maxLines: Int
    let textColor: UIColor
    let placeholderColor: UIColor
    let isDark: Bool
    var fontSize: CGFloat = 14.5
    var onCommandReturn: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> IOSComposerUITextView {
        let view = IOSComposerUITextView()
        let coordinator = context.coordinator
        view.delegate = coordinator
        view.onCommandReturn = { [weak coordinator] in coordinator?.parent.onCommandReturn?() }
        view.onCompositionEnded = { [weak coordinator, weak view] in
            // Not from inside UIKit's own commit: it is still editing the text.
            DispatchQueue.main.async {
                guard let coordinator, let view else { return }
                coordinator.finishHeldText(view)
            }
        }
        view.onMovedToWindow = { [weak coordinator, weak view] in
            guard let coordinator, let view, coordinator.parent.isFocused else { return }
            coordinator.applyFocusSoon(view)
        }
        view.text = text
        view.selectedRange = NSRange(location: view.textStorage.length, length: 0)
        coordinator.lastSyncedDraft = text
        return view
    }

    func updateUIView(_ view: IOSComposerUITextView, context: Context) {
        let coordinator = context.coordinator
        let isNewSpace = coordinator.parent.spaceKey != spaceKey
        let movesCaret = coordinator.parent.caretToEndToken != caretToEndToken
        coordinator.parent = self
        coordinator.isUpdatingView = true
        defer { coordinator.isUpdatingView = false }

        applyAppearance(to: view)
        coordinator.syncText(view, isNewSpace: isNewSpace, movesCaret: movesCaret)
        coordinator.syncFocus(view, isEnabled: context.environment.isEnabled)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: IOSComposerUITextView, context: Context) -> CGSize? {
        let proposed = proposal.width.flatMap { $0.isFinite ? $0 : nil }
        let width = proposed ?? max(uiView.bounds.width, 1)
        return CGSize(width: width, height: uiView.composerHeight(forWidth: width))
    }

    /// Font and theme restyle the whole text and the keyboard, so they are applied only when they change
    /// (never on an ordinary re-render) and wait for a composition to end.
    private func applyAppearance(to view: IOSComposerUITextView) {
        var needsLayout = false
        let canRestyle = view.markedTextRange == nil
        if canRestyle, view.appliedFontSize != fontSize {
            view.appliedFontSize = fontSize
            view.font = .systemFont(ofSize: fontSize)
            view.placeholderLabel.font = view.font
            needsLayout = true
        }
        // The colours come from the palette, so `isDark` says when they change.
        if canRestyle, view.appliedIsDark != isDark {
            view.appliedIsDark = isDark
            view.textColor = textColor
            view.placeholderLabel.textColor = placeholderColor
            view.overrideUserInterfaceStyle = isDark ? .dark : .light
            view.keyboardAppearance = isDark ? .dark : .light
            if view.isFirstResponder { view.reloadInputViews() }
        }
        if view.maxLines != maxLines {
            view.maxLines = maxLines
            needsLayout = true
        }
        if view.placeholderLabel.text != placeholder {
            view.placeholderLabel.text = placeholder
            view.accessibilityLabel = placeholder
        }
        if needsLayout { view.refreshLayout() }
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: IOSComposerTextView
        var lastSyncedDraft = ""
        var isUpdatingView = false
        private var isWritingView = false
        private var held: FeedComposerHeldText?
        private var lastRequestedFocus = false

        init(_ parent: IOSComposerTextView) {
            self.parent = parent
        }

        // MARK: Text

        func syncText(_ view: IOSComposerUITextView, isNewSpace: Bool, movesCaret: Bool) {
            let draft = parent.text
            let step = FeedComposerTextSync.step(
                draft: draft,
                lastSyncedDraft: lastSyncedDraft,
                viewText: view.text,
                isComposing: view.markedTextRange != nil,
                isUserCommand: isNewSpace || movesCaret
            )
            switch step {
            case .keep:
                if draft != lastSyncedDraft { held = nil }
            case .replace(let endingComposition):
                held = nil
                if endingComposition {
                    isWritingView = true
                    view.unmarkText()
                    isWritingView = false
                }
                write(draft, into: view)
            case .hold(let next):
                held = next
            }
            lastSyncedDraft = draft
            // Undo must not bring one Space's text into another.
            if isNewSpace { view.undoManager?.removeAllActions() }
            if movesCaret {
                view.selectedRange = NSRange(location: view.textStorage.length, length: 0)
                view.revealCaret()
            }
        }

        private func write(_ text: String, into view: IOSComposerUITextView, caret: Int? = nil) {
            isWritingView = true
            defer { isWritingView = false }
            if view.text != text {
                view.text = text
                // Undo ranges recorded against the old text are not valid for the new one.
                view.undoManager?.removeAllActions()
            }
            let length = view.textStorage.length
            view.selectedRange = NSRange(location: min(caret ?? length, length), length: 0)
            view.refreshLayout()
            view.revealCaret()
        }

        private func report(_ draft: String) {
            lastSyncedDraft = draft
            if parent.text != draft { parent.text = draft }
        }

        /// Gives the view the text that arrived during a composition, once that composition is over.
        func finishHeldText(_ view: IOSComposerUITextView) {
            guard let held, !isWritingView, view.markedTextRange == nil else { return }
            self.held = nil
            let merged = held.merged(with: view.text)
            if view.text != merged {
                write(merged, into: view, caret: view.selectedRange.location + held.prefix.utf16.count)
            }
            report(merged)
        }

        func textViewDidChange(_ textView: UITextView) {
            guard !isWritingView, let view = textView as? IOSComposerUITextView else { return }
            if held != nil, view.markedTextRange == nil {
                finishHeldText(view)
            } else {
                report(held?.merged(with: view.text) ?? view.text)
            }
            view.refreshLayout()
        }

        // MARK: Focus

        /// Acts only when the requested focus changes, so a render that still carries the old value cannot
        /// reopen a keyboard the user just closed.
        func syncFocus(_ view: IOSComposerUITextView, isEnabled: Bool) {
            if view.isEditable != isEnabled {
                view.isEditable = isEnabled
                view.isSelectable = isEnabled
            }
            guard isEnabled else {
                lastRequestedFocus = false
                if view.isFirstResponder || parent.isFocused {
                    DispatchQueue.main.async { [weak self, weak view] in
                        view?.resignFirstResponder()
                        if self?.parent.isFocused == true { self?.parent.isFocused = false }
                    }
                }
                return
            }
            guard parent.isFocused != lastRequestedFocus else { return }
            lastRequestedFocus = parent.isFocused
            applyFocusSoon(view)
        }

        func applyFocusSoon(_ view: IOSComposerUITextView) {
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self, let view, view.window != nil else { return }
                if self.parent.isFocused {
                    guard view.isEditable, !view.isFirstResponder else { return }
                    if !view.becomeFirstResponder() {
                        self.lastRequestedFocus = false
                        self.parent.isFocused = false
                    }
                } else if view.isFirstResponder {
                    view.resignFirstResponder()
                }
            }
        }

        private func report(focused: Bool, of view: UITextView) {
            lastRequestedFocus = focused
            guard isUpdatingView else {
                if parent.isFocused != focused { parent.isFocused = focused }
                return
            }
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self, let view, view.isFirstResponder == focused else { return }
                if self.parent.isFocused != focused { self.parent.isFocused = focused }
            }
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            report(focused: true, of: textView)
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            if let view = textView as? IOSComposerUITextView { view.onCompositionEnded?() }
            report(focused: false, of: textView)
        }
    }
}

/// The composer's text view: placeholder, one-to-`maxLines` height and the hardware keyboard command.
final class IOSComposerUITextView: UITextView {
    private static let insets = UIEdgeInsets(top: 9, left: 14, bottom: 9, right: 14)

    let placeholderLabel = UILabel()
    var maxLines = 1
    var appliedFontSize: CGFloat?
    var appliedIsDark: Bool?
    var onCommandReturn: (() -> Void)?
    var onCompositionEnded: (() -> Void)?
    var onMovedToWindow: (() -> Void)?
    private var needsCaretReveal = false

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        backgroundColor = .clear
        textContainerInset = Self.insets
        self.textContainer.lineFragmentPadding = 0
        isScrollEnabled = false
        autocorrectionType = .default
        spellCheckingType = .default
        autocapitalizationType = .sentences
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        placeholderLabel.isAccessibilityElement = false
        placeholderLabel.lineBreakMode = .byTruncatingTail
        addSubview(placeholderLabel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    private var lineHeight: CGFloat {
        (font ?? .systemFont(ofSize: 14.5)).lineHeight
    }

    var minimumHeight: CGFloat {
        ceil(lineHeight + Self.insets.top + Self.insets.bottom)
    }

    var maximumHeight: CGFloat {
        ceil(lineHeight * CGFloat(max(1, maxLines)) + Self.insets.top + Self.insets.bottom)
    }

    func contentHeight(forWidth width: CGFloat) -> CGFloat {
        guard textStorage.length > 0, width > Self.insets.left + Self.insets.right else { return minimumHeight }
        return ceil(sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
    }

    func composerHeight(forWidth width: CGFloat) -> CGFloat {
        min(maximumHeight, max(minimumHeight, contentHeight(forWidth: width)))
    }

    /// Call after the text, font or line cap changes: SwiftUI asks for the height again.
    func refreshLayout() {
        placeholderLabel.isHidden = textStorage.length > 0
        invalidateIntrinsicContentSize()
        setNeedsLayout()
    }

    func revealCaret() {
        needsCaretReveal = true
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        placeholderLabel.isHidden = textStorage.length > 0
        placeholderLabel.frame = CGRect(
            x: Self.insets.left,
            y: Self.insets.top,
            width: max(0, bounds.width - Self.insets.left - Self.insets.right),
            height: ceil(lineHeight)
        )
        guard bounds.width > 1 else { return }
        // One point of slack: line fragments and `lineHeight` round differently.
        let overflows = contentHeight(forWidth: bounds.width) > maximumHeight + 1
        if isScrollEnabled != overflows {
            isScrollEnabled = overflows
            needsCaretReveal = overflows
        }
        if !overflows, contentOffset != .zero { contentOffset = .zero }
        if needsCaretReveal {
            needsCaretReveal = false
            if isScrollEnabled { scrollRangeToVisible(selectedRange) }
        }
    }

    override func unmarkText() {
        super.unmarkText()
        onCompositionEnded?()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { onMovedToWindow?() }
    }

    override var keyCommands: [UIKeyCommand]? {
        let submit = UIKeyCommand(title: "Send", action: #selector(submitFromKeyboard), input: "\r", modifierFlags: .command)
        submit.wantsPriorityOverSystemBehavior = true
        return (super.keyCommands ?? []) + [submit]
    }

    @objc private func submitFromKeyboard() {
        // Never submit half-composed text.
        guard isEditable, markedTextRange == nil else { return }
        onCommandReturn?()
    }
}
