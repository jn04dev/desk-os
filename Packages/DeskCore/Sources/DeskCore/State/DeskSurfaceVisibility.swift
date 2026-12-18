/// Pure visibility rules shared by the macOS and iOS apps (JND-113: A-10, D-14, B-09, B-12, D-09, C1-07).
///
/// The app targets sample platform state (AppKit windows, SwiftUI scene phase) into the plain values
/// below and let these functions decide. Keeping the decisions here keeps them testable and identical
/// on both platforms; the views only translate the answer into "animate or not" and "stream or not".

/// One Desk window as the macOS app sees it when deciding whether anything is visible.
public struct DeskWindowVisibilitySample: Sendable, Equatable {
    /// `NSWindow.isVisible`: the window is ordered in (not closed, not ordered out, app not hidden).
    public var isOrderedIn: Bool
    /// `NSWindow.isMiniaturized`.
    public var isMiniaturized: Bool
    /// `NSWindow.occlusionState.contains(.visible)`: at least part of the window can be seen. False when
    /// it is fully covered, on another Space (desktop), or the display is asleep or locked.
    public var isOcclusionVisible: Bool

    public init(isOrderedIn: Bool, isMiniaturized: Bool, isOcclusionVisible: Bool) {
        self.isOrderedIn = isOrderedIn
        self.isMiniaturized = isMiniaturized
        self.isOcclusionVisible = isOcclusionVisible
    }

    /// The user can see at least part of this window.
    public var isSeen: Bool {
        isOrderedIn && !isMiniaturized && isOcclusionVisible
    }
}

/// SwiftUI `ScenePhase`, mirrored so the rule can live (and be tested) without SwiftUI.
public enum DeskScenePhaseSample: Sendable, Equatable {
    case active
    case inactive
    case background
}

extension DeskAppPresentation {
    /// macOS: hidden when the app is hidden (Cmd-H), or when no Desk window can be seen (every window
    /// minimised, closed, fully occluded or on another desktop). Visible as soon as one window is seen.
    public static func mac(appIsHidden: Bool, windows: [DeskWindowVisibilitySample]) -> DeskAppPresentation {
        guard !appIsHidden else { return .hidden }
        return windows.contains(where: \.isSeen) ? .visible : .hidden
    }

    /// iOS: hidden only in `.background`.
    ///
    /// `.inactive` counts as visible on purpose. The UI is still on screen while inactive (Notification
    /// Centre or Control Centre pulled over it, an incoming-call banner, a system alert, the start of the
    /// app switcher), and those spells are short. Treating them as hidden would make the feed fall behind
    /// (reduced-rate snapshot apply) exactly while the user can still see it, then pay a catch-up on every
    /// glance at Control Centre. Fed the app-level (aggregate) phase, `.background` means no scene of the
    /// app is on screen.
    public static func ios(scenePhase: DeskScenePhaseSample) -> DeskAppPresentation {
        switch scenePhase {
        case .active, .inactive:
            return .visible
        case .background:
            return .hidden
        }
    }
}

/// Whether one surface (a banner, a feed card, the terminal mirror) can be seen right now: the app is
/// visible and nothing above the surface hides it (opacity 0 behind another destination, covered by a
/// Full Width preview, scrolled out of view). It also carries the device-wide motion budget (Low Power
/// Mode), which stops repeating decorations without changing what counts as on screen.
///
/// Views receive it through the SwiftUI environment. The root sets `presentation` and `isLowPowerMode`;
/// each container that hides a subtree applies `covered(when:)`, which only ever adds cover, so a surface
/// inside two hidden containers stays covered when one of them is shown again.
///
/// Motion policy (JND-120): a repeating decoration runs only while its surface is on screen, Reduce Motion
/// is off and Low Power Mode is off. A visible but unfocused window (tiled beside another app) keeps its
/// motion on purpose: that is exactly where the user glances to see an agent is still working, and on
/// macOS the decorations run in Core Animation's render server, so they cost the app no CPU. Focus is
/// therefore not an input here.
public struct DeskSurfaceVisibility: Sendable, Equatable {
    public var presentation: DeskAppPresentation
    public var isCovered: Bool
    /// The system is in Low Power Mode (`ProcessInfo.isLowPowerModeEnabled`): repeating decorations
    /// show their static state. Does not affect `isOnScreen`, so live data (the terminal mirror) still
    /// streams.
    public var isLowPowerMode: Bool

    public init(presentation: DeskAppPresentation, isCovered: Bool = false, isLowPowerMode: Bool = false) {
        self.presentation = presentation
        self.isCovered = isCovered
        self.isLowPowerMode = isLowPowerMode
    }

    /// The default before the app reports anything: visible and uncovered.
    public static let visible = DeskSurfaceVisibility(presentation: .visible)

    /// The user can see this surface.
    public var isOnScreen: Bool {
        presentation == .visible && !isCovered
    }

    /// The same visibility with extra cover applied by a container (cover is never removed here).
    public func covered(when hidden: Bool) -> DeskSurfaceVisibility {
        DeskSurfaceVisibility(presentation: presentation, isCovered: isCovered || hidden, isLowPowerMode: isLowPowerMode)
    }

    /// A repeating decoration (a pulse, bouncing dots, a shimmer) may run only while the surface is on
    /// screen, the user has not asked for Reduce Motion and the system is not in Low Power Mode.
    /// Otherwise the view shows its static state.
    public func allowsRepeatingAnimation(reduceMotion: Bool) -> Bool {
        isOnScreen && !reduceMotion && !isLowPowerMode
    }
}

/// When the macOS terminal mirror streams (C1-07).
///
/// The mirror pauses (socket closed, render worker stopped) once it has been off screen for
/// `pauseGrace`, so quick flips (Cmd-Tab and back, a brief Full Width toggle) do not reconnect. When it
/// comes back on screen it reconnects from scratch: a fresh processor and a cleared screen, then the
/// server's full frame on connect, so the user never sees a stale or half-diffed screen.
public enum DeskTerminalMirrorPolicy {
    public static let pauseGrace: Duration = .seconds(2)

    public enum Action: Sendable, Equatable {
        /// Start (or restart) the stream for the pane: new generation, cleared screen, full frame.
        case connect
        /// Already streaming this pane: leave it alone.
        case keepStreaming
        /// Off screen while streaming: stop after `pauseGrace` unless the mirror comes back first.
        case pauseAfterGrace
        /// Off screen and not streaming: nothing to do.
        case stayPaused
    }

    /// - Parameters:
    ///   - isOnScreen: the terminal can be seen (app visible, terminal not covered).
    ///   - paneId: the pane the view wants to mirror.
    ///   - streamingPaneId: the pane the mirror is streaming now, or nil when stopped or paused.
    public static func action(isOnScreen: Bool, paneId: String?, streamingPaneId: String?) -> Action {
        if isOnScreen {
            if let streamingPaneId, streamingPaneId == paneId {
                return .keepStreaming
            }
            return .connect
        }
        return streamingPaneId == nil ? .stayPaused : .pauseAfterGrace
    }
}
