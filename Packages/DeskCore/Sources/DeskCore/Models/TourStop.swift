import Foundation

public enum TourPlatform: CaseIterable, Sendable {
    case mac
    /// iPhone and iPad.
    case phone
}

/// A real part of the app that the tour can put in the spotlight. The views mark themselves with it.
public enum TourRegion: String, CaseIterable, Sendable {
    case spaces, sidebarEdge, newSpace, feedSwitch, voice, agenda, stats, roadmap, fileMap, appearance, settings
}

/// Something the person does during the tour, which Desk notices by itself.
public enum TourAction: String, CaseIterable, Sendable {
    case resizedSidebar, openedNewSpace, openedStats, openedFileMap, changedAppearance, openedSettings
}

/// One stop of the guided tour (JND-220): a control in the spotlight, a short text, and on the Mac often a task.
public struct TourStop: Identifiable, Hashable, Sendable {
    public enum ID: String, CaseIterable, Sendable {
        case spaces, resize, newSpace, feed, voice, agenda, stats, roadmap, fileMap, appearance, settings, finish
    }

    /// What the person can try at this stop.
    public struct Task: Hashable, Sendable {
        public let action: TourAction
        public let prompt: String
        public let done: String

        public init(_ action: TourAction, prompt: String, done: String) {
            self.action = action
            self.prompt = prompt
            self.done = done
        }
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
    public let body: String
    public let task: Task?
    public let tips: [Tip]

    public init(id: ID, title: String, body: String, task: Task? = nil, tips: [Tip] = []) {
        self.id = id
        self.title = title
        self.body = body
        self.task = task
        self.tips = tips
    }

    /// Nil for the closing card, which is about no control.
    public var region: TourRegion? {
        switch id {
        case .spaces: .spaces
        case .resize: .sidebarEdge
        case .newSpace: .newSpace
        case .feed: .feedSwitch
        case .voice: .voice
        case .agenda: .agenda
        case .stats: .stats
        case .roadmap: .roadmap
        case .fileMap: .fileMap
        case .appearance: .appearance
        case .settings: .settings
        case .finish: nil
        }
    }

    /// The SF Symbol of the card: the one Desk uses for that place, where it has one.
    public var symbolName: String {
        switch id {
        case .spaces: "rectangle.stack"
        case .resize: "arrow.left.and.right"
        case .newSpace: "plus"
        case .feed: "text.bubble"
        case .voice: "mic"
        case .agenda: "checklist"
        case .stats: "gauge.with.dots.needle.67percent"
        case .roadmap: "calendar.day.timeline.left"
        case .fileMap: "folder"
        case .appearance: "circle.lefthalf.filled"
        case .settings: "gearshape"
        case .finish: "checkmark.circle"
        }
    }

    /// Trying this opens a small window under the control, so the card keeps out of its way.
    public var opensPanelBelow: Bool { task?.action == .openedStats }
}
