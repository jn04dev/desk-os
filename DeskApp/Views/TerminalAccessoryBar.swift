import DeskCore
import SwiftUI
import UIKit

/// The keys under the terminal of the iPhone, with Paste first, so that it is always one tap away (JND-218).
struct TerminalAccessoryBar: View {
    let input: TerminalInputModel
    /// A shell and an agent need other keys.
    let isPlainShell: Bool
    var pasteboard: UIPasteboard = .general
    @Environment(\.deskPalette) private var palette

    /// Also while locked: pressing a key then asks for Face ID.
    private var canType: Bool {
        switch input.access {
        case .open, .locked, .unlocking: true
        case .readOnly, .needsPairing: false
        }
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Button {
                    DeskHaptics.light()
                    input.paste(pasteboard.string)
                } label: {
                    Label(PlainTerminalCopy.paste, systemImage: "doc.on.clipboard")
                        .labelStyle(.titleAndIcon)
                        .modifier(KeyCap(isEmphasized: false))
                }
                .buttonStyle(ScalePressButtonStyle())
                .accessibilityLabel(PlainTerminalCopy.pasteSpoken)

                ForEach(isPlainShell ? TerminalKeyCatalog.shellAccessoryItems : TerminalKeyCatalog.accessoryItems) { item in
                    Button {
                        DeskHaptics.light()
                        input.press(item.key)
                    } label: {
                        Text(item.label).modifier(KeyCap(isEmphasized: item.isEmphasized))
                    }
                    .buttonStyle(ScalePressButtonStyle())
                    .accessibilityLabel(item.accessibilityLabel)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
        }
        .disabled(!canType)
        .opacity(canType ? 1 : 0.45)
        .background(palette.surface)
        .overlay(alignment: .top) {
            Rectangle().fill(palette.hairline).frame(height: 1)
        }
    }
}

private struct KeyCap: ViewModifier {
    let isEmphasized: Bool
    @Environment(\.deskPalette) private var palette

    func body(content: Content) -> some View {
        content
            .font(.system(size: 12, weight: .semibold, design: .monospaced))
            .foregroundStyle(isEmphasized ? .black : palette.inkPrimary)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                isEmphasized ? palette.accent : palette.surfaceElevated,
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isEmphasized ? Color.clear : palette.hairlineStrong, lineWidth: 1)
            )
    }
}
