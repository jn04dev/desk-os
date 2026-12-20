import AppKit
import QuartzCore
import SwiftUI

// JND-120: repeating decorations drawn by Core Animation, never by SwiftUI.
//
// On macOS a running repeating SwiftUI animation makes the window's `NSHostingView` lay out and
// re-render its whole DisplayList on every display frame (up to 120 Hz on ProMotion). With the eager
// 150-row Feed in the same window, a working Space's pulsing card cost 80-90 % of a core in 1.4.9.
//
// These decorations hand the motion to Core Animation instead. Each animation is committed once and then
// runs in the render server, so neither the app process nor SwiftUI does any per-frame work.
//
// Lifecycle: an animation is attached only while `isAnimated` is true AND the view is in a window with a
// non-empty size. Turning `isAnimated` off, leaving the window and `dismantleNSView` all remove it, and the
// layers then show the decoration's exact static state. This file depends on nothing but AppKit, QuartzCore
// and SwiftUI so it can be exercised headless (see the JND-120 handover).

/// One pulse: the values a decoration's layer moves between, and the static value it shows otherwise.
struct MacMotionPulse: Equatable {
    /// Opacity shown when not animating (0 hides the decoration).
    var restOpacity: Float
    var fromOpacity: Float
    var toOpacity: Float
    var fromScale: CGFloat = 1
    var toScale: CGFloat = 1
    /// Vertical offset in points, SwiftUI direction (negative is up).
    var fromOffsetY: CGFloat = 0
    var toOffsetY: CGFloat = 0
    /// One way, in seconds; the pulse autoreverses (SwiftUI `.easeInOut(duration:)` +
    /// The pulse runs in the render server and autoreverses.
    var period: CFTimeInterval
}

/// The repeating decorations Desk draws on macOS.
enum MacMotionDecoration: Equatable {
    /// A border inside the bounds whose opacity pulses (the `strokeBorder` look).
    case pulsingBorder(cornerRadius: CGFloat, lineWidth: CGFloat, pulse: MacMotionPulse)
    /// A filled circle centred in the bounds (a status dot, a halo).
    case pulsingDisc(diameter: CGFloat, pulse: MacMotionPulse)
    /// Dots in a row, centred, each starting `stagger` seconds after the previous one.
    case bouncingDots(count: Int, diameter: CGFloat, spacing: CGFloat, stagger: CFTimeInterval, pulse: MacMotionPulse)
    /// A soft band sweeping left to right (linear, no reverse), clipped to a rounded rectangle. Nothing
    /// is drawn while not animating.
    case shimmer(cornerRadius: CGFloat, minimumBandWidth: CGFloat, bandFraction: CGFloat, period: CFTimeInterval)
}

/// SwiftUI face of `MacMotionLayerView`. `isAnimated` is ANDed with the environment's Reduce Motion.
/// `color` is the decoration's full colour (a shimmer's band colour includes its alpha).
struct MacMotionDecorationView: NSViewRepresentable {
    let decoration: MacMotionDecoration
    let color: Color
    let isAnimated: Bool

    func makeNSView(context: Context) -> MacMotionLayerView {
        MacMotionLayerView()
    }

    func updateNSView(_ view: MacMotionLayerView, context: Context) {
        view.update(
            decoration: decoration,
            color: color.resolve(in: context.environment).cgColor,
            isAnimated: isAnimated && !context.environment.accessibilityReduceMotion
        )
    }

    static func dismantleNSView(_ view: MacMotionLayerView, coordinator: ()) {
        view.stopMotion()
    }
}

/// Layer-backed host for one `MacMotionDecoration`. Invisible to hit testing and accessibility.
final class MacMotionLayerView: NSView {
    /// Key of every repeating animation this view adds (one per animated layer).
    static let motionKey = "desk.motion"

    private(set) var decoration: MacMotionDecoration?
    private(set) var color: CGColor = CGColor(gray: 0, alpha: 0)
    private(set) var isAnimated = false

    /// Layers whose opacity / transform pulse (border, disc, dots).
    private var pulseLayers: [CALayer] = []
    /// Shimmer: the clipping container and its sweeping band.
    private var shimmerClip: CALayer?
    private var shimmerBand: CAGradientLayer?
    /// Size the current motion was built for; the shimmer restarts when the width changes.
    private var motionSize: CGSize = .zero

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    // Sublayer geometry follows the view: top-left origin like SwiftUI, so offsets keep their sign.
    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    // MARK: - Inputs

