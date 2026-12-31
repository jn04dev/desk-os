import CryptoKit
import Foundation
import Testing
@testable import DeskCore

/// Deterministic CryptoKit P-256 hardware key store double for unit-testing `S1` device session auth
/// and `S3` / `I3` biometric step-up signatures with real ECDSA P-256 verification.
final class InMemoryHardwareKeyStore: DeskHardwareKeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var deviceKey: P256.Signing.PrivateKey?
    private var biometricKey: P256.Signing.PrivateKey?
    private var staged: [UUID: (device: P256.Signing.PrivateKey?, biometric: P256.Signing.PrivateKey?)] = [:]

    var simulateAdHocUnavailable = false
    var simulateNoBiometry = false
    var generateError: Error?
    var failBiometryWith: HardwareKeyError?
    var deviceSignCount = 0
    var biometricSignCount = 0
    var biometricPromptCount = 0
    var invalidateBiometricCount = 0
    var lastBiometricPrompt: String?
    var deleteAllCallCount = 0
    private var activeReuseWindowActive = false
    private var biometricEpoch: UInt64 = 0

    func generateFreshKeyBundle() throws -> DeskDeviceKeyBundle {
        let claimId = UUID()
        let bundle = try stageFreshKeyBundle(claimId: claimId)
        try commitStagedKeyBundle(claimId: claimId)
        return bundle
    }

    func stageFreshKeyBundle(claimId: UUID) throws -> DeskDeviceKeyBundle {
        try lock.withLock {
            if let generateError {
                throw generateError
            }
            if simulateAdHocUnavailable {
                staged[claimId] = (nil, nil)
                return .unavailable
            }
            let dev = P256.Signing.PrivateKey()
            let bio: P256.Signing.PrivateKey? = simulateNoBiometry ? nil : P256.Signing.PrivateKey()
            staged[claimId] = (dev, bio)
            return DeskDeviceKeyBundle(
                devicePublicKeySPKIBase64: dev.publicKey.derRepresentation.base64EncodedString(),
                biometricPublicKeySPKIBase64: bio?.publicKey.derRepresentation.base64EncodedString(),
                keyAlgorithm: DeskProtocolConstants.deviceKeyAlgorithm,
                deviceKeyHardwareBacked: true,
                biometricKeyAvailable: bio != nil
            )
        }
    }

    func commitStagedKeyBundle(claimId: UUID) throws {
        try lock.withLock {
            guard let bundle = staged.removeValue(forKey: claimId) else {
                throw HardwareKeyError.signingFailed("Pairing claim was cancelled or superseded.")
            }
            deviceKey = bundle.device
            biometricKey = bundle.biometric
        }
    }

    func discardStagedKeyBundle(claimId: UUID) {
        lock.withLock { _ = staged.removeValue(forKey: claimId) }
    }

    var stagedCount: Int { lock.withLock { staged.count } }

    func hasKey(for kind: DeskHardwareKeyKind) -> Bool {
        lock.withLock {
            switch kind {
            case .device: return deviceKey != nil
            case .biometric: return biometricKey != nil
            }
        }
    }

    func currentBiometricSessionEpoch() -> UInt64 {
        lock.withLock { biometricEpoch }
    }

    func sign(
        payload: Data,
        with kind: DeskHardwareKeyKind,
        biometricPrompt: String?,
        biometricReuseDuration: TimeInterval?,
        expectedBiometricSessionEpoch: UInt64?
    ) throws -> Data {
        let key: P256.Signing.PrivateKey = try lock.withLock {
            switch kind {
            case .device:
                guard let k = deviceKey else { throw HardwareKeyError.keyNotFound(.device) }
                deviceSignCount += 1
                return k
            case .biometric:
                if let expectedBiometricSessionEpoch, biometricEpoch != expectedBiometricSessionEpoch {
                    throw CancellationError()
                }
                guard let k = biometricKey else { throw HardwareKeyError.keyNotFound(.biometric) }
                lastBiometricPrompt = biometricPrompt
                biometricSignCount += 1
                if let reuse = biometricReuseDuration, reuse > 0 {
                    if !activeReuseWindowActive {
                        biometricPromptCount += 1
                        activeReuseWindowActive = true
                    }
                } else {
                    biometricPromptCount += 1
                }
                if let err = failBiometryWith {
                    throw err
                }
                return k
            }
        }
        return try key.signature(for: payload).rawRepresentation
    }

    func invalidateBiometricSession() {
        lock.withLock {
            biometricEpoch &+= 1
            invalidateBiometricCount += 1
            activeReuseWindowActive = false
        }
    }

    func deleteAllKeys() throws {
        lock.withLock {
            deleteAllCallCount += 1
            activeReuseWindowActive = false
            deviceKey = nil
            biometricKey = nil
        }
    }
}

