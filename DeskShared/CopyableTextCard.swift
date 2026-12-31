import DeskCore
import SwiftUI

#if os(macOS)
private typealias PlatformColor = NSColor
private typealias PlatformFont = NSFont
private typealias RichTextView = MacSelectableRichTextView
private typealias PressStyle = MacScalePressButtonStyle
private typealias ViewAnchor = MacViewAnchor

private enum Metrics {
    static let text: CGFloat = 13.5
    static let title: CGFloat = 11.5
    static let button: CGFloat = 10.5
    static let buttonHeight: CGFloat = 22
    static let barHeight: CGFloat = 32
}
#else
private typealias PlatformColor = UIColor
private typealias PlatformFont = UIFont
private typealias RichTextView = IOSSelectableRichTextView
private typealias PressStyle = ScalePressButtonStyle
private typealias ViewAnchor = IOSViewAnchor

private enum Metrics {
    static let text: CGFloat = 14
    static let title: CGFloat = 12.5
    static let button: CGFloat = 12
    static let buttonHeight: CGFloat = 26
    /// The whole height of the bar takes the tap on Copy.
    static let barHeight: CGFloat = 40
}
#endif

/// A message an agent wrote for the user to send (JND-225): whom it is for, a Copy button, and the text in
/// the Feed's own type, wrapped. The text on the card is letter for letter what Copy copies.
struct DraftMessageCard: View {
    let draft: MarkdownDraftMessage
    @Environment(\.deskPalette) private var palette
    @Environment(\.legibilityWeight) private var legibilityWeight
    @Environment(\.markdownTableActions) private var actions
    @State private var holder = TextHolder()

    var body: some View {
        CopyableTextCard(title: draft.title, text: draft.text) {
            if !draft.text.isEmpty {
                RichTextView(
                    text: draft.text,
                    isLocal: actions.isLocal,
                    fontSize: Metrics.text,
                    foregroundColor: PlatformColor(palette.inkPrimary),
                    isDark: palette.isDark,
                    prebuilt: holder.styled(draft.text, palette: palette, isBoldText: legibilityWeight == .bold)
                )
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Keeps the styled text between body runs, so a selection in it lasts. Never outlives the view, so a
    /// private draft goes with it.
    @MainActor
    private final class TextHolder {
        private var key: FeedTextKey?
        private var styled: FeedFinishedText?

        func styled(_ text: String, palette: DeskPalette, isBoldText: Bool) -> FeedFinishedText {
            let key = FeedTextKey(text: text, fontSize: Double(Metrics.text), isDark: palette.isDark, isBoldText: isBoldText)
            if let styled, key == self.key { return styled }
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 2
            let next = FeedFinishedText(NSAttributedString(string: text, attributes: [
                .font: PlatformFont.systemFont(ofSize: Metrics.text),
                .foregroundColor: PlatformColor(palette.inkPrimary),
                .paragraphStyle: paragraph,
            ]))
            self.key = key
            styled = next
            return next
        }
    }
}

/// A quote in a message. One worth copying has a bar with a Copy button for its text without Markdown.
struct QuoteCard<Content: View>: View {
    /// Nil for a quote that is short, or holds a card with a Copy button of its own.
    let plainText: String?
    @ViewBuilder let content: () -> Content

    var body: some View {
        if let plainText {
            CopyableTextCard(title: "Quote", text: plainText, content: content)
        } else {
            content()
                .padding(.vertical, 8)
                .padding(.horizontal, 12)
                .modifier(CardSurface())
        }
    }
}

/// A title and a Copy button in a bar above some text, in the frame of a Markdown table.
private struct CopyableTextCard<Content: View>: View {
    let title: String
    /// What Copy copies.
    let text: String
    @ViewBuilder let content: () -> Content
    @Environment(\.deskPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.system(size: Metrics.title, weight: .semibold))
                    .foregroundStyle(palette.inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                CopyTextButton(text: text)
            }
            .padding(.leading, 12)
            .padding(.trailing, 6)
            .frame(height: Metrics.barHeight)
            .background(palette.surfaceMuted)
            Rectangle().fill(palette.hairlineStrong).frame(height: 1)
            content()
                .padding(.vertical, 10)
                .padding(.horizontal, 12)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(CardSurface())
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

/// The surface and the outline of a Markdown table.
private struct CardSurface: ViewModifier {
    @Environment(\.deskPalette) private var palette
    private static let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)

    func body(content: Content) -> some View {
        content
            .background(palette.canvas.opacity(0.5))
            .clipShape(Self.shape)
            .overlay(Self.shape.strokeBorder(palette.hairlineStrong, lineWidth: 1))
    }
}

/// Copies a text as it is and shows the "Copied" pill.
struct CopyTextButton: View {
    let text: String
    @Environment(\.deskPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.markdownTableActions) private var actions
    @State private var copyCount = 0
    @State private var isCopied = false
    @State private var anchor = ViewAnchor.Holder()

    var body: some View {
        Button(action: copy) {
            // Both labels take their space, so the button does not move when one replaces the other.
            ZStack {
                label("Copy", icon: "doc.on.doc").opacity(isCopied ? 0 : 1)
                label("Copied", icon: "checkmark").opacity(isCopied ? 1 : 0)
            }
            .foregroundStyle(isCopied ? palette.working : palette.inkSecondary)
            .padding(.horizontal, 9)
            .frame(height: Metrics.buttonHeight)
            .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(palette.hairline, lineWidth: 1))
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .fixedSize(horizontal: true, vertical: false)
        .background(ViewAnchor(holder: anchor))
        .disabled(text.isEmpty)
        .opacity(text.isEmpty ? 0.45 : 1)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isCopied)
        .accessibilityLabel(isCopied ? "Copied" : "Copy")
        .agendaMark("copy", press: copy)
        // Restarted by every copy, so the last one always gets its full time.
        .task(id: copyCount) {
            guard copyCount > 0 else { return }
            isCopied = true
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { isCopied = false }
        }
    }

    private func label(_ title: String, icon: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: Metrics.button - 1, weight: .semibold))
            Text(title).font(.system(size: Metrics.button, weight: .medium))
        }
    }

    private func copy() {
        #if os(macOS)
        DeskMacClipboard.copy(text, isLocal: actions.isLocal)
        MacCopiedPill.shared.show(from: anchor.view)
        #else
        DeskIOSClipboard.copy(text, isLocal: actions.isLocal)
        DeskHaptics.light()
        IOSCopiedPill.shared.show(from: anchor.view)
        #endif
        copyCount += 1
    }
}
