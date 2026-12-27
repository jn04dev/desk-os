import AppKit
import DeskCore
import SwiftUI

/// The brief "Copied" pill (JND-181), for copies nothing else confirms: a drag selection, Command-C,
/// Copy Path, and copies made inside a sheet, where the window's toast is covered.
///
/// It is a borderless panel of its own, a child of the window copied from, so it shows above a sheet's
/// content, ignores the mouse and can never become key: selection, focus, clicks and scrolling underneath
/// are untouched. There is one at most; another copy keeps it up for a fresh stretch.
@MainActor
final class MacCopiedPill {
    static let shared = MacCopiedPill()

    static let fadeDuration: TimeInterval = 0.22
    /// How far the pill rises as it appears. Reduce Motion leaves it where it is and only fades it in.
    static let entranceRise: CGFloat = 6

    final class Panel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private let timer: CopiedFeedbackTimer
    private let reduceMotion: () -> Bool
    private(set) var panel: Panel?
    /// How far the last appearance moved.
    private(set) var lastRise: CGFloat = 0
    /// Counts showings, so a fade that finishes after a newer copy leaves the pill up.
    private var showing = 0

    init(
        timer: CopiedFeedbackTimer = CopiedFeedbackTimer(),
        reduceMotion: @escaping () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    ) {
        self.timer = timer
        self.reduceMotion = reduceMotion
    }

    /// Shows the pill near the bottom of the area `source` scrolls in (`source` itself when it does not
    /// scroll). Without a source it goes near the bottom of the key window.
    func show(from source: NSView? = nil) {
        guard let window = source?.window ?? NSApp.keyWindow, window.isVisible else { return }
        showing &+= 1

        let isNew = panel?.parent !== window
        if isNew {
            remove()
            panel = Self.makePanel(appearance: window.effectiveAppearance)
        }
        guard let panel else { return }
        let size = panel.contentView?.frame.size ?? .zero
        let target = NSRect(origin: Self.origin(for: size, over: source, in: window), size: size)

        if isNew {
            lastRise = reduceMotion() ? 0 : Self.entranceRise
            panel.alphaValue = 0
            panel.setFrame(target.offsetBy(dx: 0, dy: -lastRise), display: true)
            window.addChildWindow(panel, ordered: .above)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.16
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
                panel.animator().setFrame(target, display: true)
            }
        } else {
            // Already up, possibly fading out: bring it back at once, where this copy was made.
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                panel.animator().alphaValue = 1
                panel.animator().setFrame(target, display: true)
            }
        }

        NSAccessibility.post(
            element: window,
            notification: .announcementRequested,
            userInfo: [.announcement: CopiedFeedback.label, .priority: NSAccessibilityPriorityLevel.medium.rawValue]
        )
        timer.restart { [weak self] in self?.fadeOut() }
    }

    private func fadeOut() {
        guard let panel else { return }
        let fading = showing
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.fadeDuration
            panel.animator().alphaValue = 0
        }
        // Not the animation's completion handler: AppKit can hold that back until another animation runs.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.fadeDuration))
            guard let self, self.showing == fading else { return }
            self.remove()
        }
    }

    /// Takes the pill away at once.
    func remove() {
        timer.cancel()
        guard let panel else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        self.panel = nil
    }

    /// Bottom-center of the visible scrolling area, in screen coordinates.
    private static func origin(for size: NSSize, over source: NSView?, in window: NSWindow) -> NSPoint {
        var area = source
        var bottomInset: CGFloat = 0
        // The outermost scroll view: a table's own sideways scroller sits inside the Feed's.
        while let scroll = area?.enclosingScrollView {
            area = scroll
            bottomInset = scroll.contentInsets.bottom
        }
        let content = window.contentView.map { $0.convert($0.bounds, to: nil) }
            ?? NSRect(origin: .zero, size: window.frame.size)
        var visible = content
        if let area {
            var frame = area.convert(area.bounds, to: nil)
            let inset = min(bottomInset, frame.height)
            frame.origin.y += inset
            frame.size.height -= inset
            let clipped = frame.intersection(content)
            if !clipped.isEmpty { visible = clipped }
        }
        let lift = min(CGFloat(CopiedFeedback.bottomClearance), max(0, visible.height - size.height))
        let origin = NSPoint(x: (visible.midX - size.width / 2).rounded(), y: (visible.minY + lift).rounded())
        return window.convertPoint(toScreen: origin)
    }

    private static func makePanel(appearance: NSAppearance) -> Panel {
        let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let palette: DeskPalette = isDark ? .studioDark : .warmLight

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        icon.contentTintColor = NSColor(palette.working)
        let label = NSTextField(labelWithString: CopiedFeedback.label)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = NSColor(palette.inkPrimary)

        let pill = NSStackView(views: [icon, label])
        pill.spacing = 7
        pill.edgeInsets = NSEdgeInsets(top: 8, left: 13, bottom: 8, right: 15)
        let size = pill.fittingSize
        pill.frame = NSRect(origin: .zero, size: size)
        pill.wantsLayer = true
        pill.layer?.backgroundColor = NSColor(palette.surfaceElevated).cgColor
        pill.layer?.borderColor = NSColor(palette.hairlineStrong).cgColor
        pill.layer?.borderWidth = 1
        pill.layer?.cornerRadius = size.height / 2

        let panel = Panel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.animationBehavior = .none
        panel.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle]
        panel.appearance = appearance
        panel.contentView = pill
        return panel
    }
}
