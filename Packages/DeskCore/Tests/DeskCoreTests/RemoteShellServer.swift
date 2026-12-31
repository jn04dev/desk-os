import CryptoKit
import Foundation
@testable import DeskCore

/// A Desk Server as far as plain terminals go (JND-218). It takes the keys of a claim and checks every proof with them,
/// so a wrong message, path or method fails here as it would there.
final class RemoteShellServer: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [URLRequest] = []
    private var devicePublicKey: P256.Signing.PublicKey?
    private var biometricPublicKey: P256.Signing.PublicKey?
    private var challenges: [String: String] = [:]
    private var made = 0
    private var gate: Bool?
    private var takesKeys = true
    private var token = "pairing-token"
    private var refusal: String?
    private var failure: (status: Int, body: String)?

    /// - Parameter gate: The setting, or nil for a server from before it.
    init(gate: Bool? = true) { self.gate = gate }

    var isOn: Bool? { lock.withLock { gate } }
    var requests: [URLRequest] { lock.withLock { recorded } }

    func requests(_ method: String, _ path: String) -> [URLRequest] {
        requests.filter { $0.httpMethod == method && $0.url?.path == path }
    }

    func set(gate: Bool?) { lock.withLock { self.gate = gate } }
    func set(takesKeys: Bool) { lock.withLock { self.takesKeys = takesKeys } }
    /// Empty for an answer that pairs nothing, whatever else it says.
    func set(token: String) { lock.withLock { self.token = token } }
    /// The `reason` for every request that needs a proof, whatever proof it brings.
    func refuseProofs(with reason: String?) { lock.withLock { refusal = reason } }
    /// The answer to everything except the requests for a session.
    func fail(status: Int, body: String) { lock.withLock { failure = (status, body) } }
    func recover() { lock.withLock { failure = nil } }

    /// A device that this server knows, with both keys unless told otherwise.
    func pairedAuth(keys keyStore: InMemoryHardwareKeyStore, withKeys: Bool = true) async throws -> DeskAuthManager {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore(), hardwareKeyStore: keyStore)
        if withKeys { try enrol(try await auth.generatePairingKeyBundle()) }
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "pairing-token",
            localUnlockSecret: nil,
            device: PairedDeviceSummary(
                id: "dev-1", label: "Test iPhone", pairedAt: 1, lastUsedAt: 1, expiresAt: 9_999_999_999_999,
                hasDeviceKey: withKeys, hasBiometricKey: withKeys
            )
        )
        return auth
    }

    private func enrol(_ keys: DeskDeviceKeyBundle) throws {
        let device = try keys.devicePublicKeySPKIBase64.map(Self.publicKey), biometric = try keys.biometricPublicKeySPKIBase64.map(Self.publicKey)
        lock.withLock {
            devicePublicKey = device
            biometricPublicKey = biometric
        }
    }

    private static func publicKey(_ text: String) throws -> P256.Signing.PublicKey {
        try P256.Signing.PublicKey(derRepresentation: Data(base64Encoded: text) ?? Data())
    }

    /// The `reason` to refuse this request with, or nil when its proof is right. A challenge is used up either way.
    func refusal(of request: URLRequest) -> String? {
        lock.withLock {
            if let refusal { return refusal }
            guard let biometricPublicKey else { return "hardware_key_required" }
            guard let id = request.value(forHTTPHeaderField: "X-Desk-Biometric-Challenge"),
                  let signature = request.value(forHTTPHeaderField: "X-Desk-Biometric-Signature") else { return "biometric_required" }
            guard let nonce = challenges.removeValue(forKey: id), let raw = DeskBase64URL.decode(signature),
                  let signed = try? P256.Signing.ECDSASignature(rawRepresentation: raw) else { return "biometric_invalid" }
            let path = request.url?.path(percentEncoded: true) ?? ""
            let message = Data("\(id):\(nonce):\(request.httpMethod ?? "GET"):\(path)".utf8)
            return biometricPublicKey.isValidSignature(signed, for: message) ? nil : "biometric_invalid"
        }
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (status, body) = try answer(request)
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!)
    }

    private func answer(_ request: URLRequest) throws -> (Int, String) {
        let path = request.url?.path ?? ""
        let (failure, gate, takesKeys) = lock.withLock {
            recorded.append(request)
            return (self.failure, self.gate, self.takesKeys)
        }
        let body = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any] ?? [:]
        switch path {
        case "/api/auth/challenge":
            let id = lock.withLock { () -> String in
                made += 1
                challenges["ch-\(made)"] = "nonce-\(made)"
                return "ch-\(made)"
            }
            return (200, #"{"ok":true,"challengeId":"\#(id)","nonce":"\#(id.replacingOccurrences(of: "ch", with: "nonce"))","expiresAt":9999999999999}"#)
        case "/api/auth/session":
            return (200, #"{"ok":true,"sessionToken":"session-\#(body["challengeId"] ?? "")","expiresAt":9999999999999}"#)
        default: break
        }
        if let failure { return failure }
        switch (request.httpMethod ?? "GET", path) {
        case ("POST", "/api/claim"):
            let brings = body["devicePublicKey"] is String && body["biometricPublicKey"] is String
            let kept = brings && takesKeys
            let token = lock.withLock { self.token }
            if kept, !token.isEmpty {
                try enrol(DeskDeviceKeyBundle(
                    devicePublicKeySPKIBase64: body["devicePublicKey"] as? String,
                    biometricPublicKeySPKIBase64: body["biometricPublicKey"] as? String,
                    keyAlgorithm: DeskProtocolConstants.deviceKeyAlgorithm,
                    deviceKeyHardwareBacked: true,
                    biometricKeyAvailable: true
                ))
            }
            return (200, """
            {"ok":true,"token":"\(token)","device":{"id":"dev-1","label":"Test iPhone","pairedAt":1,"lastUsedAt":1,
            "expiresAt":9999999999999,"hasDeviceKey":\(kept),"hasBiometricKey":\(kept)}}
            """)
        case ("GET", "/api/settings/security"):
            return (200, settings(gate))
        case ("PATCH", "/api/settings/security"):
            guard let wanted = body["requireBiometricForRemoteShell"] as? Bool else { return (400, #"{"ok":false}"#) }
            if gate == true, !wanted, let reason = refusal(of: request) { return refused(reason) }
            lock.withLock { self.gate = wanted }
            return (200, settings(wanted))
        case ("POST", "/api/spaces/create"):
            if gate == true, body["mode"] as? String == "shell", let reason = refusal(of: request) { return refused(reason) }
            return (200, #"{"ok":true,"workspaceId":"w9","label":"\#(body["label"] ?? "")","spaceKey":"terminal","paneId":"w9:p1","mode":"shell"}"#)
        case ("POST", let path) where path.hasPrefix("/api/terminal/"):
            if gate == true, let reason = refusal(of: request) { return refused(reason) }
            return (200, #"{"ok":true,"paneId":"w1:p1"}"#)
        default:
            return (path == "/api/snapshot" ? 503 : 200, #"{"ok":true}"#)
        }
    }

    private func settings(_ gate: Bool?) -> String {
        #"{"ok":true,"localLockMode":"off""# + (gate.map { #","requireBiometricForRemoteShell":\#($0)"# } ?? "") + "}"
    }

    private func refused(_ reason: String) -> (Int, String) {
        (403, #"{"ok":false,"error":"A biometric check is needed.","reason":"\#(reason)"}"#)
    }
}

extension DeskChromeStateTests {
    /// A Space with one pane.
    static func terminalSpace(
        _ key: String, label: String? = nil, agent: AgentKind = .shell, role: PaneRole? = .coordinator
    ) -> Space {
        Space(
            spaceKey: key, workspaceId: "w-\(key)", number: 1, label: label ?? key.uppercased(), isAthena: false, focused: false,
            status: .idle, summary: "", checklist: [], checklistSource: .live, ctxPct: nil, activeOffload: nil, paneCount: 1,
            tabCount: 1, openDecisionCount: 0, blockedCount: 0, local: false, primaryPaneId: "w-\(key):p1",
            panes: [Pane(
                paneId: "w-\(key):p1", workspaceId: "w-\(key)", tabId: "t-\(key)", title: key, agent: agent, status: .idle,
                role: role
            )],
            feed: [], artifacts: [], updatedAt: 1_000
        )
    }
}
