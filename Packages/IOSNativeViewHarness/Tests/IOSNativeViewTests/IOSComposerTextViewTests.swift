@testable import IOSNativeViews
import Observation
import SwiftUI
import UIKit
import XCTest

/// JND-172: the real `IOSComposerTextView` in a `UIWindow`, laid out as the Feed's composer bar lays it
/// out. Height, width reflow, marked text (dictation and input methods), Space switches, the caret and focus.
@MainActor
final class IOSComposerTextViewTests: XCTestCase {
    private var hosted: HostedController<ComposerHost>!
    private lazy var model = ComposerModel()

    private func host() throws -> IOSComposerUITextView {
        let controller = HostedController(ComposerHost(model: model))
        hosted = controller
        // No window or keyboard outlives its test.
        addTeardownBlock { @MainActor in
            controller.window.endEditing(true)
            controller.close()
        }
        hosted.window.makeKeyAndVisible()
        hosted.settle()
        return try XCTUnwrap(hosted.textViews.first as? IOSComposerUITextView)
    }

    private func settle() {
        hosted.settle()
    }

    private func end(of view: UITextView) -> NSRange {
        NSRange(location: view.textStorage.length, length: 0)
    }

    /// Composes `marked` at the caret as an input method does, delegate call included.
    private func compose(_ marked: String, in view: UITextView) {
        view.setMarkedText(marked, selectedRange: NSRange(location: (marked as NSString).length, length: 0))
        view.delegate?.textViewDidChange?(view)
    }

    private func focus(_ view: UITextView) {
        model.isFocused = true
        settle()
        XCTAssertTrue(view.isFirstResponder, "the composer must take focus")
    }

    private func lines(_ count: Int) -> String {
        (1...count).map { "line \($0)" }.joined(separator: "\n")
    }

    // MARK: - Height

    func testGrowsToTheLineCapThenScrollsAndShrinksWhenCleared() throws {
        let view = try host()
        let oneLine = view.bounds.height
        XCTAssertEqual(oneLine, view.minimumHeight, accuracy: 1)
        XCTAssertFalse(view.isScrollEnabled)

        model.draft = "one"
        settle()
        XCTAssertEqual(view.bounds.height, oneLine, accuracy: 1)

        model.draft = "one\n"
        settle()
        XCTAssertGreaterThan(view.bounds.height, oneLine + 10, "a trailing newline opens the next line")

        model.draft = lines(3)
        settle()
        XCTAssertGreaterThan(view.bounds.height, oneLine + 25)
        XCTAssertLessThan(view.bounds.height, view.maximumHeight)
        XCTAssertFalse(view.isScrollEnabled)

        model.draft = lines(5)
        settle()
        XCTAssertEqual(view.bounds.height, view.maximumHeight, accuracy: 1.5)
        XCTAssertFalse(view.isScrollEnabled, "five lines fit a five-line cap")

        model.draft = lines(12)
        settle()
        XCTAssertEqual(view.bounds.height, view.maximumHeight, accuracy: 1)
        XCTAssertTrue(view.isScrollEnabled)
        XCTAssertGreaterThan(view.contentSize.height, view.bounds.height)
        let fiveLineCap = view.bounds.height

        model.maxLines = 4
        settle()
        XCTAssertLessThan(view.bounds.height, fiveLineCap - 10, "Live Voice tightens the cap")
        XCTAssertEqual(view.bounds.height, view.maximumHeight, accuracy: 1)

        model.draft = ""
        settle()
        XCTAssertEqual(view.bounds.height, oneLine, accuracy: 1)
        XCTAssertFalse(view.isScrollEnabled)
        XCTAssertEqual(view.contentOffset, .zero)
    }

    func testTypingUpdatesTheDraftAndTheHeight() throws {
        let view = try host()
        focus(view)
        view.insertText("first")
        settle()
        let oneLine = view.bounds.height
        XCTAssertEqual(model.draft, "first")

        view.insertText("\nsecond")
        settle()
        XCTAssertEqual(model.draft, "first\nsecond")
        XCTAssertGreaterThan(view.bounds.height, oneLine + 10)
        XCTAssertEqual(model.submits, 0, "touch Return inserts a newline")
    }

