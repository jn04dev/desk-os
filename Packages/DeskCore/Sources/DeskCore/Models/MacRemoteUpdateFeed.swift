import Foundation

/// Configuration for the public, unauthenticated HTTPS macOS release feed (`desk-mac-latest.json`).
///
/// Defaults point at the project's GitHub Releases. Forks can override both values without editing
/// Swift source by adding these `Info.plist` keys to `DeskMacApp/Info.plist`:
/// - `DeskMacUpdateFeedURL`: HTTPS URL of the signed `.json` manifest. An empty string disables the feed.
/// - `DeskMacUpdateAllowedDownloadPrefix`: HTTPS prefix (ending in `/`) every signed `downloadUrl` must start with.
/// An override that fails validation disables the remote feed (fail closed) rather than falling back.
public struct MacRemoteUpdateFeed: Sendable, Equatable {
    public static let feedURLInfoKey = "DeskMacUpdateFeedURL"
    public static let allowedDownloadPrefixInfoKey = "DeskMacUpdateAllowedDownloadPrefix"

    public static let defaultManifestURLString =
        "https://github.com/jn04dev/JN-App-Development/releases/download/desk-mac-latest/desk-mac-latest.json"
    public static let defaultAllowedDownloadPrefix =
        "https://github.com/jn04dev/JN-App-Development/releases/download/"

    /// Hosts GitHub uses to serve release assets (the `releases/download` URL redirects to one of these).
    public static let githubReleaseAssetHosts: Set<String> = [
        "github.com",
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com",
    ]

    public static let maxRedirects = 5

    public let manifestURL: URL
    public let allowedDownloadPrefix: String
    /// Lowercase hosts an HTTPS redirect may target: the feed and prefix hosts, plus GitHub's release asset
    /// hosts only when the feed or prefix is on `github.com`.
    public let allowedRedirectHosts: Set<String>

    /// Fails (`nil`) unless both values pass strict HTTPS validation.
    public init?(manifestURLString: String, allowedDownloadPrefix: String) {
        guard let manifest = Self.parseStrictHTTPS(manifestURLString),
              let lastSegment = manifest.segments.last,
              lastSegment.hasSuffix(".json"),
              let manifestURL = URL(string: manifestURLString)
        else {
            return nil
        }
        guard allowedDownloadPrefix.hasSuffix("/"),
              let prefix = Self.parseStrictHTTPS(String(allowedDownloadPrefix.dropLast()), allowHostOnly: true)
        else {
            return nil
        }
        self.manifestURL = manifestURL
        self.allowedDownloadPrefix = allowedDownloadPrefix
        let ownHosts: Set<String> = [manifest.host, prefix.host]
        self.allowedRedirectHosts = ownHosts.contains("github.com")
            ? ownHosts.union(Self.githubReleaseAssetHosts)
            : ownHosts
    }

    /// The default project feed.
    public static var standard: MacRemoteUpdateFeed {
        // Both literals are validated by tests; a failure here is a programmer error.
        guard let feed = MacRemoteUpdateFeed(
            manifestURLString: defaultManifestURLString,
            allowedDownloadPrefix: defaultAllowedDownloadPrefix
        ) else {
            preconditionFailure("Default macOS release feed constants are invalid")
        }
        return feed
    }

    /// Resolves the feed from an app `Info.plist` dictionary. Returns `nil` when the feed is disabled
    /// (empty `DeskMacUpdateFeedURL`) or when any override fails validation.
    public static func resolved(infoDictionary: [String: Any]?) -> MacRemoteUpdateFeed? {
        let feedOverride = infoDictionary?[feedURLInfoKey] as? String
        let prefixOverride = infoDictionary?[allowedDownloadPrefixInfoKey] as? String
        if infoDictionary?[feedURLInfoKey] != nil, feedOverride == nil { return nil }
        if infoDictionary?[allowedDownloadPrefixInfoKey] != nil, prefixOverride == nil { return nil }

        let feedString = feedOverride?.trimmingCharacters(in: .whitespacesAndNewlines) ?? defaultManifestURLString
        let prefixString = prefixOverride?.trimmingCharacters(in: .whitespacesAndNewlines) ?? defaultAllowedDownloadPrefix
        guard !feedString.isEmpty else { return nil }
        return MacRemoteUpdateFeed(manifestURLString: feedString, allowedDownloadPrefix: prefixString)
    }

    // MARK: - Download URL policy

