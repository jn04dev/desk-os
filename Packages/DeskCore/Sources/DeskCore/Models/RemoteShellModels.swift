import Foundation

/// What a new Space is made for (JND-218). A server from before JND-217 does not know `mode` and would start an agent
/// all the same, so ask `RemoteShellGate` first whether the server knows it.
public enum SpaceMode: String, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    case agent
    /// A login shell and no agent.
    case shell

    public var id: String { rawValue }
}

/// Why Desk Server wants a biometric check before a paired device uses a plain shell: the `reason` of a 403.
public enum BiometricRefusal: String, Sendable, Equatable {
    /// No proof was sent.
    case required = "biometric_required"
    /// The proof was wrong, used before, or more than a minute old.
    case invalid = "biometric_invalid"
    /// The server has no biometric key of this device. Only a new pairing gives it one.
    case hardwareKeyRequired = "hardware_key_required"
}

/// Signed with the biometric key of this device, for one request to one path. It works once.
struct BiometricProof: Sendable, Equatable {
    let challengeId: String
    let signature: String

    var headers: [String: String] {
        [
            DeskProtocolConstants.biometricChallengeHeader: challengeId,
            DeskProtocolConstants.biometricSignatureHeader: signature,
        ]
    }
}

/// `GET` and `PATCH /api/settings/security`. The snapshot does not carry this setting.
struct SecuritySettingsAnswer: Decodable, Sendable, Equatable {
    let ok: Bool
    /// Nil from a server that has neither plain shell Spaces nor this setting.
    let requireBiometricForRemoteShell: Bool?
}

/// What a terminal pane is, as far as typing from a paired device goes.
public enum TerminalPaneKind: Sendable, Equatable {
    case agent
    case plainShell
    /// The Space that runs Desk Server itself.
    case deskServer
    /// Its agent was replaced. It is kept to read.
    case retired
}

public extension Pane {
    /// No agent that Desk knows runs in it. Herdr names none at all for a bare shell, which reads as `unknown`.
    var isPlainShell: Bool { role != .retired && (agent == .shell || agent == .unknown) }
}

public extension Space {
    func terminalKind(paneId: String) -> TerminalPaneKind? {
        guard let pane = panes.first(where: { $0.paneId == paneId }) else { return nil }
        if isDeskServerSpace { return .deskServer }
        if pane.role == .retired { return .retired }
        return pane.isPlainShell ? .plainShell : .agent
    }
}
