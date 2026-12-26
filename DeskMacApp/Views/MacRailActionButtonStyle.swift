import SwiftUI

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
