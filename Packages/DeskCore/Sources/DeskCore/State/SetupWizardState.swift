import Foundation
import Observation

/// The setup of a new Mac (JND-220): is everything there, are the agents signed in, and how Desk works. It ends in
/// the guided tour.
///
/// It opens by itself once, and only for somebody new to Desk. The Desk menu and Settings open it at any time.
@MainActor
@Observable
public final class SetupWizardState {
    public enum Page: Int, CaseIterable, Sendable {
        case system, agents, how
    }

    public private(set) var isPresented = false
    public private(set) var page: Page = .system

    @ObservationIgnored private let store: OnboardingStore
    @ObservationIgnored private let tour: TourState
    @ObservationIgnored private var opensAfterSettings = false

    public init(store: OnboardingStore, tour: TourState) {
        self.store = store
        self.tour = tour
    }

    public var isFirst: Bool { page == .system }
    public var isLast: Bool { page == .how }

    // MARK: - Opening

    /// Call once the saved pairing has been read.
    @discardableResult
    public func openIfNew(isPaired: Bool, isVoiceCallActive: Bool) -> Bool {
        let isNew = store.decideIsNewUser(isPaired: isPaired)
        guard isNew, !isPresented, !isVoiceCallActive, !store.setup.wasShown else { return false }
        open()
        return true
    }

    public func open() {
        tour.end()
        store.setup.waitsForPairing = false
        page = .system
        isPresented = true
    }

    public func openAfterSettings() {
        opensAfterSettings = true
    }

    public func settingsDidClose() {
        guard opensAfterSettings else { return }
        opensAfterSettings = false
        open()
    }

    /// Setup is really on screen. From now on it never opens by itself, even if the app is quit in the middle.
    public func didAppear() {
        store.setup.wasShown = true
    }

    // MARK: - The other Mac

    /// Makes room for the pairing form.
    public func stepAsideForPairing() {
        guard isPresented else { return }
        isPresented = false
        store.setup.waitsForPairing = true
    }

    /// This Mac is paired. A setup that made room for that goes on after its first page.
    public func didPair() {
        guard store.setup.waitsForPairing, !isPresented else { return }
        open()
        page = .agents
    }

    // MARK: - Moving

    public func next() {
        guard isPresented, let next = Page(rawValue: page.rawValue + 1) else { return }
        page = next
    }

    public func back() {
        guard isPresented, let previous = Page(rawValue: page.rawValue - 1) else { return }
        page = previous
    }

    /// Closes setup for now. Nothing opens by itself after that.
    public func later() {
        opensAfterSettings = false
        isPresented = false
    }

    /// The last button. The tour starts when this window has closed and the workspace is there.
    public func startTour() {
        guard isPresented else { return }
        isPresented = false
        tour.awaitWorkspace()
    }

    /// Unpaired: Settings is gone, and with it what was to follow it.
    public func didUnpair() {
        opensAfterSettings = false
    }
}
