import QuartzCore
import SwiftUI
import UIKit

// Repeating decorations drawn by Core Animation, never by SwiftUI: the iOS port of
// `DeskMacApp/Views/MacMotionDecorationView.swift` (JND-120).
//
// A running SwiftUI `repeatForever` animation makes the hosting view update its DisplayList on every
// display frame (up to 120 Hz on ProMotion), and the eager 150-row Feed lives in that same hosting view.
// Here each animation is committed once and then runs in the render server, so neither the app process
// nor SwiftUI does any per-frame work. One SwiftUI repeating animation left anywhere on screen brings the
// frame loop back, so every repeating decoration in the app must come through this file.
//
// Lifecycle: an animation is attached only while `isAnimated` is true AND the view is in a window with a
// non-empty size. Turning `isAnimated` off, leaving the window and `dismantleUIView` all remove it, and the
// layers then show the decoration's exact static state. This file depends on nothing but UIKit, QuartzCore
// and SwiftUI so the iOS native-view harness can drive it.

/// One pulse: the values a decoration's layer moves between, and the static value it shows otherwise.
struct MotionPulse: Equatable {
    /// Opacity shown when not animating (0 hides the decoration).
    var restOpacity: Float
    var fromOpacity: Float
    var toOpacity: Float
    var fromScale: CGFloat = 1
    var toScale: CGFloat = 1
    /// Vertical offset in points (negative is up).
    var fromOffsetY: CGFloat = 0
    var toOffsetY: CGFloat = 0
    /// One-way duration in seconds. The pulse autoreverses.
    var period: CFTimeInterval
}

/// The repeating decorations Desk draws on iOS.
enum MotionDecoration: Equatable {
    /// A border inside the bounds whose opacity pulses (the `strokeBorder` look).
    case pulsingBorder(cornerRadius: CGFloat, lineWidth: CGFloat, pulse: MotionPulse)
    /// A filled circle centred in the bounds (a status dot, a halo).
    case pulsingDisc(diameter: CGFloat, pulse: MotionPulse)
    /// A filled capsule covering the bounds (a count badge).
    case pulsingPill(pulse: MotionPulse)
    /// Dots in a row, centred, each starting `stagger` seconds after the previous one.
    case bouncingDots(count: Int, diameter: CGFloat, spacing: CGFloat, stagger: CFTimeInterval, pulse: MotionPulse)
    /// A soft band sweeping left to right (linear, no reverse), clipped to a rounded rectangle. Nothing
    /// is drawn while not animating.
    case shimmer(cornerRadius: CGFloat, minimumBandWidth: CGFloat, bandFraction: CGFloat, period: CFTimeInterval)
}

/// SwiftUI face of `MotionLayerView`. `isAnimated` is ANDed with the environment's Reduce Motion.
/// `color` is the decoration's full colour (a shimmer's band colour includes its alpha).
struct MotionDecorationView: UIViewRepresentable {
    let decoration: MotionDecoration
    let color: Color
    let isAnimated: Bool

    func makeUIView(context: Context) -> MotionLayerView {
        MotionLayerView(frame: .zero)
    }

    func updateUIView(_ view: MotionLayerView, context: Context) {
        view.update(
            decoration: decoration,
            color: color.resolve(in: context.environment).cgColor,
            isAnimated: isAnimated && !context.environment.accessibilityReduceMotion
        )
    }

    static func dismantleUIView(_ view: MotionLayerView, coordinator: ()) {
        view.stopMotion()
    }
}

/// Host for one `MotionDecoration`. Invisible to touches and accessibility.
final class MotionLayerView: UIView {
    /// Key of every repeating animation this view adds (one per animated layer).
    static let motionKey = "desk.motion"

    private var decoration: MotionDecoration?
    private var color = CGColor(gray: 0, alpha: 0)
    private var isAnimated = false

