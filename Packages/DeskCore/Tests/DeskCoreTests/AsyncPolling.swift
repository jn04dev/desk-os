import Foundation

/// Polls `condition` on the main actor until it holds or `timeout` passes.
///
/// Use this instead of a fixed `Task.sleep` before an assertion: a fixed sleep races the
/// async work under test and fails on slow or loaded CI runners, while polling returns as
/// soon as the work lands and only fails when it never does.
///
/// Returns `false` on timeout or when the calling task is cancelled; assert on the result.
@MainActor
func pollUntil(timeout: Duration = .seconds(5), _ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        if ContinuousClock.now >= deadline { return false }
        do {
            try await Task.sleep(for: .milliseconds(5))
        } catch {
            return false
        }
    }
    return true
}
