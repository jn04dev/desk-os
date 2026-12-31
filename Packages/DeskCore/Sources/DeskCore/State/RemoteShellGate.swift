import Foundation
import Observation

/// "Require biometric unlock for remote shell" (JND-218), one per `DeskStore`. The snapshot does not carry it, so it is
/// asked for when something depends on it.
@MainActor
@Observable
public final class RemoteShellGate {
    enum Support: Sendable, Equatable {
        case supported
        /// This Desk Server has neither the setting nor plain shell Spaces.
        case serverTooOld
        case unreachable(String)
    }

    /// Nil until the server has said it, and with one that does not have it.
    public private(set) var isOn: Bool?
    /// Whether this device can pass the check: it was paired with a key, and still has it.
    public private(set) var deviceHasKey = false
    public private(set) var isSaving = false
    /// Why the last change was not made.
    public private(set) var problem: String?

    @ObservationIgnored private let api: DeskAPIClient
    /// Bumped when the pairing changes: what was on its way is then about another server.
    @ObservationIgnored private var revision: UInt64 = 0

    init(api: DeskAPIClient) { self.api = api }

    @discardableResult
    func load() async -> Support {
        let revision = revision
        do {
            let answer = try await api.securitySettings()
            let hasKey = await api.auth.canPassBiometricCheck()
            guard revision == self.revision else { return .unreachable(CancellationError().localizedDescription) }
            deviceHasKey = hasKey
            // A change on its way has the newer value.
            if !isSaving { isOn = answer.requireBiometricForRemoteShell }
            return answer.requireBiometricForRemoteShell == nil ? .serverTooOld : .supported
        } catch {
            return .unreachable(error.localizedDescription)
        }
    }

    public func refresh() async { await load() }

    /// The switch shows the new value at once and goes back when the server does not take it.
    public func set(_ newValue: Bool) async {
        guard !isSaving, let before = isOn, before != newValue else { return }
        let revision = revision
        isSaving = true
        isOn = newValue
        problem = nil
        do {
            let answer = try await api.setRequireBiometricForRemoteShell(newValue)
            guard revision == self.revision else { return }
            isOn = answer.requireBiometricForRemoteShell ?? before
            if isOn != newValue { problem = RemoteShellCopy.notSaved }
        } catch {
            guard revision == self.revision else { return }
            isOn = before
            problem = RemoteShellCopy.problem(error, needsPairing: RemoteShellCopy.pairAgainNote) ?? RemoteShellCopy.notSaved
        }
        isSaving = false
    }

    func reset() {
        revision &+= 1
        isOn = nil
        deviceHasKey = false
        isSaving = false
        problem = nil
    }
}
