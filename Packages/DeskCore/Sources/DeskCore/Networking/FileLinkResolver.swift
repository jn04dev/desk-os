import Foundation

/// Identifiable request passed to the in-app macOS / iOS file preview sheet when tapping a `file://` link.
public struct FilePreviewSheetRequest: Identifiable, Equatable, Hashable, Sendable {
    public let id: UUID
    public let path: String
    public let fragment: String?
    public let originalURL: URL

    public var displayTitle: String {
        let last = URL(fileURLWithPath: path).lastPathComponent
        return last.isEmpty ? path : last
    }

    public init(id: UUID = UUID(), path: String, fragment: String? = nil, originalURL: URL) {
        self.id = id
        self.path = path
        self.fragment = fragment
        self.originalURL = originalURL
    }
}

/// Pure, bounded Back/Forward navigation history stack for in-app file and HTML previews.
public struct FilePreviewHistoryStack: Equatable, Sendable {
    public private(set) var entries: [FilePreviewSheetRequest]
    public private(set) var currentIndex: Int?
    public let maxEntries: Int
    /// Identity of the open preview session (C1-19), nil while no preview is open.
    ///
    /// A session starts when a request is pushed while no preview is open, continues through further
    /// pushes (in-pane file links), Back, Forward and reloads, and ends on `clear()` (close, unpair,
    /// remote lock). Views reuse one `WKWebView` per session id and build a fresh one, with a fresh
    /// non-persistent data store, for each new id, so pages from two sessions never share web state.
    public private(set) var sessionID: UUID?

    public init(maxEntries: Int = 64) {
        self.entries = []
        self.currentIndex = nil
        self.maxEntries = max(1, maxEntries)
        self.sessionID = nil
    }

    public var current: FilePreviewSheetRequest? {
        guard let currentIndex, entries.indices.contains(currentIndex) else { return nil }
        return entries[currentIndex]
    }

    public var canGoBack: Bool {
        guard let currentIndex else { return false }
        return currentIndex > 0 && entries.indices.contains(currentIndex - 1)
    }

    public var canGoForward: Bool {
        guard let currentIndex else { return false }
        return currentIndex + 1 < entries.count
    }

    /// Pushes a new preview request onto the stack:
    /// - Suppresses adjacent duplicates with the same normalized `path` and `fragment`.
    /// - Truncates any forward history when navigating to a new target from mid-stack.
    /// - Enforces `maxEntries` by dropping oldest entries.
    public mutating func push(_ request: FilePreviewSheetRequest) {
        if let active = current, active.path == request.path, active.fragment == request.fragment {
            return
        }
        if current == nil {
            sessionID = UUID()
        }
        if let idx = currentIndex, idx + 1 < entries.count {
            entries.removeSubrange((idx + 1)...)
        }
        entries.append(request)
        if entries.count > maxEntries {
            let overflow = entries.count - maxEntries
            entries.removeFirst(overflow)
        }
        currentIndex = entries.count - 1
    }

    @discardableResult
    public mutating func goBack() -> FilePreviewSheetRequest? {
        guard canGoBack, let idx = currentIndex else { return nil }
        let nextIdx = idx - 1
        currentIndex = nextIdx
        return entries[nextIdx]
    }

    @discardableResult
    public mutating func goForward() -> FilePreviewSheetRequest? {
        guard canGoForward, let idx = currentIndex else { return nil }
        let nextIdx = idx + 1
        currentIndex = nextIdx
        return entries[nextIdx]
    }

    public mutating func clear() {
        entries.removeAll()
        currentIndex = nil
        sessionID = nil
    }
}

/// High-level action produced when a Feed or Markdown link is tapped.
public enum FileLinkAction: Equatable, Sendable {
    case openFilePreview(path: String, fragment: String?, originalURL: URL)
    case openExternalInBrowser(URL)
    case unsupported(URL)
}

