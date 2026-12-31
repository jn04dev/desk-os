import DeskCore
import SwiftUI

/// A permission request as the Agenda rail row shows it, three lines at most, with the row's buttons
/// under it (JND-194). `needsReview` is false only once the layout shows that every line is on screen,
/// so Allow never stands beside words the user cannot see.
struct MacPermissionPreview<Footer: View>: View {
    let prompt: PermissionPrompt
    @ViewBuilder let footer: (_ needsReview: Bool) -> Footer
    @Environment(\.sidebarFontScale) private var scale

    var body: some View {
        // New words under the same prompt, or the same words at another size, start unproven again.
        MacMeasuredPermissionPreview(prompt: prompt, footer: footer)
            .id(prompt.promptText)
            .id(scale)
    }
}

private struct MacMeasuredPermissionPreview<Footer: View>: View {
    let prompt: PermissionPrompt
    let footer: (Bool) -> Footer
    @Environment(\.deskPalette) private var palette
    @Environment(\.sidebarFontScale) private var scale
    /// The size of the three-line text, and the height of all of it at the same width. Both are zero
    /// until the first layout, which counts as cut off.
    @State private var shown = CGSize.zero
    @State private var fullHeight: CGFloat = 0

    private var fontSize: CGFloat { scale.size(PermissionPreviewBudget.standardFontSize) }

    private var needsReview: Bool {
        PermissionPreviewBudget.exceeds(prompt.promptText, width: shown.width, fontSize: fontSize)
            || fullHeight <= 0
            || fullHeight > shown.height + 0.5
    }

    var body: some View {
        VStack(alignment: .leading, spacing: scale.spacing(5)) {
            PermissionRequestText(prompt: prompt)
                .lineLimit(PermissionPreviewBudget.lineLimit)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { shown = $0 }
                // An unseen copy at full length, laid out in the same width.
                .background(alignment: .topLeading) {
                    PermissionRequestText(prompt: prompt)
                        // A limit set higher up would clip this copy too, and the cut would not show.
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                        .hidden()
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                }
                .font(.system(size: fontSize, weight: .medium))
                .foregroundStyle(palette.inkPrimary)
            footer(needsReview)
        }
    }
}

/// Allow, Deny and Open under a permission request. Review stands in for Allow when the row cannot show
/// the whole request; it opens the details, where the request is read before it is answered.
struct MacPermissionAnswerButtons: View {
    let needsReview: Bool
    let isBusy: Bool
    let onAllow: () -> Void
    let onReview: () -> Void
    let onDeny: () -> Void
    let onOpen: () -> Void
    @Environment(\.deskPalette) private var palette
    @Environment(\.sidebarFontScale) private var scale

    var body: some View {
        SidebarLine {
            HStack(spacing: scale.spacing(8)) {
                answer
                deny
                Spacer(minLength: 4)
                open
            }
        } stacked: {
            VStack(alignment: .leading, spacing: scale.spacing(6)) {
                answer
                HStack(spacing: scale.spacing(8)) {
                    deny
                    Spacer(minLength: 4)
                    open
                }
            }
        }
    }

    @ViewBuilder
    private var answer: some View {
        if needsReview {
            MacRailActionButton(
                title: "Review", tint: palette.accent, prominent: true,
                help: "Review full permission request", action: onReview
            )
            .accessibilityLabel("Review full permission request")
        } else {
            MacRailActionButton(title: "Allow", tint: palette.working, prominent: true, action: onAllow)
                .disabled(isBusy)
        }
    }

    private var deny: some View {
        MacRailActionButton(title: "Deny", tint: palette.blocked, action: onDeny)
            .disabled(isBusy)
    }

    private var open: some View {
        MacRailActionButton(title: "Open", tint: palette.inkSecondary, action: onOpen)
    }
}