    /// True iff `raw` is a strict HTTPS URL (no credentials, port, query, fragment, percent-encoding, or
    /// traversal) whose final path segment is exactly `filename`. Prefix confinement is checked separately.
    public static func isStructurallyValidDownloadURL(_ raw: String, filename: String) -> Bool {
        guard let parsed = parseStrictHTTPS(raw), let last = parsed.segments.last else { return false }
        return !filename.isEmpty && last == filename
    }

    /// True iff `raw` is structurally valid for `filename` AND starts with this feed's allowed prefix.
    public func allowsDownloadURL(_ raw: String, filename: String) -> Bool {
        Self.isStructurallyValidDownloadURL(raw, filename: filename) && raw.hasPrefix(allowedDownloadPrefix)
    }

    // MARK: - Redirect policy

    /// Returns a fresh, header-minimal request for an HTTPS redirect to an allow-listed host, or `nil`
    /// to refuse it (HTTP downgrade, unexpected host, credentials, non-default port, or too many hops).
    /// Only `Accept` is carried over, so no `Authorization`, cookie, or Desk header can follow a redirect.
    public func redirectRequest(for proposed: URLRequest, redirectCount: Int) -> URLRequest? {
        guard redirectCount < Self.maxRedirects,
              let url = proposed.url,
              url.scheme?.lowercased() == "https",
              url.user == nil,
              url.password == nil,
              url.port == nil || url.port == 443,
              let host = url.host?.lowercased(),
              allowedRedirectHosts.contains(host)
        else {
            return nil
        }
        var clean = URLRequest(
            url: url,
            cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
            timeoutInterval: proposed.timeoutInterval
        )
        clean.httpMethod = "GET"
        clean.httpShouldHandleCookies = false
        if let accept = proposed.value(forHTTPHeaderField: "Accept") {
            clean.setValue(accept, forHTTPHeaderField: "Accept")
        }
        return clean
    }

    // MARK: - Strict parsing

    struct ParsedHTTPS: Equatable {
        let host: String
        let segments: [String]
    }

    /// Accepts only `https://<lowercase host>/<seg>/<seg>...` built from `[A-Za-z0-9._-]` path segments.
    /// Rejects credentials, ports, queries, fragments, percent-encoding, backslashes, empty segments,
    /// `.`/`..` segments, and anything Foundation parses differently.
    static func parseStrictHTTPS(_ raw: String, allowHostOnly: Bool = false) -> ParsedHTTPS? {
        let scheme = "https://"
        guard raw.hasPrefix(scheme), raw.utf8.count <= 2048 else { return nil }
        let rest = String(raw.dropFirst(scheme.count))
        let parts = rest.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard let host = parts.first, isValidHost(host) else { return nil }
        let segments = Array(parts.dropFirst())
        if segments.isEmpty {
            guard allowHostOnly else { return nil }
        }
        for segment in segments {
            guard isValidPathSegment(segment) else { return nil }
        }

        guard let url = URL(string: raw),
              url.scheme == "https",
              url.host == host,
              url.user == nil,
              url.password == nil,
              url.port == nil,
              url.query == nil,
              url.fragment == nil
        else {
            return nil
        }
        return ParsedHTTPS(host: host, segments: segments)
    }

    private static func isValidHost(_ host: String) -> Bool {
        guard !host.isEmpty, host.utf8.count <= 253,
              !host.hasPrefix("."), !host.hasSuffix("."), !host.contains(".."),
              !host.hasPrefix("-")
        else {
            return false
        }
        for byte in host.utf8 {
            let isLowerAlpha = byte >= 0x61 && byte <= 0x7A
            let isDigit = byte >= 0x30 && byte <= 0x39
            if !(isLowerAlpha || isDigit || byte == 0x2D || byte == 0x2E) { // '-', '.'
                return false
            }
        }
        return true
    }

    private static func isValidPathSegment(_ segment: String) -> Bool {
        guard !segment.isEmpty, segment != ".", segment != "..", segment.utf8.count <= 255 else { return false }
        for byte in segment.utf8 {
            let isAlphaNum = (byte >= 0x30 && byte <= 0x39)
                || (byte >= 0x41 && byte <= 0x5A)
                || (byte >= 0x61 && byte <= 0x7A)
            if !(isAlphaNum || byte == 0x2D || byte == 0x2E || byte == 0x5F) { // '-', '.', '_'
                return false
            }
        }
        return true
    }
}
