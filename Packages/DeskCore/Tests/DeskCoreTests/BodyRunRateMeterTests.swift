import Foundation
import os
import Testing
@testable import DeskCore

@Suite("Body-run rate meter (JND-113 debug overlay)")
struct BodyRunRateMeterTests {
    final class FakeClock: Sendable {
        private let t = OSAllocatedUnfairLock(initialState: 100.0)
        func advance(_ s: Double) { t.withLock { $0 += s } }
        var now: Double { t.withLock { $0 } }
    }

    @Test("Publishes the last completed one-second window, highest rate first")
    func publishesCompletedWindow() {
        let clock = FakeClock()
        let meter = BodyRunRateMeter(now: { clock.now })
        meter.record("Sidebar")
        for _ in 0..<5 { meter.record("Feed") }
        meter.record("Sidebar")
        #expect(meter.rates().isEmpty) // window still open
        clock.advance(1.2)
        #expect(meter.rates() == [
            .init(name: "Feed", perSecond: 5),
            .init(name: "Sidebar", perSecond: 2),
        ])
        // The next window starts empty.
        clock.advance(1.0)
        #expect(meter.rates().isEmpty)
    }

    @Test("A window that went stale (more than two seconds) publishes nothing")
    func staleWindowPublishesNothing() {
        let clock = FakeClock()
        let meter = BodyRunRateMeter(now: { clock.now })
        meter.record("Feed")
        clock.advance(5)
        #expect(meter.rates().isEmpty)
    }
}
