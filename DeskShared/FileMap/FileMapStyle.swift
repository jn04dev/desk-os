import DeskCore
import SwiftUI

// The File Map views (JND-188), one set for both apps. Everything a platform does its own way comes in through
// `FileMapActions` or sits behind `#if os(...)`.

/// What the map asks of the app around it.
@MainActor
struct FileMapActions {
    /// Opens the file in Desk's own preview.
    var open: (MasterFileItem) -> Void
    var togglePin: (MasterFileItem) -> Void
    var toggleProjectPin: (MasterFileProject) -> Void
    /// A path or project name whose pin is on its way to the server.
    var isSavingPin: (String) -> Bool = { _ in false }
    var copyPath: (MasterFileItem) -> Void
    /// Nil where the file's Mac is another one.
    var reveal: ((MasterFileItem) -> Void)?
    /// The file itself, for dragging out of the Index into another app.
    var dragProvider: ((MasterFileItem) -> NSItemProvider)?
    /// A light tap on iPhone.
    var tick: () -> Void = {}
}

/// Drafting paper by day, blueprint by night: the approved prototype's colours. Blue ink is structure, red
/// pencil is only for pins. The rest of Desk keeps `DeskPalette`; the map follows its light or dark.
struct FileMapInk: Equatable {
    let isDark: Bool
    let paper, plate, rim, card, under, muted, tray, glass: Color
    let ink, ink2, line: Color
    let minor, major, axis, tick, lead, crop: Color
    let accent, accentInk, accentSoft, onAccent: Color
    let hub, hubInk, hubInk2: Color
    let pin, pinSoft, onPin, mark: Color
    let shadow: Color

    static func matching(_ palette: DeskPalette) -> FileMapInk { palette.isDark ? .night : .day }

    static let day = FileMapInk(
        isDark: false,
        paper: rgb(0xE7EDF6), plate: rgb(0xFAFCFF, 0.92), rim: rgb(0x2650AA, 0.26), card: rgb(0xFFFFFF), under: rgb(0xF5F8FC),
        muted: rgb(0xE9EEF5), tray: rgb(0xE2EAF7, 0.55), glass: rgb(0xFCFDFF, 0.97),
        ink: rgb(0x14213A), ink2: rgb(0x50607C), line: rgb(0x203E76, 0.18),
        minor: rgb(0x345CA8, 0.075), major: rgb(0x345CA8, 0.16), axis: rgb(0x2650AA, 0.34), tick: rgb(0x26468C, 0.55),
        lead: rgb(0x2650AA, 0.42), crop: rgb(0x2650AA, 0.55),
        accent: rgb(0x2356C5), accentInk: rgb(0x1F4DB2), accentSoft: rgb(0xE3EBFB), onAccent: rgb(0xFFFFFF),
        hub: rgb(0x17305F), hubInk: rgb(0xFFFFFF), hubInk2: rgb(0xC3D2EF),
        pin: rgb(0xC2331F), pinSoft: rgb(0xFBEAE7), onPin: rgb(0xFFFFFF), mark: rgb(0xFFE9A8),
        shadow: rgb(0x182C54, 0.18)
    )

    static let night = FileMapInk(
        isDark: true,
        paper: rgb(0x0A162D), plate: rgb(0x122547, 0.94), rim: rgb(0xACC8FF, 0.3), card: rgb(0x182C50), under: rgb(0x132544),
        muted: rgb(0x21385F), tray: rgb(0x0C1A34, 0.5), glass: rgb(0x142647, 0.97),
        ink: rgb(0xF0F5FF), ink2: rgb(0xA9BCDF), line: rgb(0xACC8FF, 0.22),
        minor: rgb(0x96BAFF, 0.055), major: rgb(0x96BAFF, 0.125), axis: rgb(0x96BAFF, 0.32), tick: rgb(0xAAC8FF, 0.55),
        lead: rgb(0xA0C2FF, 0.45), crop: rgb(0xAAC8FF, 0.6),
        accent: rgb(0x8FB4FF), accentInk: rgb(0xA9C5FF), accentSoft: rgb(0x25427A), onAccent: rgb(0x0B1830),
        hub: rgb(0xDCE8FF), hubInk: rgb(0x0E1F3F), hubInk2: rgb(0x3D5179),
        pin: rgb(0xFF8A75), pinSoft: rgb(0x40283A), onPin: rgb(0x2A0B06), mark: rgb(0x6B5518),
        shadow: rgb(0x000000, 0.45)
    )

    private static func rgb(_ hex: UInt32, _ opacity: Double = 1) -> Color {
        Color(
            .sRGB, red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255,
            opacity: opacity
        )
    }
}

enum FileMapMotion {
    static let settle = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.28)
    static let drawer = Animation.timingCurve(0.32, 0.72, 0, 1, duration: 0.26)
    static let press = Animation.easeOut(duration: 0.12)
}

extension View {
    /// A floating bar over the map. `name` is for the view tests.
    func fileMapGlass(_ ink: FileMapInk, _ name: String, radius: CGFloat = 13) -> some View {
        background(ink.glass, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(ink.line, lineWidth: 1))
            .shadow(color: ink.shadow, radius: 7, y: 4)
            .fileMapProbed(name)
    }
}

