import Foundation

// MARK: - Sidebar text size (JND-229): larger text in the Spaces sidebar and the Agenda

/// How large one sidebar draws. `standard` is the size the app was designed at: every helper then gives back
/// exactly the number it got. The steps are few and fixed, so that no size falls between two pixels.
public enum SidebarFontScale: Double, CaseIterable, Identifiable, Sendable {
    case standard = 1.0
    case medium = 1.15
    case large = 1.30
    case extraLarge = 1.45

    public var id: Double { rawValue }

    /// The step next to `value`, which may come from another version of the app. No number is `standard`.
    public init(nearest value: Double) {
        guard value.isFinite else {
            self = .standard
            return
        }
        self = Self.allCases.min { abs($0.rawValue - value) < abs($1.rawValue - value) } ?? .standard
    }

    /// The size of something drawn: a font, a symbol, a dot, or a frame that holds one of them. In half points.
    public func size(_ base: CGFloat) -> CGFloat {
        scaled(base, by: rawValue)
    }

    /// The empty room around it: paddings and the gaps between lines and rows. It grows at half the rate, so
    /// that more of the sidebar's width goes to the words.
    public func spacing(_ base: CGFloat) -> CGFloat {
        scaled(base, by: 1 + (rawValue - 1) / 2)
    }

    /// The line limit of a text. Larger text gets one line more, so that it is not cut off sooner.
    public func lines(_ base: Int) -> Int {
        self == .standard ? base : base + 1
    }

    private func scaled(_ base: CGFloat, by factor: Double) -> CGFloat {
        self == .standard ? base : (base * factor * 2).rounded() / 2
    }
}

extension SidebarFontScale: Codable {
    public init(from decoder: Decoder) throws {
        self.init(nearest: try decoder.singleValueContainer().decode(Double.self))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}
