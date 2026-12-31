import AppKit
import DeskCore
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// Safe local preview URL validator shared by macOS preview panes.
enum MacFilePreviewSafety {
    /// Strictly resolves symlinks once and allows opening only non-executable, non-alias previewable document types
    /// in an external app. Never launches executables, `.app`, `.command`, `.terminal`, `.pkg`, scripts, aliases, or disk images.
    static func safeLocalPreviewFileURL(forPath path: String) -> URL? {
        let resolvedURL = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        let resolvedPath = resolvedURL.path
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolvedPath, isDirectory: &isDir), !isDir.boolValue else {
            return nil
        }
        if let values = try? resolvedURL.resourceValues(forKeys: [.isAliasFileKey, .isRegularFileKey]),
           values.isAliasFile == true || values.isRegularFile == false
        {
            return nil
        }
        guard !FileManager.default.isExecutableFile(atPath: resolvedPath) else {
            return nil
        }
        let ext = resolvedURL.pathExtension.lowercased()
        let allowedExtensions: Set<String> = [
            "html", "htm", "md", "markdown", "mdx", "txt", "json", "yaml", "yml", "csv", "log",
            "png", "jpg", "jpeg", "webp", "gif", "heic", "tiff", "bmp", "pdf"
        ]
        guard allowedExtensions.contains(ext) else {
            return nil
        }
        if let utType = UTType(filenameExtension: ext) {
            let dangerous: [UTType] = [
                .executable, .application, .applicationBundle, .shellScript,
                .script, .package, .aliasFile, .diskImage, .archive
            ]
            if dangerous.contains(where: { utType.conforms(to: $0) }) {
                return nil
            }
        }
        return resolvedURL
    }
}

/// Weak proxy breaking the `WKUserContentController` -> `WKScriptMessageHandler` retain cycle.
private final class WeakMacScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var delegate: WKScriptMessageHandler?
    init(_ delegate: WKScriptMessageHandler) { self.delegate = delegate }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        delegate?.userContentController(userContentController, didReceive: message)
    }
}

/// One server-hosted page for `MacServerFileWebView`: the token URL request, its sandbox scope, and the
/// preview session it belongs to (C1-19).
struct MacServerFileWebLoad: Equatable {
    let request: URLRequest
    let allowedOrigin: URL
    let allowedPathPrefix: String
    let currentFilePath: String
    let reloadToken: UInt64
    /// `DeskStore.filePreviewSessionID` when the page was resolved. A page is only ever shown in the web
    /// view of its own session.
    let sessionID: UUID?
}

/// Fail-closed macOS `WKWebView` for Desk server-hosted HTML review sheets (`/api/files/view/:token/*`).
/// Allows JS and relative assets strictly inside the single token directory, routes user-activated `file://`
/// clicks (including `target="_blank"` under `sandbox allow-scripts`) back through Desk v2 `/api/files/resolve`,
/// opens external user-clicked links in the system browser, and blocks all other origins, schemes, and `/api/*` routes.
///
/// C1-19: one instance lives for a whole preview session (the caller keys it with `.id(sessionID)`), so
/// Back, Forward, Reload and in-pane file links navigate the same web view in place: the per-token rule
/// list is swapped and the new token URL loaded. `load == nil` parks it on `about:blank` (page and its
/// scripts stopped) while the pane shows a non-HTML file. A new session gets a new web view with a new
/// non-persistent data store, so nothing a page stores crosses sessions.
struct MacServerFileWebView: NSViewRepresentable {
    let load: MacServerFileWebLoad?
    /// The device the page is shown as. A change keeps the web view and its page (JND-219).
    var viewport = PreviewViewport()
    let onOpenLocalFile: (URL) -> Void
    let onOpenExternal: (URL) -> Void
    let onBlockedNavigation: (String) -> Void

    private static let parkedRequestKey = "about:blank::parked"

