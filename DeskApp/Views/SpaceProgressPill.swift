import DeskCore
import SwiftUI

/// The small "Working..." / "Done" pill under the Space title. A view of its own, so a change of the pill does
/// not run `MainWorkspaceView.body`.
struct SpaceProgressPill: View {
    let store: DeskStore
    @Environment(\.deskPalette) private var palette

    var body: some View {
        if let progress = store.progress.pill {
            Button {
                DeskHaptics.light()
                open(progress)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: progress.phase == .done ? "checkmark.circle.fill" : "circle.dotted")
                        .font(.system(size: 9, weight: .bold))
                    Text(progress.title)
                        .font(.system(size: 10.5, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .foregroundStyle(palette.working)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(palette.working.opacity(0.13), in: Capsule())
                .contentShape(Rectangle().inset(by: -5))
            }
            .buttonStyle(ScalePressButtonStyle())
            .accessibilityLabel(progress.title)
            .accessibilityHint(progress.isElsewhere ? "Opens \(progress.label)" : "Shows the latest message")
        }
    }

    private func open(_ progress: SpaceProgress) {
        if progress.isElsewhere {
            store.selectSpace(byKey: progress.spaceKey, tab: .feed)
        } else {
            store.selectedTab = .feed
            store.progress.requestJumpToLatest()
        }
    }
}
