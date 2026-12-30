import DeskCore
import SwiftUI

/// The button above a terminal that fits it to this view, and shows whether it does (JND-216). Both apps show it.
/// Nothing shows while the server has said nothing about the size: an older one never does.
struct TerminalSizeButton: View {
    let model: TerminalSizeModel
    @Environment(\.deskPalette) private var palette

    var body: some View {
        if model.status != .unknown {
            Button {
                model.toggle()
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: Self.symbolSize))
                    .foregroundStyle(isOn ? palette.accent : palette.inkTertiary)
                    .frame(width: 24, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(TerminalSizeCopy.button(model.status))
            .accessibilityLabel(TerminalSizeCopy.button(model.status))
            .accessibilityAddTraits(isOn ? .isSelected : [])
        }
    }

    private var isOn: Bool { model.status == .controlling }

    #if os(macOS)
    private static let symbolSize: CGFloat = 11
    #else
    private static let symbolSize: CGFloat = 12
    #endif
}

/// Says under that bar why the terminal does not fit this view, and offers what can be done about it.
struct TerminalSizeNotice: View {
    let model: TerminalSizeModel
    @Environment(\.deskPalette) private var palette

    var body: some View {
        if let notice = TerminalSizeCopy.notice(model.status) {
            HStack(spacing: 10) {
                Text(notice)
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if model.status != .notAllowed {
                    Button(TerminalSizeCopy.takeOver) { model.takeOver() }
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(palette.accent)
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
}
