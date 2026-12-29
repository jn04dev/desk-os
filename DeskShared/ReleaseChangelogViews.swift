import DeskCore
import SwiftUI

// What changed in a release, for the Mac update window and the Full Changelog in Settings on both apps (JND-195).

private enum ChangelogMetrics {
    #if os(macOS)
    static let item: CGFloat = 12.5
    static let heading: CGFloat = 12
    static let version: CGFloat = 15
    static let caption: CGFloat = 11
    #else
    static let item: CGFloat = 15
    static let heading: CGFloat = 14
    static let version: CGFloat = 18
    static let caption: CGFloat = 12.5
    #endif
}

/// The categories of one release, each with its bullets and a hairline between two categories.
struct ReleaseChangelogSectionsView: View {
    let sections: [ReleaseChangelogSection]
    @Environment(\.deskPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            ForEach(Array(sections.enumerated()), id: \.offset) { index, section in
                if index > 0 {
                    Rectangle().fill(palette.hairline).frame(height: 1)
                }
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        Image(systemName: Self.symbol(for: section.category))
                            .foregroundStyle(tint(for: section.category))
                            .accessibilityHidden(true)
                        Text(verbatim: section.title)
                            .foregroundStyle(palette.inkPrimary)
                    }
                    .font(.system(size: ChangelogMetrics.heading, weight: .semibold))
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isHeader)

                    ForEach(Array(section.items.enumerated()), id: \.offset) { _, item in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(verbatim: "•")
                                .foregroundStyle(palette.inkTertiary)
                                .accessibilityHidden(true)
                            // Verbatim: notes come from outside the app, so nothing in them becomes a link.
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
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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

/// The notes of an update in a panel as tall as they are, up to `maxHeight`. Longer notes scroll.
struct ReleaseNotesPanel: View {
    let notes: String
    var maxHeight: CGFloat = 340
    @Environment(\.deskPalette) private var palette

    var body: some View {
        let sections = ReleaseChangelogParser.sections(from: notes)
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
            .padding(14)
        }
        .frame(maxHeight: maxHeight)
        .fixedSize(horizontal: false, vertical: true)
        .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: 1)
        )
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
                    VStack(alignment: .leading, spacing: 12) {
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
