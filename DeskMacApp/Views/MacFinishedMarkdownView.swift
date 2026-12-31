import AppKit
import DeskCore
import SwiftUI

/// A finished message or Markdown document (JND-161).
///
/// Without a card (a table, a draft message or a quote worth copying) it is one native text view, so a
/// selection can run through all of it. With one it is a stack: a native text view for each stretch between
/// cards, and `MacMarkdownTableView`, `DraftMessageCard` or `QuoteCard` for each card.
struct MacFinishedMarkdownView: View {
    let text: String
    let isLocal: Bool
    var onReferenceCodeTapped: ((String) -> Void)? = nil
    @Environment(\.deskPalette) private var palette
    @State private var holder = SegmentsHolder()

    var body: some View {
        if let segments = holder.segments(of: text) {
            stack(segments)
                .environment(\.markdownTableActions, MarkdownTableActions(
                    isLocal: isLocal,
                    onReferenceCodeTapped: onReferenceCodeTapped
                ))
        } else {
            nativeText(text)
        }
    }

    private func stack(_ segments: [MarkdownFeedSegment]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(segments.indices, id: \.self) { index in
                switch segments[index] {
                case .text(let source):
                    nativeText(source)
                case .table(let table):
                    MacMarkdownTableView(table: table)
                case .draft(let draft):
                    DraftMessageCard(draft: draft)
                case .quote(let inner, let plainText):
                    QuoteCard(plainText: plainText) { AnyView(stack(inner)) }
                }
            }
        }
    }

    private func nativeText(_ source: String) -> some View {
        MacSelectableRichTextView(
            text: source,
            isLocal: isLocal,
            fontSize: 13.5,
            foregroundColor: NSColor(palette.inkPrimary),
            isDark: palette.isDark,
            linkColor: NSColor(palette.accent),
            onReferenceCodeTapped: onReferenceCodeTapped
        )
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Keeps the split between body runs, so a message is only searched for cards when its text changes.
    @MainActor
    private final class SegmentsHolder {
        private var text: String?
        private var segments: [MarkdownFeedSegment]?

        func segments(of text: String) -> [MarkdownFeedSegment]? {
            if text != self.text {
                self.text = text
                segments = MarkdownFeedSegment.segments(of: text)
            }
            return segments
        }
    }
}

/// Text on an Agenda or roadmap card. With a table, a draft or a long quote in it, it is shown as a finished
/// message is; without one, `plain` is shown
/// as it always was.
struct MacTableAwareText<Plain: View>: View {
    let text: String
    let isLocal: Bool
    @ViewBuilder let plain: () -> Plain

    var body: some View {
        if MarkdownFeedSegment.segments(of: text) == nil {
            plain()
        } else {
            MacFinishedMarkdownView(text: text, isLocal: isLocal)
        }
    }
}
