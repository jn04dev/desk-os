import DeskCore
import SwiftUI

/// Everything Desk says between the bar of a terminal and the terminal itself: why the person cannot type, and why it
/// does not fit (JND-216, JND-218). Both apps show it. It reads the Space by itself, so the terminal is not redrawn.
struct TerminalNotices: View {
    let input: TerminalInputModel
    let size: TerminalSizeModel

    var body: some View {
        if let notice = input.notice { TerminalInputNoticeBar(notice: notice, unlock: input.unlock) }
        // Whoever may not type may not set the size either, and one reason is enough.
        if input.access == .open { TerminalSizeNotice(model: size) }
    }
}

private struct TerminalInputNoticeBar: View {
    let notice: TerminalInputNotice
    let unlock: () -> Void
    @Environment(\.deskPalette) private var palette

    var body: some View {
        HStack(spacing: 10) {
            if notice.isBusy { ProgressView().controlSize(.small) }
            Text(notice.text)
                .font(.system(size: 11.5))
                .foregroundStyle(palette.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if notice.offersUnlock {
                Button(action: unlock) {
                    Text(RemoteShellCopy.unlock)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(palette.accent, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .fixedSize()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(palette.surface)
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.hairline).frame(height: 1)
        }
    }
}
