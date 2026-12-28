import AppKit
import DeskCore
import SwiftUI

/// A finished message or Markdown document (JND-161).
///
/// Without a table it is one native text view, so a selection can run through all of it. With one it is
/// a stack: a native text view for each stretch between tables, and `MacMarkdownTableView` for each table.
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
                case .quote(let inner):
                    AnyView(stack(inner))
                        .padding(.vertical, 6)
                        .padding(.leading, 12)
                        .padding(.trailing, 10)
                        .background(palette.surfaceElevated.opacity(0.45), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                .fill(palette.accent.opacity(0.75))
                                .frame(width: 3)
                        }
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

    /// Keeps the split between body runs, so a message is only searched for tables when its text changes.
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

/// Text on a card. With a table in it, it is shown as a finished message is; without one, `plain` is shown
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