/// The messages a store shows, kept as they appear. Each clears itself after a few seconds, which a busy
/// host can spend inside `pair` while live sync starts.
@MainActor
private final class ShownToasts {
    private(set) var messages: [String] = []

    init(_ store: DeskStore) { watch(store) }

    private func watch(_ store: DeskStore) {
        withObservationTracking {
            _ = store.toast
        } onChange: { [weak self, weak store] in
            Task { @MainActor in
                guard let self, let store else { return }
                if let message = store.toast?.message { self.messages.append(message) }
                self.watch(store)
            }
        }
    }
}

@Suite("Hardware Identity & Biometric Step-Up (S1 + S3 + I3)")
struct DeskHardwareIdentityTests {
    private static let spkiP256Prefix = Data([
        0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2A, 0x86,
        0x48, 0xCE, 0x3D, 0x02, 0x01, 0x06, 0x08, 0x2A,
        0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07, 0x03,
        0x42, 0x00,
    ])

    private static func verifyP1363Signature(
        base64URLSignature: String,
        message: String,
        spkiBase64PublicKey: String
    ) throws -> Bool {
        let der = try #require(Data(base64Encoded: spkiBase64PublicKey))
        #expect(der.count == 91)
        #expect(der.prefix(26) == spkiP256Prefix)
        let pubKey = try P256.Signing.PublicKey(derRepresentation: der)
        let rawSig = try #require(DeskBase64URL.decode(base64URLSignature))
        #expect(rawSig.count == 64)
        #expect(!base64URLSignature.contains("+"))
        #expect(!base64URLSignature.contains("/"))
        #expect(!base64URLSignature.contains("="))
        let sig = try P256.Signing.ECDSASignature(rawRepresentation: rawSig)
        return pubKey.isValidSignature(sig, for: Data(message.utf8))
    }

    private static func minimalSnapshotJSON(schemaVersion: String = "desk-v2-1", portKind: String = "remote") -> Data {
        let json = """
        {
          "schemaVersion": "\(schemaVersion)",
          "generatedAt": 1795840000000,
          "port": 8766,
          "portKind": "\(portKind)",
          "herdrOnline": true,
          "herdrError": null,
          "spaces": [],
          "decisions": [],
          "permissions": [],
          "rolloverCandidates": [],
          "voice": {
            "engine": "standby",
            "label": "Standby",
            "ready": false,
            "isCloud": false,
            "audioOut": "none",
            "hint": ""
          },
          "telemetry": {
            "updatedAt": 1795840000000,
            "machines": [],
            "gcpBurst": { "configured": false, "running": 0, "stopped": 0, "hourlyUsd": 0, "mtdUsd": 0, "capUsd": 0, "error": null, "ageS": null },
            "quotas": [],
            "licences": [],
            "tokenDays": [],
            "weeklyTotalTokens": 0,
            "ledgerReason": null
          }
        }
        """
        return Data(json.utf8)
    }

