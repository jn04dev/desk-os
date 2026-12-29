import DeskCore
import SwiftUI

/// What changed in every version of Desk (JND-195). Opens from Settings and from the update window.
struct MacChangelogSheet: View {
    let installedVersion: String
    /// The update on offer, which this app's own changelog does not hold yet.
    var incoming: MacReleaseInfo?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.deskPalette) private var palette

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Full Changelog")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(palette.surface)
            .overlay(alignment: .bottom) {
                Rectangle().fill(palette.hairline).frame(height: 1)
            }

            ReleaseChangelogList(
                entries: ReleaseChangelogCatalog.entries(including: incoming),
                installedVersion: installedVersion
            )
        }
        .frame(width: 580, height: 660)
        .background(palette.canvas)
    }
}
