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
    private var isLocked = false
    private var isAsleep = false
    private var lastReport: Bool?

    func start(store: DeskStore, canAlert: @escaping @MainActor () -> Bool) {
        self.store = store
        self.canAlert = canAlert
        guard timer == nil else { return }
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        observe(distributed, Notification.Name("com.apple.screenIsLocked")) { $0.isLocked = true }
        observe(distributed, Notification.Name("com.apple.screenIsUnlocked")) { $0.isLocked = false }
        observe(workspace, NSWorkspace.sessionDidResignActiveNotification) { $0.isLocked = true }
        observe(workspace, NSWorkspace.sessionDidBecomeActiveNotification) { $0.isLocked = false }
        observe(workspace, NSWorkspace.willSleepNotification) { $0.isAsleep = true }
        observe(workspace, NSWorkspace.didWakeNotification) { $0.isAsleep = false }
        observe(workspace, NSWorkspace.screensDidSleepNotification) { $0.isAsleep = true }
        observe(workspace, NSWorkspace.screensDidWakeNotification) { $0.isAsleep = false }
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
            isLocked: isLocked,
            isAsleep: isAsleep,
            canAlert: canAlert()
        ).isActive
        // "Away" is said once. The server also forgets a Mac that says nothing.
        guard isActive || lastReport != false else { return }
        lastReport = isActive
        Task { await store.reportPresence(active: isActive) }
    }
}
