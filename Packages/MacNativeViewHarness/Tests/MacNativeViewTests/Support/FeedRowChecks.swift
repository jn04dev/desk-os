import AppKit
import DeskCore
import SwiftUI
import XCTest

struct FeedStepSummary {
    let textWidth: CGFloat
    let totalTextHeight: CGFloat
}

extension XCTestCase {
    /// Asserts, for every Feed text view: its laid-out text fits its frame, it clips to its frame, its
    /// text container is as wide as its frame, and neither its frame nor its drawn text reaches into
    /// the next row.
    @MainActor
    @discardableResult
    func checkFeedRows(
        _ step: String,
        _ hosted: HostedWindow<some View>,
        count: Int = FeedFixtures.messages.count,
        line: UInt = #line
    ) -> FeedStepSummary {
        let views = hosted.textViews
        XCTAssertEqual(views.count, count, "[\(step)] one text view per message", line: line)
        var maxOverflow: CGFloat = 0
        var total: CGFloat = 0
        for (index, view) in views.enumerated() {
            guard let container = view.textContainer, let layout = view.layoutManager else {
                XCTFail("[\(step)] row \(index) has no TextKit 1 layout", line: line)
                continue
            }
            layout.ensureLayout(for: container)
            let used = layout.usedRect(for: container).height
            let frame = MacHarness.windowFrame(of: view)
            total += frame.height
            maxOverflow = max(maxOverflow, used - frame.height)
            XCTAssertTrue(view.clipsToBounds, "[\(step)] row \(index) must clip to its frame", line: line)
            XCTAssertEqual(container.containerSize.width, view.frame.width, accuracy: 0.5, "[\(step)] row \(index) text container width", line: line)
            if index + 1 < views.count {
                let next = MacHarness.windowFrame(of: views[index + 1])
                XCTAssertGreaterThanOrEqual(frame.minY, next.maxY, "[\(step)] row \(index) frame overlaps row \(index + 1)", line: line)
                // Text runs downward from the top of the frame (window coordinates grow upward).
                let drawnBottom = frame.maxY - used
                XCTAssertGreaterThanOrEqual(drawnBottom, next.maxY, "[\(step)] row \(index) text draws into row \(index + 1)", line: line)
            }
        }
        XCTAssertEqual(maxOverflow, 0, "[\(step)] text is taller than its frame", line: line)
        let widest = views.map(\.frame.width).max() ?? 0
        print("[native-view harness] \(step): views=\(views.count) width=\(widest)pt totalHeight=\(total)pt maxOverflow=\(maxOverflow)pt")
        return FeedStepSummary(textWidth: widest, totalTextHeight: total)
    }
}
