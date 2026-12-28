import AppKit
import CoreGraphics
import DeskCore

/// Tells the server whether somebody is at this Mac, so that the iPhone stays quiet meanwhile (JND-146).
///
/// It reports every 30 seconds while the Mac is in use, and at once when the screen locks, the Mac or its
/// display sleeps, or another user takes over. It reads only how long ago the last input was, never the input.
@MainActor
final class MacAttendanceMonitor {
    private weak var store: DeskStore?
    private var canAlert: @MainActor () -> Bool = { false }
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var timer: Timer?
    /// Each has its own end: a Mac can wake for a moment while its display stays asleep.
    private enum Absence { case screenLocked, otherUser, asleep, displayAsleep }
    private var absences: Set<Absence> = []
    private var lastReport: Bool?
    private var sending: Task<Void, Never>?

    func start(store: DeskStore, canAlert: @escaping @MainActor () -> Bool) {
        self.store = store
        self.canAlert = canAlert
        guard timer == nil else { return }
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        observe(distributed, Notification.Name("com.apple.screenIsLocked")) { $0.absences.insert(.screenLocked) }
        observe(distributed, Notification.Name("com.apple.screenIsUnlocked")) { $0.absences.remove(.screenLocked) }
        observe(workspace, NSWorkspace.sessionDidResignActiveNotification) { $0.absences.insert(.otherUser) }
        observe(workspace, NSWorkspace.sessionDidBecomeActiveNotification) { $0.absences.remove(.otherUser) }
        observe(workspace, NSWorkspace.willSleepNotification) { $0.absences.insert(.asleep) }
        observe(workspace, NSWorkspace.didWakeNotification) { $0.absences.remove(.asleep) }
        observe(workspace, NSWorkspace.screensDidSleepNotification) { $0.absences.insert(.displayAsleep) }
        observe(workspace, NSWorkspace.screensDidWakeNotification) { $0.absences.remove(.displayAsleep) }
        let timer = Timer(timeInterval: DeskStore.presenceInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.report() }
        }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        report()
    }

    private func observe(
        _ center: NotificationCenter,
        _ name: Notification.Name,
        _ change: @escaping @MainActor (MacAttendanceMonitor) -> Void
    ) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                change(self)
                self.report()
            }
        }
        observers.append((center, token))
    }

    private func report() {
        guard let store else { return }
        // `~0` is `kCGAnyInputEventType`, which Swift does not import.
        let idle = CGEventType(rawValue: ~0).map {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0)
        }
        let isActive = MacAttendanceSample(
            idleSeconds: idle ?? .infinity,
            isLocked: !absences.isDisjoint(with: [.screenLocked, .otherUser]),
            isAsleep: !absences.isDisjoint(with: [.asleep, .displayAsleep]),
            canAlert: canAlert()
        ).isActive
        // "Away" is said once. The server also forgets a Mac that says nothing.
        guard isActive || lastReport != false else { return }
        lastReport = isActive
        // One after the other, so that an old "active" never arrives after "away".
        let previous = sending
        previous?.cancel()
        sending = Task {
            await previous?.value
            await store.reportPresence(active: isActive)
        }
    }
}