    /// Layers whose opacity / transform pulse (border, disc, pill, dots).
    private(set) var pulseLayers: [CALayer] = []
    /// Shimmer: the clipping container and its sweeping band.
    private var shimmerClip: CALayer?
    private var shimmerBand: CAGradientLayer?
    /// Width the running shimmer was built for: its sweep distance depends on it.
    private var motionWidth: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(restartMotion),
            name: UIApplication.willEnterForegroundNotification,
            object: nil
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    // MARK: - Inputs

    func update(decoration: MotionDecoration, color: CGColor, isAnimated: Bool) {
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

    /// Removes every animation for good (`dismantleUIView`).
    func stopMotion() {
        isAnimated = false
        syncMotion()
    }

    /// Repeating animations attached right now (0 when stopped). Used by the iOS native-view harness.
    var runningMotionCount: Int {
        animatedLayers.reduce(0) { $0 + ($1.animation(forKey: Self.motionKey) == nil ? 0 : 1) }
    }

    // MARK: - UIKit lifecycle

    override func didMoveToWindow() {
        super.didMoveToWindow()
        syncMotion()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        withoutActions { layoutDecorationLayers() }
        if case .shimmer = decoration, bounds.width != motionWidth {
            removeMotion()
        }
        syncMotion()
    }

    /// iOS can drop layer animations while the app is in the background, so start them afresh on return.
    @objc private func restartMotion() {
        removeMotion()
        syncMotion()
    }

    // MARK: - Layers

    private var animatedLayers: [CALayer] {
        pulseLayers + [shimmerBand].compactMap { $0 }
    }

    private func rebuildLayers() {
        withoutActions {
            for sublayer in pulseLayers { sublayer.removeFromSuperlayer() }
            shimmerClip?.removeFromSuperlayer()
            pulseLayers = []
            shimmerClip = nil
            shimmerBand = nil
            guard let decoration else { return }

            switch decoration {
            case .pulsingBorder(let cornerRadius, let lineWidth, let pulse):
                let ring = Self.pulseLayer(pulse)
                ring.cornerRadius = cornerRadius
                ring.cornerCurve = .continuous
                ring.borderWidth = lineWidth
                pulseLayers = [ring]
            case .pulsingDisc(_, let pulse), .pulsingPill(let pulse):
                pulseLayers = [Self.pulseLayer(pulse)]
            case .bouncingDots(let count, _, _, _, let pulse):
                pulseLayers = (0..<max(0, count)).map { _ in Self.pulseLayer(pulse) }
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
            for sublayer in pulseLayers { layer.addSublayer(sublayer) }
            if let shimmerClip { layer.addSublayer(shimmerClip) }
            applyColor()
            layoutDecorationLayers()
        }
    }

    /// A layer showing the static frame of a pulse: its "from" scale and offset at the rest opacity.
    private static func pulseLayer(_ pulse: MotionPulse) -> CALayer {
        let layer = CALayer()
        layer.opacity = pulse.restOpacity
        layer.transform = transform(offsetY: pulse.fromOffsetY, scale: pulse.fromScale)
        return layer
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
        case .pulsingDisc, .pulsingPill, .bouncingDots:
            pulseLayers.forEach { $0.backgroundColor = color }
        case .shimmer:
            let clear = color.copy(alpha: 0) ?? CGColor(gray: 0, alpha: 0)
            shimmerBand?.colors = [clear, color, clear]
        }
    }

    private func layoutDecorationLayers() {
        guard let decoration else { return }
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        switch decoration {
        case .pulsingBorder:
            pulseLayers.first?.frame = bounds
        case .pulsingDisc(let diameter, _):
            if let disc = pulseLayers.first {
                Self.placeDisc(disc, diameter: diameter, at: center)
            }
        case .pulsingPill:
            // Bounds and position, not frame: a layer whose transform is scaled has no usable frame.
            pulseLayers.first?.bounds = CGRect(origin: .zero, size: bounds.size)
            pulseLayers.first?.position = center
            pulseLayers.first?.cornerRadius = min(bounds.width, bounds.height) / 2
        case .bouncingDots(let count, let diameter, let spacing, _, _):
            let total = CGFloat(count) * diameter + CGFloat(max(0, count - 1)) * spacing
            var x = center.x - total / 2 + diameter / 2
            for dot in pulseLayers {
                Self.placeDisc(dot, diameter: diameter, at: CGPoint(x: x, y: center.y))
                x += diameter + spacing
            }
        case .shimmer(_, let minimumBandWidth, let bandFraction, _):
            shimmerClip?.frame = bounds
            let bandWidth = max(minimumBandWidth, bounds.width * bandFraction)
            // Model position is the start of the sweep (fully left of the card).
            shimmerBand?.frame = CGRect(x: -bandWidth, y: 0, width: bandWidth, height: bounds.height)
        }
    }

    private static func placeDisc(_ disc: CALayer, diameter: CGFloat, at center: CGPoint) {
        disc.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
        disc.cornerRadius = diameter / 2
        disc.position = center
    }

    // MARK: - Motion

    /// Attaches the animations when they should run and are missing; removes them otherwise.
    private func syncMotion() {
        if isAnimated, window != nil, !bounds.isEmpty, decoration != nil {
            if runningMotionCount == 0 { addMotion() }
        } else {
            removeMotion()
        }
    }

    private func addMotion() {
        guard let decoration else { return }
        let now = layer.convertTime(CACurrentMediaTime(), from: nil)
        switch decoration {
        case .pulsingBorder(_, _, let pulse), .pulsingDisc(_, let pulse), .pulsingPill(let pulse):
            pulseLayers.first?.add(Self.pulseAnimation(pulse, beginTime: now), forKey: Self.motionKey)
        case .bouncingDots(_, _, _, let stagger, let pulse):
            for (index, dot) in pulseLayers.enumerated() {
                dot.add(Self.pulseAnimation(pulse, beginTime: now + Double(index) * stagger), forKey: Self.motionKey)
            }
        case .shimmer(_, _, _, let period):
            guard let band = shimmerBand else { return }
            motionWidth = bounds.width
            withoutActions { band.isHidden = false }
            let sweep = CABasicAnimation(keyPath: "position.x")
            sweep.fromValue = -band.bounds.width / 2
            sweep.toValue = bounds.width + band.bounds.width / 2
            sweep.duration = period
            sweep.repeatCount = .infinity
            sweep.timingFunction = CAMediaTimingFunction(name: .linear)
            sweep.beginTime = now
            sweep.isRemovedOnCompletion = false
            band.add(sweep, forKey: Self.motionKey)
        }
    }

    private func removeMotion() {
        for sublayer in animatedLayers {
            sublayer.removeAnimation(forKey: Self.motionKey)
        }
        withoutActions { shimmerBand?.isHidden = true }
    }

    /// Opacity (and the transform when scale or vertical offset move), eased in and out, autoreversing
    /// forever. Scale and offset are one composed `transform` animation, so neither overrides the other.
    private static func pulseAnimation(_ pulse: MotionPulse, beginTime: CFTimeInterval) -> CAAnimation {
        func part(_ keyPath: String, _ from: Any, _ to: Any) -> CABasicAnimation {
            let animation = CABasicAnimation(keyPath: keyPath)
            animation.fromValue = from
            animation.toValue = to
            // A grouped animation needs its own duration (0 would mean the 0.25 s default).
            animation.duration = pulse.period
            return animation
        }
        var parts: [CAAnimation] = [part("opacity", pulse.fromOpacity, pulse.toOpacity)]
        if pulse.fromScale != pulse.toScale || pulse.fromOffsetY != pulse.toOffsetY {
            parts.append(part(
                "transform",
                NSValue(caTransform3D: transform(offsetY: pulse.fromOffsetY, scale: pulse.fromScale)),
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
