import DeskCore
import SwiftUI

// How the guided tour finds the real controls (JND-220): each one marks itself with `tourRegion`, and `TourHost`
// reads where it is. Nothing is measured while the tour is closed.

struct TourRegionKey: PreferenceKey {
    static let defaultValue: [TourRegion: [Anchor<CGRect>]] = [:]

    static func reduce(value: inout [TourRegion: [Anchor<CGRect>]], nextValue: () -> [TourRegion: [Anchor<CGRect>]]) {
        value.merge(nextValue()) { $0 + $1 }
    }
}

private struct IsTourOpenKey: EnvironmentKey {
    static let defaultValue = false
}

private struct IsTourAreaCoveredKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var isTourOpen: Bool {
        get { self[IsTourOpenKey.self] }
        set { self[IsTourOpenKey.self] = newValue }
    }

    /// Everything in here is mounted, but another page lies over it, so the tour cannot show it.
    var isTourAreaCovered: Bool {
        get { self[IsTourAreaCoveredKey.self] }
        set { self[IsTourAreaCoveredKey.self] = newValue }
    }
}

private struct TourRegionMark: ViewModifier {
    let region: TourRegion
    let isVisible: Bool
    @Environment(\.isTourOpen) private var isTourOpen
    @Environment(\.isTourAreaCovered) private var isCovered

    func body(content: Content) -> some View {
        // `transform`, because a plain anchor would replace the marks of the controls inside this one.
        content.transformAnchorPreference(key: TourRegionKey.self, value: .bounds) { regions, anchor in
            guard isTourOpen, isVisible, !isCovered else { return }
            regions[region, default: []].append(anchor)
        }
    }
}

extension View {
    /// Marks a control for the tour. Two controls with the same mark share one spotlight.
    /// - Parameter isVisible: false while the control is mounted but closed.
    func tourRegion(_ region: TourRegion, isVisible: Bool = true) -> some View {
        modifier(TourRegionMark(region: region, isVisible: isVisible))
    }
}

/// Puts the tour over the workspace: by itself for somebody new, and whenever `tour` opens.
struct TourHost: ViewModifier {
    let store: DeskStore
    let tour: TourState
    /// Another panel lies over the workspace and has the keyboard.
    var isCovered = false
    /// Brings a hidden control back on screen. Nil where that is not possible, as inside the iPhone's menu.
    var reveal: ((TourRegion) -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .environment(\.isTourOpen, tour.isPresented)
            // While there is only something to look at, VoiceOver stays with the card. A task needs the control.
            .accessibilityHidden(tour.isPresented && !tour.isControlLive)
            .overlayPreferenceValue(TourRegionKey.self) { regions in
                ZStack {
                    if tour.isPresented {
                        // The outer one stays inside the safe area and so knows how much the inner one goes past it.
                        GeometryReader { safe in
                            GeometryReader { window in
                                TourOverlay(
                                    tour: tour,
                                    control: control(in: regions, window),
                                    window: window.frame(in: .local),
                                    safeArea: safe.safeAreaInsets,
                                    takesKeys: !isCovered,
                                    reveal: reveal
                                )
                            }
                            .ignoresSafeArea()
                        }
                        .transition(.opacity)
                    }
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: tour.isPresented)
            }
            .onAppear {
                tour.openIfAwaited(
                    isPaired: store.isPaired,
                    isVoiceCallActive: store.voice.isOpen || store.voice.busyTakeoverPending
                )
            }
    }

    /// The place of the current stop's control, or nil when none of it is on screen.
    private func control(in regions: [TourRegion: [Anchor<CGRect>]], _ window: GeometryProxy) -> CGRect? {
        guard let region = tour.stop.region, let anchors = regions[region] else { return nil }
        let frame = anchors.map { window[$0] }.reduce(CGRect.null) { $0.union($1) }
        let shown = frame.intersection(window.frame(in: .local))
        return shown.isNull || shown.width < 4 || shown.height < 4 ? nil : shown
    }
}
