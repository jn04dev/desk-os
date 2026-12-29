import SwiftUI

/// One action in the agenda rail: a one-line title that is also its tooltip, unless `help` says more.
struct MacRailActionButton: View {
    let title: String
    let tint: Color
    var prominent = false
    var help: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .buttonStyle(MacRailActionButtonStyle(tint: tint, prominent: prominent))
        .help(help ?? title)
    }
}

/// Approve, Deny and Open under a decision. Approve names the answer it sends; where that does not fit beside
/// the others, it gets a line of its own instead of being cut short.
struct MacDecisionAnswerButtons: View {
    let approveTitle: String
    let canApprove: Bool
    let canDeny: Bool
    let onApprove: () -> Void
    let onDeny: () -> Void
    let onOpen: () -> Void
    @Environment(\.deskPalette) private var palette

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                approve
                others
            }
            VStack(alignment: .leading, spacing: 6) {
                approve
                HStack(spacing: 8) { others }
            }
        }
    }

    private var approve: some View {
        MacRailActionButton(title: approveTitle, tint: palette.accent, prominent: true, action: onApprove)
            .disabled(!canApprove)
    }

    @ViewBuilder
    private var others: some View {
        MacRailActionButton(title: "Deny", tint: palette.blocked, action: onDeny)
            .disabled(!canDeny)
        Spacer(minLength: 4)
        MacRailActionButton(title: "Open", tint: palette.inkSecondary, action: onOpen)
    }
}

/// Comfortable hit target (24 pt tall, padded) for rail actions; dims when disabled.
struct MacRailActionButtonStyle: ButtonStyle {
    let tint: Color
    let prominent: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(prominent ? Color.black.opacity(0.86) : tint)
            .padding(.horizontal, 10)
            .frame(minWidth: 44, minHeight: 24)
            .background(
                tint.opacity(prominent ? 0.92 : 0.13),
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(tint.opacity(prominent ? 0 : 0.38), lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .opacity(isEnabled ? (configuration.isPressed ? 0.78 : 1) : 0.38)
    }
}
