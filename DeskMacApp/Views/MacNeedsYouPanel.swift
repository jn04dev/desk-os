import AppKit
import DeskCore
import SwiftUI

/// The floating Needs You panel (JND-145). It lies over all other apps, also over a full-screen one, and
/// can never become the key window: whatever the person types keeps going to the app they are in.
final class MacNeedsYouPanel: NSPanel {
    static let width: CGFloat = 320
    private static let margin: CGFloat = 16

    /// Where its lower right corner is, once the person moved it.
    private var corner: NSPoint?
    private var isPlacing = false

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 80),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        // A panel hides with its app by default, and Desk is always behind when this one shows.
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovableByWindowBackground = true
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        animationBehavior = .none
        // A drag by hand does not go through `setFrameOrigin`.
        NotificationCenter.default.addObserver(self, selector: #selector(didMove), name: NSWindow.didMoveNotification, object: self)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    @objc private func didMove() {
        if !isPlacing { corner = NSPoint(x: frame.maxX, y: frame.minY) }
    }

    /// Shows `content` at its own height, without bringing Desk to the front.
    func show(_ content: some View) {
        let host = NeedsYouHostingView(rootView: AnyView(content.frame(width: Self.width)))
        contentView = host
        let size = NSSize(width: Self.width, height: host.fittingSize.height)
        // Lower right, away from the notification banners.
        let screens = NSScreen.screens
        let screen = (NSScreen.main ?? screens.first)?.visibleFrame ?? .zero
        let standard = NSRect(
            origin: NSPoint(x: screen.maxX - Self.margin - size.width, y: screen.minY + Self.margin),
            size: size
        )
        let moved = corner.map { NSRect(origin: NSPoint(x: $0.x - size.width, y: $0.y), size: size) }
        // The display it was moved to can be gone.
        let place = moved.flatMap { frame in
            screens.isEmpty || screens.contains { $0.visibleFrame.intersects(frame) } ? frame : nil
        }
        isPlacing = true
        setFrame(place ?? standard, display: true)
        isPlacing = false
        orderFrontRegardless()
    }
}

/// The first click presses the button, although the window is not active.
private final class NeedsYouHostingView: NSHostingView<AnyView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The list in the panel, from plain values.
struct MacNeedsYouList: View {
    private static let maxRows = 4

    let items: [NeedsYouOverlay.Item]
    let onOpen: (NeedsYouOverlay.Item) -> Void
    let onDismiss: (NeedsYouOverlay.Item) -> Void
    let onDismissAll: () -> Void
    @Environment(\.deskPalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("NEEDS YOU")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(palette.inkSecondary)
                Text("\(items.count)")
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(palette.blocked)
                Spacer()
                Button("Dismiss All", action: onDismissAll)
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(palette.inkTertiary)
            }
            ForEach(items.prefix(Self.maxRows)) { item in row(item) }
            if items.count > Self.maxRows {
                Text("\(items.count - Self.maxRows) more in Desk")
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.inkTertiary)
            }
        }
        .padding(12)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(palette.hairlineStrong, lineWidth: 1))
        .accessibilityIdentifier("desk.needs-you-panel")
    }

    private func row(_ item: NeedsYouOverlay.Item) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Circle()
                .fill(item.kind == .blocked ? palette.blocked : palette.accent)
                .frame(width: 7, height: 7)
                .padding(.top, 4)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                    .lineLimit(1)
                Text(item.detail)
                    .font(.system(size: 11))
                    .foregroundStyle(palette.inkSecondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 4)
            Button("Open") { onOpen(item) }
                .buttonStyle(MacRailActionButtonStyle(tint: palette.accent, prominent: false))
                .accessibilityLabel("Open \(item.title)")
            Button { onDismiss(item) } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(palette.inkTertiary)
                    .frame(width: 20, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss \(item.title)")
        }
    }
}