    func testReflowsOnWidthAndFontChanges() throws {
        let view = try host()
        model.draft = "Please look at the telemetry numbers and tell me what changed since yesterday."
        settle()
        let wide = view.bounds.height
        let wideWidth = view.bounds.width

        model.width = 250
        settle()
        XCTAssertLessThan(view.bounds.width, wideWidth - 50)
        XCTAssertGreaterThan(view.bounds.height, wide + 10)
        assertNothingClipped(view)

        model.width = 390
        settle()
        XCTAssertEqual(view.bounds.height, wide, accuracy: 1, "the height must not stick")
        XCTAssertFalse(view.isScrollEnabled)
        XCTAssertEqual(view.contentOffset, .zero)

        model.fontSize = 22
        settle()
        XCTAssertGreaterThan(view.bounds.height, wide + 10)
        assertNothingClipped(view)
    }

    private func assertNothingClipped(_ view: IOSComposerUITextView, file: StaticString = #filePath, line: UInt = #line) {
        if view.isScrollEnabled {
            XCTAssertEqual(view.bounds.height, view.maximumHeight, accuracy: 1, file: file, line: line)
        } else {
            XCTAssertLessThanOrEqual(
                view.contentHeight(forWidth: view.bounds.width), view.bounds.height + 1, file: file, line: line
            )
        }
    }

    /// Restyling mid-dictation can end it, so a re-render with the same theme and font must not restyle.
    func testAnOrdinaryRerenderDoesNotRestyle() throws {
        let view = try host()
        view.textColor = .red

        model.placeholder = "Queue for Alpha..."
        model.draft = "typed"
        settle()
        XCTAssertEqual(view.placeholderLabel.text, "Queue for Alpha...")
        XCTAssertEqual(view.text, "typed")
        XCTAssertEqual(view.textColor, .red)

        model.isDark = false
        settle()
        XCTAssertNotEqual(view.textColor, .red, "a theme change restyles")
    }

    // MARK: - Marked text (dictation and input methods)

    func testRerendersAndUnrelatedDraftsLeaveMarkedTextAlone() throws {
        model.draft = "Note: "
        let view = try host()
        focus(view)
        view.selectedRange = end(of: view)
        compose("にほ", in: view)
        XCTAssertNotNil(view.markedTextRange)
        XCTAssertEqual(model.draft, "Note: にほ")
        let selection = view.selectedRange

        model.placeholder = "Queue for Alpha..."
        model.maxLines = 4
        model.isDark = false
        settle()
        XCTAssertNotNil(view.markedTextRange, "a re-render must not end the composition")
        XCTAssertEqual(view.text, "Note: にほ")
        XCTAssertEqual(view.selectedRange, selection)

        model.draft = "something else"
        settle()
        XCTAssertNotNil(view.markedTextRange, "an outside draft change must not clobber the composition")
        XCTAssertEqual(view.text, "Note: にほ")
        XCTAssertEqual(view.selectedRange, selection)

        view.unmarkText()
        settle()
        XCTAssertEqual(view.text, "Note: にほ")
        XCTAssertEqual(model.draft, "Note: にほ")
    }

    func testAFailedSendRestoredDuringCompositionArrivesWhenItEnds() throws {
        let view = try host()
        focus(view)
        compose("にほ", in: view)

        model.draft = "failed send\n" + model.draft
        settle()
        XCTAssertNotNil(view.markedTextRange)
        XCTAssertEqual(view.text, "にほ")

        compose("にほん", in: view)
        XCTAssertEqual(model.draft, "failed send\nにほん", "the restored text stays in the draft while composing")
        XCTAssertEqual(view.text, "にほん")

        view.unmarkText()
        settle()
        XCTAssertEqual(view.text, "failed send\nにほん")
        XCTAssertEqual(model.draft, "failed send\nにほん")
        XCTAssertEqual(view.selectedRange, end(of: view))
    }