/// Convenience router bridging `FileLinkParser` and `FilePreviewNavigationPolicy` for `DeskStore` and `DeskAPIClient`.
public enum FileLinkRouter {
    public static func classify(_ url: URL) -> FileLinkAction {
        switch FileLinkParser.classify(url) {
        case .localFile(let path, let fragment):
            return .openFilePreview(path: path, fragment: fragment, originalURL: url)
        case .externalBrowser(let extURL):
            return .openExternalInBrowser(extURL)
        case .unsupported(let rawURL):
            return .unsupported(rawURL)
        }
    }

    public static func resolvedViewURL(baseURL: URL, viewUrl: String, fragment: String? = nil) -> URL? {
        guard let baseResolved = FilePreviewNavigationPolicy.resolvedViewURL(baseURL: baseURL, viewUrl: viewUrl) else {
            return nil
        }
        guard let cleanFrag = fragment?.trimmingCharacters(in: .whitespacesAndNewlines), !cleanFrag.isEmpty else {
            return baseResolved
        }
        var comps = URLComponents(url: baseResolved, resolvingAgainstBaseURL: false)
        comps?.fragment = cleanFrag
        return comps?.url ?? baseResolved
    }
}

/// Classified link target from a tapped Feed URL.
public enum DeskLinkTarget: Equatable, Sendable {
    case localFile(path: String, fragment: String?)
    case externalBrowser(URL)
    case unsupported(URL)
}

/// Navigation decision for Desk server-hosted file preview WebViews (`/api/files/view/:token/*`).
public enum FilePreviewNavigationDecision: Equatable, Sendable {
    case allow
    case openLocalFile(path: String, fragment: String?, originalURL: URL)
    case openExternal(URL)
    case cancel
}

/// Pure URL classifier, `file://` path normalizer, and inline markdown linkifier for Feed links.
public enum FileLinkParser {
    /// Classifies a tapped URL from a Feed bubble into a local file preview target, external browser URL, or blocked scheme.
    public static func classify(_ url: URL) -> DeskLinkTarget {
        let scheme = url.scheme?.lowercased() ?? ""
        switch scheme {
        case "file":
            if let normalized = normalizeLocalFileURL(url) {
                return .localFile(path: normalized.path, fragment: normalized.fragment)
            }
            return .unsupported(url)
        case "http", "https", "mailto", "tel":
            return .externalBrowser(url)
        default:
            return .unsupported(url)
        }
    }

    /// Extracts a normalized POSIX file path and optional fragment (e.g. `L12-L34` or `section`)
    /// from a `file://` URL, decoding percent-encoding and rejecting non-local hosts.
    public static func normalizeLocalFileURL(_ url: URL) -> (path: String, fragment: String?)? {
        guard url.scheme?.lowercased() == "file" else { return nil }
        if let host = url.host?.lowercased(), !host.isEmpty, host != "localhost" {
            return nil
        }
        let rawFragment = url.fragment?.trimmingCharacters(in: .whitespacesAndNewlines)
        let fragment = (rawFragment?.isEmpty == false) ? rawFragment : nil

        // Reconstruct without fragment/query so `url.path` cleanly decodes percent-encoded segments like `%20`.
        var comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        comps?.fragment = nil
        comps?.query = nil
        let cleanURL = comps?.url ?? url
        let decodedPath = cleanURL.path
        return normalizeLocalPathString(decodedPath, fallbackFragment: fragment)
    }