    @Test("Pairing offers its keys without asking for Face ID, works with a server that takes none, and wipes credentials on unpair")
    @MainActor
    func pairingUsesCleanBearerClaimAndWipesOnUnpair() async throws {
        let secretStore = InMemorySecretStore()
        let keyStore = InMemoryHardwareKeyStore()
        let auth = DeskAuthManager(secretStore: secretStore, hardwareKeyStore: keyStore)
        let transport = MockHTTPTransport()
        let defaults = UserDefaults(suiteName: "desk.test.hw.claim.\(UUID().uuidString)")!
        // The mock WebSocket never delivers a snapshot, so `pair()` waits out the startup
        // fallback before returning. Keep that wait short so the 2.8s "Paired as" toast is
        // still showing when the test reads it, even on a slow CI runner.
        let store = DeskStore(
            auth: auth,
            transport: transport,
            wsFactory: MockWebSocketFactory(),
            audioEngine: MockAudioDuplexEngine(),
            defaults: defaults,
            startupSnapshotFallbackDelay: 0.05
        )

        // 1) Failed claim throws cleanly without persisting pairing
        transport.handler = { _ in
            (Data(#"{"ok":false,"error":"Pairing code expired"}"#.utf8), 400)
        }
        await #expect(throws: Error.self) {
            try await store.pair(
                rawInput: "AbCdEfGhIjKlMnOpQrStUvWx1234",
                serverURLText: "https://desk.example.ts.net/",
                deviceLabel: "Test iPhone"
            )
        }
        #expect(!store.isPaired)
        #expect(!keyStore.hasKey(for: .device))
        #expect(!keyStore.hasKey(for: .biometric))

        // 2) Successful claim sends clean code + label (no hardware/biometric keys required)
        final class CaptureBox: @unchecked Sendable {
            let lock = NSLock()
            var claimBody: [String: Any]?
        }
        let captured = CaptureBox()
        transport.handler = { req in
            switch req.url?.path {
            case "/api/claim":
                if let body = req.httpBody,
                   let dict = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
                {
                    captured.lock.withLock { captured.claimBody = dict }
                }
                let body = """
                {
                  "ok": true,
                  "token": "pair-bearer-token-1234567890",
                  "device": {
                    "id": "dev-bearer-1",
                    "label": "Test iPhone",
                    "pairedAt": 1795840000000,
                    "lastUsedAt": 1795840000000,
                    "expiresAt": 1895840000000,
                    "hasDeviceKey": false,
                    "hasBiometricKey": false
                  }
                }
                """
                return (Data(body.utf8), 200)
            case "/api/snapshot":
                return (Self.minimalSnapshotJSON(), 200)
            default:
                return (Data(), 404)
            }
        }

        let shown = ShownToasts(store)
        try await store.pair(
            rawInput: "AbCdEfGhIjKlMnOpQrStUvWx1234",
            serverURLText: "https://desk.example.ts.net/",
            deviceLabel: "Test iPhone"
        )

        #expect(store.isPaired)
        #expect(store.canAccessLocalSpaces)
        #expect(await pollUntil { !shown.messages.isEmpty })
        #expect(shown.messages == ["Paired as Test iPhone"])
        #expect(keyStore.biometricPromptCount == 0)

        let claimBody = try #require(captured.lock.withLock { captured.claimBody })
        // Without these keys the device could never pass the check for plain terminals (JND-218).
        #expect(claimBody["devicePublicKey"] is String)
        #expect(claimBody["biometricPublicKey"] is String)
        #expect(!keyStore.hasKey(for: .biometric)) // this server did not take them

        // 3) Unpair wipes credentials cleanly
        await store.unpair()
        #expect(!store.isPaired)
        #expect(!store.canAccessLocalSpaces)
    }

    @Test("S1 Device session auth signs challengeId:nonce:deviceId, refreshes once on 401, and falls back on 404 older servers")
    func deviceSessionAuthHandshakeRefreshAndBackwardCompatibility() async throws {
        let secretStore = InMemorySecretStore()
        let keyStore = InMemoryHardwareKeyStore()
        let auth = DeskAuthManager(secretStore: secretStore, hardwareKeyStore: keyStore)
        let bundle = try await auth.generatePairingKeyBundle()
        let devPub = try #require(bundle.devicePublicKeySPKIBase64)

        let device = PairedDeviceSummary(
            id: "dev-s1",
            label: "My iPhone",
            pairedAt: 1,
            lastUsedAt: 1,
            expiresAt: 9_999_999_999_999,
            hasDeviceKey: true,
            hasBiometricKey: true
        )
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "pairing-bearer-000",
            localUnlockSecret: nil,
            device: device
        )

        final class ServerState: @unchecked Sendable {
            let lock = NSLock()
            var challengeSeq = 0
            var sessionSignatures: [(challengeId: String, nonce: String, sig: String)] = []
            var expireFirstSessionOnce = true
        }
        let state = ServerState()
        let transport = MockHTTPTransport()
        transport.handler = { req in
            switch req.url?.path {
            case "/api/auth/challenge":
                // Must authenticate with pairing bearer token, not expired session token
                #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer pairing-bearer-000")
                let seq = state.lock.withLock { () -> Int in
                    state.challengeSeq += 1
                    return state.challengeSeq
                }
                let body = #"{"ok":true,"challengeId":"ch-\#(seq)","nonce":"nonce-\#(seq)","expiresAt":9999999999999}"#
                return (Data(body.utf8), 200)

            case "/api/auth/session":
                let bodyDict = (try? JSONSerialization.jsonObject(with: req.httpBody ?? Data()) as? [String: Any]) ?? [:]
                let cid = bodyDict["challengeId"] as? String ?? ""
                let sig = bodyDict["signature"] as? String ?? ""
                let seq = cid.replacingOccurrences(of: "ch-", with: "")
                state.lock.withLock {
                    state.sessionSignatures.append((cid, "nonce-\(seq)", sig))
                }
                let tok = "session-token-\(seq)"
                let resp = #"{"ok":true,"sessionToken":"\#(tok)","expiresAt":9999999999999}"#
                return (Data(resp.utf8), 200)

            case "/api/snapshot":
                let authHeader = req.value(forHTTPHeaderField: "Authorization")
                if authHeader == "Bearer session-token-1" {
                    let shouldExpire = state.lock.withLock { () -> Bool in
                        if state.expireFirstSessionOnce {
                            state.expireFirstSessionOnce = false
                            return true
                        }
                        return false
                    }
                    if shouldExpire {
                        return (Data(#"{"error":"session expired"}"#.utf8), 401)
                    }
                }
                if authHeader == "Bearer session-token-2" {
                    return (Self.minimalSnapshotJSON(), 200)
                }
                return (Data(#"{"error":"unauthorized"}"#.utf8), 401)

            default:
                return (Data(), 404)
            }
        }

        let api = DeskAPIClient(auth: auth, transport: transport)
        let snap = try await api.snapshot()
        #expect(snap.schemaVersion == "desk-v2-1")

        let sigs = state.lock.withLock { state.sessionSignatures }
        #expect(sigs.count == 2)
        for item in sigs {
            let valid = try Self.verifyP1363Signature(
                base64URLSignature: item.sig,
                message: "\(item.challengeId):\(item.nonce):dev-s1",
                spkiBase64PublicKey: devPub
            )
            #expect(valid)
        }

        // Backward compatibility: older unconfirmed server (hasDeviceKey == nil) returning 404 on /api/auth/challenge falls back cleanly to Bearer token
        let legacyDevice = PairedDeviceSummary(
            id: "dev-legacy-check",
            label: "My iPhone",
            pairedAt: 1,
            lastUsedAt: 1,
            expiresAt: 9_999_999_999_999,
            hasDeviceKey: nil,
            hasBiometricKey: nil
        )
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "pairing-bearer-000",
            localUnlockSecret: nil,
            device: legacyDevice
        )
        let legacyTransport = MockHTTPTransport()
        legacyTransport.handler = { req in
            if req.url?.path == "/api/auth/challenge" {
                return (Data(#"{"error":"not found"}"#.utf8), 404)
            }
            if req.url?.path == "/api/snapshot" {
                #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer pairing-bearer-000")
                return (Self.minimalSnapshotJSON(), 200)
            }
            return (Data(), 404)
        }
        let legacyAPI = DeskAPIClient(auth: auth, transport: legacyTransport)
        _ = try await legacyAPI.snapshot()
        _ = try await legacyAPI.snapshot()
        let challengeCalls = legacyTransport.recordedRequests.filter { $0.url?.path == "/api/auth/challenge" }
        #expect(challengeCalls.count == 1)

        // Enrolled device (hasDeviceKey/hasBiometricKey == true) receiving a 404 on /api/auth/challenge MUST fail closed (no downgrade)
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "pairing-bearer-enrolled",
            localUnlockSecret: nil,
            device: device
        )
        let failClosedTransport = MockHTTPTransport()
        failClosedTransport.handler = { req in
            if req.url?.path == "/api/auth/challenge" {
                return (Data(#"{"error":"endpoint missing"}"#.utf8), 404)
            }
            return (Self.minimalSnapshotJSON(), 200)
        }
        let enrolledAPI = DeskAPIClient(auth: auth, transport: failClosedTransport)
        await #expect(throws: DeskAPIError.httpError(status: 404, message: "endpoint missing")) {
            _ = try await enrolledAPI.snapshot()
        }
        let snapshotReqs = failClosedTransport.recordedRequests.filter { $0.url?.path == "/api/snapshot" }
        #expect(snapshotReqs.isEmpty)
        #expect(await auth.isServerDeviceSessionSupported() != false)
    }

    @Test("Remote actions run smoothly with zero biometric step-up prompts on upgraded devices")
    func remoteActionsTriggerZeroBiometricStepUpPrompts() async throws {
        let secretStore = InMemorySecretStore()
        let keyStore = InMemoryHardwareKeyStore()
        let auth = DeskAuthManager(secretStore: secretStore, hardwareKeyStore: keyStore)
        _ = try await auth.generatePairingKeyBundle()

        let device = PairedDeviceSummary(
            id: "dev-s3",
            label: "My iPhone",
            pairedAt: 1,
            lastUsedAt: 1,
            expiresAt: 9_999_999_999_999,
            hasDeviceKey: true,
            hasBiometricKey: true
        )
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "pairing-bearer-s3",
            localUnlockSecret: "legacy-secret",
            device: device
        )
        await auth.setDeviceSession(token: "active-session-s3", expiresAtEpochMs: 9_999_999_999_999)

        let transport = MockHTTPTransport()
        transport.handler = { req in
            let path = req.url?.path ?? ""
            #expect(req.value(forHTTPHeaderField: DeskProtocolConstants.biometricChallengeHeader) == nil)
            #expect(req.value(forHTTPHeaderField: DeskProtocolConstants.biometricSignatureHeader) == nil)
            if path.hasPrefix("/api/permissions/") {
                return (Data(#"{"delivered":true,"paneId":"w1:p1"}"#.utf8), 200)
            }
            if path.hasPrefix("/api/terminal/") {
                return (Data(#"{"ok":true,"paneId":"w1:p1"}"#.utf8), 200)
            }
            if path.hasPrefix("/api/spaces/") {
                return (Data(#"{"ok":true,"spaceKey":"new-space","label":"NEW"}"#.utf8), 200)
            }
            return (Data(), 404)
        }

        let api = DeskAPIClient(auth: auth, transport: transport)
        _ = try await api.respondPermission(id: "perm-1", paneId: "w1:p1", responseText: "allow_once")
        _ = try await api.respondPermission(id: "perm-1", paneId: "w1:p1", responseText: "allow_always")
        _ = try await api.sendTerminalInput(paneId: "w1:p1", text: "ls")
        _ = try await api.createSpace(SpaceCreateRequest(label: "NEW"))
        _ = try await api.closeSpace(spaceKey: "new-space", force: true)
        #expect(keyStore.biometricPromptCount == 0)
        #expect(keyStore.biometricSignCount == 0)
    }

    @Test("PermissionOptionPolicy identifies standing 'always' options and DeskProtocolCompatibility checks schema versions")
    func permissionOptionPolicyAndProtocolVersionChecks() async throws {
        let alwaysOpt = PromptOption(key: "2", label: "Yes, allow always for this project", selected: false)
        let onceOpt = PromptOption(key: "1", label: "Yes, allow once", selected: true)
        let dontAskOpt = PromptOption(key: "3", label: "Allow and don't ask again", selected: false)
        let sessionOpt = PromptOption(key: "4", label: "Yes, allow all edits during this session", selected: false)
        let autoAcceptOpt = PromptOption(key: "5", label: "Yes, and auto-accept edits", selected: false)
        #expect(PermissionOptionPolicy.requiresBiometricStepUp(option: alwaysOpt))
        #expect(!PermissionOptionPolicy.requiresBiometricStepUp(option: onceOpt))
        #expect(PermissionOptionPolicy.requiresBiometricStepUp(option: dontAskOpt))
        #expect(PermissionOptionPolicy.requiresBiometricStepUp(option: sessionOpt))
        #expect(PermissionOptionPolicy.requiresBiometricStepUp(option: autoAcceptOpt))

        #expect(DeskProtocolCompatibility.evaluate("desk-v2-1") == .compatible)
        #expect(DeskProtocolCompatibility.evaluate("desk-v2-2") == .compatible)
        #expect(DeskProtocolCompatibility.evaluate("desk-v2-9") == .newerMinor("desk-v2-9"))
        #expect(DeskProtocolCompatibility.evaluate("desk-v3-1") == .incompatible("desk-v3-1"))
        #expect(DeskProtocolCompatibility.evaluate("bogus") == .incompatible("bogus"))

        // DeskAPIClient.snapshot fails closed on incompatible protocol version
        let auth = DeskAuthManager(secretStore: InMemorySecretStore(), hardwareKeyStore: InMemoryHardwareKeyStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "tok-proto",
            localUnlockSecret: nil,
            device: nil
        )
        let transport = MockHTTPTransport()
        transport.handler = { _ in (Self.minimalSnapshotJSON(schemaVersion: "desk-v3-0"), 200) }
        let api = DeskAPIClient(auth: auth, transport: transport)
        await #expect(throws: DeskAPIError.incompatibleProtocol("desk-v3-0")) {
            _ = try await api.snapshot()
        }
    }

    @Test("Ad-hoc macOS build pairs cleanly without noisy team-signing warnings")
    @MainActor
    func adHocMacFallbackPairingIsClean() async throws {
        let secretStore = InMemorySecretStore()
        secretStore.saveErrorByKey[.localUnlockSecret] = KeychainError.biometricStorageUnavailable
        let keyStore = InMemoryHardwareKeyStore()
        keyStore.simulateAdHocUnavailable = true
        let auth = DeskAuthManager(secretStore: secretStore, hardwareKeyStore: keyStore)
        let transport = MockHTTPTransport()
        transport.handler = { req in
            if req.url?.path == "/api/claim" {
                let body = """
                {
                  "ok": true,
                  "token": "adhoc-bearer-token-1234567890",
                  "device": {
                    "id": "dev-adhoc",
                    "label": "AdHoc Mac",
                    "pairedAt": 1,
                    "lastUsedAt": 1,
                    "expiresAt": 9999999999999
                  }
                }
                """
                return (Data(body.utf8), 200)
            }
            if req.url?.path == "/api/snapshot" {
                return (Self.minimalSnapshotJSON(), 200)
            }
            return (Data(), 404)
        }
        let defaults = UserDefaults(suiteName: "desk.test.adhoc.\(UUID().uuidString)")!
        let store = DeskStore(
            auth: auth,
            transport: transport,
            wsFactory: MockWebSocketFactory(),
            audioEngine: MockAudioDuplexEngine(),
            defaults: defaults
        )

        let shown = ShownToasts(store)
        try await store.pair(
            rawInput: "AbCdEfGhIjKlMnOpQrStUvWx1234",
            serverURLText: "https://desk.example.ts.net/",
            deviceLabel: "AdHoc Mac"
        )
        #expect(store.isPaired)
        #expect(store.canAccessLocalSpaces)
        #expect(await pollUntil { !shown.messages.isEmpty })
        #expect(shown.messages == ["Paired as AdHoc Mac"])
        await store.snapshotStream.stop()
    }

    @Test("Delayed 401 after switching servers never sends the new server's session token to the old server")
    func delayed401AfterServerSwitchNeverLeaksNewTokenToOldOrigin() async throws {
        let secretStore = InMemorySecretStore()
        let keyStore = InMemoryHardwareKeyStore()
        let auth = DeskAuthManager(secretStore: secretStore, hardwareKeyStore: keyStore)
        _ = try await auth.generatePairingKeyBundle()
        let oldDevice = PairedDeviceSummary(
            id: "dev-old",
            label: "Old",
            pairedAt: 1,
            lastUsedAt: 1,
            expiresAt: 9_999_999_999_999,
            hasDeviceKey: true,
            hasBiometricKey: true
        )
        try await auth.savePairing(
            serverURL: URL(string: "https://old-server.example.ts.net/")!,
            bearerToken: "old-bearer",
            localUnlockSecret: nil,
            device: oldDevice
        )
        await auth.setDeviceSession(token: "old-session-tok", expiresAtEpochMs: 9_999_999_999_999)

        final class AsyncSwitchTransport: HTTPTransport, @unchecked Sendable {
            let auth: DeskAuthManager
            let lock = NSLock()
            var recorded: [URLRequest] = []

            init(auth: DeskAuthManager) { self.auth = auth }

            func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                lock.withLock { recorded.append(request) }
                if request.url?.host == "old-server.example.ts.net" {
                    // Simulate user switching servers while this old-server request was in flight
                    let newDevice = PairedDeviceSummary(
                        id: "dev-new",
                        label: "New",
                        pairedAt: 2,
                        lastUsedAt: 2,
                        expiresAt: 9_999_999_999_999,
                        hasDeviceKey: true,
                        hasBiometricKey: true
                    )
                    try await auth.savePairing(
                        serverURL: URL(string: "https://new-server.example.ts.net/")!,
                        bearerToken: "new-bearer",
                        localUnlockSecret: nil,
                        device: newDevice
                    )
                    await auth.setDeviceSession(token: "new-secret-session-tok", expiresAtEpochMs: 9_999_999_999_999)
                    let resp = HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: "HTTP/1.1", headerFields: nil)!
                    return (Data(#"{"error":"session expired"}"#.utf8), resp)
                }
                let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (Data("{}".utf8), resp)
            }
        }

        let switchTransport = AsyncSwitchTransport(auth: auth)
        let api = DeskAPIClient(auth: auth, transport: switchTransport)
        await #expect(throws: DeskAPIError.unauthorized("session expired")) {
            _ = try await api.snapshot()
        }
        let sentToOld = switchTransport.lock.withLock { switchTransport.recorded }
            .filter { $0.url?.host == "old-server.example.ts.net" }
        #expect(sentToOld.count == 1)
        #expect(sentToOld.first?.value(forHTTPHeaderField: "Authorization") == "Bearer old-session-tok")
    }

    @Test("TerminalStreamClient sends 10 rapid inputs in FIFO order over WS with zero biometric prompts")
    func terminalStreamOrderedWSZeroBiometricFriction() async throws {
        let secretStore = InMemorySecretStore()
        let keyStore = InMemoryHardwareKeyStore()
        let auth = DeskAuthManager(secretStore: secretStore, hardwareKeyStore: keyStore)
        _ = try await auth.generatePairingKeyBundle()
        let device = PairedDeviceSummary(
            id: "dev-term",
            label: "My iPhone",
            pairedAt: 1,
            lastUsedAt: 1,
            expiresAt: 9_999_999_999_999,
            hasDeviceKey: true,
            hasBiometricKey: true
        )
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "term-bearer",
            localUnlockSecret: nil,
            device: device
        )
        await auth.setDeviceSession(token: "term-session-tok", expiresAtEpochMs: 9_999_999_999_999)

        let transport = MockHTTPTransport()
        let wsFactory = MockWebSocketFactory()
        let api = DeskAPIClient(auth: auth, transport: transport)
        let termClient = TerminalStreamClient(api: api, wsFactory: wsFactory)

        await termClient.connect(paneId: "w1:p1", format: .ansi, source: .visible, lines: 80) { _ in }
        try await Task.sleep(for: .milliseconds(30))

        let chars = ["0", "1", "2", "3", "4", "5", "6", "7", "8", "9"]
        for ch in chars {
            try await termClient.sendInput(text: ch, keys: nil)
        }

        let ws = wsFactory.taskToReturn
        let inputPayloads = ws.sentTexts.compactMap { raw -> [String: Any]? in
            guard let data = raw.data(using: .utf8),
                  let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  dict["type"] as? String == "input"
            else { return nil }
            return dict
        }

        #expect(inputPayloads.count == 10)
        #expect(inputPayloads.compactMap { $0["text"] as? String } == chars)
        #expect(keyStore.biometricPromptCount == 0)
        #expect(keyStore.biometricSignCount == 0)

        let terminalHTTPReqs = transport.recordedRequests.filter { $0.url?.path.contains("/api/terminal/") == true }
        #expect(terminalHTTPReqs.isEmpty)

        await termClient.disconnect()
    }

    @Test("Enrolled device pairing fails closed when local device key is missing")
    func enrolledPairingFailsClosedWhenLocalDeviceKeyIsMissing() async throws {
        let secretStore1 = InMemorySecretStore()
        let keyStore1 = InMemoryHardwareKeyStore()
        let auth1 = DeskAuthManager(secretStore: secretStore1, hardwareKeyStore: keyStore1)
        let enrolledDevice = PairedDeviceSummary(
            id: "dev-missing-keys",
            label: "My iPhone",
            pairedAt: 1,
            lastUsedAt: 1,
            expiresAt: 9_999_999_999_999,
            hasDeviceKey: true,
            hasBiometricKey: false
        )
        try await auth1.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "enrolled-bearer",
            localUnlockSecret: nil,
            device: enrolledDevice
        )
        let transport1 = MockHTTPTransport()
        transport1.handler = { _ in (Self.minimalSnapshotJSON(), 200) }
        let api1 = DeskAPIClient(auth: auth1, transport: transport1)

        await #expect(throws: HardwareKeyError.keyNotFound(.device)) {
            _ = try await api1.snapshot()
        }
        #expect(transport1.recordedRequests.isEmpty)
    }

    @Test("Pre-transmission pairing switch during device session handshake aborts without sending request to old server")
    func preTransmissionPairingSwitchAbortsRequestBeforeSending() async throws {
        let secretStore = InMemorySecretStore()
        let keyStore = InMemoryHardwareKeyStore()
        let auth = DeskAuthManager(secretStore: secretStore, hardwareKeyStore: keyStore)
        _ = try await auth.generatePairingKeyBundle()
        let oldDevice = PairedDeviceSummary(
            id: "dev-old-pre",
            label: "Old",
            pairedAt: 1,
            lastUsedAt: 1,
            expiresAt: 9_999_999_999_999,
            hasDeviceKey: true,
            hasBiometricKey: true
        )
        try await auth.savePairing(
            serverURL: URL(string: "https://old-pre.example.ts.net/")!,
            bearerToken: "old-pre-bearer",
            localUnlockSecret: nil,
            device: oldDevice
        )

        final class PreSwitchTransport: HTTPTransport, @unchecked Sendable {
            let auth: DeskAuthManager
            let lock = NSLock()
            var recorded: [URLRequest] = []

            init(auth: DeskAuthManager) { self.auth = auth }

            func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                lock.withLock { recorded.append(request) }
                if request.url?.path == "/api/auth/challenge" {
                    // User switches servers while /api/auth/challenge is in flight
                    let newDevice = PairedDeviceSummary(
                        id: "dev-new-pre",
                        label: "New",
                        pairedAt: 2,
                        lastUsedAt: 2,
                        expiresAt: 9_999_999_999_999,
                        hasDeviceKey: true,
                        hasBiometricKey: true
                    )
                    try await auth.savePairing(
                        serverURL: URL(string: "https://new-pre.example.ts.net/")!,
                        bearerToken: "new-pre-bearer",
                        localUnlockSecret: nil,
                        device: newDevice
                    )
                    let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                    return (Data(#"{"ok":true,"challengeId":"ch-stale","nonce":"n-stale","expiresAt":9999999999999}"#.utf8), resp)
                }
                let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (DeskHardwareIdentityTests.minimalSnapshotJSON(), resp)
            }
        }

        let transport = PreSwitchTransport(auth: auth)
        let api = DeskAPIClient(auth: auth, transport: transport)
        await #expect(throws: Error.self) {
            _ = try await api.snapshot()
        }
        let snapshotReqs = transport.lock.withLock { transport.recorded }.filter { $0.url?.path == "/api/snapshot" }
        #expect(snapshotReqs.isEmpty)
        let sessionReqs = transport.lock.withLock { transport.recorded }.filter { $0.url?.path == "/api/auth/session" }
        #expect(sessionReqs.isEmpty)
    }

    @Test("makeRequest refuses attaching pairing credentials to a different explicit baseURL origin")
    func explicitCrossOriginBaseURLRefusesCredentials() async throws {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore(), hardwareKeyStore: InMemoryHardwareKeyStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://trusted.example.ts.net/")!,
            bearerToken: "secret-bearer",
            localUnlockSecret: nil,
            device: nil
        )
        await auth.setLocalUnlockSession(token: "secret-unlock", expiresAtEpochMs: 9_999_999_999_999)
        let api = DeskAPIClient(auth: auth, transport: MockHTTPTransport())

        await #expect(throws: DeskAPIError.forbidden("Cannot attach pairing credentials to a different server origin.")) {
            _ = try await api.makeRequest(
                baseURL: URL(string: "https://other-host.example.ts.net/")!,
                method: "GET",
                path: "/api/snapshot",
                requiresAuth: true
            )
        }

        // Unauthenticated health probe on another origin stays credential-free and succeeds
        let probe = try await api.makeRequest(
            baseURL: URL(string: "https://other-host.example.ts.net/")!,
            method: "GET",
            path: "/api/health",
            requiresAuth: false,
            allowLocalUnlockHeader: false,
            useDeviceSessionToken: false
        )
        #expect(probe.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(probe.value(forHTTPHeaderField: DeskProtocolConstants.localUnlockHeader) == nil)
    }

    @Test("Local unlock token cleared during device session handshake is never attached to the outgoing request")
    func localUnlockClearedMidHandshakeIsNeverAttached() async throws {
        let keyStore = InMemoryHardwareKeyStore()
        let auth = DeskAuthManager(secretStore: InMemorySecretStore(), hardwareKeyStore: keyStore)
        _ = try await auth.generatePairingKeyBundle()
        let device = PairedDeviceSummary(
            id: "dev-lock-race",
            label: "My iPhone",
            pairedAt: 1,
            lastUsedAt: 1,
            expiresAt: 9_999_999_999_999,
            hasDeviceKey: true,
            hasBiometricKey: true
        )
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "bearer-lock-race",
            localUnlockSecret: nil,
            device: device
        )
        await auth.setLocalUnlockSession(token: "live-unlock-tok", expiresAtEpochMs: 9_999_999_999_999)

        final class LockMidHandshakeTransport: HTTPTransport, @unchecked Sendable {
            let auth: DeskAuthManager
            let lock = NSLock()
            var snapshotReq: URLRequest?
            init(auth: DeskAuthManager) { self.auth = auth }

            func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                let resp200 = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                if request.url?.path == "/api/auth/challenge" {
                    // User locks private Spaces while session handshake is in flight
                    await auth.clearLocalUnlockSession()
                    return (Data(#"{"ok":true,"challengeId":"ch-lr","nonce":"n-lr","expiresAt":9999999999999}"#.utf8), resp200)
                }
                if request.url?.path == "/api/auth/session" {
                    return (Data(#"{"ok":true,"sessionToken":"sess-lr","expiresAt":9999999999999}"#.utf8), resp200)
                }
                if request.url?.path == "/api/snapshot" {
                    lock.withLock { snapshotReq = request }
                    return (DeskHardwareIdentityTests.minimalSnapshotJSON(), resp200)
                }
                return (Data(), resp200)
            }
        }

        let transport = LockMidHandshakeTransport(auth: auth)
        let api = DeskAPIClient(auth: auth, transport: transport)
        _ = try await api.snapshot()
        let captured = try #require(transport.lock.withLock { transport.snapshotReq })
        #expect(captured.value(forHTTPHeaderField: DeskProtocolConstants.localUnlockHeader) == nil)
    }
}
