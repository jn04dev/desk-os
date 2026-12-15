import Foundation

/// Errors from the public HTTPS macOS release feed.
public enum MacRemoteReleaseError: Error, LocalizedError, Equatable, Sendable {
    case redirectRefused
    case httpStatus(Int)
    case manifestTooLarge
    case invalidDownloadURL
    case network(String)

    public var errorDescription: String? {
        switch self {
        case .redirectRefused:
            return "The release feed redirected to an untrusted location. Refusing to continue."
        case .httpStatus(let status):
            return "The release feed returned HTTP \(status)."
        case .manifestTooLarge:
            return "The release feed manifest is too large."
        case .invalidDownloadURL:
            return "The release download URL is not allowed."
        case .network(let detail):
            return detail
        }
    }
}

/// Result of fetching the remote manifest. The manifest bytes are NOT yet trusted: verify them with
/// `MacReleaseManifestVerifier.decodeAndVerifyRemoteManifest` before using any field.
public enum MacRemoteManifestFetchResult: Sendable, Equatable {
    /// HTTP 404: no macOS release has been published to the feed yet.
    case notPublished
    case manifest(Data)
}

/// Fetches the signed macOS release feed and downloads release archives from public HTTPS hosts.
///
/// Uses its own ephemeral `URLSession` per request: no cookies, cache, or credential storage, and never
/// any `Authorization`, Bearer, or `X-Desk-*` header. Redirects are followed only over HTTPS to the
/// feed's allow-listed hosts; anything else fails closed.
public struct MacRemoteReleaseClient: Sendable {
    public let feed: MacRemoteUpdateFeed
    private let timeoutInterval: TimeInterval
    private let protocolClasses: [AnyClass]?

    public init(feed: MacRemoteUpdateFeed, timeoutInterval: TimeInterval = 15, protocolClasses: [AnyClass]? = nil) {
        self.feed = feed
        self.timeoutInterval = timeoutInterval
        self.protocolClasses = protocolClasses
    }

    /// Fetches `desk-mac-latest.json`. Returns `.notPublished` on HTTP 404.
    public func fetchLatestManifest() async throws -> MacRemoteManifestFetchResult {
        var request = URLRequest(
            url: feed.manifestURL,
            cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
            timeoutInterval: timeoutInterval
        )
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue("application/json, application/octet-stream", forHTTPHeaderField: "Accept")

        let feed = self.feed
        let delegate = RemoteFeedSessionDelegate { proposed, followed in
            feed.redirectRequest(for: proposed, redirectCount: followed)
        }
        let session = URLSession(configuration: makeConfiguration(), delegate: delegate, delegateQueue: nil)
        // Tear the connection down on every exit path, including early aborts mid-body.
        defer { session.invalidateAndCancel() }

        // Stream the body so an oversized response is cut off at the cap instead of buffered in memory.
        let cap = MacReleaseManifestVerifier.maxRemoteManifestBytes
        var data = Data()
        let http: HTTPURLResponse
        do {
            let (bytes, response) = try await session.bytes(for: request)
            if delegate.didRefuseRedirect { throw MacRemoteReleaseError.redirectRefused }
            guard let httpResponse = response as? HTTPURLResponse else {
                throw MacRemoteReleaseError.network("Release feed returned a non-HTTP response.")
            }
            http = httpResponse
            if (200...299).contains(http.statusCode) {
                if http.expectedContentLength > Int64(cap) { throw MacRemoteReleaseError.manifestTooLarge }
                data.reserveCapacity(min(cap, max(0, Int(http.expectedContentLength))))
                for try await byte in bytes {
                    data.append(byte)
                    if data.count > cap { throw MacRemoteReleaseError.manifestTooLarge }
                }
            }
        } catch let error as MacRemoteReleaseError {
            throw error
        } catch {
            if delegate.didRefuseRedirect { throw MacRemoteReleaseError.redirectRefused }
            if error is CancellationError || (error as? URLError)?.code == .cancelled {
                throw CancellationError()
            }
            throw MacRemoteReleaseError.network(error.localizedDescription)
        }
        if http.statusCode == 404 { return .notPublished }
        guard (200...299).contains(http.statusCode) else {
            throw MacRemoteReleaseError.httpStatus(http.statusCode)
        }
        return .manifest(data)
    }

    /// Streams a verified remote release `.zip` to `destinationURL` (`0600`, `O_NOFOLLOW`), aborting as soon as
    /// the body exceeds the signed `sizeBytes`. Callers must still verify size and SHA-256 afterward.
    public func downloadRelease(
        _ release: MacReleaseInfo,
        to destinationURL: URL,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws {
        guard release.releaseSchema == .remoteV2,
              let raw = release.downloadUrl,
              feed.allowsDownloadURL(raw, filename: release.filename),
              let url = URL(string: raw),
              release.sizeBytes > 0
        else {
            throw MacRemoteReleaseError.invalidDownloadURL
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 30)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue("application/zip, application/octet-stream", forHTTPHeaderField: "Accept")

        let feed = self.feed
        let cfg = makeConfiguration()
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 300
        let (_, http) = try await StreamingFileDownloadDelegate.download(
            request: request,
            to: destinationURL,
            configuration: cfg,
            progress: progress,
            maxBytes: release.sizeBytes,
            redirectPolicy: { proposed, followed in
                feed.redirectRequest(for: proposed, redirectCount: followed)
            }
        )
        guard (200...299).contains(http.statusCode) else {
            throw MacRemoteReleaseError.httpStatus(http.statusCode)
        }
    }

    private func makeConfiguration() -> URLSessionConfiguration {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpShouldSetCookies = false
        cfg.httpCookieAcceptPolicy = .never
        cfg.httpCookieStorage = nil
        cfg.urlCredentialStorage = nil
        cfg.urlCache = nil
        cfg.httpAdditionalHeaders = nil
        cfg.timeoutIntervalForRequest = timeoutInterval
        cfg.timeoutIntervalForResource = max(timeoutInterval * 4, 60)
        cfg.waitsForConnectivity = false
        if let classes = protocolClasses {
            cfg.protocolClasses = classes
        }
        return cfg
    }
}

/// Session delegate for remote manifest fetches: applies the redirect allow-list and refuses every
/// credential challenge other than default server-trust evaluation.
final class RemoteFeedSessionDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let policy: DownloadRedirectPolicy
    private let lock = NSLock()
    private var followed = 0
    private var refused = false

    init(policy: @escaping DownloadRedirectPolicy) {
        self.policy = policy
    }

    var didRefuseRedirect: Bool {
        lock.withLock { refused }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        let count = lock.withLock { followed }
        guard let allowed = policy(request, count) else {
            lock.withLock { refused = true }
            completionHandler(nil)
            task.cancel()
            return
        }
        lock.withLock { followed += 1 }
        completionHandler(allowed)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            completionHandler(.performDefaultHandling, nil)
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }
}
