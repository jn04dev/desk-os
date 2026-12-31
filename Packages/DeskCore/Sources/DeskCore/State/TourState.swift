import Foundation
import Observation

/// The guided tour of both apps (JND-220): whether it is open, at which stop, and what the person has tried.
///
/// It opens by itself once, for somebody new to Desk (`awaitWorkspace`). After that only the ? button and
/// Settings open it.
@MainActor
@Observable
public final class TourState {
    public let stops: [TourStop]
    public private(set) var isPresented = false
    public private(set) var index = 0
    public private(set) var completed: Set<TourStop.ID>
    public private(set) var skipped: Set<TourStop.ID>
    /// The tour went on at a later stop, so the card offers to start over. Ends with the first move.
    public private(set) var isResumed = false

    @ObservationIgnored private let store: OnboardingStore
    @ObservationIgnored private var restartsAfterSettings = false

    public init(stops: [TourStop], store: OnboardingStore) {
        precondition(!stops.isEmpty)
        self.stops = stops
        self.store = store
        let saved = store.tour
        completed = saved.completed
        skipped = saved.skipped
    }

    public var stop: TourStop { stops[index] }
    public var isFirst: Bool { index == 0 }
    public var isLast: Bool { index == stops.count - 1 }
    /// The person did what this stop asks for, now or on an earlier visit.
    public var isTaskDone: Bool { stop.task != nil && completed.contains(stop.id) }
    /// The control in the spotlight really works, because there is something to try.
    public var isControlLive: Bool { stop.task != nil }

    // MARK: - Opening

    /// The ? button: goes on where the tour was ended, or starts it.
    public func open() {
        guard let saved = store.tour.resumeAt.flatMap({ id in stops.firstIndex { $0.id == id } }), saved > 0 else {
            return restart()
        }
        show(at: saved)
        isResumed = true
    }

    public func restart() {
        completed = []
        skipped = []
        show(at: 0)
    }

    private func show(at start: Int) {
        index = start
        isResumed = false
        isPresented = true
        store.tour.isAwaited = false
        save()
    }

    /// The tour starts the next time the workspace can show it, also after a restart of the app.
    public func awaitWorkspace() {
        store.tour.isAwaited = true
    }

    /// For the iPhone, which has no setup of its own: somebody new gets the tour with their first workspace. Call it
    /// once the saved pairing has been read.
    public func awaitWorkspaceIfNew(isPaired: Bool) {
        guard store.setup.isNewUser == nil, store.decideIsNewUser(isPaired: isPaired) else { return }
        awaitWorkspace()
    }

    /// Call when the workspace comes on screen. During a call nothing opens, and nothing opens when it ends:
    /// the tour then waits for the next time.
    @discardableResult
    public func openIfAwaited(isPaired: Bool, isVoiceCallActive: Bool) -> Bool {
        guard isPaired, !isVoiceCallActive, !isPresented, store.tour.isAwaited else { return false }
        restart()
        return true
    }

    /// From Settings: the spotlight cannot work under a window that is still closing.
    public func restartAfterSettings() {
        restartsAfterSettings = true
    }

    public func settingsDidClose() {
        guard restartsAfterSettings else { return }
        restartsAfterSettings = false
        restart()
    }

    // MARK: - Trying things

    /// The person did something. It counts only at the stop that asks for it, and never moves the tour.
    public func record(_ action: TourAction) {
        guard isPresented, stop.task?.action == action, !completed.contains(stop.id) else { return }
        completed.insert(stop.id)
        skipped.remove(stop.id)
        save()
    }

    // MARK: - Moving

    /// Next and Return. A task that was not done counts as skipped. On the last card it is Done.
    public func next() {
        guard isPresented else { return }
        if stop.task != nil { markSkipped() }
        if isLast { end() } else { move(to: index + 1) }
    }

    public func skip() {
        guard isPresented else { return }
        markSkipped()
        if isLast { end() } else { move(to: index + 1) }
    }

    /// The right arrow key: as Next, but it never closes the tour.
    public func stepForward() {
        if !isLast { next() }
    }

    public func back() {
        guard isPresented, !isFirst else { return }
        move(to: index - 1)
    }

    /// End tour, Esc, Done, and unpairing. The stop stays, so the card does not change while it fades out.
    public func end() {
        restartsAfterSettings = false
        guard isPresented else { return }
        isPresented = false
        save()
    }

    private func move(to next: Int) {
        index = next
        isResumed = false
        save()
    }

    private func markSkipped() {
        guard !completed.contains(stop.id) else { return }
        skipped.insert(stop.id)
    }

    /// After every move, so quitting the app in the middle loses nothing.
    private func save() {
        var progress = store.tour
        progress.resumeAt = isFirst || isLast ? nil : stop.id
        progress.completed = completed
        progress.skipped = skipped
        store.tour = progress
    }
}