    func testSendDuringCompositionClearsAndDoesNotComeBack() throws {
        let view = try host()
        focus(view)
        compose("にほ", in: view)

        model.draft = ""
        settle()
        XCTAssertNil(view.markedTextRange)
        XCTAssertEqual(view.text, "")
        XCTAssertEqual(model.draft, "")
        XCTAssertEqual(view.bounds.height, view.minimumHeight, accuracy: 1)
    }

    func testSpaceSwitchDuringCompositionDoesNotBleed() throws {
        model.drafts["beta"] = "beta draft"
        let view = try host()
        focus(view)
        compose("にほ", in: view)

        model.spaceKey = "beta"
        settle()
        XCTAssertNil(view.markedTextRange)
        XCTAssertEqual(view.text, "beta draft")
        XCTAssertEqual(model.drafts["alpha"], "にほ")
        XCTAssertEqual(model.drafts["beta"], "beta draft")
    }

    // MARK: - Space isolation and caret

    func testSpaceSwitchShowsOnlyThatSpacesDraft() throws {
        model.drafts["alpha"] = lines(8)
        model.placeholder = "Message Alpha..."
        let view = try host()
        XCTAssertEqual(view.text, lines(8))
        XCTAssertTrue(view.isScrollEnabled)
        XCTAssertTrue(view.placeholderLabel.isHidden)

        model.placeholder = "Message Beta..."
        model.spaceKey = "beta"
        settle()
        XCTAssertEqual(view.text, "")
        XCTAssertEqual(view.bounds.height, view.minimumHeight, accuracy: 1)
        XCTAssertFalse(view.isScrollEnabled)
        XCTAssertFalse(view.placeholderLabel.isHidden)
        XCTAssertEqual(view.placeholderLabel.text, "Message Beta...")
        XCTAssertFalse(view.undoManager?.canUndo ?? false, "undo must not reach the other Space's text")

        focus(view)
        view.insertText("b")
        settle()
        XCTAssertEqual(model.drafts["beta"], "b")
        XCTAssertEqual(model.drafts["alpha"], lines(8))

        model.spaceKey = "alpha"
        settle()
        XCTAssertEqual(view.text, lines(8))
        XCTAssertEqual(view.bounds.height, view.maximumHeight, accuracy: 1)
        XCTAssertEqual(model.drafts["beta"], "b")
    }

    func testReferenceCodeInsertMovesTheCaretToTheEnd() throws {
        model.draft = "Review 👍"
        let view = try host()
        view.selectedRange = NSRange(location: 0, length: 0)

        model.placeholder = "Queue for Alpha..."
        settle()
        XCTAssertEqual(view.selectedRange.location, 0, "a re-render leaves the caret where it is")

        model.draft = "Review 👍 JND-1: "
        model.caretToEndToken += 1
        settle()
        XCTAssertEqual(view.text, "Review 👍 JND-1: ")
        XCTAssertEqual(view.selectedRange, end(of: view))

        view.selectedRange = NSRange(location: 2, length: 0)
        model.caretToEndToken += 1
        settle()
        XCTAssertEqual(view.selectedRange, end(of: view))
    }

    // MARK: - Focus, keyboard and appearance

    func testFocusFollowsTheBindingAndDismissalDoesNotReopen() throws {
        let view = try host()
        XCTAssertFalse(view.isFirstResponder)
        focus(view)

        model.isFocused = false
        settle()
        XCTAssertFalse(view.isFirstResponder)

        XCTAssertTrue(view.becomeFirstResponder(), "a tap focuses the composer")
        settle()
        XCTAssertTrue(model.isFocused)

        hosted.window.endEditing(true)
        settle()
        XCTAssertFalse(view.isFirstResponder, "a dismissed keyboard stays dismissed")
        XCTAssertFalse(model.isFocused)

        focus(view)
        model.isEnabled = false
        settle()
        XCTAssertFalse(view.isFirstResponder)
        XCTAssertFalse(view.isEditable)
        XCTAssertFalse(model.isFocused)

        model.isFocused = true
        settle()
        XCTAssertFalse(view.isFirstResponder, "a disabled composer cannot take focus")

        model.isEnabled = true
        settle()
        XCTAssertTrue(view.isEditable)
    }

