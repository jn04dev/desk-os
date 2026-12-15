import Darwin
import Foundation

/// Decides whether a download may follow an HTTP redirect. Receives the proposed request and the number of
/// redirects already followed; returns the request to follow, or `nil` to refuse (failing the download).
typealias DownloadRedirectPolicy = @Sendable (URLRequest, Int) -> URLRequest?

/// Streams a single `URLSessionDataTask` directly to a private `0600` file.
///
/// With no redirect policy every redirect is refused (authenticated Desk Server downloads). Remote release
/// downloads pass an allow-list policy that only follows HTTPS redirects to trusted release hosts.
final class StreamingFileDownloadDelegate: NSObject, URLSessionDataDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    static let maxDownloadBytes: Int64 = 250 * 1024 * 1024
    private static let maxErrorBodyBytes = 16 * 1024

    private let destinationURL: URL
    private let progress: (@Sendable (Double) -> Void)?
    private let maxBytes: Int64
    private let redirectPolicy: DownloadRedirectPolicy?
    private let lock = NSLock()
    private var redirectsFollowed = 0

    private var continuation: CheckedContinuation<(Data?, HTTPURLResponse), Error>?
    private var session: URLSession?
    private var response: HTTPURLResponse?
    private var fileHandle: FileHandle?
    private var errorBuffer = Data()
    private var bytesReceived: Int64 = 0
    private var expectedLength: Int64 = -1
    private var lastReportedFraction: Double = -1
    private var lastReportedBytes: Int64 = 0
    private var streamFailure: Error?
    private var finished = false
    private var cancelled = false

    init(
        destinationURL: URL,
        progress: (@Sendable (Double) -> Void)?,
        maxBytes: Int64 = StreamingFileDownloadDelegate.maxDownloadBytes,
        redirectPolicy: DownloadRedirectPolicy? = nil
    ) {
        self.destinationURL = destinationURL
        self.progress = progress
        self.maxBytes = min(max(0, maxBytes), Self.maxDownloadBytes)
        self.redirectPolicy = redirectPolicy
    }

    /// Runs one streaming download in its own ephemeral, cookie-free, cache-free session and returns the
    /// error body (non-2xx only) and final HTTP response. Supports cooperative `Task` cancellation.
    static func download(
        request: URLRequest,
        to destinationURL: URL,
        progress: (@Sendable (Double) -> Void)?,
        maxBytes: Int64 = StreamingFileDownloadDelegate.maxDownloadBytes,
        redirectPolicy: DownloadRedirectPolicy?
    ) async throws -> (Data?, HTTPURLResponse) {
        try Task.checkCancellation()

        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpShouldSetCookies = false
        cfg.httpCookieAcceptPolicy = .never
        cfg.httpCookieStorage = nil
        cfg.urlCredentialStorage = nil
        cfg.urlCache = nil
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 300
        cfg.waitsForConnectivity = false
        return try await download(
            request: request,
            to: destinationURL,
            configuration: cfg,
            progress: progress,
            maxBytes: maxBytes,
            redirectPolicy: redirectPolicy
        )
    }

    /// Same as `download(request:to:progress:maxBytes:redirectPolicy:)` with a caller-supplied configuration
    /// (tests inject `protocolClasses`).
    static func download(
        request: URLRequest,
        to destinationURL: URL,
        configuration: URLSessionConfiguration,
        progress: (@Sendable (Double) -> Void)?,
        maxBytes: Int64 = StreamingFileDownloadDelegate.maxDownloadBytes,
        redirectPolicy: DownloadRedirectPolicy?
    ) async throws -> (Data?, HTTPURLResponse) {
        try Task.checkCancellation()
        let delegate = StreamingFileDownloadDelegate(
            destinationURL: destinationURL,
            progress: progress,
            maxBytes: maxBytes,
            redirectPolicy: redirectPolicy
        )
        let downloadSession = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        let dataTask = downloadSession.dataTask(with: request)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.start(continuation: continuation, session: downloadSession, task: dataTask)
            }
        } onCancel: {
            delegate.cancel(task: dataTask)
        }
    }

    func start(
        continuation: CheckedContinuation<(Data?, HTTPURLResponse), Error>,
        session: URLSession,
        task: URLSessionDataTask
    ) {
        let alreadyCancelled: Bool = lock.withLock {
            if cancelled {
                finished = true
                return true
            }
            self.continuation = continuation
            self.session = session
            return false
        }
        if alreadyCancelled {
            session.invalidateAndCancel()
            continuation.resume(throwing: CancellationError())
            return
        }
        task.resume()
    }

    func cancel(task: URLSessionDataTask) {
        lock.withLock {
            cancelled = true
        }
        task.cancel()
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let redirectPolicy else {
            // Strictly refuse HTTP redirects on authenticated release downloads.
            lock.withLock {
                streamFailure = DeskAPIError.forbidden("Release download redirects are not permitted.")
            }
            completionHandler(nil)
            task.cancel()
            return
        }

        let followed = lock.withLock { redirectsFollowed }
        guard let allowed = redirectPolicy(request, followed) else {
            lock.withLock {
                streamFailure = DeskAPIError.forbidden("Release download redirect to an untrusted location was refused.")
            }
            completionHandler(nil)
            task.cancel()
            return
        }
        lock.withLock { redirectsFollowed += 1 }
        completionHandler(allowed)
    }

    /// Only default server-trust evaluation is allowed; every credential challenge is refused.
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

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            lock.withLock {
                streamFailure = DeskAPIError.invalidResponse
            }
            completionHandler(.cancel)
            return
        }

        if (200...299).contains(http.statusCode) {
            do {
                try? FileManager.default.removeItem(at: destinationURL)
                let fd = Darwin.open(
                    destinationURL.path,
                    O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW,
                    mode_t(0o600)
                )
                guard fd >= 0 else {
                    let errCode = errno
                    throw DeskAPIError.network("Could not create download file (errno \(errCode)).")
                }
                let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                lock.withLock {
                    self.response = http
                    self.fileHandle = handle
                    self.expectedLength = http.expectedContentLength
                }
                progress?(0.0)
                completionHandler(.allow)
            } catch {
                lock.withLock {
                    self.response = http
                    self.streamFailure = error
                }
                completionHandler(.cancel)
            }
        } else {
            lock.withLock {
                self.response = http
            }
            completionHandler(.allow)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        var progressToEmit: Double?
        var shouldCancel = false

        lock.withLock {
            guard !finished, streamFailure == nil else { return }
            if let handle = fileHandle {
                let nextTotal = bytesReceived + Int64(data.count)
                if nextTotal > maxBytes {
                    streamFailure = DeskAPIError.network("Downloaded update exceeded maximum allowed size.")
                    shouldCancel = true
                    return
                }
                do {
                    try handle.write(contentsOf: data)
                    bytesReceived = nextTotal
                    if expectedLength > 0 {
                        let frac = min(1.0, max(0.0, Double(bytesReceived) / Double(expectedLength)))
                        if frac - lastReportedFraction >= 0.01 || bytesReceived - lastReportedBytes >= 65_536 || bytesReceived >= expectedLength {
                            lastReportedFraction = frac
                            lastReportedBytes = bytesReceived
                            progressToEmit = frac
                        }
                    }
                } catch {
                    streamFailure = DeskAPIError.network("Failed writing downloaded update: \(error.localizedDescription)")
                    shouldCancel = true
                }
            } else if errorBuffer.count < Self.maxErrorBodyBytes {
                let remaining = Self.maxErrorBodyBytes - errorBuffer.count
                errorBuffer.append(data.prefix(remaining))
            }
        }

        if shouldCancel {
            dataTask.cancel()
        } else if let progressToEmit {
            progress?(progressToEmit)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let outcome: (
            continuation: CheckedContinuation<(Data?, HTTPURLResponse), Error>?,
            session: URLSession?,
            result: Result<(Data?, HTTPURLResponse), Error>,
            cleanupFile: Bool
        ) = lock.withLock {
            guard !finished else {
                return (nil, nil, .failure(CancellationError()), false)
            }
            finished = true
            let cont = self.continuation
            self.continuation = nil
            let sess = self.session
            self.session = nil

            let hadFile = self.fileHandle != nil
            if let handle = self.fileHandle {
                try? handle.close()
                self.fileHandle = nil
            }

            if let explicitFailure = self.streamFailure {
                return (cont, sess, .failure(explicitFailure), hadFile)
            }
            if self.cancelled {
                return (cont, sess, .failure(CancellationError()), hadFile)
            }
            if let error {
                let nsErr = error as NSError
                if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled {
                    return (cont, sess, .failure(CancellationError()), hadFile)
                }
                return (cont, sess, .failure(DeskAPIError.network(error.localizedDescription)), hadFile)
            }
            guard let http = self.response else {
                return (cont, sess, .failure(DeskAPIError.invalidResponse), hadFile)
            }
            if (200...299).contains(http.statusCode) {
                return (cont, sess, .success((nil, http)), false)
            } else {
                return (cont, sess, .success((self.errorBuffer, http)), hadFile)
            }
        }

        if outcome.cleanupFile {
            try? FileManager.default.removeItem(at: destinationURL)
        }
        outcome.session?.finishTasksAndInvalidate()
        if case .success((nil, _)) = outcome.result {
            progress?(1.0)
        }
        outcome.continuation?.resume(with: outcome.result)
    }
}
