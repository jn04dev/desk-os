import Foundation

/// Spacing between the connect attempts of a live stream: no wait after a working connection drops, a
/// doubling wait while attempts keep failing.
struct ReconnectBackoff: Sendable {
    /// Upper bound of the random wait before the first retry, so that clients dropped together (a server
    /// restart) do not all come back in the same instant.
    static let dropJitterSeconds = 0.1

    private let base: Double
    private let factor: Double
    private let cap: Double
    private var step: Double

    init(base: Double, factor: Double, cap: Double) {
        self.base = base
        self.factor = factor
        self.cap = cap
        step = base
    }

    mutating func reset() {
        step = base
    }

    /// A server that accepts and then drops every connection is still tried at most once per `base`: only
    /// a connection that lasted that long has spaced the attempts out by itself.
    mutating func delayAfterDrop(connectedSeconds: Double) -> Double {
        reset()
        return max(0, base - connectedSeconds) + Double.random(in: 0...Self.dropJitterSeconds)
    }

    mutating func delayAfterFailure() -> Double {
        defer { step = min(cap, step * factor) }
        return step * Double.random(in: 0.8...1)
    }

    /// Whether preparing the socket request failed for a reason that says nothing about this device's
    /// access, so trying again can work. Anything else (not paired, refused, signing key missing) needs a
    /// new pairing, and retrying it would only repeat the refusal.
    static func isRetryable(_ error: any Error) -> Bool {
        if error is URLError { return true }
        switch error as? DeskAPIError {
        case .network, .invalidResponse, .rateLimited:
            return true
        case .httpError(let status, _):
            return status >= 500
        default:
            return false
        }
    }
}
