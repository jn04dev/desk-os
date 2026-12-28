import Foundation

/// Whether somebody is at a Mac that runs Desk (JND-146). Only a hint: a server that does not say, or that
/// cannot be reached, means "alert as usual".
public struct AttendanceSummary: Codable, Sendable, Hashable {
    public let macActive: Bool

    public init(macActive: Bool) {
        self.macActive = macActive
    }
}

/// What the Mac app knows about the person in front of it.
public struct MacAttendanceSample: Sendable {
    /// Without a key press, click or pointer move for this long, nobody is there.
    public static let idleLimit: TimeInterval = 180

    public let idleSeconds: TimeInterval
    public let isLocked: Bool
    public let isAsleep: Bool
    /// Desk may show a notification or the Needs You panel here. Otherwise the phone must not stay quiet.
    public let canAlert: Bool

    public init(idleSeconds: TimeInterval, isLocked: Bool, isAsleep: Bool, canAlert: Bool) {
        self.idleSeconds = idleSeconds
        self.isLocked = isLocked
        self.isAsleep = isAsleep
        self.canAlert = canAlert
    }

    public var isActive: Bool {
        idleSeconds >= 0 && idleSeconds < Self.idleLimit && !isLocked && !isAsleep && canAlert
    }
}

struct PresenceRequest: Encodable, Sendable {
    let clientId: String
    let state: String
}

struct PresenceResponse: ServerAnswer {
    let ok: Bool
    let error: String?

    var explainsRefusal: Bool { error != nil }
}

public extension DeskStore {
    /// Tells the server whether somebody is at this Mac. The Mac app says so every `presenceInterval`, and the
    /// server forgets it after three missed reports. A failure is not shown: then the phone simply alerts.
    func reportPresence(active: Bool) async {
        guard isPaired, serverKnowsAttendance else { return }
        _ = await ask(isPrivate: false, failure: nil) { pairing in
            try await self.api.reportPresence(
                PresenceRequest(clientId: self.draftClientId, state: active ? "active" : "away"),
                expectedPairingGeneration: pairing
            )
        }
    }

    static var presenceInterval: TimeInterval { 30 }
}
