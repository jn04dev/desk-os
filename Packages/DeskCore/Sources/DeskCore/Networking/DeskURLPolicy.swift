import Foundation

public enum URLPolicyError: Error, LocalizedError, Equatable, Sendable {
    case invalidURL
    case insecureSchemeRequiredHTTPS
    case unsupportedHost

    public var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Server URL is not valid."
        case .insecureSchemeRequiredHTTPS:
            return "Remote Desk servers must use HTTPS over Tailscale."
        case .unsupportedHost:
            return "Server host is missing or invalid."
        }
    }
}

public enum DeskURLPolicy {
    /// Percent-encodes a single URL path segment (encoding `/`, `?`, `#`, `&`, `%`, spaces, etc.)
    /// so callers never collide with `URLComponents.path` double-encoding.
    public static func encodePathSegment(_ segment: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#&%")
        return segment.addingPercentEncoding(withAllowedCharacters: allowed) ?? segment
    }

    /// Normalizes a Desk v2 base URL. Enforces HTTPS for all non-loopback hosts (Tailscale HTTPS).
    public static func validateBaseURL(_ raw: String, allowLoopbackHTTP: Bool = false) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(),
              !host.isEmpty
        else {
            throw URLPolicyError.invalidURL
        }

        let isLoopback = host == "127.0.0.1" || host == "localhost"
        if scheme == "http" {
            guard allowLoopbackHTTP && isLoopback else {
                throw URLPolicyError.insecureSchemeRequiredHTTPS
            }
        } else if scheme != "https" {
            throw URLPolicyError.insecureSchemeRequiredHTTPS
        }

        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = host
        comps.port = url.port
        comps.percentEncodedPath = "/"
        guard let normalized = comps.url else {
            throw URLPolicyError.invalidURL
        }
        return normalized
    }

    public static func canonicalBaseURL(from url: URL, allowLoopbackHTTP: Bool = false) -> URL? {
        try? validateBaseURL(url.absoluteString, allowLoopbackHTTP: allowLoopbackHTTP)
    }

    /// Normalizes a pre-encoded path safely so `URLComponents.percentEncodedPath` never traps on unencoded input
    /// and already-encoded segments (`%253`, `a%2Fb`, `x%20y`) are never double-encoded.
    private static func safePercentEncodedPath(_ rawPath: String) -> String {
        let prefixed = rawPath.hasPrefix("/") ? rawPath : "/\(rawPath)"
        var allowed = CharacterSet.urlPathAllowed
        allowed.insert(charactersIn: "%")
        // Verify every '%' is followed by two hex digits and all other characters are URL-path-allowed.
        let bytes = Array(prefixed.utf8)
        var validEncoded = true
        var i = 0
        while i < bytes.count {
            let b = bytes[i]
            if b == 0x25 { // '%'
                if i + 2 >= bytes.count || !isHexDigit(bytes[i + 1]) || !isHexDigit(bytes[i + 2]) {
                    validEncoded = false
                    break
                }
                i += 3
                continue
            }
            if let scalar = UnicodeScalar(Int(b)), !allowed.contains(scalar) {
                validEncoded = false
                break
            }
            i += 1
        }
        if validEncoded {
            return prefixed
        }
        return prefixed.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "/"
    }

    private static func isHexDigit(_ byte: UInt8) -> Bool {
        (byte >= 0x30 && byte <= 0x39) ||
        (byte >= 0x41 && byte <= 0x46) ||
        (byte >= 0x61 && byte <= 0x66)
    }

    /// Builds an endpoint URL from a pre-encoded path (`percentEncodedPath`) so segments encoded via
    /// `encodePathSegment` are encoded exactly once.
    public static func endpointURL(baseURL: URL, path: String, queryItems: [URLQueryItem] = []) -> URL {
        var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) ?? URLComponents()
        comps.percentEncodedPath = safePercentEncodedPath(path)
        comps.queryItems = queryItems.isEmpty ? nil : queryItems
        comps.fragment = nil
        return comps.url ?? baseURL
    }

    public static func webSocketURL(baseURL: URL, path: String, queryItems: [URLQueryItem] = []) -> URL {
        var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) ?? URLComponents()
        comps.scheme = (comps.scheme?.lowercased() == "http") ? "ws" : "wss"
        comps.percentEncodedPath = safePercentEncodedPath(path)
        comps.queryItems = queryItems.isEmpty ? nil : queryItems
        comps.fragment = nil
        return comps.url ?? baseURL
    }

    /// Returns true strictly for `http://127.0.0.1[:port]` or `http://localhost[:port]`.
    public static func isLoopbackHTTP(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http",
              let host = url.host?.lowercased()
        else {
            return false
        }
        return host == "127.0.0.1" || host == "localhost"
    }

    /// Returns the canonical `scheme://host[:port]` origin header value (no trailing slash).
    public static func originHeaderValue(for url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(),
              !host.isEmpty
        else {
            return nil
        }
        if let port = url.port {
            return "\(scheme)://\(host):\(port)"
        }
        return "\(scheme)://\(host)"
    }
}

