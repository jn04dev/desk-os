import DeskCore
import SwiftUI

/// The device switcher under the header of an HTML preview (JND-219): one click for each device, a button that
/// turns the device, and the size the page sees. A pane too narrow for the strip gets a menu.
struct MacPreviewDeviceBar: View {
    @Binding var viewport: PreviewViewport
    let zoomLabel: String?

    @Environment(\.deskPalette) private var palette

    private var device: Binding<ViewportDevice> {
        Binding(get: { viewport.device }, set: { viewport.select($0) })
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row {
                Picker("Device", selection: device) {
                    ForEach(ViewportDevice.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .help("Show the page at the size of a device")
            }
            row {
                Picker("Device", selection: device) {
                    ForEach(ViewportDevice.allCases) { Text($0.name).tag($0) }
                }
                .pickerStyle(.menu)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(palette.surface)
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.hairline).frame(height: 1)
        }
    }

    private func row(@ViewBuilder picker: () -> some View) -> some View {
        HStack(spacing: 7) {
            picker()
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()

            if viewport.canRotate {
                Button {
                    viewport.rotate()
                } label: {
                    Image(systemName: "rotate.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.inkSecondary)
                        .frame(width: 25, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(MacScalePressButtonStyle())
                .help(viewport.isLandscape ? "Turn to portrait" : "Turn to landscape")
                .accessibilityLabel(viewport.isLandscape ? "Turn to portrait" : "Turn to landscape")
            }

            Spacer(minLength: 6)

            if let size = viewport.sizeLabel {
                HStack(spacing: 8) {
                    Text(size)
                        .foregroundStyle(palette.inkSecondary)
                    if let zoomLabel {
                        Text(zoomLabel)
                            .foregroundStyle(palette.inkTertiary)
                    }
                }
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .lineLimit(1)
                .fixedSize()
                .accessibilityElement(children: .combine)
            }
        }
        // One height for every device, with or without the turn button.
        .frame(height: 22)
    }
}
