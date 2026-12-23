import Foundation
import Testing
@testable import DeskCore

@Suite("The Mac Feed's width while a divider or the window edge is dragged")
struct FeedWidthHoldTests {
    /// The widths the Feed takes for a drag along `lanes`, then its width once the drag has ended.
    private static func drag(_ lanes: some Sequence<Double>, from start: Double, isVisible: Bool = true) -> [Double] {
        var hold = FeedWidthHold()
        var widths = [hold.width(lane: start, isResizing: false, isVisible: isVisible)]
        var last = start
        for lane in lanes {
            widths.append(hold.width(lane: lane, isResizing: true, isVisible: isVisible))
            last = lane
        }
        widths.append(hold.width(lane: last, isResizing: false, isVisible: isVisible))
        return widths
    }

    /// How often one message is laid out along `widths`, with the cache the message views use.
    private static func layouts(_ widths: [Double]) -> Int {
        var cache = FeedTextHeightCache()
        var count = 0
        for width in widths {
            let measured = FeedSelectableTextSizing.measurementWidth(forProposedWidth: width)
            _ = cache.size(contentVersion: 1, width: measured) { width in
                count += 1
                return FeedTextSize(width: width ?? 0, height: 17)
            }
        }
        return count
    }

    @Test("Dragging wider lays the messages out once, at the end")
    func widening() {
        let lanes = stride(from: 505.0, through: 800, by: 5)
        let widths = Self.drag(lanes, from: 500)
        #expect(widths.dropLast().allSatisfy { $0 == 500 })
        #expect(widths.last == 800)
        #expect(Self.layouts([500] + lanes) == 61)
        #expect(Self.layouts(widths) == 2)
    }

    @Test("Dragging narrower goes down in steps and is never wider than the lane")
    func narrowing() {
        let lanes = Array(stride(from: 795.0, through: 500, by: -5))
        let widths = Self.drag(lanes, from: 800)
        #expect(zip(widths.dropFirst(), lanes).allSatisfy { $0 <= $1 })
        #expect(widths.last == 500)
        #expect(Self.layouts([800] + lanes) == 61)
        #expect(Self.layouts(widths) <= 9)
    }

    @Test("Going back and forth over the same few points lays nothing out again")
    func wobble() {
        let lanes = (0..<100).map { 600 - Double($0 % 10) }
        #expect(Set(Self.drag(lanes, from: 600)).count <= 3)
    }

    @Test("A covered Feed waits for the end of the drag")
    func hidden() {
        let widths = Self.drag(stride(from: 795.0, through: 500, by: -5), from: 800, isVisible: false)
        #expect(Set(widths) == [800, 500])
    }

    @Test("Without a drag the Feed always has the lane's width")
    func noDrag() {
        var hold = FeedWidthHold()
        for lane in [900.0, 595, 900, 300, 301.5] {
            #expect(hold.width(lane: lane, isResizing: false, isVisible: true) == lane)
            #expect(hold.width(lane: lane, isResizing: false, isVisible: false) == lane)
        }
        // A drag that is already under way when the Feed first appears.
        var fresh = FeedWidthHold()
        #expect(fresh.width(lane: 640, isResizing: true, isVisible: true) == 640)
    }
}
