@testable import DeskCore
import Testing

/// How long the "Copied" pill stays up (JND-181). Time is handed in, so nothing here waits on a clock.
@MainActor
@Suite struct CopiedFeedbackTimerTests {
    @Test func oneCopyExpiresOnceAfterTheVisibleDuration() async {
        let sleeper = ManualSleeper()
        let timer = CopiedFeedbackTimer(sleep: sleeper.sleep)
        var expiries = 0

        let task = timer.restart { expiries += 1 }
        #expect(await pollUntil { sleeper.requested.count == 1 })
        #expect(sleeper.requested == [CopiedFeedback.visibleDuration])
        #expect(expiries == 0, "the pill stays up until its time has passed")

        sleeper.wake(0)
        await task.value
        #expect(expiries == 1)
    }

    /// A second copy must get its full time: the first copy's dismissal may already be waking when it lands.
    @Test func aSecondCopyIsNeverCutShortByTheFirstOnesDismissal() async {
        let sleeper = ManualSleeper()
        let timer = CopiedFeedbackTimer(sleep: sleeper.sleep)
        var expiries: [String] = []

        let first = timer.restart { expiries.append("first") }
        #expect(await pollUntil { sleeper.requested.count == 1 })
        let second = timer.restart { expiries.append("second") }
        #expect(await pollUntil { sleeper.requested.count == 2 })

        // This sleeper ignores cancellation, as a sleep that has just ended does.
        sleeper.wake(0)
        await first.value
        #expect(expiries == [], "the replaced dismissal does nothing")

        sleeper.wake(1)
        await second.value
        #expect(expiries == ["second"])
    }

    @Test func aNewCopyCancelsTheEarlierWait() async {
        let sleeper = ManualSleeper()
        let timer = CopiedFeedbackTimer(sleep: sleeper.sleep)

        let first = timer.restart {}
        #expect(await pollUntil { sleeper.requested.count == 1 })
        let second = timer.restart {}
        #expect(await pollUntil { sleeper.requested.count == 2 })

        #expect(first.isCancelled)
        #expect(!second.isCancelled)
        sleeper.wake(0)
        sleeper.wake(1)
        await second.value
    }

    @Test func cancellingDropsThePendingDismissal() async {
        let sleeper = ManualSleeper()
        let timer = CopiedFeedbackTimer(sleep: sleeper.sleep)
        var expiries = 0

        let task = timer.restart { expiries += 1 }
        #expect(await pollUntil { sleeper.requested.count == 1 })
        timer.cancel()
        sleeper.wake(0)
        await task.value
        #expect(expiries == 0)
    }

    @Test func theLabelStaysMinimalAndTheTimeBrief() {
        #expect(CopiedFeedback.label == "Copied")
        #expect(CopiedFeedback.visibleDuration >= .milliseconds(1_400))
        #expect(CopiedFeedback.visibleDuration <= .milliseconds(1_800))
    }
}

/// A sleep that ends only when the test says so, and that does not react to cancellation.
@MainActor
private final class ManualSleeper {
    private(set) var requested: [Duration] = []
    private var waiting: [CheckedContinuation<Void, Never>] = []

    var sleep: CopiedFeedbackTimer.Sleep {
        { duration in await self.wait(duration) }
    }

    private func wait(_ duration: Duration) async {
        requested.append(duration)
        await withCheckedContinuation { waiting.append($0) }
    }

    func wake(_ index: Int) {
        waiting[index].resume()
    }
}
