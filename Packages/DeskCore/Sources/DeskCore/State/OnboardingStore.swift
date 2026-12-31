import Foundation

/// How far this device is with the guided tour.
public struct TourProgress: Equatable, Sendable {
    /// Where "?" goes on. Nil: at the first stop.
    public var resumeAt: TourStop.ID?
    public var completed: Set<TourStop.ID> = []
    public var skipped: Set<TourStop.ID> = []
    /// The tour opens by itself the next time the workspace is on screen, once.
    public var isAwaited = false

    public init() {}
}

/// How far this device is with the setup of a new Mac.
public struct SetupProgress: Equatable, Sendable {
    /// Decided once, on the first launch with this version. Nil: not decided yet.
    public var isNewUser: Bool?
    /// Setup was on screen, so it never opens by itself again.
    public var wasShown = false
    /// Setup made room for the pairing form and goes on when this Mac is paired.
    public var waitsForPairing = false

    public init() {}
}

/// What the tour and the setup remember, in this device's own defaults. Nothing here is ever sent anywhere.
@MainActor
public final class OnboardingStore {
    static let tourKey = "desk.tour.v1"
    static let setupKey = "desk.setup.v1"

    private let defaults: UserDefaults
    /// Desk was used on this device before it had this setup.
    private let hasEarlierUse: Bool

    /// Make it first at launch, before anything else saves a setting.
    /// - Parameter domain: the name the defaults are kept under, the bundle identifier for an app.
    public init(defaults: UserDefaults, domain: String) {
        self.defaults = defaults
        let saved = defaults.persistentDomain(forName: domain) ?? [:]
        hasEarlierUse = saved.keys.contains { $0.hasPrefix("desk.") && $0 != Self.tourKey && $0 != Self.setupKey }
    }

    public static func forThisApp() -> OnboardingStore {
        OnboardingStore(defaults: .standard, domain: Bundle.main.bundleIdentifier ?? "")
    }

    /// Whether this is somebody's first time with Desk. Call it once the saved pairing has been read. The first
    /// answer is kept: a person who pairs a minute later is still new, and one who updates never becomes new.
    @discardableResult
    public func decideIsNewUser(isPaired: Bool) -> Bool {
        if let decided = setup.isNewUser { return decided }
        let isNew = !isPaired && !hasEarlierUse
        setup.isNewUser = isNew
        return isNew
    }

    public var tour: TourProgress {
        get {
            let saved = defaults.dictionary(forKey: Self.tourKey) ?? [:]
            func stops(_ key: String) -> Set<TourStop.ID> {
                Set((saved[key] as? [String] ?? []).compactMap(TourStop.ID.init(rawValue:)))
            }
            var progress = TourProgress()
            // A stop that a later version no longer has is left out.
            progress.resumeAt = (saved["resumeAt"] as? String).flatMap(TourStop.ID.init(rawValue:))
            progress.completed = stops("completed")
            progress.skipped = stops("skipped")
            progress.isAwaited = saved["isAwaited"] as? Bool ?? false
            return progress
        }
        set {
            var saved: [String: Any] = [
                "completed": newValue.completed.map(\.rawValue).sorted(),
                "skipped": newValue.skipped.map(\.rawValue).sorted(),
                "isAwaited": newValue.isAwaited,
            ]
            saved["resumeAt"] = newValue.resumeAt?.rawValue
            defaults.set(saved, forKey: Self.tourKey)
        }
    }

    public var setup: SetupProgress {
        get {
            let saved = defaults.dictionary(forKey: Self.setupKey) ?? [:]
            var progress = SetupProgress()
            progress.isNewUser = saved["isNewUser"] as? Bool
            progress.wasShown = saved["wasShown"] as? Bool ?? false
            progress.waitsForPairing = saved["waitsForPairing"] as? Bool ?? false
            return progress
        }
        set {
            var saved: [String: Any] = ["wasShown": newValue.wasShown, "waitsForPairing": newValue.waitsForPairing]
            saved["isNewUser"] = newValue.isNewUser
            defaults.set(saved, forKey: Self.setupKey)
        }
    }
}
