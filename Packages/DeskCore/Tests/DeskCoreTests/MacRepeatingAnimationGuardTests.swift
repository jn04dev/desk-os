import Foundation
import Testing

/// JND-120 regression guard: no SwiftUI repeating animation on macOS.
///
/// In 1.4.9 a working Space burned 80-90 % CPU on a 120 Hz Mac: any running SwiftUI `repeatForever`
/// animation makes the window's `NSHostingView` lay out and re-render its whole DisplayList every
/// display frame, and the Feed renders up to 150 rows eagerly in the same window (see
/// `MacFeedRowStackGuardTests`). The live status card, the cross-Space blocker banner and the optimistic
/// Sending bubble now pulse through Core Animation (`MacMotionDecorationView`), which runs in the render
/// server without waking SwiftUI. These tests fail if a SwiftUI repeating animation comes back.
@Suite("macOS repeating decorations use Core Animation, never SwiftUI repeatForever (JND-120)")
struct MacRepeatingAnimationGuardTests {
    private static let feedView = "DeskMacApp/Views/MacFeedView.swift"
    private static let bannerView = "DeskMacApp/Views/MacCrossSpaceBlockerBanner.swift"

    /// SwiftUI animations that run forever on the hosting view's frame clock. A `phaseAnimator` with no
    /// `trigger:` cycles forever too; it is checked separately.
    private static let swiftUIRepeatingPatterns = [
        #"\.repeatForever\b"#,
        #"\brepeating:\s*true\b"#,
        #"\bMacRepeatingPulse\b"#,
    ]

    private static func repeatingMatches(in source: String) -> [String] {
        var matches = swiftUIRepeatingPatterns.filter { source.range(of: $0, options: .regularExpression) != nil }
        var searchStart = source.startIndex
        while let call = source.range(of: #"\bphaseAnimator\s*\("#, options: .regularExpression, range: searchStart..<source.endIndex) {
            let header = source[call.lowerBound...].prefix(while: { $0 != "{" })
            if !header.contains("trigger:") {
                matches.append("phaseAnimator without trigger:")
            }
            searchStart = call.upperBound
        }
        return matches
    }

    @Test(
        "The three pulsing views contain no SwiftUI repeating animation and use the Core Animation decoration",
        arguments: [
            ("MacFeedLiveStatusCard", "DeskMacApp/Views/MacFeedView.swift"),
            ("MacFeedOptimisticBubbleView", "DeskMacApp/Views/MacFeedView.swift"),
            ("MacCrossSpaceBlockerBanner", "DeskMacApp/Views/MacCrossSpaceBlockerBanner.swift"),
        ]
    )
    func pulsingViewsUseCoreAnimation(name: String, path: String) throws {
        let body = try MacSourceGuard.structSource(named: name, in: path)
        #expect(Self.repeatingMatches(in: body).isEmpty, "\(name) must not use a SwiftUI repeating animation")
        #expect(body.contains("MacMotionDecorationView("), "\(name) should draw its pulse with MacMotionDecorationView")
    }

    @Test("No file in DeskMacApp uses a SwiftUI repeating animation")
    func noRepeatingSwiftUIAnimationAnywhereOnMac() throws {
        let files = try MacSourceGuard.swiftFiles(under: "DeskMacApp")
        #expect(files.contains(Self.feedView))
        for file in files {
            let matches = Self.repeatingMatches(in: try MacSourceGuard.strippedSource(file))
            #expect(matches.isEmpty, "\(file) uses \(matches); use MacMotionDecorationView (Core Animation) instead")
        }
    }

    @Test("Every frame-rate TimelineView on macOS can pause")
    func frameRateTimelinesCanPause() throws {
        for file in try MacSourceGuard.swiftFiles(under: "DeskMacApp") {
            let source = try MacSourceGuard.strippedSource(file)
            var searchStart = source.startIndex
            while let match = source.range(of: #"TimelineView\s*\(\s*\.animation\b"#, options: .regularExpression, range: searchStart..<source.endIndex) {
                let call = source[match.lowerBound...].prefix(200)
                let header = call.prefix(while: { $0 != "{" })
                #expect(header.contains("paused:"), "\(file): TimelineView(.animation) must pass paused: so it stops once settled")
                searchStart = match.upperBound
            }
        }
    }

    @Test("Repeating decorations are gated by the shared visibility rule")
    func pulsesAreGatedByVisibility() throws {
        for (name, path) in [("MacFeedLiveStatusCard", Self.feedView), ("MacFeedOptimisticBubbleView", Self.feedView), ("MacCrossSpaceBlockerBanner", Self.bannerView)] {
            let body = try MacSourceGuard.structSource(named: name, in: path)
            #expect(body.contains("allowsRepeatingAnimation(reduceMotion:"), "\(name) must gate motion with DeskSurfaceVisibility")
        }
    }
}