    func makeCoordinator() -> Coordinator {
        // Mounted only once a page exists; the placeholder scope (no origin can match `about:`)
        // keeps the delegate fail-closed if that ever changes.
        Coordinator(
            allowedOrigin: load?.allowedOrigin ?? URL(string: "about:blank")!,
            allowedPathPrefix: load?.allowedPathPrefix ?? "/__desk_no_preview__/",
            currentFilePath: load?.currentFilePath ?? "",
            onOpenLocalFile: onOpenLocalFile,
            onOpenExternal: onOpenExternal,
            onBlockedNavigation: onBlockedNavigation
        )
    }

    func makeNSView(context: Context) -> MacDeviceViewportView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.suppressesIncrementalRendering = false
        config.preferences.javaScriptCanOpenWindowsAutomatically = false

        // Isolated `.defaultClient` click interceptor for user-trusted `file://` and `target="_blank"` links.
        let bridgeScript = WKUserScript(
            source: FilePreviewNavigationPolicy.trustedLinkBridgeScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true,
            in: .defaultClient
        )
        config.userContentController.addUserScript(bridgeScript)
        config.userContentController.add(
            WeakMacScriptMessageHandler(context.coordinator),
            contentWorld: .defaultClient,
            name: FilePreviewNavigationPolicy.trustedLinkMessageHandlerName
        )

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.underPageBackgroundColor = .clear
        let view = MacDeviceViewportView(webView: webView)
        context.coordinator.deviceView = view
        return view
    }

    static func dismantleNSView(_ view: MacDeviceViewportView, coordinator: Coordinator) {
        let webView = view.webView
        coordinator.isDismantled = true
        coordinator.loadGeneration &+= 1
        webView.stopLoading()
        webView.configuration.userContentController.removeScriptMessageHandler(
            forName: FilePreviewNavigationPolicy.trustedLinkMessageHandlerName,
            contentWorld: .defaultClient
        )
        webView.configuration.userContentController.removeAllUserScripts()
    }

    func updateNSView(_ view: MacDeviceViewportView, context: Context) {
        view.show(
            viewport,
            outlineColor: NSColor(context.environment.deskPalette.hairlineStrong),
            animated: !context.environment.accessibilityReduceMotion
        )
        let webView = view.webView
        let coordinator = context.coordinator
        coordinator.onOpenLocalFile = onOpenLocalFile
        coordinator.onOpenExternal = onOpenExternal
        coordinator.onBlockedNavigation = onBlockedNavigation

        guard let load else {
            // Park: stop the page (and its scripts) but keep the web view for the rest of the session.
            // The current rule list and scope stay in force; `about:blank` is allowed by both.
            guard coordinator.loadedRequestKey != Self.parkedRequestKey else { return }
            coordinator.loadedRequestKey = Self.parkedRequestKey
            coordinator.loadGeneration &+= 1
            webView.stopLoading()
            if let blank = URL(string: "about:blank") {
                webView.load(URLRequest(url: blank))
            }
            return
        }

        let request = load.request
        let allowedOrigin = load.allowedOrigin
        let allowedPathPrefix = load.allowedPathPrefix
        coordinator.allowedOrigin = allowedOrigin
        coordinator.allowedPathPrefix = allowedPathPrefix
        coordinator.currentFilePath = load.currentFilePath
        coordinator.baseRequestHeaders = request.allHTTPHeaderFields

        let requestKey = "\(request.url?.absoluteString ?? "")::\(load.reloadToken)"
        guard coordinator.loadedRequestKey != requestKey else { return }
        coordinator.loadedRequestKey = requestKey
        coordinator.loadGeneration &+= 1
        let expectedGen = coordinator.loadGeneration

        guard let ruleJSON = FilePreviewNavigationPolicy.contentRuleListJSON(
            allowedOrigin: allowedOrigin,
            allowedPathPrefix: allowedPathPrefix
        ), let ruleStore = WKContentRuleListStore.default() else {
            coordinator.onBlockedNavigation("HTML preview sandbox unavailable")
            return
        }

        let ruleId = "desk.mac.filepreview.active.v1"
        ruleStore.compileContentRuleList(forIdentifier: ruleId, encodedContentRuleList: ruleJSON) { [weak webView] ruleList, error in
            Task { @MainActor in
                guard let webView, !coordinator.isDismantled, coordinator.loadGeneration == expectedGen else { return }
                guard let ruleList else {
                    coordinator.loadedRequestKey = nil
                    coordinator.onBlockedNavigation("Sandbox compile failed: \(error?.localizedDescription ?? "unknown")")
                    return
                }
                webView.configuration.userContentController.removeAllContentRuleLists()
                webView.configuration.userContentController.add(ruleList)
                webView.load(request)
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        var allowedOrigin: URL
        var allowedPathPrefix: String
        var currentFilePath: String
        var baseRequestHeaders: [String: String]?
        var onOpenLocalFile: (URL) -> Void
        var onOpenExternal: (URL) -> Void
        var onBlockedNavigation: (String) -> Void
        var loadedRequestKey: String?
        var loadGeneration: UInt64 = 0
        var isDismantled: Bool = false
        weak var deviceView: MacDeviceViewportView?

        init(
            allowedOrigin: URL,
            allowedPathPrefix: String,
            currentFilePath: String,
            onOpenLocalFile: @escaping (URL) -> Void,
            onOpenExternal: @escaping (URL) -> Void,
            onBlockedNavigation: @escaping (String) -> Void
        ) {
            self.allowedOrigin = allowedOrigin
            self.allowedPathPrefix = allowedPathPrefix
            self.currentFilePath = currentFilePath
            self.onOpenLocalFile = onOpenLocalFile
            self.onOpenExternal = onOpenExternal
            self.onBlockedNavigation = onBlockedNavigation
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            deviceView?.updateScrollBars()
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard !isDismantled,
                  message.name == FilePreviewNavigationPolicy.trustedLinkMessageHandlerName,
                  message.frameInfo.isMainFrame,
                  let dict = message.body as? [String: Any],
                  let rawHref = dict["href"] as? String
            else {
                return
            }
            let decision = FilePreviewNavigationPolicy.decideTrustedBridgeMessage(
                rawHref: rawHref,
                allowedOrigin: allowedOrigin,
                allowedPathPrefix: allowedPathPrefix
            )
            switch decision {
            case .openLocalFile(let targetPath, let fragment, let url):
                let sameFile = URL(fileURLWithPath: targetPath).standardizedFileURL.path
                    == URL(fileURLWithPath: currentFilePath).standardizedFileURL.path
                if sameFile, let currentWebURL = message.webView?.url {
                    if let fragment, !fragment.isEmpty {
                        var comps = URLComponents(url: currentWebURL, resolvingAgainstBaseURL: false)
                        comps?.fragment = fragment
                        if let fragURL = comps?.url {
                            var req = URLRequest(url: fragURL)
                            req.httpShouldHandleCookies = false
                            req.allHTTPHeaderFields = baseRequestHeaders
                            message.webView?.load(req)
                        }
                    } else {
                        message.webView?.evaluateJavaScript("window.scrollTo(0, 0)", in: nil, in: .defaultClient, completionHandler: nil)
                    }
                } else {
                    onOpenLocalFile(url)
                }
            case .openExternal(let url):
                onOpenExternal(url)
            case .allow:
                if let url = URL(string: rawHref.trimmingCharacters(in: .whitespacesAndNewlines)) {
                    if let siblingFileURL = FilePreviewNavigationPolicy.localFileURL(
                        forSameTokenURL: url,
                        allowedOrigin: allowedOrigin,
                        allowedPathPrefix: allowedPathPrefix,
                        currentFilePath: currentFilePath
                    ) {
                        onOpenLocalFile(siblingFileURL)
                    } else {
                        var req = URLRequest(url: url)
                        req.httpShouldHandleCookies = false
                        req.allHTTPHeaderFields = baseRequestHeaders
                        message.webView?.load(req)
                    }
                }
            case .cancel:
                onBlockedNavigation(rawHref)
            }
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            guard navigationAction.sourceFrame.isMainFrame else {
                if let str = navigationAction.request.url?.absoluteString {
                    onBlockedNavigation(str)
                }
                return nil
            }
            let decision = FilePreviewNavigationPolicy.decide(
                targetURL: navigationAction.request.url,
                allowedOrigin: allowedOrigin,
                allowedPathPrefix: allowedPathPrefix,
                isMainFrame: true,
                isLinkActivated: navigationAction.navigationType == .linkActivated
            )
            switch decision {
            case .openExternal(let url):
                onOpenExternal(url)
            case .openLocalFile, .allow, .cancel:
                // `file://` opens flow strictly through the `.defaultClient` trusted click bridge
                // (`event.isTrusted === true`) so untrusted/programmatic clicks cannot probe `/api/files/resolve`.
                if let str = navigationAction.request.url?.absoluteString {
                    onBlockedNavigation(str)
                }
            }
            return nil
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
        ) {
            let isMain = navigationAction.targetFrame?.isMainFrame ?? true
            let isLink = navigationAction.navigationType == .linkActivated
            let decision = FilePreviewNavigationPolicy.decide(
                targetURL: navigationAction.request.url,
                allowedOrigin: allowedOrigin,
                allowedPathPrefix: allowedPathPrefix,
                isMainFrame: isMain,
                isLinkActivated: isLink
            )
            switch decision {
            case .allow:
                decisionHandler(.allow)
            case .openExternal(let url):
                onOpenExternal(url)
                decisionHandler(.cancel)
            case .openLocalFile, .cancel:
                // Cancel native `file://` navigations here; user-trusted clicks are handled exclusively
                // by `userContentController(_:didReceive:)` in `WKContentWorld.defaultClient`.
                if let str = navigationAction.request.url?.absoluteString {
                    onBlockedNavigation(str)
                }
                decisionHandler(.cancel)
            }
        }
    }
}

struct MacPDFKitView: NSViewRepresentable {
    let document: PDFDocument

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displaysPageBreaks = true
        view.document = document
        return view
    }

    func updateNSView(_ pdfView: PDFView, context: Context) {
        if pdfView.document !== document {
            pdfView.document = document
        }
    }
}

