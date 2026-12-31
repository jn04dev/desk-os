import Darwin
import Foundation

public enum DeskAPIError: Error, LocalizedError, Equatable, Sendable {
    case notPaired
    case invalidResponse
    case unauthorized(String)
    case forbidden(String)
    case conflict(String)
    case rateLimited(String)
    case httpError(status: Int, message: String)
    case decodingFailed(String)
    case incompatibleProtocol(String)
    /// Desk Server wants a biometric check first (JND-218).
    case biometricRefused(BiometricRefusal)
    case network(String)

    public var errorDescription: String? {
        switch self {
        case .notPaired:
            return "This iPhone is not paired with Desk v2."
        case .invalidResponse:
            return "Received an invalid response from Desk v2."
        case .unauthorized(let msg):
            return msg
        case .forbidden(let msg):
            return msg
        case .conflict(let msg):
            return msg
        case .rateLimited(let msg):
            return msg
        case .httpError(let status, let msg):
            let trimmed = msg.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return "Desk v2 error (\(status))"
            }
            let generic = HTTPURLResponse.localizedString(forStatusCode: status)
            if trimmed.caseInsensitiveCompare(generic) == .orderedSame {
                return "Desk v2 error (\(status)): \(trimmed)"
            }
            return trimmed
        case .decodingFailed(let detail):
            return "Could not decode Desk v2 payload: \(detail)"
        case .incompatibleProtocol(let version):
            return "Incompatible Desk v2 protocol version (\(version)). Update Desk to continue."
        case .biometricRefused(let refusal):
            return RemoteShellCopy.refused(refusal)
        case .network(let detail):
            return detail
        }
    }
}

public protocol HTTPTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
    func download(
        for request: URLRequest,
        to destinationURL: URL,
        progress: (@Sendable (Double) -> Void)?
    ) async throws -> (Data?, HTTPURLResponse)
}

public extension HTTPTransport {
    func download(
        for request: URLRequest,
        to destinationURL: URL,
        progress: (@Sendable (Double) -> Void)?
    ) async throws -> (Data?, HTTPURLResponse) {
        let (data, http) = try await self.data(for: request)
        guard (200...299).contains(http.statusCode) else {
            return (data, http)
        }
        do {
            try? FileManager.default.removeItem(at: destinationURL)
            try data.write(to: destinationURL, options: .atomic)
            progress?(1.0)
            return (nil, http)
        } catch {
            try? FileManager.default.removeItem(at: destinationURL)
            throw DeskAPIError.network("Failed to write downloaded file: \(error.localizedDescription)")
        }
    }
}

/// Delegate attached to the main API `URLSession` to refuse all HTTP redirects so
/// `Authorization` and `X-Desk-Local-Unlock` headers can never follow a redirect off-origin.
private final class NoRedirectSessionDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

/// Ephemeral URLSession transport with cookies explicitly disabled so `Authorization: Bearer`
/// can never collide with a stale `desk_v2` cookie on Desk v2's remote guard, and HTTP redirects
/// strictly refused on both regular API calls and streaming downloads.
public final class URLSessionHTTPTransport: HTTPTransport, @unchecked Sendable {
    public let session: URLSession

    public init(
        timeoutInterval: TimeInterval = 20,
        protocolClasses: [AnyClass]? = nil
    ) {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpShouldSetCookies = false
        cfg.httpCookieAcceptPolicy = .never
        cfg.httpCookieStorage = nil
        cfg.urlCache = nil
        cfg.timeoutIntervalForRequest = timeoutInterval
        cfg.timeoutIntervalForResource = max(timeoutInterval * 6, 120)
        cfg.waitsForConnectivity = false
        if let protocolClasses {
            cfg.protocolClasses = protocolClasses
        }
        self.session = URLSession(configuration: cfg, delegate: NoRedirectSessionDelegate(), delegateQueue: nil)
    }

    deinit {
        session.finishTasksAndInvalidate()
    }

    private static let redirectStatusCodes: Set<Int> = [301, 302, 303, 307, 308]

    public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw DeskAPIError.network(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw DeskAPIError.invalidResponse
        }
        if Self.redirectStatusCodes.contains(http.statusCode) {
            throw DeskAPIError.forbidden("HTTP redirects are not permitted.")
        }
        return (data, http)
    }

    /// Streams a response body directly to `destinationURL` without loading the payload into memory,
    /// refuses HTTP redirects so bearer tokens can never leak off-origin, opens the target file with
    /// `O_NOFOLLOW | 0600`, and supports cooperative Swift `Task` cancellation.
    public func download(
        for request: URLRequest,
        to destinationURL: URL,
        progress: (@Sendable (Double) -> Void)?
    ) async throws -> (Data?, HTTPURLResponse) {
        try await StreamingFileDownloadDelegate.download(
            request: request,
            to: destinationURL,
            progress: progress,
            redirectPolicy: nil
        )
    }
}

/// Platform-agnostic client identity metadata attached as `X-Desk-Client`, `X-Desk-Version`, and `X-Desk-Build`.
public struct DeskClientMetadata: Sendable, Equatable {
    public let client: String
    public let version: String?
    public let build: String?

    public init(client: String, version: String? = nil, build: String? = nil) {
        self.client = client
        self.version = version
        self.build = build
    }

