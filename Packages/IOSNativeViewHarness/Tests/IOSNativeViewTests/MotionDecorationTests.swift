@testable import IOSNativeViews
import SwiftUI
import UIKit
import XCTest

/// The Core Animation decorations behind Desk's working pulses: when their animations run, and that they
/// come back after everything that can remove them. The real `MotionLayerView` sits in a real window.
@MainActor
final class MotionDecorationTests: XCTestCase {
    private let red = CGColor(red: 1, green: 0, blue: 0, alpha: 1)
    private let blue = CGColor(red: 0, green: 0, blue: 1, alpha: 1)
    private let dots = MotionDecoration.bouncingDots(
        count: 3,
        diameter: 5.5,
        spacing: 3.5,
        stagger: 0.16,
        pulse: MotionPulse(restOpacity: 0.35, fromOpacity: 0.35, toOpacity: 1, fromOffsetY: 1, toOffsetY: -3, period: 0.6)
    )

    private func makeWindow() -> UIWindow {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.isHidden = false
        return window
    }

    func testMotionRunsOnlyWhileAnimatedAndInAWindow() {
        let window = makeWindow()
        defer { window.isHidden = true }
        let view = MotionLayerView(frame: CGRect(x: 0, y: 0, width: 24, height: 18))

        view.update(decoration: dots, color: red, isAnimated: true)
        XCTAssertEqual(view.runningMotionCount, 0, "no motion outside a window")
        window.addSubview(view)
        XCTAssertEqual(view.runningMotionCount, 3, "one animation per dot once in a window")
        view.update(decoration: dots, color: red, isAnimated: false)
        XCTAssertEqual(view.runningMotionCount, 0, "Reduce Motion, Low Power Mode or a hidden tab stop it")
        view.update(decoration: dots, color: red, isAnimated: true)
        XCTAssertEqual(view.runningMotionCount, 3, "and it starts again")
        view.removeFromSuperview()
        XCTAssertEqual(view.runningMotionCount, 0, "a full-screen cover takes the view out of the window")
        window.addSubview(view)
        XCTAssertEqual(view.runningMotionCount, 3, "motion returns with the window")
        view.stopMotion()
        XCTAssertEqual(view.runningMotionCount, 0)
    }

    func testMotionRestartsWhenTheAppReturnsToTheForeground() {
        let window = makeWindow()
        defer { window.isHidden = true }
        let view = MotionLayerView(frame: CGRect(x: 0, y: 0, width: 24, height: 18))
        window.addSubview(view)
        view.update(decoration: dots, color: red, isAnimated: true)

        view.pulseLayers.forEach { $0.removeAllAnimations() }
        XCTAssertEqual(view.runningMotionCount, 0)
        NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        XCTAssertEqual(view.runningMotionCount, 3)

        view.update(decoration: dots, color: red, isAnimated: false)
        NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        XCTAssertEqual(view.runningMotionCount, 0, "a stopped decoration stays stopped")
    }

    func testPaletteChangeRecoloursWithoutRestartingTheMotion() throws {
        let window = makeWindow()
        defer { window.isHidden = true }
        let view = MotionLayerView(frame: CGRect(x: 0, y: 0, width: 200, height: 50))
        window.addSubview(view)
        let border = MotionDecoration.pulsingBorder(
            cornerRadius: 14,
            lineWidth: 1,
            pulse: MotionPulse(restOpacity: 0.28, fromOpacity: 0.28, toOpacity: 0.56, period: 1.15)
        )
        view.update(decoration: border, color: red, isAnimated: true)
        let ring = try XCTUnwrap(view.pulseLayers.first)
        let begin = try XCTUnwrap(ring.animation(forKey: MotionLayerView.motionKey)).beginTime

        view.update(decoration: border, color: blue, isAnimated: true)
        XCTAssertTrue(view.pulseLayers.first === ring)
        XCTAssertEqual(ring.borderColor, blue)
        XCTAssertEqual(ring.animation(forKey: MotionLayerView.motionKey)?.beginTime, begin)
        XCTAssertEqual(ring.opacity, 0.28, accuracy: 0.001, "the static border shows whenever motion is off")
    }

    func testPillFollowsTheBadgeWidth() throws {
        let window = makeWindow()
        defer { window.isHidden = true }
        let view = MotionLayerView(frame: CGRect(x: 0, y: 0, width: 17, height: 17))
        window.addSubview(view)
        let pill = MotionDecoration.pulsingPill(
            pulse: MotionPulse(restOpacity: 1, fromOpacity: 1, toOpacity: 1, toScale: 1.08, period: 1.4)
        )
        view.update(decoration: pill, color: red, isAnimated: true)
        view.frame.size.width = 24
        view.layoutIfNeeded()

        let layer = try XCTUnwrap(view.pulseLayers.first)
        XCTAssertEqual(layer.bounds.size, CGSize(width: 24, height: 17))
        XCTAssertEqual(layer.position, CGPoint(x: 12, y: 8.5))
        XCTAssertEqual(layer.cornerRadius, 8.5)
        XCTAssertEqual(view.runningMotionCount, 1)
    }

    func testSwiftUIHostStartsAndStopsTheShimmer() throws {
        func root(isAnimated: Bool) -> some View {
            MotionDecorationView(
                decoration: .shimmer(cornerRadius: 14, minimumBandWidth: 64, bandFraction: 0.42, period: 1.55),
                color: .orange.opacity(0.18),
                isAnimated: isAnimated
            )
            .frame(width: 300, height: 50)
        }
        try XCTSkipIf(UIAccessibility.isReduceMotionEnabled, "the simulator has Reduce Motion on")
        let window = makeWindow()
        defer { window.isHidden = true }
        let controller = UIHostingController(rootView: root(isAnimated: true))
        window.rootViewController = controller
        spin()
        let view = try XCTUnwrap(motionView(in: window))
        XCTAssertFalse(view.isUserInteractionEnabled)
        XCTAssertEqual(view.bounds.size, CGSize(width: 300, height: 50))
        XCTAssertEqual(view.runningMotionCount, 1)

        controller.rootView = root(isAnimated: false)
        spin()
        XCTAssertEqual(view.runningMotionCount, 0)
    }

    private func spin() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    }

    private func motionView(in view: UIView) -> MotionLayerView? {
        if let found = view as? MotionLayerView { return found }
        for sub in view.subviews {
            if let found = motionView(in: sub) { return found }
        }
        return nil
    }
}