/// Collects where the bars and panels are, so the view tests can check that nothing leaves the window or lies
/// over something else. The apps never set one, and then nothing is measured.
@MainActor
final class FileMapProbe {
    fileprivate let markers = NSHashTable<FileMapMarker>.weakObjects()

    /// By name, from the window's top left. Asked of the views on screen, so what has gone is not in it.
    var frames: [String: CGRect] {
        var frames: [String: CGRect] = [:]
        for marker in markers.allObjects { if let frame = marker.frameInWindow { frames[marker.name] = frame } }
        return frames
    }
}

#if os(macOS)
private final class FileMapMarker: NSView {
    var name = ""

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    var frameInWindow: CGRect? {
        guard let content = window?.contentView else { return nil }
        let frame = convert(bounds, to: nil)
        return CGRect(x: frame.minX, y: content.bounds.height - frame.maxY, width: frame.width, height: frame.height)
    }
}

private struct FileMapMarkerView: NSViewRepresentable {
    let name: String
    let probe: FileMapProbe

    func makeNSView(context: Context) -> FileMapMarker {
        let marker = FileMapMarker()
        marker.name = name
        probe.markers.add(marker)
        return marker
    }

    func updateNSView(_ marker: FileMapMarker, context: Context) { marker.name = name }
}
#else
private final class FileMapMarker: UIView {
    var name = ""
    var frameInWindow: CGRect? { window == nil ? nil : convert(bounds, to: nil) }
}

private struct FileMapMarkerView: UIViewRepresentable {
    let name: String
    let probe: FileMapProbe

    func makeUIView(context: Context) -> FileMapMarker {
        let marker = FileMapMarker()
        marker.name = name
        marker.isUserInteractionEnabled = false
        probe.markers.add(marker)
        return marker
    }

    func updateUIView(_ marker: FileMapMarker, context: Context) { marker.name = name }
}
#endif

private struct FileMapProbeKey: EnvironmentKey {
    static let defaultValue: FileMapProbe? = nil
}

extension EnvironmentValues {
    var fileMapProbe: FileMapProbe? {
        get { self[FileMapProbeKey.self] }
        set { self[FileMapProbeKey.self] = newValue }
    }
}

private struct FileMapProbed: ViewModifier {
    let name: String
    @Environment(\.fileMapProbe) private var probe

    func body(content: Content) -> some View {
        if let probe {
            content.background { FileMapMarkerView(name: name, probe: probe) }
        } else {
            content
        }
    }
}

extension View {
    func fileMapProbed(_ name: String) -> some View { modifier(FileMapProbed(name: name)) }
}

/// Every button of the map's bars and windows.
struct FileMapButtonStyle: ButtonStyle {
    enum Role { case plain, quiet, primary, destructive, primaryDestructive }

    let ink: FileMapInk
    var role: Role = .plain
    var isOn = false
    var height: CGFloat = 34

    func makeBody(configuration: Configuration) -> some View {
        Label(style: self, configuration: configuration)
    }

    /// A view, because only a view is sure to get its environment and state.
    private struct Label: View {
        let style: FileMapButtonStyle
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovered = false

        private var ink: FileMapInk { style.ink }

        var body: some View {
            configuration.label
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
                .padding(.horizontal, 11)
                .frame(minWidth: style.height, minHeight: style.height)
                .foregroundStyle(foreground)
                .background(background, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .contentShape(Rectangle())
                .scaleEffect(configuration.isPressed ? 0.96 : 1)
                .opacity(isEnabled ? 1 : 0.45)
                .animation(FileMapMotion.press, value: configuration.isPressed)
                .onHover { isHovered = $0 }
        }

        private var foreground: Color {
            if style.isOn { return ink.onAccent }
            switch style.role {
            case .plain: return ink.ink
            case .quiet: return isHovered ? ink.ink : ink.ink2
            case .primary: return ink.onAccent
            case .destructive: return ink.pin
            case .primaryDestructive: return ink.onPin
            }
        }

        private var background: Color {
            if style.isOn { return ink.accent }
            switch style.role {
            case .plain, .destructive: return ink.muted
            case .quiet: return isHovered ? ink.muted : .clear
            case .primary: return ink.accent
            case .primaryDestructive: return ink.pin
            }
        }
    }
}

/// A key's letter beside its button.
struct FileMapKeyCap: View {
    let key: String
    let isOn: Bool
    let ink: FileMapInk

    var body: some View {
        Text(key)
            .font(.system(size: 11, weight: .medium, design: .monospaced))
            .foregroundStyle(isOn ? ink.onAccent : ink.ink2)
            .frame(minWidth: 18, minHeight: 18)
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(isOn ? ink.onAccent : ink.line, lineWidth: 1))
            .accessibilityHidden(true)
    }
}

/// `text` with the words of the search marked.
func fileMapMarked(_ text: String, _ words: [String], _ ink: FileMapInk) -> AttributedString {
    var marked = AttributedString(text)
    for word in words {
        var start = text.startIndex
        while let found = text.range(of: word, options: [.caseInsensitive, .diacriticInsensitive], range: start..<text.endIndex),
              !found.isEmpty {
            if let range = Range(found, in: marked) { marked[range].backgroundColor = ink.mark }
            start = found.upperBound
        }
    }
    return marked
}