    public static func current(bundle: Bundle = .main) -> DeskClientMetadata {
        #if os(macOS)
        let defaultClient = "macos"
        #elseif os(iOS)
        let defaultClient = "ios"
        #else
        let defaultClient = "unknown"
        #endif

        let version = (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let build = (bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return DeskClientMetadata(
            client: defaultClient,
            version: (version?.isEmpty == false) ? version : nil,
            build: (build?.isEmpty == false) ? build : nil
        )
    }
}

/// Coalesces concurrent ES256 device session handshakes (`POST /api/auth/challenge` -> `POST /api/auth/session`)
/// per pairing generation so parallel API calls share one round trip and stale handshakes across server switches are discarded.
private actor DeviceSessionRefreshCoordinator {
    private var inFlightGeneration: UInt64?
    private var inFlight: Task<String?, Error>?

    func coalesce(
        generation: UInt64,
        _ work: @escaping @Sendable () async throws -> String?
    ) async throws -> String? {
        if let existing = inFlight, inFlightGeneration == generation {
            return try await existing.value
        }
        inFlight?.cancel()
        let task = Task {
            try await work()
        }
        inFlightGeneration = generation
        inFlight = task
        defer {
            if inFlightGeneration == generation {
                inFlight = nil
                inFlightGeneration = nil
            }
        }
        return try await task.value
    }
}

public final class DeskAPIClient: Sendable {
    public let auth: DeskAuthManager
    public let clientMetadata: DeskClientMetadata
    private let transport: HTTPTransport
    private let decoder: JSONDecoder
    private let encoder: JSONEncoder
    private let sessionRefreshCoordinator = DeviceSessionRefreshCoordinator()

    public init(
        auth: DeskAuthManager,
        transport: HTTPTransport = URLSessionHTTPTransport(),
        clientMetadata: DeskClientMetadata = .current()
    ) {
        self.auth = auth
        self.transport = transport
        self.clientMetadata = clientMetadata
        self.decoder = JSONDecoder()
        self.encoder = JSONEncoder()
    }

    private struct BuiltRequest: Sendable {
        var request: URLRequest
        let pairingGeneration: UInt64
        let attachedLocalUnlockHeader: Bool
        let expectedBiometricSessionEpoch: UInt64?
    }

    // MARK: - Request Builders

    /// Builds an authenticated HTTP request.
    /// Hard safety invariants:
    /// 1. `X-Desk-Local-Unlock` is NEVER attached when `allowLocalUnlockHeader == false`
    ///    (specifically all `/api/voice` and `/api/voicews` routes).
    /// 2. When a remote device holds a hardware P-256 device key and the server supports
    ///    `/api/auth/challenge` + `/api/auth/session`, uses the short-lived device-bound session token.
    public func makeRequest(
        baseURL: URL? = nil,
        method: String,
        path: String,
        queryItems: [URLQueryItem] = [],
        body: Data? = nil,
        requiresAuth: Bool = true,
        allowLocalUnlockHeader: Bool = true,
        useDeviceSessionToken: Bool = true,
        expectedPairingGeneration: UInt64? = nil,
        timeoutInterval: TimeInterval? = nil
    ) async throws -> URLRequest {
        try await buildRequest(
            baseURL: baseURL,
            method: method,
            path: path,
            queryItems: queryItems,
            body: body,
            requiresAuth: requiresAuth,
            allowLocalUnlockHeader: allowLocalUnlockHeader,
            useDeviceSessionToken: useDeviceSessionToken,
            expectedPairingGeneration: expectedPairingGeneration,
            timeoutInterval: timeoutInterval
        ).request
    }

    private func buildRequest(
        baseURL: URL? = nil,
        method: String,
        path: String,
        queryItems: [URLQueryItem] = [],
        body: Data? = nil,
        requiresAuth: Bool = true,
        allowLocalUnlockHeader: Bool = true,
        useDeviceSessionToken: Bool = true,
        expectedPairingGeneration: UInt64? = nil,
        expectedBiometricSessionEpoch: UInt64? = nil,
        timeoutInterval: TimeInterval? = nil,
        extraHeaders: [String: String] = [:]
    ) async throws -> BuiltRequest {
        let snapshot = await auth.currentRequestSnapshot()
        if let expectedPairingGeneration, snapshot.generation != expectedPairingGeneration {
            throw DeskAPIError.unauthorized("Pairing changed before sending request.")
        }
        if let expectedBiometricSessionEpoch,
           auth.currentBiometricSessionEpoch() != expectedBiometricSessionEpoch
        {
            throw CancellationError()
        }
        let resolvedBase = baseURL ?? snapshot.serverURL
        let attachesCredentials = requiresAuth || allowLocalUnlockHeader
        if attachesCredentials, baseURL != nil {
            let targetOrigin = DeskURLPolicy.originHeaderValue(for: resolvedBase)
            let pairedOrigin = DeskURLPolicy.originHeaderValue(for: snapshot.serverURL)
            guard targetOrigin != nil, targetOrigin == pairedOrigin else {
                throw DeskAPIError.forbidden("Cannot attach pairing credentials to a different server origin.")
            }
        }
        let url = DeskURLPolicy.endpointURL(baseURL: resolvedBase, path: path, queryItems: queryItems)
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.httpShouldHandleCookies = false
        if let timeoutInterval {
            req.timeoutInterval = timeoutInterval
        }
        applyClientMetadataHeaders(to: &req)

        let isLoopback = DeskURLPolicy.isLoopbackHTTP(resolvedBase)
        if isLoopback, let origin = DeskURLPolicy.originHeaderValue(for: resolvedBase) {
            req.setValue(origin, forHTTPHeaderField: "Origin")
        }

        if requiresAuth {
            guard let pairingToken = snapshot.bearerToken else {
                throw DeskAPIError.notPaired
            }
            if pairingToken == DeskProtocolConstants.localLoopbackToken {
                guard isLoopback else {
                    throw DeskAPIError.notPaired
                }
            } else {
                let effectiveToken: String
                if !isLoopback && useDeviceSessionToken,
                   let sessionToken = try await resolveDeviceSessionTokenIfApplicable(
                       forceRefresh: false,
                       expectedGeneration: snapshot.generation,
                       expectedBaseURL: resolvedBase,
                       expectedDevice: snapshot.device
                   )
                {
                    effectiveToken = sessionToken
                } else {
                    effectiveToken = pairingToken
                }
                guard await auth.currentPairingGeneration() == snapshot.generation else {
                    throw DeskAPIError.unauthorized("Pairing changed while preparing request.")
                }
                req.setValue("Bearer \(effectiveToken)", forHTTPHeaderField: "Authorization")
            }
        }

        var attachedLocalUnlockHeader = false
        let isVoiceRoute = path.hasPrefix("/api/voice")
        if allowLocalUnlockHeader && !isVoiceRoute && !isLoopback {
            if let unlockToken = try await auth.activeLocalUnlockToken(expectedGeneration: snapshot.generation) {
                req.setValue(unlockToken, forHTTPHeaderField: DeskProtocolConstants.localUnlockHeader)
                attachedLocalUnlockHeader = true
            }
        }

        if let body {
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        for (header, value) in extraHeaders {
            if isVoiceRoute && header.caseInsensitiveCompare(DeskProtocolConstants.localUnlockHeader) == .orderedSame {
                continue
            }
            req.setValue(value, forHTTPHeaderField: header)
        }
        if let expectedBiometricSessionEpoch,
           auth.currentBiometricSessionEpoch() != expectedBiometricSessionEpoch
        {
            throw CancellationError()
        }
        return BuiltRequest(
            request: req,
            pairingGeneration: snapshot.generation,
            attachedLocalUnlockHeader: attachedLocalUnlockHeader,
            expectedBiometricSessionEpoch: expectedBiometricSessionEpoch
        )
    }

    /// Builds a WebSocket upgrade `URLRequest` for `/api/ws`, `/api/terminal/:paneId/ws`, or `/api/voicews`.
    /// The server ends a socket when the session token that opened it expires (`sessionExpired`);
    /// `forceRefreshSession` gets a new token first, which then lasts its full 15 minutes.
    public func makeWebSocketRequest(
        path: String,
        queryItems: [URLQueryItem] = [],
        voiceTicket: String? = nil,
        allowLocalUnlockHeader: Bool = true,
        expectedPairingGeneration: UInt64? = nil,
        extraHeaders: [String: String] = [:],
        forceRefreshSession: Bool = false
    ) async throws -> URLRequest {
        let snapshot = await auth.currentRequestSnapshot()
        if let expectedPairingGeneration, snapshot.generation != expectedPairingGeneration {
            throw DeskAPIError.unauthorized("Pairing changed before opening WebSocket.")
        }
        guard let pairingToken = snapshot.bearerToken else {
            throw DeskAPIError.notPaired
        }
        let baseURL = snapshot.serverURL
        let isLoopback = DeskURLPolicy.isLoopbackHTTP(baseURL)
        let url = DeskURLPolicy.webSocketURL(baseURL: baseURL, path: path, queryItems: queryItems)
        var req = URLRequest(url: url)
        req.httpShouldHandleCookies = false
        applyClientMetadataHeaders(to: &req)
        if isLoopback, let origin = DeskURLPolicy.originHeaderValue(for: baseURL) {
            req.setValue(origin, forHTTPHeaderField: "Origin")
        }
        if pairingToken == DeskProtocolConstants.localLoopbackToken {
            guard isLoopback else {
                throw DeskAPIError.notPaired
            }
        } else {
            let effectiveToken: String
            if !isLoopback,
               let sessionToken = try await resolveDeviceSessionTokenIfApplicable(
                   forceRefresh: forceRefreshSession,
                   expectedGeneration: snapshot.generation,
                   expectedBaseURL: baseURL,
                   expectedDevice: snapshot.device
               )
            {
                effectiveToken = sessionToken
            } else {
                effectiveToken = pairingToken
            }
            guard await auth.currentPairingGeneration() == snapshot.generation else {
                throw DeskAPIError.unauthorized("Pairing changed while preparing WebSocket request.")
            }
            req.setValue("Bearer \(effectiveToken)", forHTTPHeaderField: "Authorization")
        }

        let isVoiceRoute = path.hasPrefix("/api/voice")
        if allowLocalUnlockHeader && !isVoiceRoute && !isLoopback {
            if let unlockToken = try await auth.activeLocalUnlockToken(expectedGeneration: snapshot.generation) {
                req.setValue(unlockToken, forHTTPHeaderField: DeskProtocolConstants.localUnlockHeader)
            }
        }

        if let voiceTicket {
            let subprotocols = "\(DeskProtocolConstants.voiceSubprotocol), \(DeskProtocolConstants.ticketPrefix)\(voiceTicket)"
            req.setValue(subprotocols, forHTTPHeaderField: "Sec-WebSocket-Protocol")
        }

        for (header, value) in extraHeaders {
            if isVoiceRoute && header.caseInsensitiveCompare(DeskProtocolConstants.localUnlockHeader) == .orderedSame {
                continue
            }
            req.setValue(value, forHTTPHeaderField: header)
        }

        return req
    }

    // MARK: - Health, Pairing & Hardware Device/Biometric Auth (`S1` + `S3` + `I3`)

    public func health(baseURL: URL? = nil) async throws -> HealthResponse {
        let built = try await buildRequest(
            baseURL: baseURL,
            method: "GET",
            path: "/api/health",
            requiresAuth: false,
            allowLocalUnlockHeader: false,
            useDeviceSessionToken: false
        )
        return try await execute(built, decode: HealthResponse.self, retrySessionOn401: false)
    }

    public func claim(
        baseURL: URL,
        code: String,
        label: String,
        keys: DeskDeviceKeyBundle? = nil
    ) async throws -> ClaimDeviceResponse {
        let payload = try encoder.encode(
            ClaimDeviceRequest(
                code: code,
                label: label,
                returnToken: true,
                devicePublicKey: keys?.devicePublicKeySPKIBase64,
                biometricPublicKey: keys?.biometricPublicKeySPKIBase64,
                keyAlgorithm: keys?.keyAlgorithm
            )
        )
        let built = try await buildRequest(
            baseURL: baseURL,
            method: "POST",
            path: "/api/claim",
            body: payload,
            requiresAuth: false,
            allowLocalUnlockHeader: false,
            useDeviceSessionToken: false
        )
        return try await execute(built, decode: ClaimDeviceResponse.self, retrySessionOn401: false)
    }

    /// Requests a single-use 60s auth challenge (`POST /api/auth/challenge`).
    /// Returns `nil` ONLY when talking to an unconfirmed older Desk v2 server that returns HTTP 404/405.
    /// Once hardware key enrollment or a successful device session has been established, a 404/405 fails
    /// closed instead of downgrading to static Bearer or skipping biometric step-up.
    public func requestAuthChallenge(
        deviceId: String? = nil,
        expectedPairingGeneration: UInt64? = nil
    ) async throws -> AuthChallengeResponse? {
        let snap = await auth.currentRequestSnapshot()
        let initialGeneration = expectedPairingGeneration ?? snap.generation
        guard snap.generation == initialGeneration else {
            throw DeskAPIError.unauthorized("Pairing changed before requesting auth challenge.")
        }
        let currentDevice = snap.device
        let resolvedDeviceId = deviceId ?? currentDevice?.id
        let enrollmentConfirmed = (currentDevice?.hasDeviceKey == true || currentDevice?.hasBiometricKey == true)

        let payload = try encoder.encode(AuthChallengeRequest(deviceId: resolvedDeviceId))
        let req = try await makeRequest(
            method: "POST",
            path: "/api/auth/challenge",
            body: payload,
            requiresAuth: true,
            allowLocalUnlockHeader: false,
            useDeviceSessionToken: false,
            expectedPairingGeneration: initialGeneration
        )
        let (data, http) = try await transport.data(for: req)
        if http.statusCode == 404 || http.statusCode == 405 {
            if !enrollmentConfirmed,
               await auth.markServerDeviceSessionUnsupportedIfUnconfirmed(expectedGeneration: initialGeneration)
            {
                return nil
            }
            throw apiError(status: http.statusCode, data: data)
        }
        guard (200...299).contains(http.statusCode) else {
            throw apiError(status: http.statusCode, data: data)
        }
        do {
            return try decoder.decode(AuthChallengeResponse.self, from: data)
        } catch {
            throw DeskAPIError.decodingFailed(error.localizedDescription)
        }
    }

    /// Exchanges a device-key-signed challenge for a short-lived device-bound session token (`POST /api/auth/session`).
    public func exchangeDeviceSession(
        deviceId: String,
        challengeId: String,
        signature: String,
        expectedPairingGeneration: UInt64? = nil
    ) async throws -> AuthSessionResponse {
        let payload = try encoder.encode(
            AuthSessionRequest(deviceId: deviceId, challengeId: challengeId, signature: signature)
        )
        let req = try await makeRequest(
            method: "POST",
            path: "/api/auth/session",
            body: payload,
            requiresAuth: true,
            allowLocalUnlockHeader: false,
            useDeviceSessionToken: false,
            expectedPairingGeneration: expectedPairingGeneration
        )
        let (data, http) = try await transport.data(for: req)
        guard (200...299).contains(http.statusCode) else {
            throw apiError(status: http.statusCode, data: data)
        }
        do {
            return try decoder.decode(AuthSessionResponse.self, from: data)
        } catch {
            throw DeskAPIError.decodingFailed(error.localizedDescription)
        }
    }

    // MARK: - Local Device Pairing Management (local loopback port only)

    public func fetchPairedDevices() async throws -> PairedDevicesResponse {
        let built = try await buildRequest(
            method: "GET",
            path: "/api/devices",
            requiresAuth: true,
            allowLocalUnlockHeader: false
        )
        return try await execute(built, decode: PairedDevicesResponse.self)
    }

    public func createPairingCode(label: String? = nil) async throws -> PairingCodeResponse {
        let payload = try encoder.encode(CreatePairingCodeRequest(label: label))
        let built = try await buildRequest(
            method: "POST",
            path: "/api/devices/pair",
            body: payload,
            requiresAuth: true,
            allowLocalUnlockHeader: false
        )
        return try await execute(built, decode: PairingCodeResponse.self)
    }

    public func forgetPairedDevice(id: String) async throws -> ForgetDeviceResponse {
        let cleanId = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty else {
            throw DeskAPIError.httpError(status: 400, message: "Device id is required.")
        }
        let built = try await buildRequest(
            method: "POST",
            path: "/api/devices/\(encodePathSegment(cleanId))/forget",
            body: Data("{}".utf8),
            requiresAuth: true,
            allowLocalUnlockHeader: false
        )
        return try await execute(built, decode: ForgetDeviceResponse.self)
    }

    private func resolveDeviceSessionTokenIfApplicable(
        forceRefresh: Bool,
        expectedGeneration: UInt64? = nil,
        expectedBaseURL: URL? = nil,
        expectedDevice: PairedDeviceSummary? = nil
    ) async throws -> String? {
        let snap = await auth.currentRequestSnapshot()
        let targetGen = expectedGeneration ?? snap.generation
        guard snap.generation == targetGen else {
            throw DeskAPIError.unauthorized("Pairing changed while resolving device session.")
        }
        let baseURL = expectedBaseURL ?? snap.serverURL
        guard !DeskURLPolicy.isLoopbackHTTP(baseURL) else { return nil }
        let device = expectedDevice ?? snap.device
        let serverEnrolledDeviceKey = (device?.hasDeviceKey == true)
        let localHasDeviceKey = await auth.hasDeviceHardwareKey()

        // Fail closed: if server enrolled a device key, never downgrade silently to static Bearer when local key is absent.
        if serverEnrolledDeviceKey && !localHasDeviceKey {
            throw HardwareKeyError.keyNotFound(.device)
        }
        guard localHasDeviceKey else { return nil }
        guard let deviceId = device?.id, !deviceId.isEmpty else { return nil }
        if device?.hasDeviceKey == false { return nil }
        if !serverEnrolledDeviceKey, await auth.isServerDeviceSessionSupported() == false { return nil }

        if !forceRefresh, let active = await auth.activeDeviceSessionToken() {
            return active
        }

        return try await sessionRefreshCoordinator.coalesce(generation: targetGen) { [self] in
            guard await self.auth.currentPairingGeneration() == targetGen else {
                throw DeskAPIError.unauthorized("Pairing changed during device session handshake.")
            }
            if !forceRefresh, let active = await self.auth.activeDeviceSessionToken() {
                return active
            }
            if !serverEnrolledDeviceKey, await self.auth.isServerDeviceSessionSupported() == false {
                return nil
            }
            guard let challenge = try await self.requestAuthChallenge(
                deviceId: deviceId,
                expectedPairingGeneration: targetGen
            ) else {
                return nil
            }
            guard await self.auth.currentPairingGeneration() == targetGen else {
                throw DeskAPIError.unauthorized("Pairing changed during device session handshake.")
            }
            let signature = try await self.auth.signDeviceChallenge(
                challengeId: challenge.challengeId,
                nonce: challenge.nonce,
                deviceId: deviceId
            )
            guard await self.auth.currentPairingGeneration() == targetGen else {
                throw DeskAPIError.unauthorized("Pairing changed during device session handshake.")
            }
            let sessionResp = try await self.exchangeDeviceSession(
                deviceId: deviceId,
                challengeId: challenge.challengeId,
                signature: signature,
                expectedPairingGeneration: targetGen
            )
            guard let token = sessionResp.resolvedToken else {
                throw DeskAPIError.unauthorized(sessionResp.error ?? "Server did not return a device session token.")
            }
            let expiresAt = sessionResp.expiresAt ?? ((Date().timeIntervalSince1970 + 900) * 1000)
            let saved = await self.auth.setDeviceSession(
                token: token,
                expiresAtEpochMs: expiresAt,
                expectedGeneration: targetGen
            )
            guard saved else {
                throw DeskAPIError.unauthorized("Pairing changed during device session handshake.")
            }
            return token
        }
    }

    // MARK: - Local Lock

    public func localLock() async throws -> LocalLockResponse {
        let built = try await buildRequest(
            method: "DELETE",
            path: "/api/local-unlock",
            requiresAuth: true,
            allowLocalUnlockHeader: false
        )
        return try await execute(built, decode: LocalLockResponse.self)
    }

    /// The `localLock()` request, built only from what is already in memory and with no handshake, so Unpair
    /// can build it, erase the sign-in at once and send it afterwards. Nil when nothing is unlocked.
    func heldLocalLockRequest() async -> URLRequest? {
        guard await auth.activeLocalUnlockToken() != nil else { return nil }
        // A device with a hardware key is refused with its pairing token: use the session token if one is held.
        let sessionToken = await auth.activeDeviceSessionToken(leewaySeconds: 0)
        var request = try? await makeRequest(
            method: "DELETE",
            path: "/api/local-unlock",
            allowLocalUnlockHeader: false,
            useDeviceSessionToken: false
        )
        if let sessionToken {
            request?.setValue("Bearer \(sessionToken)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    // MARK: - Snapshot & Feed / Decisions / Permissions / Rollover

    public func snapshot(activeSpaceKey: String? = nil) async throws -> DeskSnapshot {
        var queryItems: [URLQueryItem] = []
        if let key = activeSpaceKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
            queryItems.append(URLQueryItem(name: "activeSpace", value: key))
        }
        let built = try await buildRequest(method: "GET", path: "/api/snapshot", queryItems: queryItems)
        let snap = try await execute(built, decode: DeskSnapshot.self)
        if case .incompatible(let version) = DeskProtocolCompatibility.evaluate(snap.schemaVersion) {
            throw DeskAPIError.incompatibleProtocol(version)
        }
        return snap
    }

    /// Fetches a single Space's full feed via `GET /api/spaces/:spaceKey/feed?limit=<limit>` (used by `lazy-feeds-v1`).
    /// Decodes `locked: true` responses cleanly on HTTP 403/423 so private remote boundaries fail closed.
    /// With `isPrefetch` the system refuses the request on cellular, a hotspot or in Low Data Mode. Without
    /// `allowLocalUnlockHeader` the server refuses a private Space even while private Spaces are unlocked.
    public func fetchSpaceFeed(
        spaceKey: String,
        limit: Int = 150,
        isPrefetch: Bool = false,
        allowLocalUnlockHeader: Bool = true
    ) async throws -> SpaceFeedResponse {
        let encodedSpace = encodePathSegment(spaceKey)
        let clampedLimit = max(1, min(limit, 150))
        var built = try await buildRequest(
            method: "GET",
            path: "/api/spaces/\(encodedSpace)/feed",
            queryItems: [URLQueryItem(name: "limit", value: String(clampedLimit))],
            requiresAuth: true,
            allowLocalUnlockHeader: allowLocalUnlockHeader
        )
        if isPrefetch {
            #if !canImport(FoundationNetworking) // Linux has neither.
            built.request.allowsExpensiveNetworkAccess = false
            built.request.allowsConstrainedNetworkAccess = false
            #endif
        }
        let (data, http) = try await executeRaw(built, retrySessionOn401: true)
        if (200...299).contains(http.statusCode) {
            do {
                return try decoder.decode(SpaceFeedResponse.self, from: data)
            } catch {
                throw DeskAPIError.decodingFailed(error.localizedDescription)
            }
        }
        if (http.statusCode == 403 || http.statusCode == 423),
           let decoded = try? decoder.decode(SpaceFeedResponse.self, from: data),
           decoded.locked == true
        {
            return decoded
        }
        throw apiError(status: http.statusCode, data: data)
    }

    public func sendPrompt(paneId: String, text: String, requestId: String = UUID().uuidString) async throws -> SendPromptResponse {
        let payload = try encoder.encode(SendPromptRequest(paneId: paneId, text: text, requestId: requestId))
        let built = try await buildRequest(method: "POST", path: "/api/prompt", body: payload)
        return try await execute(built, decode: SendPromptResponse.self)
    }

    public func decide(
        decisionId: String,
        answer: String? = nil,
        yes: Bool? = nil,
        requestId: String = UUID().uuidString
    ) async throws -> DecideResponse {
        let payload = try encoder.encode(DecideRequest(decisionId: decisionId, answer: answer, yes: yes, requestId: requestId))
        let built = try await buildRequest(method: "POST", path: "/api/decide", body: payload)
        return try await execute(built, decode: DecideResponse.self)
    }

    public func respondPermission(
        id: String,
        paneId: String,
        responseText: String? = nil,
        keys: [TerminalAllowedKey]? = nil,
        action: PermissionRespondAction? = nil,
        optionKey: String? = nil,
        text: String? = nil,
        requiresBiometricStepUp: Bool? = nil,
        requestId: String = UUID().uuidString
    ) async throws -> SendPromptResponse {
        // Raw `.option` calls without resolved `PromptOption` metadata always require biometric proof
        // conservatively; callers with a resolved `PromptOption` use `respondPermissionOption(option:)`.
        let needsBiometric = PermissionOptionPolicy.requiresBiometricStepUp(responseText: responseText, action: action)
            || (action == .option)
            || (requiresBiometricStepUp == true)
        return try await performRespondPermission(
            id: id,
            paneId: paneId,
            responseText: responseText,
            keys: keys,
            action: action,
            optionKey: optionKey,
            text: text,
            enforcedBiometric: needsBiometric,
            requestId: requestId
        )
    }

    public func respondPermissionOption(
        id: String,
        paneId: String,
        option: PromptOption,
        requiresBiometricStepUp: Bool = false,
        requestId: String = UUID().uuidString
    ) async throws -> SendPromptResponse {
        let enforcedBiometric = PermissionOptionPolicy.requiresBiometricStepUp(option: option) || requiresBiometricStepUp
        return try await performRespondPermission(
            id: id,
            paneId: paneId,
            responseText: nil,
            keys: nil,
            action: .option,
            optionKey: option.key,
            text: nil,
            enforcedBiometric: enforcedBiometric,
            requestId: requestId
        )
    }

    private func performRespondPermission(
        id: String,
        paneId: String,
        responseText: String?,
        keys: [TerminalAllowedKey]?,
        action: PermissionRespondAction?,
        optionKey: String?,
        text: String?,
        enforcedBiometric: Bool,
        requestId: String
    ) async throws -> SendPromptResponse {
        _ = enforcedBiometric
        let actionGeneration = await auth.currentPairingGeneration()
        let encodedId = encodePathSegment(id)
        let path = "/api/permissions/\(encodedId)/respond"
        let payload = try encoder.encode(
            PermissionRespondRequest(
                paneId: paneId,
                responseText: responseText,
                keys: keys,
                action: action,
                optionKey: optionKey,
                text: text,
                requestId: requestId
            )
        )
        let built = try await buildRequest(
            method: "POST",
            path: path,
            body: payload,
            expectedPairingGeneration: actionGeneration
        )
        return try await execute(built, decode: SendPromptResponse.self)
    }

    // MARK: - Queue or Steer While Working

    public func queuePrompt(
        spaceKey: String,
        paneId: String? = nil,
        text: String,
        mode: QueuedPromptMode = .queue,
        requestId: String = UUID().uuidString
    ) async throws -> QueuePromptResponse {
        let encodedSpace = encodePathSegment(spaceKey)
        let payload = try encoder.encode(
            QueuePromptRequest(text: text, paneId: paneId, mode: mode, requestId: requestId)
        )
        let built = try await buildRequest(method: "POST", path: "/api/spaces/\(encodedSpace)/queue", body: payload)
        return try await execute(built, decode: QueuePromptResponse.self)
    }

    public func updateQueuedPrompt(
        spaceKey: String,
        itemId: String,
        text: String
    ) async throws -> UpdateQueuedPromptResponse {
        let encodedSpace = encodePathSegment(spaceKey)
        let encodedItem = encodePathSegment(itemId)
        let payload = try encoder.encode(UpdateQueuedPromptRequest(text: text))
        let built = try await buildRequest(
            method: "PATCH",
            path: "/api/spaces/\(encodedSpace)/queue/\(encodedItem)",
            body: payload
        )
        return try await execute(built, decode: UpdateQueuedPromptResponse.self)
    }

    public func deleteQueuedPrompt(
        spaceKey: String,
        itemId: String
    ) async throws -> DeleteQueuedPromptResponse {
        let encodedSpace = encodePathSegment(spaceKey)
        let encodedItem = encodePathSegment(itemId)
        let built = try await buildRequest(
            method: "DELETE",
            path: "/api/spaces/\(encodedSpace)/queue/\(encodedItem)"
        )
        return try await execute(built, decode: DeleteQueuedPromptResponse.self)
    }

    public func triggerRollover(_ request: RolloverRequest) async throws -> RolloverResponse {
        let payload = try encoder.encode(request)
        let built = try await buildRequest(
            method: "POST",
            path: "/api/rollover",
            body: payload,
            timeoutInterval: DeskProtocolConstants.rolloverTimeoutInterval
        )
        return try await execute(built, decode: RolloverResponse.self)
    }

    // MARK: - Interactive Terminal

    public func readTerminal(
        paneId: String,
        format: TerminalFormat = .ansi,
        source: TerminalSource = .visible,
        lines: Int = 120
    ) async throws -> TerminalReadResponse {
        let encodedPane = encodePathSegment(paneId)
        let built = try await buildRequest(
            method: "GET",
            path: "/api/terminal/\(encodedPane)",
            queryItems: [
                URLQueryItem(name: "format", value: format.rawValue),
                URLQueryItem(name: "source", value: source.rawValue),
                URLQueryItem(name: "lines", value: String(lines)),
            ]
        )
        return try await execute(built, decode: TerminalReadResponse.self)
    }

    public func sendTerminalInput(
        paneId: String,
        text: String? = nil,
        keys: [TerminalAllowedKey]? = nil,
        requestId: String = UUID().uuidString,
        expectedPairingGeneration: UInt64? = nil,
        expectedBiometricSessionEpoch: UInt64? = nil
    ) async throws -> TerminalInputResponse {
        let actionGeneration: UInt64
        if let expectedPairingGeneration {
            actionGeneration = expectedPairingGeneration
        } else {
            actionGeneration = await auth.currentPairingGeneration()
        }
        let encodedPane = encodePathSegment(paneId)
        let path = "/api/terminal/\(encodedPane)/input"
        let payload = try encoder.encode(TerminalInputRequest(text: text, keys: keys, requestId: requestId))
        return try await withBiometricProof(
            method: "POST",
            path: path,
            reason: RemoteShellCopy.askType,
            expectedPairingGeneration: actionGeneration,
            expectedBiometricSessionEpoch: expectedBiometricSessionEpoch
        ) { proof in
            let built = try await buildRequest(
                method: "POST",
                path: path,
                body: payload,
                expectedPairingGeneration: actionGeneration,
                expectedBiometricSessionEpoch: expectedBiometricSessionEpoch,
                extraHeaders: proof
            )
            return try await execute(built, decode: TerminalInputResponse.self)
        }
    }

    // MARK: - Artifacts & File Previews

    public func readArtifact(id: String) async throws -> ArtifactContentResponse {
        let result = try await readArtifact(id: id, ifNoneMatch: nil, preferBinary: true)
        switch result {
        case .updated(let response, _):
            return response
        case .notModified:
            throw DeskAPIError.invalidResponse
        }
    }

    public func readArtifact(
        id: String,
        ifNoneMatch: String?,
        preferBinary: Bool = true
    ) async throws -> ConditionalFetchResult<ArtifactContentResponse> {
        let encodedId = encodePathSegment(id)
        var built = try await buildRequest(method: "GET", path: "/api/artifacts/\(encodedId)")
        if preferBinary {
            built.request.setValue(
                "application/octet-stream, text/plain, image/*, application/json;q=0.5",
                forHTTPHeaderField: "Accept"
            )
            built.request.setValue(
                DeskProtocolConstants.binaryPayloadsCapability,
                forHTTPHeaderField: DeskProtocolConstants.capabilitiesHeader
            )
        }
        if let etag = Self.sanitizedHeaderValue(ifNoneMatch) {
            built.request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }

        let (data, http) = try await executeRaw(built, retrySessionOn401: true)
        if http.statusCode == 304 {
            let serverETag = Self.sanitizedHeaderValue(http.value(forHTTPHeaderField: "ETag"))
            return .notModified(etag: serverETag ?? Self.sanitizedHeaderValue(ifNoneMatch))
        }
        if http.statusCode == 406 && preferBinary {
            return try await readArtifact(id: id, ifNoneMatch: ifNoneMatch, preferBinary: false)
        }
        guard (200...299).contains(http.statusCode) else {
            throw apiError(status: http.statusCode, data: data)
        }

        let responseETag = Self.sanitizedHeaderValue(http.value(forHTTPHeaderField: "ETag"))
        let contentTypeRaw = http.value(forHTTPHeaderField: "Content-Type") ?? ""
        let mediaType = contentTypeRaw
            .split(separator: ";", maxSplits: 1)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""

        if mediaType == "application/json" || mediaType.hasSuffix("+json") || mediaType.isEmpty {
            do {
                let decoded = try decoder.decode(ArtifactContentResponse.self, from: data)
                return .updated(decoded, etag: responseETag)
            } catch {
                throw DeskAPIError.decodingFailed(error.localizedDescription)
            }
        }

        // Reconstruct `ArtifactContentResponse` from negotiated raw/binary artifact payload.
        let artId = Self.sanitizedHeaderValue(
            http.value(forHTTPHeaderField: DeskProtocolConstants.artifactIdHeader)
        ) ?? id
        let rawKind = http.value(forHTTPHeaderField: DeskProtocolConstants.artifactKindHeader)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let kind: ArtifactKind
        switch rawKind {
        case "image":
            kind = .image
        case "html":
            kind = .html
        case "markdown":
            kind = .markdown
        default:
            if mediaType.hasPrefix("image/") || mediaType == "application/octet-stream" {
                kind = .image
            } else if mediaType == "text/html" {
                kind = .html
            } else {
                kind = .markdown
            }
        }
        let encodedTitle = http.value(forHTTPHeaderField: DeskProtocolConstants.artifactTitleHeader)
        let title = encodedTitle?.removingPercentEncoding ?? encodedTitle ?? artId
        let localHeader = http.value(forHTTPHeaderField: DeskProtocolConstants.artifactLocalHeader)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let isLocal: Bool? = localHeader == "true" ? true : (localHeader == "false" ? false : nil)

        if kind == .image {
            let safeMime: String
            switch mediaType {
            case "image/png", "image/jpeg", "image/webp", "image/gif":
                safeMime = mediaType
            default:
                safeMime = "image/png"
            }
            let reconstructed = ArtifactContentResponse(
                ok: true,
                id: artId,
                kind: .image,
                title: title,
                local: isLocal,
                content: nil,
                dataUrl: "data:\(safeMime);base64,\(data.base64EncodedString())",
                error: nil
            )
            return .updated(reconstructed, etag: responseETag)
        }

        let text = String(decoding: data, as: UTF8.self)
        let reconstructed = ArtifactContentResponse(
            ok: true,
            id: artId,
            kind: kind,
            title: title,
            local: isLocal,
            content: text,
            dataUrl: nil,
            error: nil
        )
        return .updated(reconstructed, etag: responseETag)
    }

    /// Resolves a local file path via Desk v2 `POST /api/files/resolve`.
    /// Decodes structured `locked: true` payloads cleanly even when returned with HTTP 403/423.
    public func resolveFilePreview(path: String) async throws -> FilePreviewResponse {
        let payload = try encoder.encode(FileResolveRequest(path: path))
        let req = try await makeRequest(
            method: "POST",
            path: "/api/files/resolve",
            body: payload,
            requiresAuth: true,
            allowLocalUnlockHeader: true
        )
        let (data, http) = try await transport.data(for: req)
        if (200...299).contains(http.statusCode) {
            do {
                return try decoder.decode(FilePreviewResponse.self, from: data)
            } catch {
                throw DeskAPIError.decodingFailed(error.localizedDescription)
            }
        }
        if (http.statusCode == 403 || http.statusCode == 423),
           let decoded = try? decoder.decode(FilePreviewResponse.self, from: data),
           decoded.locked == true
        {
            return decoded
        }
        throw apiError(status: http.statusCode, data: data)
    }

    // MARK: - Master File Index (JND-148)

    /// One page of the cross-project file index. An older Desk Server without the route and a locked
    /// device are answers here, not errors.
    public func fetchMasterFileIndex(
        filter: MasterFileFilter = MasterFileFilter(),
        limit: Int = MasterFileIndexStore.pageSize,
        refresh: Bool = false
    ) async throws -> MasterFileIndexFetchResult {
        let built = try await buildRequest(
            method: "GET",
            path: "/api/files/index",
            queryItems: filter.queryItems(limit: limit, refresh: refresh),
            // The server scans the disk before it answers, which took over 11 seconds at 45,000 files.
            timeoutInterval: 60
        )
        let (data, http) = try await executeRaw(built)
        if http.statusCode == 404 || http.statusCode == 405 { return .unsupportedServer }
        if http.statusCode == 403 || http.statusCode == 423, Self.isLockedPayload(data) { return .locked }
        guard (200...299).contains(http.statusCode) else {
            throw apiError(status: http.statusCode, data: data)
        }
        // A server that answers unknown paths with its web page.
        if Self.looksLikeHTMLPayload(data) { return .unsupportedServer }
        do {
            return .loaded(try decoder.decode(MasterFileIndexResponse.self, from: data))
        } catch {
            throw DeskAPIError.decodingFailed(error.localizedDescription)
        }
    }

    public func addMasterFilePin(_ pin: MasterFilePinRequest) async throws -> MasterFilePinResponse {
        let built = try await buildRequest(method: "POST", path: "/api/files/pins", body: try encoder.encode(pin))
        return try await execute(built, decode: MasterFilePinResponse.self)
    }

    public func removeMasterFilePin(id: String) async throws -> MasterFilePinResponse {
        let built = try await buildRequest(method: "DELETE", path: "/api/files/pins/\(encodePathSegment(id))")
        return try await execute(built, decode: MasterFilePinResponse.self)
    }

    // MARK: - Agent Memory (JND-149)

    public func fetchAgentMemoryStats() async throws -> AgentMemoryFetch<AgentMemoryStats> {
        try await fetchAgentMemory(path: "/api/memory/stats")
    }

    public func fetchAgentMemorySettings() async throws -> AgentMemoryFetch<AgentMemorySettingsResponse> {
        try await fetchAgentMemory(path: "/api/memory/settings")
    }

    public func searchAgentMemory(query: String) async throws -> AgentMemoryFetch<AgentMemorySearchResponse> {
        try await fetchAgentMemory(path: "/api/memory/search", queryItems: [URLQueryItem(name: "q", value: query)])
    }

    public func updateAgentMemorySettings(_ patch: AgentMemoryPatch) async throws -> AgentMemorySettingsResponse {
        let built = try await buildRequest(method: "PATCH", path: "/api/memory/settings", body: try encoder.encode(patch))
        return try await execute(built, decode: AgentMemorySettingsResponse.self)
    }

    /// As for the file index, an older Desk Server and a locked device are answers, not errors.
    private func fetchAgentMemory<T: Decodable & Sendable>(
        path: String,
        queryItems: [URLQueryItem] = []
    ) async throws -> AgentMemoryFetch<T> {
        let built = try await buildRequest(method: "GET", path: path, queryItems: queryItems)
        let (data, http) = try await executeRaw(built)
        if http.statusCode == 404 || http.statusCode == 405 { return .unsupportedServer }
        if http.statusCode == 403 || http.statusCode == 423, Self.isLockedPayload(data) { return .locked }
        guard (200...299).contains(http.statusCode) else {
            throw apiError(status: http.statusCode, data: data)
        }
        if Self.looksLikeHTMLPayload(data) { return .unsupportedServer }
        do {
            return .loaded(try decoder.decode(T.self, from: data))
        } catch {
            throw DeskAPIError.decodingFailed(error.localizedDescription)
        }
    }

    private static func isLockedPayload(_ data: Data) -> Bool {
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return json?["locked"] as? Bool == true
    }

    /// Builds an authenticated `URLRequest` for `GET /api/files/view/:token/*` (used by in-app `WKWebView` HTML previews).
    public func makeFileViewURLRequest(viewUrl: String, fragment: String? = nil) async throws -> URLRequest {
        // Address and credentials of one pairing: getting a session takes time, and the pairing can change meanwhile.
        let snapshot = await auth.currentRequestSnapshot()
        let baseURL = snapshot.serverURL
        guard let resolved = FileLinkRouter.resolvedViewURL(baseURL: baseURL, viewUrl: viewUrl, fragment: fragment) else {
            throw DeskAPIError.forbidden("Invalid file preview path.")
        }
        var req = URLRequest(url: resolved)
        req.httpMethod = "GET"
        req.httpShouldHandleCookies = false
        applyClientMetadataHeaders(to: &req)

        let isLoopback = DeskURLPolicy.isLoopbackHTTP(baseURL)
        if isLoopback, let origin = DeskURLPolicy.originHeaderValue(for: baseURL) {
            req.setValue(origin, forHTTPHeaderField: "Origin")
        }

        guard let token = snapshot.bearerToken else {
            throw DeskAPIError.notPaired
        }
        if token == DeskProtocolConstants.localLoopbackToken {
            guard isLoopback else {
                throw DeskAPIError.notPaired
            }
        } else {
            // A device with a hardware key is refused with its pairing token.
            let sessionToken = isLoopback ? nil : try await resolveDeviceSessionTokenIfApplicable(
                forceRefresh: false,
                expectedGeneration: snapshot.generation,
                expectedBaseURL: baseURL,
                expectedDevice: snapshot.device
            )
            guard await auth.currentPairingGeneration() == snapshot.generation else {
                throw DeskAPIError.unauthorized("Pairing changed while preparing request.")
            }
            req.setValue("Bearer \(sessionToken ?? token)", forHTTPHeaderField: "Authorization")
        }

        if !isLoopback, let unlockToken = try await auth.activeLocalUnlockToken(expectedGeneration: snapshot.generation) {
            req.setValue(unlockToken, forHTTPHeaderField: DeskProtocolConstants.localUnlockHeader)
        }
        return req
    }

    /// Fetches raw preview bytes from `GET /api/files/view/:token/*` for native image, PDF, markdown, or text rendering.
    public func fetchFileViewData(viewUrl: String) async throws -> (Data, String?) {
        var req = try await makeFileViewURLRequest(viewUrl: viewUrl)
        req.setValue("*/*", forHTTPHeaderField: "Accept")
        let (data, http) = try await transport.data(for: req)
        guard (200...299).contains(http.statusCode) else {
            throw apiError(status: http.statusCode, data: data)
        }
        let maxPreviewBytes = 32 * 1024 * 1024
        guard data.count <= maxPreviewBytes else {
            throw DeskAPIError.network("File preview exceeded the 32 MB viewer limit.")
        }
        return (data, http.value(forHTTPHeaderField: "Content-Type"))
    }

    // MARK: - Space Lifecycle

    public func createSpace(_ request: SpaceCreateRequest) async throws -> SpaceLifecycleResult {
        let actionGeneration = await auth.currentPairingGeneration()
        let path = "/api/spaces/create"
        let payload = try encoder.encode(request)
        return try await withBiometricProof(
            method: "POST", path: path, reason: RemoteShellCopy.askOpen, expectedPairingGeneration: actionGeneration
        ) { proof in
            let built = try await buildRequest(
                method: "POST",
                path: path,
                body: payload,
                expectedPairingGeneration: actionGeneration,
                extraHeaders: proof
            )
            return try await execute(built, decode: SpaceLifecycleResult.self)
        }
    }

    public func renameSpace(spaceKey: String, label: String) async throws -> SpaceLifecycleResult {
        let encodedKey = encodePathSegment(spaceKey)
        let payload = try encoder.encode(SpaceRenameRequest(label: label))
        let built = try await buildRequest(method: "POST", path: "/api/spaces/\(encodedKey)/rename", body: payload)
        return try await execute(built, decode: SpaceLifecycleResult.self)
    }

    public func closeSpace(spaceKey: String, force: Bool = false) async throws -> SpaceLifecycleResult {
        let actionGeneration = await auth.currentPairingGeneration()
        let encodedKey = encodePathSegment(spaceKey)
        let path = "/api/spaces/\(encodedKey)/close"
        let payload = try encoder.encode(SpaceCloseRequest(force: force))
        let built = try await buildRequest(
            method: "POST",
            path: path,
            body: payload,
            expectedPairingGeneration: actionGeneration
        )
        return try await execute(built, decode: SpaceLifecycleResult.self)
    }

    public func reorderSpaces(workspaceIds: [String]) async throws -> SpaceLifecycleResult {
        let payload = try encoder.encode(SpaceReorderRequest(workspaceIds: workspaceIds))
        let built = try await buildRequest(method: "POST", path: "/api/spaces/reorder", body: payload)
        return try await execute(built, decode: SpaceLifecycleResult.self)
    }

    // MARK: - System

    /// Ends every agent Desk Server manages. A server without this endpoint (1.6.0 and older) answers 404.
    /// The server lets the agents exit in order, so it may take longer than a normal request.
    func stopAllAgents() async throws -> StopAllAgentsResponse {
        let payload = try encoder.encode(StopAllAgentsRequest(requestId: UUID().uuidString))
        let built = try await buildRequest(
            method: "POST",
            path: "/api/system/stop-all-agents",
            body: payload,
            timeoutInterval: 60
        )
        let (data, http) = try await executeRaw(built)
        let succeeded = (200...299).contains(http.statusCode)
        // The counts come with an error status too, when some agents did not stop. A yes needs a good status.
        if let answer = try? decoder.decode(StopAllAgentsResponse.self, from: data), succeeded || !answer.ok {
            return answer
        }
        throw succeeded ? DeskAPIError.invalidResponse : apiError(status: http.statusCode, data: data)
    }

    // MARK: - Deferred Approvals

    /// `reviewedStaleAt` forces an item that the server marked stale. It is the `updatedAt` of the item that the
    /// person looked at, so nobody approves a state that only another device has shown.
    public func approveDeferred(
        id: String,
        reviewedStaleAt: Double? = nil,
        expectedPairingGeneration: UInt64? = nil
    ) async throws -> ApprovalMutationResponse {
        try await executeAnswer(
            method: "POST",
            path: "/api/approvals/\(encodePathSegment(id))/approve",
            body: try encoder.encode(ApproveDeferredRequest(allowStale: reviewedStaleAt != nil, reviewedAt: reviewedStaleAt)),
            expectedPairingGeneration: expectedPairingGeneration
        )
    }

    public func dismissDeferred(id: String, expectedPairingGeneration: UInt64? = nil) async throws -> ApprovalMutationResponse {
        try await executeAnswer(
            method: "POST",
            path: "/api/approvals/\(encodePathSegment(id))/dismiss",
            body: Data("{}".utf8),
            expectedPairingGeneration: expectedPairingGeneration
        )
    }

    // MARK: - Space inbox, calendar and decision threads (JND-145)

    func settleSpace(key: String, outcome: SpaceOutcome, expectedPairingGeneration: UInt64) async throws -> SpaceInboxResponse {
        try await executeAnswer(
            method: "POST",
            path: "/api/spaces/\(encodePathSegment(key))/settle",
            body: try encoder.encode(SettleSpaceRequest(outcome: outcome)),
            expectedPairingGeneration: expectedPairingGeneration
        )
    }

    func wakeSpace(key: String, expectedPairingGeneration: UInt64) async throws -> SpaceInboxResponse {
        try await executeAnswer(
            method: "POST",
            path: "/api/spaces/\(encodePathSegment(key))/wake",
            body: Data("{}".utf8),
            expectedPairingGeneration: expectedPairingGeneration
        )
    }

    func pinSpace(key: String, pinned: Bool, expectedPairingGeneration: UInt64) async throws -> SpaceInboxResponse {
        try await executeAnswer(
            method: "POST",
            path: "/api/spaces/\(encodePathSegment(key))/pin",
            body: try encoder.encode(PinSpaceRequest(pinned: pinned)),
            expectedPairingGeneration: expectedPairingGeneration
        )
    }

    // MARK: Space groups (JND-182)

    func createSpaceGroup(name: String, spaceKey: String?, expectedPairingGeneration: UInt64) async throws -> SpaceGroupsResponse {
        try await executeAnswer(
            method: "POST",
            path: "/api/space-groups",
            body: try encoder.encode(CreateSpaceGroupRequest(name: name, spaceKey: spaceKey)),
            expectedPairingGeneration: expectedPairingGeneration
        )
    }

    func renameSpaceGroup(id: String, name: String, expectedPairingGeneration: UInt64) async throws -> SpaceGroupsResponse {
        try await executeAnswer(
            method: "PATCH",
            path: "/api/space-groups/\(encodePathSegment(id))",
            body: try encoder.encode(RenameSpaceGroupRequest(name: name)),
            expectedPairingGeneration: expectedPairingGeneration
        )
    }

    func moveSpaceGroup(id: String, beforeId: String?, expectedPairingGeneration: UInt64) async throws -> SpaceGroupsResponse {
        try await executeAnswer(
            method: "PATCH",
            path: "/api/space-groups/\(encodePathSegment(id))",
            body: try encoder.encode(MoveSpaceGroupRequest(beforeId: beforeId)),
            expectedPairingGeneration: expectedPairingGeneration
        )
    }

    func deleteSpaceGroup(id: String, expectedPairingGeneration: UInt64) async throws -> SpaceGroupsResponse {
        try await executeAnswer(
            method: "DELETE",
            path: "/api/space-groups/\(encodePathSegment(id))",
            expectedPairingGeneration: expectedPairingGeneration
        )
    }

    func assignSpaceGroup(
        spaceKey: String,
        _ choice: AssignSpaceGroupRequest,
        expectedPairingGeneration: UInt64
    ) async throws -> SpaceGroupsResponse {
        try await executeAnswer(
            method: "POST",
            path: "/api/spaces/\(encodePathSegment(spaceKey))/group",
            body: try encoder.encode(choice),
            expectedPairingGeneration: expectedPairingGeneration
        )
    }

    // MARK: Calendar and decision threads (JND-145)

    func fetchCalendar(_ range: DateInterval, expectedPairingGeneration: UInt64) async throws -> CalendarResponse {
        try await executeAnswer(
            method: "GET",
            path: "/api/calendar",
            queryItems: [
                URLQueryItem(name: "from", value: range.start.formatted(.iso8601)),
                URLQueryItem(name: "to", value: range.end.formatted(.iso8601)),
            ],
            expectedPairingGeneration: expectedPairingGeneration
        )
    }

    func setCalendarOutcome(id: String, outcome: SpaceOutcome, expectedPairingGeneration: UInt64) async throws -> SpaceInboxResponse {
        try await executeAnswer(
            method: "PATCH",
            path: "/api/calendar/\(encodePathSegment(id))",
            body: try encoder.encode(SettleSpaceRequest(outcome: outcome)),
            expectedPairingGeneration: expectedPairingGeneration
        )
    }

    func removeCalendarEntry(id: String, expectedPairingGeneration: UInt64) async throws -> SpaceInboxResponse {
        try await executeAnswer(
            method: "DELETE",
            path: "/api/calendar/\(encodePathSegment(id))",
            expectedPairingGeneration: expectedPairingGeneration
        )
    }

    func steerDecision(id: String, text: String, requestId: String, expectedPairingGeneration: UInt64) async throws -> DecisionThreadResponse {
        try await executeAnswer(
            method: "POST",
            path: "/api/decisions/\(encodePathSegment(id))/steer",
            body: try encoder.encode(DecisionSteerRequest(text: text, requestId: requestId)),
            expectedPairingGeneration: expectedPairingGeneration
        )
    }

    func saveDecisionDraft(id: String, text: String, clientId: String, expectedPairingGeneration: UInt64) async throws -> DecisionThreadResponse {
        try await executeAnswer(
            method: "POST",
            path: "/api/decisions/\(encodePathSegment(id))/draft",
            body: try encoder.encode(DecisionDraftRequest(text: text, clientId: clientId)),
            expectedPairingGeneration: expectedPairingGeneration
        )
    }

    func reportPresence(_ report: PresenceRequest, expectedPairingGeneration: UInt64) async throws -> PresenceResponse {
        try await executeAnswer(
            method: "POST",
            path: "/api/presence",
            body: try encoder.encode(report),
            expectedPairingGeneration: expectedPairingGeneration
        )
    }

    /// An id means something only on the server that gave it, so an action never goes out under a
    /// pairing other than the one it was tapped under.
    private func executeAnswer<Answer: ServerAnswer>(
        method: String,
        path: String,
        queryItems: [URLQueryItem] = [],
        body: Data? = nil,
        expectedPairingGeneration: UInt64?
    ) async throws -> Answer {
        let built = try await buildRequest(
            method: method,
            path: path,
            queryItems: queryItems,
            body: body,
            expectedPairingGeneration: expectedPairingGeneration
        )
        let (data, http) = try await executeRaw(built)
        let decoded = try? decoder.decode(Answer.self, from: data)
        if (200...299).contains(http.statusCode) {
            guard let decoded else { throw DeskAPIError.decodingFailed("Desk Server sent an unreadable answer.") }
            return decoded
        }
        // A refusal says why, and often carries the item as it is now.
        if http.statusCode != 401, let decoded, !decoded.ok, decoded.explainsRefusal { return decoded }
        throw apiError(status: http.statusCode, data: data)
    }

    /// For the routes about the backend of the Mac, where the status says more than yes or no
    /// (`DeskAPIClient+Backend`). They have nothing to do with private Spaces.
    func answer(method: String, path: String, body: Data? = nil) async throws -> (data: Data, status: Int) {
        let built = try await buildRequest(method: method, path: path, body: body, allowLocalUnlockHeader: false)
        let (data, http) = try await executeRaw(built)
        return (data, http.statusCode)
    }

    // MARK: - Security settings (JND-218)

    func securitySettings() async throws -> SecuritySettingsAnswer {
        let built = try await buildRequest(method: "GET", path: "/api/settings/security", allowLocalUnlockHeader: false)
        return try await execute(built, decode: SecuritySettingsAnswer.self)
    }

    /// Off, from a paired device, needs the check that this setting is about. This Mac never does.
    func setRequireBiometricForRemoteShell(_ isOn: Bool) async throws -> SecuritySettingsAnswer {
        let generation = await auth.currentPairingGeneration()
        let path = "/api/settings/security"
        let payload = try encoder.encode(["requireBiometricForRemoteShell": isOn])
        return try await withBiometricProof(
            method: "PATCH", path: path, reason: RemoteShellCopy.askTurnOff, expectedPairingGeneration: generation
        ) { proof in
            let built = try await buildRequest(
                method: "PATCH",
                path: path,
                body: payload,
                allowLocalUnlockHeader: false,
                expectedPairingGeneration: generation,
                extraHeaders: proof
            )
            return try await execute(built, decode: SecuritySettingsAnswer.self)
        }
    }

    // MARK: - Agenda v2 (JND-215)

    /// The item with its `detailsMarkdown`, which snapshots leave out.
    public func fetchAgendaItem(id: String, expectedPairingGeneration: UInt64? = nil) async throws -> AgendaItemResponse {
        try await executeAnswer(
            method: "GET",
            path: "/api/agenda/items/\(encodePathSegment(id))",
            expectedPairingGeneration: expectedPairingGeneration
        )
    }

    /// Creates an objective for today, or a sub-task of `parentId`.
    public func createAgendaItem(
        title: String,
        parentId: String? = nil,
        expectedPairingGeneration: UInt64? = nil
    ) async throws -> AgendaItemResponse {
        try await executeAnswer(
            method: "POST",
            path: "/api/agenda/items",
            body: try encoder.encode(AgendaCreateRequest(title: title, parent: parentId, horizon: parentId == nil ? .today : nil)),
            expectedPairingGeneration: expectedPairingGeneration
        )
    }

    public func updateAgendaItem(
        id: String,
        _ patch: AgendaItemPatch,
        expectedPairingGeneration: UInt64? = nil
    ) async throws -> AgendaItemResponse {
        try await executeAnswer(
            method: "PATCH",
            path: "/api/agenda/items/\(encodePathSegment(id))",
            body: try encoder.encode(patch),
            expectedPairingGeneration: expectedPairingGeneration
        )
    }

    /// Dismisses the item and its sub-tasks. The server remembers that, so no agent brings them back.
    public func dismissAgendaItem(id: String, expectedPairingGeneration: UInt64? = nil) async throws -> AgendaItemResponse {
        try await executeAnswer(
            method: "DELETE",
            path: "/api/agenda/items/\(encodePathSegment(id))",
            expectedPairingGeneration: expectedPairingGeneration
        )
    }

    // MARK: - Daily Task & Review Queue

    public func fetchReviewQueue() async throws -> ReviewQueueListResponse {
        let req = try await makeRequest(method: "GET", path: "/api/review-queue")
        let (data, http) = try await transport.data(for: req)
        if (200...299).contains(http.statusCode) {
            do {
                return try decoder.decode(ReviewQueueListResponse.self, from: data)
            } catch {
                throw DeskAPIError.decodingFailed(error.localizedDescription)
            }
        }
        if (http.statusCode == 403 || http.statusCode == 423),
           let decoded = try? decoder.decode(ReviewQueueListResponse.self, from: data),
           decoded.locked == true
        {
            return decoded
        }
        throw apiError(status: http.statusCode, data: data)
    }

    public func createReviewTask(
        title: String,
        priority: ReviewQueuePriority = .normal,
        subtitle: String? = nil,
        spaceId: String? = nil,
        linkPath: String? = nil
    ) async throws -> ReviewQueueMutationResponse {
        let payload = try encoder.encode(
            ReviewQueueCreateRequest(
                title: title,
                priority: priority,
                subtitle: subtitle,
                spaceId: spaceId,
                linkPath: linkPath
            )
        )
        let req = try await makeRequest(method: "POST", path: "/api/review-queue", body: payload)
        return try await executeReviewQueueMutation(req)
    }

    public func updateReviewItemStatus(
        id: String,
        status: ReviewQueueStatus
    ) async throws -> ReviewQueueMutationResponse {
        let encodedId = encodePathSegment(id)
        let payload = try encoder.encode(ReviewQueuePatchRequest(status: status))
        let req = try await makeRequest(method: "PATCH", path: "/api/review-queue/\(encodedId)", body: payload)
        return try await executeReviewQueueMutation(req)
    }

    public func deleteReviewItem(id: String) async throws -> ReviewQueueMutationResponse {
        let encodedId = encodePathSegment(id)
        let req = try await makeRequest(method: "DELETE", path: "/api/review-queue/\(encodedId)")
        return try await executeReviewQueueMutation(req)
    }

    private func executeReviewQueueMutation(_ req: URLRequest) async throws -> ReviewQueueMutationResponse {
        let (data, http) = try await transport.data(for: req)
        if (200...299).contains(http.statusCode) {
            do {
                return try decoder.decode(ReviewQueueMutationResponse.self, from: data)
            } catch {
                throw DeskAPIError.decodingFailed(error.localizedDescription)
            }
        }
        if http.statusCode == 403 || http.statusCode == 423 {
            if let decoded = try? decoder.decode(ReviewQueueMutationResponse.self, from: data),
               decoded.locked == true
            {
                return decoded
            }
            if http.statusCode == 423 {
                let msg = Self.extractServerErrorMessage(from: data) ?? "Unlock private local access to modify the Queue."
                return ReviewQueueMutationResponse(ok: false, locked: true, error: msg)
            }
        }
        throw apiError(status: http.statusCode, data: data)
    }

    // MARK: - Live Voice (Never sends X-Desk-Local-Unlock)

    public func voiceStatus() async throws -> VoiceStatusPayload {
        let built = try await buildRequest(
            method: "GET",
            path: "/api/voice",
            requiresAuth: true,
            allowLocalUnlockHeader: false
        )
        return try await execute(built, decode: VoiceStatusPayload.self)
    }

    public func startVoiceSession(
        mode: VoiceMode = .live,
        spaceKey: String? = nil,
        paneId: String? = nil,
        speakReplies: Bool = true,
        takeover: Bool? = nil,
        capabilities: [String] = [DeskProtocolConstants.voiceDTXCapability],
        resumeSessionId: String? = nil,
        voiceName: String? = nil,
        speakingRate: String? = nil
    ) async throws -> VoiceSessionResponse {
        let payload = try encoder.encode(
            VoiceSessionRequest(
                mode: mode,
                spaceKey: spaceKey,
                paneId: paneId,
                speakReplies: speakReplies,
                takeover: takeover,
                resumeSessionId: resumeSessionId,
                voiceName: voiceName,
                speakingRate: speakingRate
            )
        )
        var extraHeaders: [String: String] = [:]
        let cleanCaps = capabilities
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !cleanCaps.isEmpty {
            extraHeaders[DeskProtocolConstants.capabilitiesHeader] = cleanCaps.joined(separator: ",")
        }
        let built = try await buildRequest(
            method: "POST",
            path: "/api/voice",
            body: payload,
            requiresAuth: true,
            allowLocalUnlockHeader: false,
            extraHeaders: extraHeaders
        )
        return try await execute(built, decode: VoiceSessionResponse.self)
    }

    public func confirmVoiceAction(confirmId: String, approved: Bool) async throws -> VoiceConfirmResponse {
        let payload = try encoder.encode(VoiceConfirmRequest(confirmId: confirmId, approved: approved))
        let built = try await buildRequest(
            method: "POST",
            path: "/api/voice",
            body: payload,
            requiresAuth: true,
            allowLocalUnlockHeader: false
        )
        return try await execute(built, decode: VoiceConfirmResponse.self)
    }

    // MARK: - Owner-Only Speaker Gate & Enrollment (Never sends X-Desk-Local-Unlock)

    /// Fetches Speaker Gate status from `GET /api/voice/speaker-gate`.
    /// Returns `.unsupportedServer` cleanly on HTTP 404/405 or HTML fallback from older servers.
    public func fetchSpeakerGate() async throws -> SpeakerGateState {
        let built = try await buildRequest(
            method: "GET",
            path: "/api/voice/speaker-gate",
            requiresAuth: true,
            allowLocalUnlockHeader: false
        )
        let (data, http) = try await executeRaw(built, retrySessionOn401: true)
        if http.statusCode == 404 || http.statusCode == 405 {
            return .unsupportedServer
        }
        guard (200...299).contains(http.statusCode) else {
            throw apiError(status: http.statusCode, data: data)
        }
        let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        if contentType.contains("text/html") || Self.looksLikeHTMLPayload(data) {
            return .unsupportedServer
        }
        do {
            return try decoder.decode(SpeakerGateState.self, from: data)
        } catch {
            throw DeskAPIError.decodingFailed(error.localizedDescription)
        }
    }

    public func updateSpeakerGate(
        mode: SpeakerGateMode? = nil,
        allowOwnerInterrupt: Bool? = nil,
        threshold: Double? = nil
    ) async throws -> SpeakerGateState {
        let payload = try encoder.encode(
            SpeakerGateUpdateRequest(
                mode: mode,
                allowOwnerInterrupt: allowOwnerInterrupt,
                threshold: threshold
            )
        )
        let built = try await buildRequest(
            method: "POST",
            path: "/api/voice/speaker-gate",
            body: payload,
            requiresAuth: true,
            allowLocalUnlockHeader: false
        )
        return try await execute(built, decode: SpeakerGateState.self)
    }

    public func enrollSpeakerClip(
        condition: SpeakerEnrollmentCondition,
        pcm16: Data,
        sampleRate: Int = SpeakerEnrollmentPolicy.sampleRate
    ) async throws -> SpeakerEnrollResponse {
        guard !pcm16.isEmpty, pcm16.count % 2 == 0 else {
            throw DeskAPIError.httpError(status: 400, message: "Recorded clip was empty or malformed.")
        }
        guard pcm16.count <= SpeakerEnrollmentPolicy.serverMaxPCMBytes else {
            throw DeskAPIError.httpError(status: 413, message: "Recorded clip exceeds the 30-second limit.")
        }

        // Binary PCM16 upload (`binary-payloads-v1`): ~25% smaller uplink vs base64 JSON.
        var binaryBuilt = try await buildRequest(
            method: "POST",
            path: "/api/voice/enroll",
            body: pcm16,
            requiresAuth: true,
            allowLocalUnlockHeader: false,
            timeoutInterval: 30
        )
        binaryBuilt.request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        binaryBuilt.request.setValue(
            condition.rawValue,
            forHTTPHeaderField: DeskProtocolConstants.conditionHeader
        )
        binaryBuilt.request.setValue(
            String(sampleRate),
            forHTTPHeaderField: DeskProtocolConstants.sampleRateHeader
        )
        binaryBuilt.request.setValue(
            DeskProtocolConstants.binaryPayloadsCapability,
            forHTTPHeaderField: DeskProtocolConstants.capabilitiesHeader
        )

        let (binaryData, binaryHTTP) = try await executeRaw(binaryBuilt, retrySessionOn401: true)
        if (200...299).contains(binaryHTTP.statusCode) {
            do {
                return try decoder.decode(SpeakerEnrollResponse.self, from: binaryData)
            } catch {
                throw DeskAPIError.decodingFailed(error.localizedDescription)
            }
        }

        // Older Desk Servers (1.4.3) reject raw PCM16 with 415 or 400 ("Invalid JSON payload").
        // Fall back automatically to legacy JSON pcm16Base64 without masking real audio errors.
        let shouldFallback =
            binaryHTTP.statusCode == 415
            || (binaryHTTP.statusCode == 400 && Self.isLegacyBinaryEnrollFallbackError(data: binaryData))
        guard shouldFallback else {
            throw apiError(status: binaryHTTP.statusCode, data: binaryData)
        }

        let payload = try encoder.encode(
            SpeakerEnrollRequest(
                condition: condition,
                sampleRate: sampleRate,
                pcm16Base64: pcm16.base64EncodedString()
            )
        )
        let built = try await buildRequest(
            method: "POST",
            path: "/api/voice/enroll",
            body: payload,
            requiresAuth: true,
            allowLocalUnlockHeader: false,
            timeoutInterval: 30
        )
        return try await execute(built, decode: SpeakerEnrollResponse.self)
    }

    private static func isLegacyBinaryEnrollFallbackError(data: Data) -> Bool {
        guard let msg = extractServerErrorMessage(from: data)?.lowercased() else {
            return false
        }
        return msg.contains("invalid json")
            || msg.contains("json payload")
            || msg.contains("pcm16base64")
            || msg.contains("unsupported media")
            || msg.contains("content-type")
    }

    public func deleteSpeakerEnrollment(condition: SpeakerEnrollmentCondition? = nil) async throws -> SpeakerGateState {
        let path: String
        if let condition {
            path = "/api/voice/enroll/\(encodePathSegment(condition.rawValue))"
        } else {
            path = "/api/voice/enroll"
        }
        let built = try await buildRequest(
            method: "DELETE",
            path: path,
            requiresAuth: true,
            allowLocalUnlockHeader: false
        )
        return try await execute(built, decode: SpeakerGateState.self)
    }

    // MARK: - Linear Roadmap (Read-Only; Never sends X-Desk-Local-Unlock)

    public func fetchLinearRoadmap() async throws -> LinearRoadmapSnapshot {
        let result = try await fetchLinearRoadmap(ifNoneMatch: nil)
        switch result {
        case .updated(let snapshot, _):
            return snapshot
        case .notModified:
            throw DeskAPIError.invalidResponse
        }
    }

    public func fetchLinearRoadmap(
        ifNoneMatch: String?
    ) async throws -> ConditionalFetchResult<LinearRoadmapSnapshot> {
        var built = try await buildRequest(
            method: "GET",
            path: "/api/linear/roadmap",
            requiresAuth: true,
            allowLocalUnlockHeader: false
        )
        if let etag = Self.sanitizedHeaderValue(ifNoneMatch) {
            built.request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        return try await executeConditionalLinearRoadmapRequest(built, sentIfNoneMatch: ifNoneMatch)
    }

    public func refreshLinearRoadmap() async throws -> LinearRoadmapSnapshot {
        try await refreshLinearRoadmapWithETag().snapshot
    }

    public func refreshLinearRoadmapWithETag() async throws -> (snapshot: LinearRoadmapSnapshot, etag: String?) {
        let built = try await buildRequest(
            method: "POST",
            path: "/api/linear/refresh",
            requiresAuth: true,
            allowLocalUnlockHeader: false
        )
        let result = try await executeConditionalLinearRoadmapRequest(built, sentIfNoneMatch: nil)
        switch result {
        case .updated(let snapshot, let etag):
            return (snapshot, etag)
        case .notModified:
            throw DeskAPIError.invalidResponse
        }
    }

    public func stageLinearIssue(issueId: String, action: LinearStagingAction) async throws -> LinearStageIssueResponse {
        let cleanId = issueId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty else {
            throw DeskAPIError.httpError(status: 400, message: "Linear issue id is required.")
        }
        let body = try encoder.encode(LinearStageIssueRequest(action: action))
        let built = try await buildRequest(
            method: "POST",
            path: "/api/linear/issues/\(DeskURLPolicy.encodePathSegment(cleanId))/stage",
            body: body,
            requiresAuth: true,
            allowLocalUnlockHeader: false
        )
        return try await execute(built, decode: LinearStageIssueResponse.self)
    }

    private func executeConditionalLinearRoadmapRequest(
        _ built: BuiltRequest,
        sentIfNoneMatch: String?
    ) async throws -> ConditionalFetchResult<LinearRoadmapSnapshot> {
        let (data, http) = try await executeRaw(built, retrySessionOn401: true)
        if http.statusCode == 304 {
            let serverETag = Self.sanitizedHeaderValue(http.value(forHTTPHeaderField: "ETag"))
            return .notModified(etag: serverETag ?? Self.sanitizedHeaderValue(sentIfNoneMatch))
        }
        if http.statusCode == 404 || http.statusCode == 405 {
            return .updated(.unsupportedServer, etag: nil)
        }
        guard (200...299).contains(http.statusCode) else {
            throw apiError(status: http.statusCode, data: data)
        }
        let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        if contentType.contains("text/html") || Self.looksLikeHTMLPayload(data) {
            return .updated(.unsupportedServer, etag: nil)
        }
        do {
            let snapshot = try decoder.decode(LinearRoadmapSnapshot.self, from: data)
            let etag = Self.sanitizedHeaderValue(http.value(forHTTPHeaderField: "ETag"))
            return .updated(snapshot, etag: etag)
        } catch {
            throw DeskAPIError.decodingFailed(error.localizedDescription)
        }
    }

    private static func looksLikeHTMLPayload(_ data: Data) -> Bool {
        guard !data.isEmpty,
              let prefix = String(data: data.prefix(64), encoding: .utf8)
        else {
            return false
        }
        let trimmed = prefix.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.hasPrefix("<!doctype html") || trimmed.hasPrefix("<html")
    }

    // MARK: - Mac In-App Releases (Never sends X-Desk-Local-Unlock)

    public func fetchLatestMacRelease() async throws -> MacReleaseResponse {
        let built = try await buildRequest(
            method: "GET",
            path: "/api/releases/mac/latest",
            requiresAuth: true,
            allowLocalUnlockHeader: false
        )
        return try await execute(built, decode: MacReleaseResponse.self)
    }

    public func downloadMacRelease(
        to destinationURL: URL,
        expectedPath: String,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws {
        guard MacReleaseInfo.isValidDownloadPath(expectedPath) else {
            throw DeskAPIError.forbidden("Invalid Mac release download path.")
        }
        var req = try await makeRequest(
            method: "GET",
            path: expectedPath,
            requiresAuth: true,
            allowLocalUnlockHeader: false
        )
        req.setValue("application/zip, application/octet-stream", forHTTPHeaderField: "Accept")
        let (errorData, http) = try await transport.download(for: req, to: destinationURL, progress: progress)
        guard (200...299).contains(http.statusCode) else {
            throw apiError(status: http.statusCode, data: errorData ?? Data())
        }
    }

    // MARK: - Internal Execution

    private func execute<T: Decodable>(
        _ built: BuiltRequest,
        decode type: T.Type,
        retrySessionOn401: Bool = true
    ) async throws -> T {
        let (data, http) = try await executeRaw(built, retrySessionOn401: retrySessionOn401)
        guard (200...299).contains(http.statusCode) else {
            throw apiError(status: http.statusCode, data: data)
        }
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw DeskAPIError.decodingFailed(error.localizedDescription)
        }
    }

    private func executeRaw(
        _ built: BuiltRequest,
        retrySessionOn401: Bool = true
    ) async throws -> (Data, HTTPURLResponse) {
        let initialGeneration = built.pairingGeneration
        let requestOrigin = built.request.url.flatMap { DeskURLPolicy.originHeaderValue(for: $0) }
        if let expectedEpoch = built.expectedBiometricSessionEpoch,
           auth.currentBiometricSessionEpoch() != expectedEpoch
        {
            throw CancellationError()
        }
        var currentRequest = built.request
        var (data, http) = try await transport.data(for: currentRequest)

        // If a short-lived device session token expired mid-flight, refresh it once ONLY when both
        // the build-time pairing generation and target origin are unchanged (preventing cross-server
        // or cross-pairing token leaks), and re-validate any attached local-unlock token and biometric
        // session epoch so locking during refresh never replays a stale request.
        if retrySessionOn401,
           http.statusCode == 401,
           currentRequest.value(forHTTPHeaderField: DeskProtocolConstants.biometricChallengeHeader) == nil,
           await auth.currentPairingGeneration() == initialGeneration,
           let currentOrigin = DeskURLPolicy.originHeaderValue(for: await auth.currentServerURL()),
           currentOrigin == requestOrigin,
           await auth.hasDeviceHardwareKey(),
           await auth.isServerDeviceSessionSupported() == true
        {
            await auth.clearDeviceSession(expectedGeneration: initialGeneration)
            if let refreshedToken = try? await resolveDeviceSessionTokenIfApplicable(
                forceRefresh: true,
                expectedGeneration: initialGeneration
            ),
               await auth.currentPairingGeneration() == initialGeneration,
               DeskURLPolicy.originHeaderValue(for: await auth.currentServerURL()) == requestOrigin
            {
                var allowRetry = true
                if built.attachedLocalUnlockHeader {
                    if let liveUnlock = try? await auth.activeLocalUnlockToken(expectedGeneration: initialGeneration) {
                        currentRequest.setValue(liveUnlock, forHTTPHeaderField: DeskProtocolConstants.localUnlockHeader)
                    } else {
                        // Local Spaces were locked during refresh: never replay a cleared unlock token.
                        allowRetry = false
                    }
                }
                // Check biometric epoch AFTER all awaits, immediately before submitting retry.
                if let expectedEpoch = built.expectedBiometricSessionEpoch,
                   auth.currentBiometricSessionEpoch() != expectedEpoch
                {
                    throw CancellationError()
                }
                if allowRetry {
                    currentRequest.setValue("Bearer \(refreshedToken)", forHTTPHeaderField: "Authorization")
                    (data, http) = try await transport.data(for: currentRequest)
                }
            }
        }

        return (data, http)
    }

    private func apiError(status: Int, data: Data) -> DeskAPIError {
        let msg = Self.extractServerErrorMessage(from: data) ?? HTTPURLResponse.localizedString(forStatusCode: status)
        switch status {
        case 401:
            return .unauthorized(msg)
        case 403:
            if let refusal = Self.biometricRefusal(in: data) { return .biometricRefused(refusal) }
            return .forbidden(msg)
        case 409:
            return .conflict(msg)
        case 429:
            return .rateLimited(msg)
        default:
            return .httpError(status: status, message: msg)
        }
    }

    private static func biometricRefusal(in data: Data) -> BiometricRefusal? {
        struct Refusal: Decodable { let reason: String? }
        return (try? JSONDecoder().decode(Refusal.self, from: data))?.reason.flatMap(BiometricRefusal.init)
    }

    private static func extractServerErrorMessage(from data: Data) -> String? {
        guard !data.isEmpty else { return nil }

        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for key in ["error", "message", "detail", "reason"] {
                if let str = nonEmptyTrimmed(json[key] as? String) {
                    return str
                }
                if key == "error",
                   let nested = json[key] as? [String: Any],
                   let nestedMsg = nonEmptyTrimmed(nested["message"] as? String)
                {
                    return nestedMsg
                }
            }
        }

        if let rawText = String(data: data, encoding: .utf8) {
            let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty,
               trimmed.count <= 300,
               !trimmed.hasPrefix("<"),
               !trimmed.hasPrefix("{"),
               !trimmed.hasPrefix("[")
            {
                return trimmed
            }
        }
        return nil
    }

    private static func nonEmptyTrimmed(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func applyClientMetadataHeaders(to request: inout URLRequest) {
        if let client = Self.sanitizedHeaderValue(clientMetadata.client) {
            request.setValue(client, forHTTPHeaderField: DeskProtocolConstants.clientHeader)
        }
        if let version = Self.sanitizedHeaderValue(clientMetadata.version) {
            request.setValue(version, forHTTPHeaderField: DeskProtocolConstants.versionHeader)
        }
        if let build = Self.sanitizedHeaderValue(clientMetadata.build) {
            request.setValue(build, forHTTPHeaderField: DeskProtocolConstants.buildHeader)
        }
        request.setValue(
            DeskProtocolConstants.defaultCapabilitiesHeaderValue,
            forHTTPHeaderField: DeskProtocolConstants.capabilitiesHeader
        )
    }

    private static func sanitizedHeaderValue(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let cleaned = String(raw.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F })
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    private func encodePathSegment(_ segment: String) -> String {
        DeskURLPolicy.encodePathSegment(segment)
    }
}
