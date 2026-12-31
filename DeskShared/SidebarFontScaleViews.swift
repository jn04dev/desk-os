import DeskCore
import SwiftUI

// MARK: - Text size of the Spaces sidebar and the Agenda (JND-229)

private struct SidebarFontScaleKey: EnvironmentKey {
    static let defaultValue = SidebarFontScale.standard
}

extension EnvironmentValues {
    /// Set by each sidebar around its own content only. A sheet that opens from it keeps the standard size.
    var sidebarFontScale: SidebarFontScale {
        get { self[SidebarFontScaleKey.self] }
        set { self[SidebarFontScaleKey.self] = newValue }
    }
}

/// A line of a sidebar that larger text can make too wide for it: then `stacked` takes its place. At the
/// standard size it is always `line`, as it was before there was a choice.
struct SidebarLine<Line: View, Stacked: View>: View {
    @ViewBuilder let line: Line
    @ViewBuilder let stacked: Stacked
    @Environment(\.sidebarFontScale) private var scale

    var body: some View {
        if scale == .standard {
            line
        } else {
            ViewThatFits(in: .horizontal) {
                line
                stacked
            }
        }
    }
}

extension View {
    /// The lines of a Space's name. Larger text gives it a second one, but a single word has no place to break:
    /// that one gets a little smaller instead of being split in the middle.
    func sidebarNameLines(_ name: String, _ scale: SidebarFontScale) -> some View {
        let isOneWord = !name.contains(where: \.isWhitespace), isLarger = scale != .standard
        return lineLimit(isOneWord ? 1 : scale.lines(1))
            .minimumScaleFactor(isOneWord && isLarger ? 0.75 : 1)
            // Else a row that is short of height takes the second line away again.
            .fixedSize(horizontal: false, vertical: !isOneWord && isLarger)
    }
}

extension View {
    /// For the few words in a pill: larger ones never wrap inside it, the text beside them gives way.
    func sidebarPillText(_ scale: SidebarFontScale) -> some View {
        fixedSize(horizontal: scale != .standard, vertical: false)
    }
}

/// The two settings, in the Appearance section of both apps.
struct SidebarFontScalePickers: View {
    let store: DeskStore
    @Environment(\.deskPalette) private var palette

    var body: some View {
        picker(SidebarFontScaleCopy.spacesTitle, store.spacesSidebarFontScale, store.setSpacesSidebarFontScale)
        picker(SidebarFontScaleCopy.agendaTitle, store.agendaSidebarFontScale, store.setAgendaSidebarFontScale)
        Text(SidebarFontScaleCopy.note)
            .font(.system(size: SharedMetrics.caption + 1))
            .foregroundStyle(palette.inkSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func picker(
        _ title: String, _ scale: SidebarFontScale, _ set: @escaping @MainActor (SidebarFontScale) -> Void
    ) -> some View {
        Picker(title, selection: Binding(get: { scale }, set: { set($0) })) {
            ForEach(SidebarFontScale.allCases) { Text(SidebarFontScaleCopy.name(of: $0)).tag($0) }
        }
        .pickerStyle(.menu)
    }
}

enum SidebarFontScaleCopy {
    #if os(macOS)
    static let spacesTitle = "Spaces Sidebar Text Size"
    static let agendaTitle = "Agenda Sidebar Text Size"
    static let note = "Icons and row spacing change too. Drag a sidebar's inner edge to give larger text more room. Applies to this Mac only."
    #else
    static let spacesTitle = "Spaces List Text Size"
    static let agendaTitle = "Agenda Text Size"
    static let note = "Icons and row spacing change too. Applies to this iPhone only."
    #endif

    static func name(of scale: SidebarFontScale) -> String {
        switch scale {
        case .standard: "Default"
        case .medium: "Medium"
        case .large: "Large"
        case .extraLarge: "Extra Large"
        }
    }
}
