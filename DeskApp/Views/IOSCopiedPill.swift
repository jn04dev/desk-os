import DeskCore
import SwiftUI
import UIKit

/// The brief "Copied" pill (JND-181), for copies nothing else confirms: the selection menu's Copy,
/// Copy Link, Copy Path, and copies made inside a sheet, where the window's toast is covered.
///
/// It is a plain view on top of the window copied from, so it shows above a presented sheet. It takes no
/// touches and never becomes first responder, so selection, the keyboard and scrolling underneath are
/// untouched. There is one at most; another copy keeps it up for a fresh stretch.
@MainActor
final class IOSCopiedPill {
    static let shared = IOSCopiedPill()

    static let fadeDuration: TimeInterval = 0.22
    /// How far the pill rises as it appears. Reduce Motion leaves it where it is and only fades it in.
    static let entranceRise: CGFloat = 8

    final class PillView: UIView {}

    private let timer: CopiedFeedbackTimer
    private let reduceMotion: () -> Bool
    private(set) var pill: PillView?
    /// How far the last appearance moved.
    private(set) var lastRise: CGFloat = 0
    /// Counts showings, so a fade that finishes after a newer copy leaves the pill up.
    private var showing = 0

    init(
        timer: CopiedFeedbackTimer = CopiedFeedbackTimer(),
        reduceMotion: @escaping () -> Bool = { UIAccessibility.isReduceMotionEnabled }
    ) {
        self.timer = timer
        self.reduceMotion = reduceMotion
    }

    /// Shows the pill near the bottom of the area `source` scrolls in (`source` itself when it does not
    /// scroll). Without a source it goes near the bottom of the key window.
    func show(from source: UIView? = nil) {
        guard let window = source?.window ?? Self.keyWindow else { return }
        showing &+= 1

        let isNew = pill?.superview !== window
        if isNew {
            remove()
            pill = Self.makePill(isDark: window.traitCollection.userInterfaceStyle == .dark)
        }
        guard let pill else { return }
        let target = Self.center(for: pill.bounds.size, over: source, in: window)

        if isNew {
            lastRise = reduceMotion() ? 0 : Self.entranceRise
            pill.alpha = 0
            pill.center = CGPoint(x: target.x, y: target.y + lastRise)
            window.addSubview(pill)
            UIView.animate(withDuration: 0.18, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                pill.alpha = 1
                pill.center = target
            }
        } else {
            // Already up, possibly fading out: bring it back at once, where this copy was made.
            window.bringSubviewToFront(pill)
            pill.layer.removeAllAnimations()
            pill.alpha = 1
            pill.center = target
        }

        UIAccessibility.post(notification: .announcement, argument: CopiedFeedback.label)
        timer.restart { [weak self] in self?.fadeOut() }
    }

    private func fadeOut() {
        guard let pill else { return }
        let fading = showing
        UIView.animate(
            withDuration: Self.fadeDuration,
            delay: 0,
            options: [.curveEaseIn, .allowUserInteraction],
            animations: { pill.alpha = 0 },
            completion: { [weak self] _ in
                guard let self, self.showing == fading else { return }
                self.remove()
            }
        )
    }

    /// Takes the pill away at once.
    func remove() {
        timer.cancel()
        pill?.removeFromSuperview()
        pill = nil
    }

    private static var keyWindow: UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
    }

    /// Bottom-center of the visible scrolling area, above the safe area.
    private static func center(for size: CGSize, over source: UIView?, in window: UIWindow) -> CGPoint {
        var area = source
        var bottomInset: CGFloat = 0
        // The outermost scroll view: the text view and a table's sideways scroller are scroll views too.
        var node = source
        while let current = node {
            if let scroll = current as? UIScrollView {
                area = scroll
                bottomInset = scroll.adjustedContentInset.bottom
            }
            node = current.superview
        }
        var safe = window.bounds.inset(by: window.safeAreaInsets)
        // A keyboard covers the window from its top edge down.
        let keyboardTop = window.keyboardLayoutGuide.layoutFrame.minY
        if keyboardTop > safe.minY, keyboardTop < safe.maxY { safe.size.height = keyboardTop - safe.minY }
        var visible = safe
        if let area {
            // A scroll view's bounds are its viewport, so this is where it sits on screen.
            var frame = area.convert(area.bounds, to: window)
            frame.size.height = max(0, frame.size.height - bottomInset)
            let clipped = frame.intersection(safe)
            if !clipped.isEmpty { visible = clipped }
        }
        let lift = min(CGFloat(CopiedFeedback.bottomClearance), max(0, visible.height - size.height))
        return CGPoint(x: visible.midX.rounded(), y: (visible.maxY - lift - size.height / 2).rounded())
    }

    private static func makePill(isDark: Bool) -> PillView {
        let palette: DeskPalette = isDark ? .studioDark : .warmLight

        let icon = UIImageView(image: UIImage(
            systemName: "checkmark.circle.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        ))
        icon.tintColor = UIColor(palette.working)
        let label = UILabel()
        label.text = CopiedFeedback.label
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = UIColor(palette.inkPrimary)

        let row = UIStackView(arrangedSubviews: [icon, label])
        row.spacing = 7
        row.alignment = .center
        let rowSize = row.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        let size = CGSize(width: rowSize.width + 30, height: rowSize.height + 18)
        row.frame = CGRect(x: 14, y: 9, width: rowSize.width, height: rowSize.height)

        let pill = PillView(frame: CGRect(origin: .zero, size: size))
        pill.isUserInteractionEnabled = false
        pill.backgroundColor = UIColor(palette.surfaceElevated)
        pill.layer.cornerRadius = size.height / 2
        pill.layer.borderWidth = 1
        pill.layer.borderColor = UIColor(palette.hairlineStrong).cgColor
        pill.layer.shadowColor = UIColor.black.cgColor
        pill.layer.shadowOpacity = isDark ? 0.35 : 0.14
        pill.layer.shadowRadius = 10
        pill.layer.shadowOffset = CGSize(width: 0, height: 4)
        pill.addSubview(row)
        return pill
    }
}
