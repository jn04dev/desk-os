import DeskCore
import SwiftUI

// MARK: - The sections of the Agenda (JND-215)
//
// The Mac rail and the iPhone sheet have the same three: Needs You, Today, Live Work. Each one reads its own
// stored slice of `store.chrome`, so a change in one never re-runs another.

/// Sizes of the Agenda, on top of `SharedMetrics`.
enum AgendaMetrics {
    #if os(macOS)
    static let title: CGFloat = 11
    static let header: CGFloat = 9.5
    static let check: CGFloat = 12
    static let target: CGFloat = 22
    static let padding: CGFloat = 8
    static let corner: CGFloat = 8
    static let cardOpacity = 0.42
    #else
    static let title: CGFloat = 14
    static let header: CGFloat = 11
    static let check: CGFloat = 17
    static let target: CGFloat = 34
    static let padding: CGFloat = 12
    static let corner: CGFloat = 12
    static let cardOpacity = 1.0
    #endif

    /// Puts the first line of a title level with the checkbox beside it.
    static func titleTop(_ scale: SidebarFontScale) -> CGFloat { (scale.size(target) - scale.size(title) * 1.25) / 2 }
}

/// One section: a header that folds it, and what it holds.
struct AgendaSectionCard<Content: View>: View {
    let title: String
    let countText: String
    let tint: Color
    @Binding var isExpanded: Bool
    @ViewBuilder let content: Content
    @Environment(\.deskPalette) private var palette
    @Environment(\.sidebarFontScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { isExpanded.toggle() } label: {
                HStack(spacing: scale.spacing(6)) {
                    AgendaChevron(isExpanded: isExpanded)
                    Circle().fill(tint).frame(width: scale.size(6), height: scale.size(6))
                    Text(title)
                        .foregroundStyle(palette.inkSecondary)
                    Text(countText)
                        .monospacedDigit()
                        .foregroundStyle(tint)
                    Spacer(minLength: 0)
                }
                .font(.system(size: scale.size(AgendaMetrics.header), weight: .bold, design: .monospaced))
                .lineLimit(1)
                .padding(.horizontal, scale.spacing(AgendaMetrics.padding))
                .frame(minHeight: scale.size(AgendaMetrics.target + 4))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title.capitalized), \(countText)")
            .accessibilityHint(isExpanded ? "Hides the section" : "Shows the section")
            .agendaMark("header:\(title)")
            if isExpanded { content }
        }
        // With a minimum, so that a wrapped line that measures a point too much never makes the section wider.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .background(
            palette.surfaceElevated.opacity(AgendaMetrics.cardOpacity),
            in: RoundedRectangle(cornerRadius: AgendaMetrics.corner, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AgendaMetrics.corner, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: 1)
        )
        .agendaMark("section:\(title)")
    }
}

struct AgendaChevron: View {
    let isExpanded: Bool
    @Environment(\.deskPalette) private var palette
    @Environment(\.sidebarFontScale) private var scale

    var body: some View {
        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
            .font(.system(size: scale.size(AgendaMetrics.header - 1.5), weight: .bold))
            .foregroundStyle(palette.inkTertiary)
            .frame(width: scale.size(AgendaMetrics.header))
    }
}

/// What waits for the person: permission requests, approvals and decisions, never a task. The count is the
/// number the header badge shows. With nothing waiting it is one quiet line.
struct AgendaNeedsYouSection<Rows: View>: View {
    let store: DeskStore
    @Binding var isExpanded: Bool
    @ViewBuilder let rows: Rows
    @Environment(\.deskPalette) private var palette

    var body: some View {
        let count = store.chrome.queue.needsYouCount
        AgendaSectionCard(
            title: "NEEDS YOU",
            countText: "\(count)",
            tint: count > 0 ? palette.blocked : palette.inkTertiary,
            isExpanded: $isExpanded
        ) {
            rows
            // An approval that has run is not waiting any more, but its result still stands here.
            if count == 0, store.chrome.approvals.items.isEmpty {
                AgendaQuietLine(text: "Nothing waits for you")
            }
        }
    }
}

struct AgendaQuietLine: View {
    let text: String
    @Environment(\.deskPalette) private var palette
    @Environment(\.sidebarFontScale) private var scale

    var body: some View {
        Text(text)
            .font(.system(size: scale.size(SharedMetrics.body - 1)))
            .foregroundStyle(palette.inkTertiary)
            .padding(.horizontal, scale.spacing(AgendaMetrics.padding))
            .padding(.bottom, scale.spacing(AgendaMetrics.padding))
    }
}

// MARK: - Where things are

/// Tells a layout test where the marked parts of the real Agenda or Spaces sidebar stand, and lets it press the buttons among
/// them where it can send no clicks (the iOS harness). The apps never set it.
struct AgendaMarkReporter {
    /// `view` tells apart two views with one name, as when a row moves to another section: the new one can
    /// report its place before the old one reports, with a nil frame, that it is gone.
    let report: @MainActor (_ name: String, _ view: UUID, _ frame: CGRect?) -> Void
    /// What the button does as it is drawn now.
    let reportPress: @MainActor (_ name: String, _ press: @escaping @MainActor () -> Void) -> Void
}

private struct AgendaMarkReporterKey: EnvironmentKey {
    static let defaultValue: AgendaMarkReporter? = nil
}

extension EnvironmentValues {
    var agendaMarkReporter: AgendaMarkReporter? {
        get { self[AgendaMarkReporterKey.self] }
        set { self[AgendaMarkReporterKey.self] = newValue }
    }
}

private struct AgendaMark: ViewModifier {
    let name: String
    let press: (@MainActor () -> Void)?
    @Environment(\.agendaMarkReporter) private var reporter

    func body(content: Content) -> some View {
        if let reporter {
            let _ = press.map { reporter.reportPress(name, $0) }
            content.modifier(ReportedAgendaMark(name: name, reporter: reporter))
        } else {
            content
        }
    }
}

private struct ReportedAgendaMark: ViewModifier {
    let name: String
    let reporter: AgendaMarkReporter
    @State private var view = UUID()

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { reporter.report(name, view, $0) }
            .onDisappear { reporter.report(name, view, nil) }
    }
}

extension View {
    /// `press` is the action of a marked button.
    func agendaMark(_ name: String, press: (@MainActor () -> Void)? = nil) -> some View { modifier(AgendaMark(name: name, press: press)) }
}
