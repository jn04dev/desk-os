import CoreGraphics
import Foundation

/// Where the tour's card stands: beside the control in the spotlight, and never over it.
public enum TourPlacement {
    public enum Side: Sendable, Equatable {
        case below, above, trailing, leading
        /// There is no control on screen, or a window too small to leave it free.
        case alone
    }

    public struct Spot: Sendable, Equatable {
        public let frame: CGRect
        public let side: Side
    }

    /// Between the spotlight and the card.
    public static let gap: CGFloat = 14
    /// Between the spotlight's edge and the control itself.
    public static let halo: CGFloat = 5
    /// The size of the small window that opens under a control (`TourStop.opensPanelBelow`), with its arrow.
    static let panel = CGSize(width: 300, height: 330)

    /// The hole in the dimmed layer. It stays inside the window, so its edge is always visible. Nil for a control
    /// that is outside the window.
    public static func spotlight(around control: CGRect, in window: CGRect) -> CGRect? {
        let hole = control.insetBy(dx: -halo, dy: -halo).intersection(window.insetBy(dx: 2, dy: 2))
        return hole.isEmpty ? nil : hole
    }

    /// - Parameters:
    ///   - spotlight: from `spotlight(around:in:)`, or nil when the control is not on screen.
    ///   - area: where a card may stand: the window without its margins.
    ///   - standsLow: without a control the card stands at the bottom, as on an iPhone, and not in the middle.
    public static func place(
        card: CGSize, beside spotlight: CGRect?, in area: CGRect, opensPanelBelow: Bool = false, standsLow: Bool = false
    ) -> Spot {
        guard let spotlight else { return Spot(frame: alone(card, in: area, standsLow: standsLow), side: .alone) }
        let isTall = spotlight.height > area.height * 0.5
        let sides: [Side] = isTall ? [.trailing, .leading, .below, .above] : [.below, .above, .trailing, .leading]
        if opensPanelBelow {
            let width = max(spotlight.width, panel.width)
            let taken = CGRect(x: spotlight.midX - width / 2, y: spotlight.minY, width: width, height: spotlight.height + panel.height)
            // Beside the small window, on the side with more room, and level with its top.
            let besideIt = [taken.maxX + gap, taken.minX - gap - card.width]
            for x in taken.midX <= area.midX ? besideIt : besideIt.reversed() {
                let frame = CGRect(origin: CGPoint(x: x, y: spotlight.maxY + gap), size: card)
                if area.contains(frame) { return Spot(frame: frame, side: .below) }
            }
        }
        for side in sides {
            let frame = frame(card, side, of: spotlight, in: area)
            if area.contains(frame) { return Spot(frame: frame, side: side) }
        }
        // No side has room for all of it. The end with more room covers least.
        let isBelow = area.maxY - spotlight.maxY >= spotlight.minY - area.minY
        let y = isBelow ? area.maxY - card.height : area.minY
        return Spot(frame: CGRect(origin: CGPoint(x: along(spotlight.midX, card.width, area.minX, area.maxX), y: max(area.minY, y)), size: card), side: .alone)
    }

    private static func frame(_ card: CGSize, _ side: Side, of spotlight: CGRect, in area: CGRect) -> CGRect {
        let x = along(spotlight.midX, card.width, area.minX, area.maxX)
        let y = along(spotlight.midY, card.height, area.minY, area.maxY)
        let origin: CGPoint = switch side {
        case .below, .alone: CGPoint(x: x, y: spotlight.maxY + gap)
        case .above: CGPoint(x: x, y: spotlight.minY - gap - card.height)
        case .trailing: CGPoint(x: spotlight.maxX + gap, y: y)
        case .leading: CGPoint(x: spotlight.minX - gap - card.width, y: y)
        }
        return CGRect(origin: origin, size: card)
    }

    /// Centred on `middle`, moved as far as needed to stay between the two ends.
    private static func along(_ middle: CGFloat, _ length: CGFloat, _ start: CGFloat, _ end: CGFloat) -> CGFloat {
        max(start, min(middle - length / 2, end - length))
    }

    private static func alone(_ card: CGSize, in area: CGRect, standsLow: Bool) -> CGRect {
        let y = standsLow ? area.maxY - card.height : area.midY - card.height / 2
        return CGRect(origin: CGPoint(x: area.midX - card.width / 2, y: max(area.minY, y)), size: card)
    }
}
