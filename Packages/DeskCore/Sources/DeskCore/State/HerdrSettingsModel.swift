import Foundation
import Observation

/// The Herdr that Desk Server runs itself, for the settings of the Mac app (JND-216).
///
/// Only for a session with this Mac: the server tells nobody else about it. With a Herdr of the person's own there is
/// nothing to show, and `herdr` stays nil.
@MainActor
@Observable
public final class HerdrSettingsModel {
    public enum RulesNote: Sendable, Equatable {
        case savedForNextStart
        case notSaved
    }

    public private(set) var herdr: EmbeddedHerdrStatus?
    /// Nil until the server has said it.
    public private(set) var getsNewRules: Bool?
    public private(set) var rulesNote: RulesNote?
    public private(set) var isSavingRules = false
    public private(set) var isStarting = false

    @ObservationIgnored private let api: DeskAPIClient

    public init(api: DeskAPIClient) { self.api = api }

    /// Looks again and again for as long as the settings are open.
    public func watch(every interval: Duration = .seconds(3)) async {
        while !Task.isCancelled {
            await load()
            try? await Task.sleep(for: interval)
        }
    }

    public func load() async {
        let health = try? await api.health()
        guard !Task.isCancelled else { return }
        if let health {
            if herdr != health.embeddedHerdr { herdr = health.embeddedHerdr }
        } else if herdr != nil {
            // The server is silent. What it said last is no longer known to be so.
            herdr = EmbeddedHerdrStatus(state: .unknown)
        }
        guard health?.embeddedHerdr != nil, getsNewRules == nil, !isSavingRules,
              let settings = try? await api.backendSettings(), getsNewRules == nil
        else { return }
        getsNewRules = settings.detectionRuleUpdates
    }

    public func setGetsNewRules(_ isOn: Bool) async {
        guard !isSavingRules, let before = getsNewRules, before != isOn else { return }
        isSavingRules = true
        defer { isSavingRules = false }
        getsNewRules = isOn
        rulesNote = nil
        do {
            switch try await api.setBackendSettings(BackendSettings(detectionRuleUpdates: isOn)) {
            case .applied(let settings):
                getsNewRules = settings.detectionRuleUpdates
            case .savedForNextStart(let settings):
                getsNewRules = settings.detectionRuleUpdates
                rulesNote = .savedForNextStart
            }
        } catch {
            getsNewRules = before
            rulesNote = .notSaved
        }
    }

    /// Asks the server to try again after it stopped starting Herdr.
    public func start() async {
        guard !isStarting else { return }
        isStarting = true
        defer { isStarting = false }
        _ = try? await api.refreshSystem()
        await load()
    }
}
