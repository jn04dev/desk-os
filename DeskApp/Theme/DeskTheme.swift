import DeskCore
import SwiftUI

/// Studio Dark (default) and Warm Light visual tokens for Desk iOS.
/// Follows concentric border radii, subtle structural hairlines, and crisp SF Pro + SF Mono typography.
public struct DeskPalette: Sendable, Equatable {
    public let isDark: Bool
    public let canvas: Color
    public let surface: Color
    public let surfaceElevated: Color
    public let surfaceMuted: Color
    public let hairline: Color
    public let hairlineStrong: Color

    public let inkPrimary: Color
    public let inkSecondary: Color
    public let inkTertiary: Color

    public let accent: Color        // Warm Amber (ATHENA / Decisions / Primary Action)
    public let working: Color       // Emerald
    public let waiting: Color       // Warm Amber
    public let blocked: Color       // Crimson
    public let voiceActive: Color   // Crisp Cobalt
    public let terminalBG: Color

    public static let studioDark = DeskPalette(
        isDark: true,
        canvas: Color(red: 0.067, green: 0.067, blue: 0.063),          // #111110 warm obsidian
        surface: Color(red: 0.098, green: 0.098, blue: 0.092),         // #191917
        surfaceElevated: Color(red: 0.133, green: 0.131, blue: 0.123), // #22211F
        surfaceMuted: Color(red: 0.165, green: 0.162, blue: 0.153),    // #2A2927
        hairline: Color.white.opacity(0.08),
        hairlineStrong: Color.white.opacity(0.16),
        inkPrimary: Color(red: 0.961, green: 0.953, blue: 0.933),      // #F5F3EE
        inkSecondary: Color(red: 0.651, green: 0.631, blue: 0.596),    // #A6A198
        inkTertiary: Color(red: 0.451, green: 0.435, blue: 0.408),     // #736F68
        accent: Color(red: 0.898, green: 0.635, blue: 0.263),          // #E5A243
        working: Color(red: 0.220, green: 0.757, blue: 0.447),         // #38C172
        waiting: Color(red: 0.898, green: 0.635, blue: 0.263),         // #E5A243
        blocked: Color(red: 0.898, green: 0.325, blue: 0.294),         // #E5534B
        voiceActive: Color(red: 0.357, green: 0.608, blue: 0.973),     // #5B9BF8
        terminalBG: Color(red: 0.055, green: 0.055, blue: 0.052)
    )

    public static let warmLight = DeskPalette(
        isDark: false,
        canvas: Color(red: 0.969, green: 0.961, blue: 0.941),          // #F7F5F0 warm paper
        surface: Color.white,
        surfaceElevated: Color(red: 0.992, green: 0.988, blue: 0.980),
        surfaceMuted: Color(red: 0.933, green: 0.922, blue: 0.898),    // #EEEBE5
        hairline: Color.black.opacity(0.08),
        hairlineStrong: Color.black.opacity(0.16),
        inkPrimary: Color(red: 0.110, green: 0.106, blue: 0.098),      // #1C1B19
        inkSecondary: Color(red: 0.380, green: 0.365, blue: 0.341),    // #615D57
        inkTertiary: Color(red: 0.545, green: 0.525, blue: 0.494),     // #8B867E
        accent: Color(red: 0.761, green: 0.482, blue: 0.118),          // #C27B1E
        working: Color(red: 0.118, green: 0.588, blue: 0.325),         // #1E9653
        waiting: Color(red: 0.761, green: 0.482, blue: 0.118),
        blocked: Color(red: 0.788, green: 0.212, blue: 0.184),         // #C9362F
        voiceActive: Color(red: 0.169, green: 0.451, blue: 0.878),     // #2B73E0
        terminalBG: Color(red: 0.082, green: 0.082, blue: 0.078)
    )

    public static func forAppearance(_ appearance: DeskAppearance) -> DeskPalette {
        appearance == .studioDark ? .studioDark : .warmLight
    }

    public func color(for status: PaneStatus) -> Color {
        switch status {
        case .working: return working
        case .waiting: return waiting
        case .blocked: return blocked
        case .idle, .done, .stopped, .unknown: return inkTertiary
        }
    }

    public func color(for health: MachineHealth) -> Color {
        switch health {
        case .ok: return working
        case .busy: return voiceActive
        case .warn: return blocked
        case .idle: return inkTertiary
        }
    }

    public func color(for tone: FleetHealthTone) -> Color {
        switch tone {
        case .ok: return working
        case .warn: return waiting
        case .error: return blocked
        case .neutral: return inkTertiary
        }
    }
}

private struct DeskPaletteKey: EnvironmentKey {
    static let defaultValue: DeskPalette = .studioDark
}

public extension EnvironmentValues {
    var deskPalette: DeskPalette {
        get { self[DeskPaletteKey.self] }
        set { self[DeskPaletteKey.self] = newValue }
    }
}

/// Tactile scale-on-press button style (`0.96` scale, 150ms easeOut).
public struct ScalePressButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
            .opacity(configuration.isPressed ? 0.92 : 1.0)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

public enum DeskHaptics {
    @MainActor
    public static func light() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    @MainActor
    public static func medium() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    @MainActor
    public static func success() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    @MainActor
    public static func warning() {
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
    }
}
