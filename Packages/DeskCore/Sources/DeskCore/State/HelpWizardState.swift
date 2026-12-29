import Foundation
import Observation

/// Remembers on this device that the Help Tour was on screen.
@MainActor
public protocol HelpWizardSeenStore: AnyObject {
    var hasSeenHelpWizard: Bool { get set }
}

public final class UserDefaultsHelpWizardStore: HelpWizardSeenStore {
    public static let key = "desk.helpWizard.hasSeen"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var hasSeenHelpWizard: Bool {
        get { defaults.bool(forKey: Self.key) }
        set { defaults.set(newValue, forKey: Self.key) }
    }
}

/// The Help Tour of both apps: whether it is open, and at which step (JND-201).
///
/// It opens by itself once per device, for new and for existing users. After that only the ? button and
/// "Replay Help Tour" in Settings open it.
@MainActor
@Observable
public final class HelpWizardState {
    public let steps: [HelpWizardStep]
    public private(set) var isPresented = false
    public private(set) var stepIndex = 0

    @ObservationIgnored private let store: HelpWizardSeenStore
    @ObservationIgnored private var replaysAfterSettings = false

    public init(steps: [HelpWizardStep], store: HelpWizardSeenStore) {
        precondition(!steps.isEmpty)
        self.steps = steps
        self.store = store
    }

    public var step: HelpWizardStep { steps[stepIndex] }
    public var isFirstStep: Bool { stepIndex == 0 }
    public var isLastStep: Bool { stepIndex == steps.count - 1 }

    // MARK: - Opening

    /// Call when the workspace comes on screen. During a call nothing opens, and nothing opens when it ends:
    /// the tour then waits for the next time the workspace comes on screen.
    @discardableResult
    public func openOnFirstRun(isPaired: Bool, isVoiceCallActive: Bool) -> Bool {
        guard isPaired, !isVoiceCallActive, !isPresented, !store.hasSeenHelpWizard else { return false }
        open()
        return true
    }

    public func open() {
        stepIndex = 0
        isPresented = true
    }

    /// "Replay Help Tour": one window cannot open while the other is still closing.
    public func replayAfterSettings() {
        replaysAfterSettings = true
    }

    public func settingsDidClose() {
        guard replaysAfterSettings else { return }
        replaysAfterSettings = false
        open()
    }

    /// The tour is really on screen. From now on it never opens by itself, even if the app is quit before Done.
    public func didAppear() {
        store.hasSeenHelpWizard = true
    }

    // MARK: - Moving

    /// Next, or Done on the last step.
    public func next() {
        if isLastStep { close() } else { stepForward() }
    }

    public func stepForward() {
        guard isPresented, !isLastStep else { return }
        stepIndex += 1
    }

    public func back() {
        guard isPresented, !isFirstStep else { return }
        stepIndex -= 1
    }

    /// Done, Skip Tour, Esc or a swipe. The step stays, so the text does not change while the window closes.
    /// A replay that still waits for Settings is dropped: after unpairing there is no workspace to open over.
    public func close() {
        replaysAfterSettings = false
        guard isPresented else { return }
        isPresented = false
        store.hasSeenHelpWizard = true
    }
}