struct MacZoomableImageDataView: View {
    let data: Data?
    let onPointAt: (PointAtTool) -> Void
    @Environment(\.deskPalette) private var palette
    @State private var decodedImage: NSImage?
    @State private var scale: CGFloat = 1.0
    @State private var pointAt = PointAtTool()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Spacer()
                Button {
                    scale = max(0.25, scale - 0.25)
                } label: {
                    Image(systemName: "minus.magnifyingglass")
                }
                .buttonStyle(.plain)

                Text("\(Int((scale * 100).rounded()))%")
                    .font(.system(size: 11, design: .monospaced).monospacedDigit())
                    .foregroundStyle(palette.inkSecondary)
                    .frame(width: 44)

                Button {
                    scale = min(5.0, scale + 0.25)
                } label: {
                    Image(systemName: "plus.magnifyingglass")
                }
                .buttonStyle(.plain)

                Button("Fit") {
                    scale = 1.0
                }
                .font(.system(size: 11, weight: .medium))
                .buttonStyle(.plain)
                .foregroundStyle(palette.accent)
            }
            .foregroundStyle(palette.inkSecondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(palette.surface.opacity(0.6))

            GeometryReader { geo in
                ScrollView([.horizontal, .vertical]) {
                    if let nsImage = decodedImage {
                        Image(nsImage: nsImage)
                            .pointable(with: pointAt)
                            .frame(
                                width: max(200, (geo.size.width - 40) * scale),
                                height: max(200, (geo.size.height - 40) * scale)
                            )
                            .frame(minWidth: geo.size.width, minHeight: geo.size.height)
                    } else {
                        ContentUnavailableView("Image Unavailable", systemImage: "photo")
                            .frame(width: geo.size.width, height: geo.size.height)
                    }
                }
            }

            if decodedImage != nil {
                PointAtBar(tool: pointAt) { onPointAt(pointAt) }
            }
        }
        .task(id: data) {
            pointAt.stop()
            decodedImage = data.flatMap(NSImage.init(data:))
        }
    }
}
