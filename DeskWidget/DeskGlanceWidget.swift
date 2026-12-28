import DeskCore
import SwiftUI
import WidgetKit

/// The Needs You widget of the iPhone, for the Home Screen and the Lock Screen (JND-146).
///
/// It only reads what the app wrote last (`DeskGlance`), which holds nothing of a private Space. It has no
/// connection of its own, so it says from when its count is.
@main
struct DeskWidgets: WidgetBundle {
    var body: some Widget {
        DeskGlanceWidget()
    }
}

struct DeskGlanceWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: DeskGlanceFile.widgetKind, provider: DeskGlanceProvider()) { entry in
            DeskGlanceView(entry: entry)
        }
        .configurationDisplayName("Needs You")
        .description("Shows how many things need you and the one waiting longest, updated only while Desk runs.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular])
    }
}

struct DeskGlanceEntry: TimelineEntry {
    let date: Date
    let glance: DeskGlance?

    var isStale: Bool {
        glance.map { date >= $0.updatedAt + DeskGlance.freshFor } ?? false
    }
}

struct DeskGlanceProvider: TimelineProvider {
    func placeholder(in context: Context) -> DeskGlanceEntry {
        DeskGlanceEntry(date: .now, glance: DeskGlance(needsYou: 0, top: nil, updatedAt: .now))
    }

    func getSnapshot(in context: Context, completion: @escaping (DeskGlanceEntry) -> Void) {
        completion(DeskGlanceEntry(date: .now, glance: DeskGlanceFile()?.read()))
    }

    /// Now, and once more when the count gets old. The app asks for a new timeline when there is news.
    func getTimeline(in context: Context, completion: @escaping (Timeline<DeskGlanceEntry>) -> Void) {
        let now = DeskGlanceEntry(date: .now, glance: DeskGlanceFile()?.read())
        var entries = [now]
        if let glance = now.glance, !now.isStale {
            entries.append(DeskGlanceEntry(date: glance.updatedAt + DeskGlance.freshFor, glance: glance))
        }
        completion(Timeline(entries: entries, policy: .never))
    }
}

struct DeskGlanceView: View {
    let entry: DeskGlanceEntry
    @Environment(\.widgetFamily) private var family

    private static let amber = Color(red: 0.96, green: 0.65, blue: 0.14)

    var body: some View {
        content
            .containerBackground(for: .widget) { Color(.systemBackground) }
    }

    @ViewBuilder
    private var content: some View {
        if let glance = entry.glance {
            if family == .accessoryCircular {
                ZStack {
                    AccessoryWidgetBackground()
                    count(glance).font(.system(size: 26, weight: .bold, design: .rounded))
                }
            } else {
                details(glance)
            }
        } else if family == .accessoryCircular {
            Image(systemName: "questionmark")
                .accessibilityLabel("No data yet. Open Desk on this iPhone.")
        } else {
            Text("No data yet. Open Desk on this iPhone.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func count(_ glance: DeskGlance) -> some View {
        Text("\(glance.needsYou)")
            .monospacedDigit()
            .opacity(entry.isStale ? 0.5 : 1)
            .accessibilityLabel("Needs you: \(glance.needsYou)")
    }

    private func details(_ glance: DeskGlance) -> some View {
        let isLockScreen = family == .accessoryRectangular
        return VStack(alignment: .leading, spacing: isLockScreen ? 1 : 5) {
            HStack(alignment: .firstTextBaseline) {
                Text("Needs You")
                    .font(isLockScreen ? .caption2.weight(.semibold) : .caption.weight(.semibold))
                Spacer()
                count(glance)
                    .font(.system(size: isLockScreen ? 15 : 28, weight: .bold, design: .rounded))
                    .foregroundStyle(glance.needsYou > 0 ? Self.amber : .secondary)
            }
            if let top = glance.top {
                Text(top.space)
                    .font(isLockScreen ? .caption2 : .subheadline.weight(.semibold))
                    .lineLimit(1)
                    // Hidden on a locked phone that is set to hide such content.
                    .privacySensitive()
                Text(top.detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(isLockScreen ? 1 : 3)
                    .privacySensitive()
            } else {
                Text("Nothing waiting")
                    .font(isLockScreen ? .caption2 : .subheadline)
                    .foregroundStyle(.secondary)
            }
            if !isLockScreen {
                Spacer(minLength: 0)
                HStack(spacing: 4) {
                    Text(glance.updatedAt, style: .time)
                    if entry.isStale { Text("May be out of date") }
                }
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
            } else if entry.isStale {
                Text("May be out of date")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
    }
}