/// Fail-closed navigation policy for sandboxed HTML artifact previews inside `WKWebView`.
/// Blocks all external network fetches/navigations, file:// access, and arbitrary schemes.
public enum ArtifactNavigationDecision: Equatable, Sendable {
    case allow
    case cancel
}

public enum ArtifactNavigationPolicy {
    /// WebKit content rule list JSON using strictly supported URLFilterParser syntax
    /// (no lookahead or `|`): blocks every load by default, allowing only `about:` and `data:`.
    public static let blockExternalLoadsRuleListJSON = """
    [
      {
        "trigger": {
          "url-filter": ".*"
        },
        "action": {
          "type": "block"
        }
      },
      {
        "trigger": {
          "url-filter": "^about:"
        },
        "action": {
          "type": "ignore-previous-rules"
        }
      },
      {
        "trigger": {
          "url-filter": "^data:"
        },
        "action": {
          "type": "ignore-previous-rules"
        }
      }
    ]
    """

    public static func decide(targetURL: URL?, isMainFrame: Bool, isInitialLoad: Bool) -> ArtifactNavigationDecision {
        guard let url = targetURL else { return .cancel }
        let scheme = url.scheme?.lowercased() ?? ""

        // Initial `loadHTMLString(..., baseURL: nil)` uses `about:blank` or `about:srcdoc`.
        if scheme == "about" {
            let lower = url.absoluteString.lowercased()
            if lower == "about:blank" || lower == "about:srcdoc" || lower.hasPrefix("about:blank#") {
                return .allow
            }
            return .cancel
        }

        // Allow strictly inline `data:` image payloads in subframes if present, never top-level script redirects.
        if scheme == "data" && !isMainFrame {
            let lower = url.absoluteString.lowercased()
            if lower.hasPrefix("data:image/png;") ||
                lower.hasPrefix("data:image/jpeg;") ||
                lower.hasPrefix("data:image/webp;") ||
                lower.hasPrefix("data:image/gif;")
            {
                return .allow
            }
            return .cancel
        }

        // Block every external http/https, file://, tel:, sms:, javascript:, custom app scheme, etc.
        _ = isInitialLoad
        return .cancel
    }

    /// Always prepends a leading document `<head>` with strict CSP meta before untrusted artifact HTML,
    /// avoiding fragile substring matching against `<head>` inside comments or scripts.
    public static func sandboxedHTML(_ rawHTML: String) -> String {
        let cspMeta = #"<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; img-src data:; font-src data:; connect-src 'none'; frame-src 'none'; object-src 'none'; base-uri 'none'; form-action 'none';">"#
        // Strip leading <!doctype ...> so our CSP <head> sits at the very start of the document.
        let stripped: String
        if let regex = try? NSRegularExpression(pattern: #"^\s*<!doctype[^>]*>"#, options: [.caseInsensitive]),
           let match = regex.firstMatch(in: rawHTML, range: NSRange(rawHTML.startIndex..., in: rawHTML)),
           let range = Range(match.range, in: rawHTML)
        {
            stripped = String(rawHTML[range.upperBound...])
        } else {
            stripped = rawHTML
        }
        return "<!doctype html><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width, initial-scale=1.0\">\(cspMeta)</head>\n\(stripped)"
    }
}
