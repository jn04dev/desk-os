import Foundation

/// The body of `POST /api/system/stop-all-agents`. The server refuses a request without `confirmed`.
struct StopAllAgentsRequest: Encodable, Sendable {
    let confirmed = true
    let requestId: String
}

/// The answer of `POST /api/system/stop-all-agents`.
struct StopAllAgentsResponse: Decodable, Sendable, Equatable {
    struct Failure: Decodable, Sendable, Equatable {
        let paneId: String?
        let error: String?
    }

    /// False when nothing could be tried, or when an agent is still running.
    let ok: Bool
    let stopped: Int
    /// Agents that were meant to stop and did not.
    let errors: [Failure]?
    let error: String?
}

/// How "Quit and Stop All Agents" ended. Only `stopped` lets Desk quit without another word.
public enum StopAllAgentsOutcome: Sendable, Equatable {
    /// Every agent stopped but those the server leaves alone, which the confirmation names.
    case stopped
    case partlyStopped(stopped: Int, failed: Int)
    /// Nothing was sent.
    case notConnected
    /// The server has no such endpoint (1.6.0 and older), so it stopped nothing.
    case serverTooOld
    /// Sent, but no answer that says what happened.
    case unconfirmed
    case refused(String)

    init(_ response: StopAllAgentsResponse) {
        let failed = response.errors?.count ?? 0
        if failed > 0 {
            self = .partlyStopped(stopped: response.stopped, failed: failed)
        } else if response.ok {
            self = .stopped
        } else {
            self = Self.refusal(response.error ?? "")
        }
    }

    init(_ error: Error) {
        switch error as? DeskAPIError {
        case .notPaired:
            self = .notConnected
        case .httpError(let status, _) where [404, 405, 501].contains(status):
            self = .serverTooOld
        case .httpError(_, let message), .unauthorized(let message), .forbidden(let message),
             .conflict(let message), .rateLimited(let message), .biometricRequired(let message):
            self = Self.refusal(message)
        case .network, .invalidResponse, .decodingFailed, .incompatibleProtocol, nil:
            self = .unconfirmed
        }
    }

    private static func refusal(_ message: String) -> Self {
        let message = message.trimmingCharacters(in: .whitespacesAndNewlines)
        return message.isEmpty ? .unconfirmed : .refused(message)
    }
}