    /// Normalizes a raw POSIX path string (stripping optional `#fragment` and trailing `:line[:col]` locators).
    public static func normalizeLocalPathString(
        _ rawPath: String,
        fallbackFragment: String? = nil
    ) -> (path: String, fragment: String?)? {
        var working = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !working.isEmpty else { return nil }

        var fragment = fallbackFragment
        if let hashIdx = working.firstIndex(of: "#") {
            let afterHash = String(working[working.index(after: hashIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if fragment == nil, !afterHash.isEmpty {
                fragment = afterHash
            }
            working = String(working[..<hashIdx])
        }

        // Strip trailing `:line` or `:line:col` suffix (e.g. `/Users/demo/app.swift:42:10`).
        if let lineMatch = stripTrailingLineSuffix(from: working) {
            working = lineMatch.path
            if fragment == nil {
                fragment = lineMatch.lineTag
            }
        }

        // Normalize percent-encoding if caller passed a raw encoded path string without `file://`.
        if working.contains("%"), let decoded = working.removingPercentEncoding, decoded.hasPrefix("/") {
            working = decoded
        }

        guard working.hasPrefix("/") else { return nil }
        // Reject NUL bytes or traversal-only paths.
        guard !working.contains("\0") else { return nil }
        return (path: working, fragment: fragment)
    }

    /// Converts a local POSIX path into a properly percent-encoded `file://` URL.
    public static func fileURL(forLocalPath path: String) -> URL? {
        guard path.hasPrefix("/"), !path.contains("\0") else { return nil }
        return URL(fileURLWithPath: path)
    }

    /// Prepares inline markdown so SwiftUI `AttributedString(markdown:)` makes:
    /// 1. `[label](file:///path with spaces/doc.html)` clickable by encoding spaces in `file://` destinations.
    /// 2. Bare `/Users/...` file paths (outside existing markdown links and inline code spans) clickable as `file://` links.
    public static func prepareInlineMarkdown(_ content: String) -> String {
        guard mayContainLocalPath(content) else { return content }
        let encodedFileLinks = encodeSpacesInFileMarkdownLinks(content)
        return linkifyBareLocalPaths(encodedFileLinks)
    }

    /// Infers a best-effort `FilePreviewKind` from a file path extension when no server metadata is available.
    public static func inferredKind(forPath path: String) -> FilePreviewKind {
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        switch ext {
        case "html", "htm":
            return .html
        case "md", "markdown", "mdx":
            return .markdown
        case "png", "jpg", "jpeg", "webp", "gif", "heic", "tiff", "bmp":
            return .image
        case "pdf":
            return .pdf
        default:
            return .text
        }
    }

    // MARK: - Private Helpers

    // Compiled once: a Feed prepares hundreds of pieces when it opens, and compiling a pattern costs
    // more than running it.
    private static let lineSuffixRegex = try? NSRegularExpression(pattern: #":(\d+)(?::(\d+))?$"#)
    private static let fileMarkdownLinkRegex = try? NSRegularExpression(pattern: #"\]\((file://[^)\r\n]+)\)"#)
    /// Inline code spans (`...`), markdown links (`[...](...)`) and URLs, which are never linkified.
    private static let protectedRegex = try? NSRegularExpression(
        pattern: #"`[^`\r\n]+`|\[[^\]\r\n]+\]\([^)\r\n]+\)|https?://[^\s)\]>]+|file://[^\s)\]>]+"#
    )
    private static let barePathRegex = try? NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_:/.-])(/Users/[A-Za-z0-9._~@+-]+(?:/[A-Za-z0-9._~@+-]+)+\.[A-Za-z0-9]{1,10}(?:#[A-Za-z0-9._-]+|:\d+(?::\d+)?)?)"#
    )

    /// Whether `text` holds the bytes of `/Users/` or `file://`. Most pieces hold neither, and
    /// `String.contains` compares whole characters, which cost more than parsing the message did. It
    /// can only pass more than `contains` would, and the helpers below still check with `contains`.
    private static func mayContainLocalPath(_ text: String) -> Bool {
        var text = text
        return text.withUTF8 { bytes in
            guard let base = bytes.baseAddress else { return false }
            return memmem(base, bytes.count, "/Users/", 7) != nil
                || memmem(base, bytes.count, "file://", 7) != nil
        }
    }

    private static func stripTrailingLineSuffix(from path: String) -> (path: String, lineTag: String)? {
        guard let regex = lineSuffixRegex,
              let match = regex.firstMatch(in: path, range: NSRange(path.startIndex..., in: path)),
              let fullRange = Range(match.range, in: path),
              let lineRange = Range(match.range(at: 1), in: path)
        else {
            return nil
        }
        let stripped = String(path[..<fullRange.lowerBound])
        guard !stripped.isEmpty, stripped.contains(".") || stripped.contains("/") else { return nil }
        let lineNum = String(path[lineRange])
        return (path: stripped, lineTag: "L\(lineNum)")
    }

    private static func encodeSpacesInFileMarkdownLinks(_ input: String) -> String {
        guard input.contains("](file://") else { return input }
        guard let regex = fileMarkdownLinkRegex else { return input }
        let nsInput = input as NSString
        let matches = regex.matches(in: input, range: NSRange(location: 0, length: nsInput.length))
        guard !matches.isEmpty else { return input }

        var result = input
        for match in matches.reversed() {
            guard match.numberOfRanges >= 2,
                  let targetRange = Range(match.range(at: 1), in: result)
            else { continue }
            let rawTarget = String(result[targetRange])
            if rawTarget.contains(" ") {
                let encoded = rawTarget.replacingOccurrences(of: " ", with: "%20")
                result.replaceSubrange(targetRange, with: encoded)
            }
        }
        return result
    }

    private static func linkifyBareLocalPaths(_ input: String) -> String {
        guard input.contains("/Users/") else { return input }
        // Never touch paths inside code spans and existing links.
        guard let protectedRegex, let barePathRegex else { return input }

        let nsInput = input as NSString
        let protectedRanges = protectedRegex.matches(in: input, range: NSRange(location: 0, length: nsInput.length)).map(\.range)
        let pathMatches = barePathRegex.matches(in: input, range: NSRange(location: 0, length: nsInput.length))
        guard !pathMatches.isEmpty else { return input }

        var result = input
        for match in pathMatches.reversed() {
            let nsRange = match.range(at: 1)
            let overlapsProtected = protectedRanges.contains { NSIntersectionRange($0, nsRange).length > 0 }
            if overlapsProtected { continue }
            guard let swiftRange = Range(nsRange, in: result) else { continue }
            let rawToken = String(result[swiftRange])
            guard let normalized = normalizeLocalPathString(rawToken),
                  let fileURL = fileURL(forLocalPath: normalized.path)
            else { continue }

            var href = fileURL.absoluteString
            if let fragment = normalized.fragment, !fragment.isEmpty {
                href += "#\(fragment)"
            }
            let displayName = URL(fileURLWithPath: normalized.path).lastPathComponent
            let label = displayName.isEmpty ? rawToken : displayName
            result.replaceSubrange(swiftRange, with: "[\(label)](\(href))")
        }
        return result
    }
}

/// Fail-closed navigation and origin validation policy for Desk v2 `/api/files/view/:token/*` previews.
public enum FilePreviewNavigationPolicy {
    /// Resolves a server-returned relative `viewUrl` (must start with `/api/files/view/`) against `baseURL`.
    /// Uses non-trapping `URL(string:relativeTo:)` so malformed percent-encoding or raw spaces never crash.
    public static func resolvedViewURL(baseURL: URL, viewUrl: String) -> URL? {
        let trimmed = viewUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/api/files/view/") else { return nil }
        guard !trimmed.contains("://"), !trimmed.hasPrefix("//"), !trimmed.contains(".."), !trimmed.contains("\0") else {
            return nil
        }

        guard let candidate = URL(string: trimmed, relativeTo: baseURL)?.absoluteURL,
              sameOrigin(candidate, baseURL)
        else {
            return nil
        }
        guard candidate.path.hasPrefix("/api/files/view/") else {
            return nil
        }
        var comps = URLComponents(url: candidate, resolvingAgainstBaseURL: false)
        comps?.fragment = nil
        return comps?.url ?? candidate
    }

    /// Extracts the `/api/files/view/<token>/` directory prefix from a resolved `viewURL`.
    public static func tokenPathPrefix(for viewURL: URL) -> String? {
        let path = viewURL.path
        guard path.hasPrefix("/api/files/view/") else { return nil }
        let remainder = path.dropFirst("/api/files/view/".count)
        guard let slash = remainder.firstIndex(of: "/") else {
            return remainder.isEmpty ? nil : "/api/files/view/\(remainder)/"
        }
        let token = remainder[..<slash]
        guard !token.isEmpty else { return nil }
        return "/api/files/view/\(token)/"
    }

    /// Evaluates whether a `WKWebView` navigation inside a server-hosted file preview should be allowed,
    /// handed off to the external browser, or blocked.
    public static func decide(
        targetURL: URL?,
        allowedOrigin: URL,
        allowedPathPrefix: String,
        isMainFrame: Bool,
        isLinkActivated: Bool
    ) -> FilePreviewNavigationDecision {
        guard let url = targetURL else { return .cancel }
        let scheme = url.scheme?.lowercased() ?? ""

        if scheme == "about" {
            let lower = url.absoluteString.lowercased()
            if lower == "about:blank" || lower == "about:srcdoc" || lower.hasPrefix("about:blank#") {
                return .allow
            }
            return .cancel
        }

        if scheme == "data" && !isMainFrame {
            let lower = url.absoluteString.lowercased()
            if lower.hasPrefix("data:image/png;")
                || lower.hasPrefix("data:image/jpeg;")
                || lower.hasPrefix("data:image/webp;")
                || lower.hasPrefix("data:image/gif;")
                || lower.hasPrefix("data:image/svg+xml;")
            {
                return .allow
            }
            return .cancel
        }

        if scheme == "http" || scheme == "https" {
            if sameOrigin(url, allowedOrigin) {
                let normalizedPath = url.path
                let barePrefix = allowedPathPrefix.hasSuffix("/")
                    ? String(allowedPathPrefix.dropLast())
                    : allowedPathPrefix
                if normalizedPath.hasPrefix(allowedPathPrefix) || normalizedPath == barePrefix {
                    return .allow
                }
                // Never navigate or hand off other routes on the Desk server origin (e.g. /api/*).
                return .cancel
            }
            // User clicked an external web link inside the HTML preview -> hand off to Safari / default browser.
            if isMainFrame && isLinkActivated {
                return .openExternal(url)
            }
            return .cancel
        }

        if scheme == "file" {
            // Only user-activated main-frame clicks on normalized local `file://` URLs are routed
            // back to Desk v2 `POST /api/files/resolve`. Subframes, non-link-activated redirects,
            // non-localhost hosts, malformed paths, and NUL bytes always fail closed.
            if isMainFrame && isLinkActivated,
               let normalized = FileLinkParser.normalizeLocalFileURL(url)
            {
                return .openLocalFile(path: normalized.path, fragment: normalized.fragment, originalURL: url)
            }
            return .cancel
        }

        // Block javascript:, tel:, custom schemes, etc.
        return .cancel
    }

    /// Script message handler name registered strictly in `WKContentWorld.defaultClient` (isolated from untrusted page JS).
    public static let trustedLinkMessageHandlerName = "deskFileLink"

    /// Isolated `WKContentWorld.defaultClient` capturing click listener for Desk server-hosted HTML boards.
    /// Necessary because Desk v2 serves previews with strict CSP `sandbox allow-scripts` (no `allow-popups`),
    /// which causes WebKit to suppress `<a href="file:///..." target="_blank">` and external `target="_blank"`
    /// clicks before `decidePolicyFor` / `createWebViewWith` fires.
    /// Hard security guard: checks `event.isTrusted === true` inside `.defaultClient` so untrusted page JS
    /// cannot forge clicks or access `window.webkit.messageHandlers.deskFileLink`.
    public static let trustedLinkBridgeScript = """
    (function() {
      if (window.__deskFileLinkBridgeInstalled) { return; }
      window.__deskFileLinkBridgeInstalled = true;
      document.addEventListener('click', function(event) {
        if (!event || event.isTrusted !== true) { return; }
        if (event.defaultPrevented) { return; }
        if (typeof event.button === 'number' && event.button !== 0) { return; }
        var el = event.target;
        while (el && el.nodeType === 1) {
          if (el.tagName && el.tagName.toUpperCase() === 'A') {
            var rawHref = (
              el.getAttribute('href') ||
              (el.getAttributeNS ? el.getAttributeNS('http://www.w3.org/1999/xlink', 'href') : '') ||
              ''
            ).trim();
            if (!rawHref) { return; }
            var lower = rawHref.toLowerCase();
            var target = (el.getAttribute('target') || '').trim().toLowerCase();
            if (!target) {
              var baseEl = document.querySelector('base[target]');
              if (baseEl) { target = (baseEl.getAttribute('target') || '').trim().toLowerCase(); }
            }
            var isFile = lower.indexOf('file:') === 0;
            if (isFile) {
              event.preventDefault();
              event.stopImmediatePropagation();
              try {
                window.webkit.messageHandlers.\(trustedLinkMessageHandlerName).postMessage({
                  href: rawHref,
                  target: target
                });
              } catch (_) {}
              return;
            }
            var parsed = null;
            try {
              parsed = new URL(rawHref, el.baseURI || document.baseURI);
            } catch (_) {
              return;
            }
            var proto = (parsed.protocol || '').toLowerCase();
            if (proto !== 'http:' && proto !== 'https:') { return; }
            var loc = window.location;
            var isSameDoc = (parsed.origin === loc.origin && parsed.pathname === loc.pathname && parsed.search === loc.search);
            if (isSameDoc) {
              if (target === '_blank') {
                event.preventDefault();
                event.stopImmediatePropagation();
                if (parsed.hash) {
                  window.location.hash = parsed.hash;
                } else if (rawHref.indexOf('#') !== -1) {
                  window.scrollTo(0, 0);
                }
              }
              return;
            }
            event.preventDefault();
            event.stopImmediatePropagation();
            try {
              window.webkit.messageHandlers.\(trustedLinkMessageHandlerName).postMessage({
                href: parsed.href,
                target: target
              });
            } catch (_) {}
            return;
          }
          el = el.parentElement;
        }
      }, true);
    })();
    """

    /// Validates a raw `href` string received from the isolated `.defaultClient` `deskFileLink` message handler.
    /// Returns `.openLocalFile` for valid local `file://` links, `.openExternal` for off-origin `http(s)://` links,
    /// `.allow` strictly for same-origin URLs inside `allowedPathPrefix` (so `target="_blank"` sibling board links
    /// can load in-place in the main frame), and `.cancel` for everything else (including same-origin `/api/*`).
    public static func decideTrustedBridgeMessage(
        rawHref: String,
        allowedOrigin: URL,
        allowedPathPrefix: String
    ) -> FilePreviewNavigationDecision {
        let trimmed = rawHref.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\0") else { return .cancel }
        let candidateString: String
        if trimmed.lowercased().hasPrefix("file://") && trimmed.contains(" ") {
            candidateString = trimmed.replacingOccurrences(of: " ", with: "%20")
        } else {
            candidateString = trimmed
        }
        guard let url = URL(string: candidateString) else { return .cancel }
        return decide(
            targetURL: url,
            allowedOrigin: allowedOrigin,
            allowedPathPrefix: allowedPathPrefix,
            isMainFrame: true,
            isLinkActivated: true
        )
    }

    /// Maps a validated same-token sibling document URL (`/api/files/view/:token/<relPath>`) back to its
    /// local `file://` URL under `currentFilePath`'s directory so navigating to a sibling updates
    /// `FilePreviewHistoryStack`, header metadata, and Reload targets consistently.
    /// Returns `nil` when the URL points to the same file (e.g. an in-page `#fragment` jump) or escapes `baseDir`.
    public static func localFileURL(
        forSameTokenURL url: URL,
        allowedOrigin: URL,
        allowedPathPrefix: String,
        currentFilePath: String
    ) -> URL? {
        guard sameOrigin(url, allowedOrigin) else { return nil }
        let normalizedPrefix = allowedPathPrefix.hasSuffix("/") ? allowedPathPrefix : allowedPathPrefix + "/"
        let path = url.path
        guard path.hasPrefix(normalizedPrefix) else { return nil }
        let relative = String(path.dropFirst(normalizedPrefix.count))
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !relative.isEmpty, !relative.contains("\0") else { return nil }

        let parts = relative.split(separator: "/")
        guard !parts.isEmpty, !parts.contains(where: { $0 == "." || $0 == ".." }) else { return nil }

        let currentURL = URL(fileURLWithPath: currentFilePath).standardizedFileURL
        let baseDir = currentURL.deletingLastPathComponent().standardizedFileURL
        var targetURL = baseDir
        for segment in parts {
            targetURL.appendPathComponent(String(segment), isDirectory: false)
        }
        targetURL = targetURL.standardizedFileURL

        let basePrefix = baseDir.path.hasSuffix("/") ? baseDir.path : baseDir.path + "/"
        guard targetURL.path.hasPrefix(basePrefix) else { return nil }
        // Keep same-file `#fragment` jumps in-place inside the WebView instead of reloading.
        if targetURL.path == currentURL.path {
            return nil
        }

        if let fragment = url.fragment, !fragment.isEmpty {
            var comps = URLComponents(url: targetURL, resolvingAgainstBaseURL: false)
            comps?.fragment = fragment
            return comps?.url ?? targetURL
        }
        return targetURL
    }

    /// Builds a WebKit `WKContentRuleList` JSON blocking all subresource loads except `about:`, `data:`, `blob:`,
    /// and the exact Desk server origin + `/api/files/view/<token>` (exact path, query, or `/...` asset tree).
    /// Uses strictly WebKit-supported URLFilterParser syntax (no alternation `|`).
    public static func contentRuleListJSON(allowedOrigin: URL, allowedPathPrefix: String) -> String? {
        guard let origin = DeskURLPolicy.originHeaderValue(for: allowedOrigin) else { return nil }
        let barePrefix = allowedPathPrefix.hasSuffix("/")
            ? String(allowedPathPrefix.dropLast())
            : allowedPathPrefix
        guard !barePrefix.isEmpty else { return nil }
        let escapedOrigin = escapeRegex(origin)
        let escapedBarePrefix = escapeRegex(barePrefix)
        let rules: [[String: Any]] = [
            [
                "trigger": ["url-filter": ".*"],
                "action": ["type": "block"],
            ],
            [
                "trigger": ["url-filter": "^about:"],
                "action": ["type": "ignore-previous-rules"],
            ],
            [
                "trigger": ["url-filter": "^data:"],
                "action": ["type": "ignore-previous-rules"],
            ],
            [
                "trigger": ["url-filter": "^blob:"],
                "action": ["type": "ignore-previous-rules"],
            ],
            [
                "trigger": ["url-filter": "^\(escapedOrigin)\(escapedBarePrefix)$"],
                "action": ["type": "ignore-previous-rules"],
            ],
            [
                "trigger": ["url-filter": "^\(escapedOrigin)\(escapedBarePrefix)/"],
                "action": ["type": "ignore-previous-rules"],
            ],
            [
                "trigger": ["url-filter": "^\(escapedOrigin)\(escapedBarePrefix)#"],
                "action": ["type": "ignore-previous-rules"],
            ],
            [
                "trigger": ["url-filter": "^\(escapedOrigin)\(escapedBarePrefix)\\?"],
                "action": ["type": "ignore-previous-rules"],
            ],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: rules, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8)
        else {
            return nil
        }
        return json
    }

    private static func sameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        guard let lScheme = lhs.scheme?.lowercased(),
              let rScheme = rhs.scheme?.lowercased(),
              lScheme == rScheme,
              let lHost = lhs.host?.lowercased(),
              let rHost = rhs.host?.lowercased(),
              lHost == rHost
        else {
            return false
        }
        let lPort = lhs.port ?? (lScheme == "https" ? 443 : 80)
        let rPort = rhs.port ?? (rScheme == "https" ? 443 : 80)
        return lPort == rPort
    }

    private static func escapeRegex(_ literal: String) -> String {
        let metachars = Set("\\.^$*+?()[]{}|")
        var out = ""
        out.reserveCapacity(literal.count + 8)
        for ch in literal {
            if metachars.contains(ch) {
                out.append("\\")
            }
            out.append(ch)
        }
        return out
    }
}
