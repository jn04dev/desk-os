import DeskCore
import SwiftUI

/// The dimmed layer with the spotlight, and the card beside it.
struct TourOverlay: View {
    let tour: TourState
    /// The control of this stop, in this view's own space. Nil: it is not on screen.
    let control: CGRect?
    let window: CGRect
    let safeArea: EdgeInsets
    let takesKeys: Bool
    let reveal: ((TourRegion) -> Void)?

    @Environment(\.deskPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var cardSize = CGSize(width: 340, height: 220)

    private var spotlight: CGRect? { control.flatMap { TourPlacement.spotlight(around: $0, in: window) } }

    private var area: CGRect {
        CGRect(
            x: window.minX + safeArea.leading + TourMetrics.margin,
            y: window.minY + safeArea.top + TourMetrics.margin,
            width: max(0, window.width - safeArea.leading - safeArea.trailing - 2 * TourMetrics.margin),
            height: max(0, window.height - safeArea.top - safeArea.bottom - 2 * TourMetrics.margin)
        )
    }

    var body: some View {
        let spot = TourPlacement.place(
            card: cardSize, beside: spotlight, in: area,
            opensPanelBelow: tour.stop.opensPanelBelow, standsLow: TourMetrics.standsLow
        )
        // A closed spotlight waits where the card is, so it opens and closes on the way to it.
        let hole = SpotlightShape(hole: spotlight ?? CGRect(origin: CGPoint(x: spot.frame.midX, y: spot.frame.midY), size: .zero))
        ZStack(alignment: .topLeading) {
            hole
                .fill(.black.opacity(palette.isDark ? 0.66 : 0.46), style: FillStyle(eoFill: true))
                .contentShape(TourTouchShape(hole: tour.isControlLive ? spotlight : nil), eoFill: true)
                // Takes every click but those in the spotlight of a task.
                .onTapGesture {}
                .accessibilityHidden(true)
            if spotlight != nil {
                SpotlightRing(hole: hole.hole)
                    .stroke(palette.accent, lineWidth: 1.5)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            TourCard(tour: tour, isHidden: control == nil && tour.stop.region != nil, reveal: reveal, maxHeight: area.height)
                .frame(width: min(TourMetrics.cardWidth, area.width))
                .onGeometryChange(for: CGSize.self, of: \.size) { cardSize = $0 }
                .offset(x: spot.frame.minX, y: spot.frame.minY)
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.32), value: tour.index)
        #if os(macOS)
        .background { if takesKeys { TourKeys(tour: tour) } }
        // Without this the message field keeps the arrow keys and Return.
        .onAppear { NSApp.keyWindow?.makeFirstResponder(nil) }
        #endif
    }
}

enum TourMetrics {
    #if os(macOS)
    static let cardWidth: CGFloat = 348
    static let margin: CGFloat = 16
    static let standsLow = false
    static let title: CGFloat = 15
    static let text: CGFloat = 12.5
    static let small: CGFloat = 11.5
    static let buttonHeight: CGFloat = 26
    static let tipsHeight: CGFloat = 190
    #else
    static let cardWidth: CGFloat = 420
    static let margin: CGFloat = 12
    static let standsLow = true
    static let title: CGFloat = 19
    static let text: CGFloat = 15
    static let small: CGFloat = 14
    static let buttonHeight: CGFloat = 44
    static let tipsHeight: CGFloat = 240
    #endif
}

/// The whole window without a rounded hole. The hole glides from one control to the next.
struct SpotlightShape: Shape {
    var hole: CGRect

    var animatableData: CGRect.AnimatableData {
        get { hole.animatableData }
        set { hole.animatableData = newValue }
    }

    static func radius(_ hole: CGRect) -> CGFloat {
        min(10, min(hole.width, hole.height) / 2)
    }

    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        if hole.width > 0, hole.height > 0 {
            path.addRoundedRect(in: hole, cornerSize: CGSize(width: Self.radius(hole), height: Self.radius(hole)), style: .continuous)
        }
        return path
    }
}

/// Where clicks stop. Not animated: the control works from the first moment.
private struct TourTouchShape: Shape {
    let hole: CGRect?

    func path(in rect: CGRect) -> Path {
        SpotlightShape(hole: hole ?? .zero).path(in: rect)
    }
}

private struct SpotlightRing: Shape {
    var hole: CGRect

    var animatableData: CGRect.AnimatableData {
        get { hole.animatableData }
        set { hole.animatableData = newValue }
    }

    func path(in rect: CGRect) -> Path {
        Path(roundedRect: hole, cornerRadius: SpotlightShape.radius(hole), style: .continuous)
    }
}

#if os(macOS)
/// Return goes on, the arrows step, and Esc ends the tour. The next opening goes on at the same stop.
private struct TourKeys: View {
    let tour: TourState

    var body: some View {
        ZStack {
            Button("") { tour.next() }.keyboardShortcut(.defaultAction)
            Button("") { tour.back() }.keyboardShortcut(.leftArrow, modifiers: [])
            Button("") { tour.stepForward() }.keyboardShortcut(.rightArrow, modifiers: [])
            Button("") { tour.end() }.keyboardShortcut(.cancelAction)
        }
        .opacity(0)
        .accessibilityHidden(true)
    }
}
#endif
