import Foundation

/// The biometric check before a paired device uses a plain shell (JND-218). Only the server knows whether the check is
/// needed, so a request goes out without a proof first, and the person is asked only when the server asks for one.
extension DeskAPIClient {
    /// `send` gets the headers of the proof: none the first time, and those of a new proof if the server asked for one.
    /// A request that was refused changed nothing, so sending it again is safe.
    func withBiometricProof<Answer: Sendable>(
        method: String,
        path: String,
        reason: String,
        expectedPairingGeneration: UInt64,
        expectedBiometricSessionEpoch: UInt64? = nil,
        send: (_ proof: [String: String]) async throws -> Answer
    ) async throws -> Answer {
        do {
            return try await send([:])
        } catch DeskAPIError.biometricRefused(.required) {
            let proof = try await biometricProof(
                method: method,
                path: path,
                reason: reason,
                // Nobody is asked for a request that a new pairing has made pointless.
                expectedPairingGeneration: expectedPairingGeneration,
                expectedBiometricSessionEpoch: expectedBiometricSessionEpoch
            )
            return try await send(proof.headers)
        }
    }

    /// Asks the person for Face ID or Touch ID, and signs for one request to `path`.
    func biometricProof(
        method: String,
        path: String,
        reason: String,
        expectedPairingGeneration: UInt64? = nil,
        expectedBiometricSessionEpoch: UInt64? = nil
    ) async throws -> BiometricProof {
        guard auth.hasBiometricKey() else { throw DeskAPIError.biometricRefused(.hardwareKeyRequired) }
        guard let challenge = try await requestAuthChallenge(expectedPairingGeneration: expectedPairingGeneration) else {
            throw DeskAPIError.biometricRefused(.hardwareKeyRequired)
        }
        do {
            let signature = try await auth.signBiometricChallenge(
                challengeId: challenge.challengeId,
                nonce: challenge.nonce,
                method: method,
                path: path,
                reason: reason,
                expectedBiometricSessionEpoch: expectedBiometricSessionEpoch
            )
            return BiometricProof(challengeId: challenge.challengeId, signature: signature)
        } catch HardwareKeyError.keyNotFound, HardwareKeyError.signingFailed {
            // The system drops the key when the faces or fingers of the device change. A new pairing makes another.
            throw DeskAPIError.biometricRefused(.hardwareKeyRequired)
        }
    }
}