    func testCommandReturnSubmitsButNeverHalfComposedText() throws {
        let view = try host()
        focus(view)
        view.insertText("ship it")
        let command = try XCTUnwrap(view.keyCommands?.first { $0.input == "\r" && $0.modifierFlags == .command })
        let action: Selector = try XCTUnwrap(command.action)

        view.perform(action)
        XCTAssertEqual(model.submits, 1)
        XCTAssertEqual(model.draft, "ship it")

        compose("にほ", in: view)
        view.perform(action)
        XCTAssertEqual(model.submits, 1)
    }

    func testAppearanceAndAccessibility() throws {
        let view = try host()
        XCTAssertEqual(view.accessibilityLabel, "Message Alpha...")
        XCTAssertFalse(view.placeholderLabel.isAccessibilityElement)
        XCTAssertFalse(view.placeholderLabel.isHidden)
        XCTAssertEqual(view.overrideUserInterfaceStyle, .dark)
        XCTAssertEqual(view.keyboardAppearance, .dark)
        XCTAssertEqual(view.font?.pointSize, 14.5)
        XCTAssertEqual(view.autocorrectionType, .default)
        XCTAssertEqual(view.spellCheckingType, .default)
        XCTAssertEqual(view.autocapitalizationType, .sentences)

        model.isDark = false
        model.draft = "typed"
        settle()
        XCTAssertEqual(view.overrideUserInterfaceStyle, .light)
        XCTAssertEqual(view.keyboardAppearance, .light)
        XCTAssertTrue(view.placeholderLabel.isHidden)

        // Text typed after the draft was emptied keeps the composer's font and colour.
        model.draft = ""
        settle()
        focus(view)
        view.insertText("again")
        let font = view.textStorage.attribute(.font, at: 0, effectiveRange: nil) as? UIFont
        let color = view.textStorage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor
        XCTAssertEqual(font?.pointSize, 14.5)
        XCTAssertEqual(color, view.textColor)
    }
}

/// What the Feed's composer section holds: per-Space drafts and the composer's state.
@MainActor
@Observable
final class ComposerModel {
    var drafts: [String: String] = [:]
    var spaceKey = "alpha"
    var isFocused = false
    var isEnabled = true
    var isDark = true
    var caretToEndToken = 0
    var placeholder = "Message Alpha..."
    var maxLines = 5
    var fontSize: CGFloat = 14.5
    var width: CGFloat = 390
    var submits = 0

    var draft: String {
        get { drafts[spaceKey] ?? "" }
        set { drafts[spaceKey] = newValue }
    }
}

struct ComposerHost: View {
    let model: ComposerModel

    var body: some View {
        let key = model.spaceKey
        let palette: DeskPalette = model.isDark ? .studioDark : .warmLight
        // Read here, as the app's composer section does, so a change re-runs this view.
        let _ = (model.drafts[key], model.isFocused)

        VStack(spacing: 0) {
            Spacer(minLength: 0)
            HStack(alignment: .bottom, spacing: 8) {
                IOSComposerTextView(
                    text: Binding(get: { model.drafts[key] ?? "" }, set: { model.drafts[key] = $0 }),
                    isFocused: Binding(get: { model.isFocused }, set: { model.isFocused = $0 }),
                    spaceKey: key,
                    caretToEndToken: model.caretToEndToken,
                    placeholder: model.placeholder,
                    maxLines: model.maxLines,
                    // The app's own colours, converted as the Feed converts them.
                    textColor: UIColor(palette.inkPrimary),
                    placeholderColor: UIColor(palette.inkTertiary),
                    isDark: model.isDark,
                    fontSize: model.fontSize,
                    onCommandReturn: { model.submits += 1 }
                )
                Color.red.frame(width: 36, height: 36)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .disabled(!model.isEnabled)
        }
        .frame(width: model.width)
    }
}
