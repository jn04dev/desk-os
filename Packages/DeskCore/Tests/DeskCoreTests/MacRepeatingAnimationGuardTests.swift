import Foundation
import Testing

/// JND-120 regression guard: no SwiftUI repeating animation on macOS or iOS.
///
/// In 1.4.9 a working Space burned 80-90 % CPU on a 120 Hz Mac: any running SwiftUI `repeatForever`
/// animation makes the window's `NSHostingView` lay out and re-render its whole DisplayList every
/// display frame, and the Feed renders up to 150 rows eagerly in the same window (see
/// `MacFeedRowStackGuardTests`). The live status card, the cross-Space blocker banner and the optimistic
/// Sending bubble now pulse through Core Animation (`MacMotionDecorationView`), which runs in the render
/// server without waking SwiftUI. The iPhone app draws the same decorations, plus its header halo, queue
/// badge and blocked dot, with `MotionDecorationView`. One SwiftUI repeating animation anywhere on screen
/// brings the whole frame loop back, so these tests fail if one appears in either app.
@Suite("Repeating decorations use Core Animation, never SwiftUI repeatForever (JND-120)")
struct MacRepeatingAnimationGuardTests {
    private static let feedView = "DeskMacApp/Views/MacFeedView.swift"
    private static let bannerView = "DeskMacApp/Views/MacCrossSpaceBlockerBanner.swift"
    private static let iosFeedView = "DeskApp/Views/FeedTabView.swift"

    /// SwiftUI animations that run forever on the hosting view's frame clock. A `phaseAnimator` with no
    /// `trigger:` cycles forever too; it is checked separately.
    private static let swiftUIRepeatingPatterns = [
        #"\.repeatForever\b"#,
        #"\brepeating:\s*true\b"#,
        #"\b(Mac|Desk)RepeatingPulse\b"#,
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

    /// Every view that pulses, with the file it lives in and the Core Animation view it must use.
    private static let pulsingViews = [
        ("MacFeedLiveStatusCard", feedView, "MacMotionDecorationView("),
        ("MacFeedOptimisticBubbleView", feedView, "MacMotionDecorationView("),
        ("MacCrossSpaceBlockerBanner", bannerView, "MacMotionDecorationView("),
        ("FeedLiveStatusCard", iosFeedView, "MotionDecorationView("),
        ("FeedOptimisticBubbleView", iosFeedView, "MotionDecorationView("),
        ("CrossSpaceBlockerBanner", "DeskApp/Views/CrossSpaceBlockerBanner.swift", "MotionDecorationView("),
        ("MainWorkspaceView", "DeskApp/Views/MainWorkspaceView.swift", "MotionDecorationView("),
    ]

    @Test(
        "The pulsing views contain no SwiftUI repeating animation and use the Core Animation decoration",
        arguments: pulsingViews
    )
    func pulsingViewsUseCoreAnimation(name: String, path: String, decoration: String) throws {
        let body = try MacSourceGuard.structSource(named: name, in: path)
        #expect(Self.repeatingMatches(in: body).isEmpty, "\(name) must not use a SwiftUI repeating animation")
        #expect(body.contains(decoration), "\(name) should draw its pulse with \(decoration)...)")
    }

    @Test(
        "No app file uses a SwiftUI repeating animation",
        arguments: [("DeskMacApp", feedView), ("DeskApp", iosFeedView)]
    )
    func noRepeatingSwiftUIAnimationAnywhere(folder: String, knownFile: String) throws {
        let files = try MacSourceGuard.swiftFiles(under: folder)
        #expect(files.contains(knownFile))
        for file in files {
            let matches = Self.repeatingMatches(in: try MacSourceGuard.strippedSource(file))
            #expect(matches.isEmpty, "\(file) uses \(matches); draw it with Core Animation instead")
        }
    }

    @Test("Every frame-rate TimelineView can pause", arguments: ["DeskMacApp", "DeskApp"])
    func frameRateTimelinesCanPause(folder: String) throws {
        for file in try MacSourceGuard.swiftFiles(under: folder) {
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

    @Test("Repeating decorations are gated by the shared visibility rule", arguments: pulsingViews)
    func pulsesAreGatedByVisibility(name: String, path: String, decoration: String) throws {
        let body = try MacSourceGuard.structSource(named: name, in: path)
        #expect(body.contains("allowsRepeatingAnimation(reduceMotion:"), "\(name) must gate motion with DeskSurfaceVisibility")
    }
}
