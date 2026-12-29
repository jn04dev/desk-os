import Foundation

public enum HelpWizardPlatform: CaseIterable, Sendable {
    case mac
    /// iPhone and iPad.
    case phone
}

/// One page of the Help Tour (JND-201).
public struct HelpWizardStep: Identifiable, Hashable, Sendable {
    public enum ID: String, CaseIterable, Sendable {
        case spaces, feed, agenda, stats, roadmap, files, settings
    }

    public struct Tip: Hashable, Sendable {
        public let lead: String
        public let text: String

        public init(lead: String, text: String) {
            self.lead = lead
            self.text = text
        }
    }

    public let id: ID
    public let title: String
    public let summary: String
    public let tips: [Tip]

    public init(id: ID, title: String, summary: String, tips: [Tip]) {
        self.id = id
        self.title = title
        self.summary = summary
        self.tips = tips
    }

    /// The SF Symbol of the page: the one Desk uses for that place, where it has one.
    public var symbolName: String {
        switch id {
        case .spaces: "rectangle.stack"
        case .feed: "text.bubble"
        case .agenda: "checklist"
        case .stats: "gauge.with.dots.needle.67percent"
        case .roadmap: "calendar.day.timeline.left"
        case .files: "folder"
        case .settings: "gearshape"
        }
    }

    /// Four smaller SF Symbols beside it, for what the page is about.
    public var controlSymbols: [String] {
        switch id {
        case .spaces: ["pin", "exclamationmark.circle", "folder.badge.plus", "checkmark.circle"]
        case .feed: ["link", "tablecells", "number", "terminal"]
        case .agenda: ["checkmark.shield", "hand.raised", "bubble.left.and.bubble.right", "calendar"]
        case .stats: ["desktopcomputer", "chart.bar", "doc.text", "arrow.triangle.2.circlepath"]
        case .roadmap: ["flag", "line.3.horizontal.decrease", "key", "arrow.up.right.square"]
        case .files: ["map", "list.bullet", "viewfinder", "pencil"]
        case .settings: ["waveform", "bell", "moon", "clock.arrow.circlepath"]
        }
    }
}