    func update(decoration: MacMotionDecoration, color: CGColor, isAnimated: Bool) {
        let rebuild = decoration != self.decoration
        let recolor = color != self.color
        guard rebuild || recolor || isAnimated != self.isAnimated else { return }
        self.decoration = decoration
        self.color = color
        self.isAnimated = isAnimated
        if rebuild {
            rebuildLayers()
        } else if recolor {
            withoutActions { applyColor() }
        }
        syncMotion()
    }

    /// Removes every animation for good (`dismantleNSView`).
    func stopMotion() {
        isAnimated = false
        syncMotion()
    }

    /// Repeating animations attached right now (0 when stopped). Used by the headless check.
    var runningMotionCount: Int {
        allDecorationLayers.reduce(0) { $0 + ($1.animation(forKey: Self.motionKey) == nil ? 0 : 1) }
    }

    // MARK: - AppKit lifecycle

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateContentsScale()
        syncMotion()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateContentsScale()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        relayout()
    }

    override func layout() {
        super.layout()
        relayout()
    }

    // MARK: - Layers

    private var allDecorationLayers: [CALayer] {
        pulseLayers + [shimmerBand].compactMap { $0 }
    }

    private func rebuildLayers() {
        withoutActions {
            for sublayer in pulseLayers { sublayer.removeFromSuperlayer() }
            shimmerClip?.removeFromSuperlayer()
            pulseLayers = []
            shimmerClip = nil
            shimmerBand = nil
            motionSize = .zero
            guard let host = layer, let decoration else { return }

            switch decoration {
            case .pulsingBorder(let cornerRadius, let lineWidth, let pulse):
                let ring = CALayer()
                ring.cornerRadius = cornerRadius
                ring.cornerCurve = .continuous
                ring.borderWidth = lineWidth
                ring.opacity = pulse.restOpacity
                pulseLayers = [ring]
            case .pulsingDisc(let diameter, let pulse):
                pulseLayers = [Self.disc(diameter: diameter, pulse: pulse)]
            case .bouncingDots(let count, let diameter, _, _, let pulse):
                pulseLayers = (0..<max(0, count)).map { _ in Self.disc(diameter: diameter, pulse: pulse) }
            case .shimmer(let cornerRadius, _, _, _):
                let clip = CALayer()
                clip.masksToBounds = true
                clip.cornerRadius = cornerRadius
                clip.cornerCurve = .continuous
                let band = CAGradientLayer()
                band.startPoint = CGPoint(x: 0, y: 0.5)
                band.endPoint = CGPoint(x: 1, y: 0.5)
                band.isHidden = true
                clip.addSublayer(band)
                shimmerClip = clip
                shimmerBand = band
            }
            for sublayer in pulseLayers { host.addSublayer(sublayer) }
            if let shimmerClip { host.addSublayer(shimmerClip) }
            applyColor()
            updateContentsScale()
            layoutDecorationLayers()
        }
    }

    private static func disc(diameter: CGFloat, pulse: MacMotionPulse) -> CALayer {
        let disc = CALayer()
        disc.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
        disc.cornerRadius = diameter / 2
        disc.opacity = pulse.restOpacity
        disc.transform = Self.restTransform(pulse)
        return disc
    }

    /// The static frame of a pulse: its "from" scale and offset (what SwiftUI showed before the pulse).
    private static func restTransform(_ pulse: MacMotionPulse) -> CATransform3D {
        transform(offsetY: pulse.fromOffsetY, scale: pulse.fromScale)
    }

    /// Offset then scale about the layer's centre (SwiftUI `.scaleEffect` + `.offset`).
    private static func transform(offsetY: CGFloat, scale: CGFloat) -> CATransform3D {
        CATransform3DScale(CATransform3DMakeTranslation(0, offsetY, 0), scale, scale, 1)
    }

    private func applyColor() {
        guard let decoration else { return }
        switch decoration {
        case .pulsingBorder:
            pulseLayers.forEach { $0.borderColor = color }
        case .pulsingDisc, .bouncingDots:
            pulseLayers.forEach { $0.backgroundColor = color }
        case .shimmer:
            let clear = color.copy(alpha: 0) ?? CGColor(gray: 0, alpha: 0)
            shimmerBand?.colors = [clear, color, clear]
        }
    }

    private func updateContentsScale() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        withoutActions {
            for sublayer in allDecorationLayers + [shimmerClip].compactMap({ $0 }) {
                sublayer.contentsScale = scale
            }
        }
    }

    private func relayout() {
        withoutActions { layoutDecorationLayers() }
        // The shimmer's sweep distance depends on the width: restart it when that changes.
        if case .shimmer = decoration, runningMotionCount > 0, bounds.size.width != motionSize.width {
            removeMotion()
        }
        syncMotion()
    }

    private func layoutDecorationLayers() {
        guard let decoration else { return }
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        switch decoration {
        case .pulsingBorder:
            pulseLayers.first?.frame = bounds
        case .pulsingDisc:
            pulseLayers.first?.position = center
        case .bouncingDots(let count, let diameter, let spacing, _, _):
            let total = CGFloat(count) * diameter + CGFloat(max(0, count - 1)) * spacing
            var x = center.x - total / 2 + diameter / 2
            for dot in pulseLayers {
                dot.position = CGPoint(x: x, y: center.y)
                x += diameter + spacing
            }
        case .shimmer(_, let minimumBandWidth, let bandFraction, _):
            shimmerClip?.frame = bounds
            let bandWidth = Self.shimmerBandWidth(for: bounds.width, minimum: minimumBandWidth, fraction: bandFraction)
            // Model position is the start of the sweep (fully left of the card).
            shimmerBand?.frame = CGRect(x: -bandWidth, y: 0, width: bandWidth, height: bounds.height)
        }
    }

    private static func shimmerBandWidth(for width: CGFloat, minimum: CGFloat, fraction: CGFloat) -> CGFloat {
        max(minimum, width * fraction)
    }

    // MARK: - Motion

    /// Attaches the animations when they should run and are missing; removes them otherwise.
    private func syncMotion() {
        let shouldRun = isAnimated && window != nil && !bounds.isEmpty && decoration != nil
        if shouldRun {
            if runningMotionCount == 0 { addMotion() }
        } else {
            removeMotion()
        }
    }

    private func addMotion() {
        guard let decoration, let host = layer else { return }
        let now = host.convertTime(CACurrentMediaTime(), from: nil)
        motionSize = bounds.size
        switch decoration {
        case .pulsingBorder(_, _, let pulse), .pulsingDisc(_, let pulse):
            pulseLayers.first?.add(Self.pulseAnimation(pulse, beginTime: now), forKey: Self.motionKey)
        case .bouncingDots(_, _, _, let stagger, let pulse):
            for (index, dot) in pulseLayers.enumerated() {
                dot.add(Self.pulseAnimation(pulse, beginTime: now + Double(index) * stagger), forKey: Self.motionKey)
            }
        case .shimmer(_, let minimumBandWidth, let bandFraction, let period):
            guard let band = shimmerBand else { return }
            let bandWidth = Self.shimmerBandWidth(for: bounds.width, minimum: minimumBandWidth, fraction: bandFraction)
            withoutActions { band.isHidden = false }
            let sweep = CABasicAnimation(keyPath: "position.x")
            sweep.fromValue = -bandWidth / 2
            sweep.toValue = bounds.width + bandWidth / 2
            sweep.duration = period
            sweep.repeatCount = .infinity
            sweep.timingFunction = CAMediaTimingFunction(name: .linear)
            sweep.beginTime = now
            sweep.isRemovedOnCompletion = false
            band.add(sweep, forKey: Self.motionKey)
        }
    }

    private func removeMotion() {
        for sublayer in allDecorationLayers {
            sublayer.removeAnimation(forKey: Self.motionKey)
        }
        withoutActions { shimmerBand?.isHidden = true }
    }

    /// Opacity (and the transform when scale or vertical offset move), eased in and out, autoreversing
    /// forever. Scale and offset are one composed `transform` animation, so neither overrides the other.
    private static func pulseAnimation(_ pulse: MacMotionPulse, beginTime: CFTimeInterval) -> CAAnimation {
        func part(_ keyPath: String, _ from: Any, _ to: Any) -> CABasicAnimation {
            let animation = CABasicAnimation(keyPath: keyPath)
            animation.fromValue = from
            animation.toValue = to
            // A grouped animation needs its own duration (0 would mean the 0.25 s default).
            animation.duration = pulse.period
            return animation
        }
        var parts = [part("opacity", pulse.fromOpacity, pulse.toOpacity)]
        if pulse.fromScale != pulse.toScale || pulse.fromOffsetY != pulse.toOffsetY {
            parts.append(part(
                "transform",
                NSValue(caTransform3D: restTransform(pulse)),
                NSValue(caTransform3D: transform(offsetY: pulse.toOffsetY, scale: pulse.toScale))
            ))
        }
        let group = CAAnimationGroup()
        group.animations = parts
        group.duration = pulse.period
        group.autoreverses = true
        group.repeatCount = .infinity
        group.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        group.beginTime = beginTime
        // Before a staggered start, show the "from" frame (SwiftUI's `.delay` look).
        group.fillMode = .backwards
        group.isRemovedOnCompletion = false
        return group
    }

    private func withoutActions(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }
}
