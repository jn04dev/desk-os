import DeskCore
import SwiftUI

// What changed in a release, for the Mac update window and the Full Changelog in Settings on both apps (JND-195).

private enum ChangelogMetrics {
    #if os(macOS)
    static let item: CGFloat = 13
    static let area: CGFloat = 13
    static let heading: CGFloat = 15
    static let version: CGFloat = 18
    static let caption: CGFloat = 11
    #else
    static let item: CGFloat = 15
    static let area: CGFloat = 15
    static let heading: CGFloat = 17
    static let version: CGFloat = 21
    static let caption: CGFloat = 12.5
    #endif
}

/// The categories of one release with a hairline between two of them. The bullets of a category stand under the
/// name of their area when they have one.
struct ReleaseChangelogSectionsView: View {
    let sections: [ReleaseChangelogSection]
    @Environment(\.deskPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ForEach(Array(sections.enumerated()), id: \.offset) { index, section in
                if index > 0 {
                    Rectangle().fill(palette.hairline).frame(height: 1)
                }
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 7) {
                        Image(systemName: Self.symbol(for: section.category))
                            .foregroundStyle(tint(for: section.category))
                            .accessibilityHidden(true)
                        Text(verbatim: section.title)
                            .foregroundStyle(palette.inkPrimary)
                    }
                    .font(.system(size: ChangelogMetrics.heading, weight: .semibold))
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isHeader)

                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(Array(section.groups.enumerated()), id: \.offset) { _, group in
                            groupView(group)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // Verbatim texts: notes come from outside the app, so nothing in them becomes a link.
    private func groupView(_ group: ReleaseChangelogSection.Group) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            if let area = group.area {
                Text(verbatim: area)
                    .font(.system(size: ChangelogMetrics.area, weight: .semibold))
                    .foregroundStyle(palette.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }
            ForEach(Array(group.items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: "•")
                        .foregroundStyle(palette.inkTertiary)
                        .accessibilityHidden(true)
                    Text(verbatim: item)
                        .foregroundStyle(palette.inkPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .font(.system(size: ChangelogMetrics.item))
            }
        }
    }

    static func symbol(for category: ReleaseChangelogSection.Category) -> String {
        switch category {
        case .newFeatures: "sparkles"
        case .bugFixes: "wrench.and.screwdriver"
        case .improvements: "arrow.up.circle"
        case .other: "list.bullet"
        }
    }

    private func tint(for category: ReleaseChangelogSection.Category) -> Color {
        switch category {
        case .newFeatures: palette.accent
        case .bugFixes: palette.working
        case .improvements: palette.voiceActive
        case .other: palette.inkSecondary
        }
    }
}

/// The notes of an update in a panel as tall as they are, from `minHeight` to `maxHeight`. Longer notes scroll, and
/// so do shorter ones in a window without room for the whole panel.
struct ReleaseNotesPanel: View {
    let notes: String
    var minHeight: CGFloat = 340
    var maxHeight: CGFloat = 520
    @Environment(\.deskPalette) private var palette

    var body: some View {
        let sections = ReleaseChangelogParser.sections(from: notes)
        NotesHeight(range: minHeight...maxHeight) {
            ScrollView {
                Group {
                    if sections.isEmpty {
                        Text("This update came without release notes.")
                            .font(.system(size: ChangelogMetrics.item))
                            .foregroundStyle(palette.inkSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        ReleaseChangelogSectionsView(sections: sections)
                    }
                }
                .padding(18)
            }
        }
        .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: 1)
        )
    }
}

/// Gives a scroll view the height of its content within `range`, and less when the window has less room. A frame with
/// a `minHeight` would push the buttons below it out of a short window instead.
private struct NotesHeight: Layout {
    let range: ClosedRange<CGFloat>

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let content = subviews[0].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        let wanted = min(max(content.height, range.lowerBound), range.upperBound)
        return CGSize(width: proposal.width ?? content.width, height: min(wanted, proposal.height ?? wanted))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// Every version, newest first, with a mark on the installed one.
struct ReleaseChangelogList: View {
    var entries = ReleaseChangelogCatalog.entries
    let installedVersion: String
    @Environment(\.deskPalette) private var palette

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(entries) { entry in
                    VStack(alignment: .leading, spacing: 16) {
                        header(entry)
                        ReleaseChangelogSectionsView(sections: entry.sections)
                    }
                    .padding(16)
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(palette.hairline, lineWidth: 1)
                    )
                }
            }
            .padding(16)
        }
        .background(palette.canvas)
    }

    private func header(_ entry: ReleaseChangelogEntry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: "Desk \(entry.version)")
                .font(.system(size: ChangelogMetrics.version, weight: .semibold))
                .foregroundStyle(palette.inkPrimary)
            if ReleaseChangelogCatalog.isSame(entry.version, installedVersion) {
                Text("Installed")
                    .font(.system(size: ChangelogMetrics.caption, weight: .semibold))
                    .foregroundStyle(palette.working)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(palette.working.opacity(0.14), in: Capsule())
            }
            Spacer(minLength: 8)
            if let date = entry.date {
                Text(verbatim: date)
                    .font(.system(size: ChangelogMetrics.caption, design: .monospaced))
                    .foregroundStyle(palette.inkTertiary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}
