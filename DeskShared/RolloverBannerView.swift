import DeskCore
import SwiftUI

/// The banner above the Feed that offers a fresh session (JND-213). Both apps show it.
struct RolloverBannerView: View {
    let content: RolloverBannerContent
    let isDisabled: Bool
    /// Line limit of the title and of the subtitle beside the button. Tests pass nil to measure the uncut text.
    var maxLines: Int? = 2
    let action: () -> Void
    @Environment(\.deskPalette) private var palette

    var actionTitle: String {
        guard content.restoresLiveVoice else { return "Roll Over" }
        #if os(macOS)
        return "Refresh Session"
        #else
        return "Refresh"
        #endif
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                icon
                text(maxLines: maxLines)
                    .frame(minWidth: Self.textWidth, idealWidth: Self.textWidth, maxWidth: .infinity, alignment: .leading)
                button
            }
            // Too narrow for both, as beside a file preview: the button goes below and the text wraps freely.
            HStack(alignment: .top, spacing: 10) {
                icon
                VStack(alignment: .leading, spacing: 6) {
                    text(maxLines: nil)
                    button
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, Self.horizontalPadding)
        .padding(.vertical, 8)
        .background(palette.accent.opacity(0.11))
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.accent.opacity(0.28)).frame(height: 1)
        }
    }

    private var icon: some View {
        Image(systemName: "arrow.triangle.2.circlepath")
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(palette.accent)
    }

    private func text(maxLines: Int?) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(content.title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(palette.inkPrimary)
                .lineLimit(maxLines)
                .fixedSize(horizontal: false, vertical: true)
            Text(content.subtitle)
                .font(.system(size: 11))
                .foregroundStyle(palette.inkSecondary)
                .lineLimit(maxLines)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var button: some View {
        Button(action: action) {
            Text(actionTitle)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.black)
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(palette.accent, in: Capsule())
        }
        #if os(macOS)
        .buttonStyle(MacScalePressButtonStyle())
        #else
        .buttonStyle(ScalePressButtonStyle())
        #endif
        .fixedSize()
        .disabled(isDisabled)
    }

    /// The least room the text may have beside the button: enough for the stale-CLI copy in two lines.
    private static let textWidth: CGFloat = 220

    #if os(macOS)
    private static let horizontalPadding: CGFloat = 16
    #else
    private static let horizontalPadding: CGFloat = 14
    #endif
}
