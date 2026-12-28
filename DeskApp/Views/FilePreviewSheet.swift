import DeskCore
import PDFKit
import SwiftUI
import UIKit
import WebKit

/// In-app iOS viewer sheet for clickable `file://` links (HTML with relative assets, Markdown, Images, PDF, Text).
struct FilePreviewSheet: View {
    @Bindable var store: DeskStore
    let request: FilePreviewSheetRequest

    @Environment(\.dismiss) private var dismiss
    @Environment(\.deskPalette) private var palette
    @Environment(\.openURL) private var systemOpenURL

    @State private var isLoading = true
    @State private var response: FilePreviewResponse?
    /// The server page the session web view shows; nil parks it (C1-19). Left untouched while the next
    /// file loads, so the current page stays up under the spinner instead of being torn down.
    @State private var webLoad: IOSServerFileWebLoad?
    /// The preview session whose web view is mounted. Set by its first HTML page; the web view then
    /// stays mounted (parked between HTML pages) until the session ends.
    @State private var mountedWebSessionID: UUID?
    @State private var fetchedData: Data?
    /// Parsed once per download, off the main actor (C1-17), and reused on every re-render so the
    /// `PDFView` keeps its document, scroll position and zoom.
    @State private var pdfDocument: PDFDocument?
    @State private var textContent: String?
    @State private var isSealed = false
    @State private var errorMessage: String?
    @State private var blockedNavigationNote: String?
    @State private var loadGeneration: UInt64 = 0
    @State private var reloadToken: UInt64 = 0

    private var effectivePath: String {
        if let p = response?.path?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty {
            return p
        }
        return request.path
    }

    private var effectiveTitle: String {
        if let t = response?.title?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
            return t
        }
        return request.displayTitle
    }

    private var effectiveKind: FilePreviewKind {
        response?.kind ?? FileLinkParser.inferredKind(forPath: effectivePath)
    }

    /// The session the sheet shows. While the cover animates away after Done, the store has already
    /// ended the session (nil); the sheet keeps its last session for that animation. No new session can
    /// exist then, so nothing crosses sessions.
    private var displayedSessionID: UUID? {
        store.filePreviewSessionID ?? mountedWebSessionID
    }

    /// The page for the displayed session only: a page resolved in an earlier session is never handed
    /// to a new session's web view.
    private var sessionWebLoad: IOSServerFileWebLoad? {
        guard let webLoad, webLoad.sessionID == displayedSessionID else { return nil }
        return webLoad
    }

    private var showsWebPage: Bool {
        sessionWebLoad != nil && !isSealed && errorMessage == nil
    }

    var body: some View {
        let _ = DeskBodyRunCounter.tick("FilePreviewSheet")
        NavigationStack {
            VStack(spacing: 0) {
                if let blockedNavigationNote {
                    HStack(spacing: 6) {
                        Image(systemName: "shield.lefthalf.filled")
                            .foregroundStyle(palette.accent)
                        Text(blockedNavigationNote)
                            .font(.system(size: 11))
                            .foregroundStyle(palette.inkSecondary)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(palette.surfaceElevated)
                }

                contentBody
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(palette.canvas)
            .navigationTitle(effectiveTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button {
                        DeskHaptics.light()
                        store.goBackInFilePreview()
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                    .disabled(!store.canGoBackInFilePreview)
                    .accessibilityLabel("Back")

                    Button {
                        DeskHaptics.light()
                        store.goForwardInFilePreview()
                    } label: {
                        Image(systemName: "chevron.right")
                    }
                    .disabled(!store.canGoForwardInFilePreview)
                    .accessibilityLabel("Forward")

                    Menu {
                        Button {
                            DeskHaptics.light()
                            reloadToken &+= 1
                        } label: {
                            Label("Reload", systemImage: "arrow.clockwise")
                        }

                        Button {
                            UIPasteboard.general.string = effectivePath
                            DeskHaptics.light()
                            store.showToast("Copied path")
                        } label: {
                            Label("Copy Path", systemImage: "doc.on.doc")
                        }

                        if let copyable = textContent ?? response?.content, !copyable.isEmpty {
                            Button {
                                UIPasteboard.general.string = copyable
                                DeskHaptics.light()
                                store.showToast("Copied content")
                            } label: {
                                Label("Copy Content", systemImage: "text.alignleft")
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        store.closeFilePreview()
                        dismiss()
                    }
                }
            }
            .task(id: "\(request.id.uuidString):\(reloadToken)") {
                await loadPreview()
            }
            .environment(\.openURL, OpenURLAction { url in
                let action = store.openFileLink(url)
                switch action {
                case .openFilePreview:
                    return .handled
                case .openExternalInBrowser(let extURL):
                    systemOpenURL(extURL)
                    return .handled
                case .unsupported:
                    return .discarded
                }
            })
        }
    }

    /// The session web view sits under the other content so Back, Forward, Reload and in-sheet links
    /// navigate it in place (C1-19); it is hidden and parked while another kind of file shows.
    private var contentBody: some View {
        ZStack {
            if let sessionID = mountedWebSessionID, sessionID == displayedSessionID {
                IOSServerFileWebView(
                    load: sessionWebLoad,
                    onOpenLocalFile: { fileURL in
                        DeskHaptics.light()
                        _ = store.openFileLink(fileURL)
                    },
                    onOpenExternal: { extURL in
                        systemOpenURL(extURL)
                    },
                    onBlockedNavigation: { blocked in
                        blockedNavigationNote = "Blocked navigation: \(blocked)"
                    }
                )
                .id(sessionID)
                .opacity(showsWebPage ? 1 : 0)
                .allowsHitTesting(showsWebPage)
                .accessibilityHidden(!showsWebPage)
            }

            if !showsWebPage {
                nonWebContent
            } else if isLoading {
                ProgressView("Loading \(request.displayTitle)...")
                    .padding(.horizontal, 18)
                    .padding(.vertical, 14)
                    .background(palette.surfaceElevated.opacity(0.94), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
    }

    @ViewBuilder
    private var nonWebContent: some View {
        if isLoading {
            ProgressView("Loading \(request.displayTitle)...")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if isSealed {
            VStack(spacing: 12) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 32))
                    .foregroundStyle(palette.inkTertiary)
                Text("Sealed on local Mac")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                Text(errorMessage ?? "This file stays sealed on your local Mac and cannot be previewed remotely.")
                    .font(.system(size: 13.5))
                    .foregroundStyle(palette.inkSecondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let errorMessage {
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 30))
                    .foregroundStyle(palette.waiting)
                Text(errorMessage)
                    .font(.system(size: 13.5))
                    .foregroundStyle(palette.inkSecondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                Button("Retry") {
                    reloadToken &+= 1
                }
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.black)
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .background(palette.accent, in: Capsule())
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            switch effectiveKind {
            case .html:
                // A token page shows in the session web view above; this is the inline fallback.
                if let rawHTML = textContent ?? response?.content {
                    SandboxedArtifactWebView(
                        rawHTML: rawHTML,
                        onBlockedNavigation: { blocked in
                            blockedNavigationNote = "Blocked external navigation: \(blocked)"
                        }
                    )
                } else {
                    ContentUnavailableView("HTML Preview Unavailable", systemImage: "globe")
                }

            case .markdown:
                ScrollView {
                    RichMarkdownView(text: textContent ?? response?.content ?? "")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                }

            case .image:
                IOSZoomableImageDataView(data: fetchedData) { tool in
                    // The message field is under this sheet.
                    if store.addToMessage(tool, path: effectivePath, imageData: fetchedData) { dismiss() }
                }

            case .pdf:
                if let pdfDocument {
                    IOSPDFKitView(document: pdfDocument)
                } else {
                    ContentUnavailableView("PDF Unavailable", systemImage: "doc.richtext")
                }

            case .text:
                ScrollView([.vertical, .horizontal]) {
                    Text(textContent ?? response?.content ?? "")
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundStyle(palette.inkPrimary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                }
            }
        }
    }

    private func loadPreview() async {
        loadGeneration &+= 1
        let gen = loadGeneration
        isLoading = true
        isSealed = false
        errorMessage = nil
        blockedNavigationNote = nil
        response = nil
        fetchedData = nil
        pdfDocument = nil
        textContent = nil
        // `webLoad` is left as is: the current page stays up (under the spinner) until the next file
        // resolves, then `finishLoading` either navigates the same web view or parks it.
        let sessionID = store.filePreviewSessionID

        do {
            let res = try await store.resolveFilePreview(path: request.path)
            guard gen == loadGeneration else { return }
            response = res

            if res.locked == true {
                isSealed = true
                errorMessage = res.error ?? "This file stays sealed on your local Mac."
                finishLoading(webLoad: nil)
                return
            }

            guard res.ok else {
                errorMessage = res.error ?? "Could not resolve file preview."
                finishLoading(webLoad: nil)
                return
            }

            let maxInAppBytes = 32 * 1024 * 1024
            let kind = res.kind ?? FileLinkParser.inferredKind(forPath: res.path ?? request.path)
            if (kind == .image || kind == .pdf || ((kind == .markdown || kind == .text) && res.content == nil)),
               let sizeBytes = res.sizeBytes, sizeBytes > maxInAppBytes
            {
                errorMessage = "File is too large for in-app preview (exceeds 32 MB limit)."
                finishLoading(webLoad: nil)
                return
            }
            let baseURL = await store.currentServerBaseURL()
            guard gen == loadGeneration else { return }

            var nextWebLoad: IOSServerFileWebLoad?
            switch kind {
            case .html:
                if let viewUrl = res.viewUrl, !viewUrl.isEmpty {
                    let req = try await store.makeFileViewURLRequest(viewUrl: viewUrl, fragment: request.fragment)
                    guard gen == loadGeneration else { return }
                    if let fullURL = req.url, let prefix = FilePreviewNavigationPolicy.tokenPathPrefix(for: fullURL) {
                        nextWebLoad = IOSServerFileWebLoad(
                            request: req,
                            allowedOrigin: baseURL,
                            allowedPathPrefix: prefix,
                            currentFilePath: effectivePath,
                            reloadToken: reloadToken,
                            sessionID: sessionID
                        )
                    } else {
                        textContent = res.content
                    }
                } else {
                    textContent = res.content
                }

            case .markdown, .text:
                if let inline = res.content {
                    textContent = inline
                } else if let viewUrl = res.viewUrl, !viewUrl.isEmpty {
                    let (data, _) = try await store.fetchFileViewData(viewUrl: viewUrl)
                    guard gen == loadGeneration else { return }
                    textContent = String(decoding: data, as: UTF8.self)
                } else {
                    textContent = ""
                }

            case .image:
                if let viewUrl = res.viewUrl, !viewUrl.isEmpty {
                    let (data, _) = try await store.fetchFileViewData(viewUrl: viewUrl)
                    guard gen == loadGeneration else { return }
                    fetchedData = data
                } else {
                    errorMessage = "Preview URL missing for \(kind.rawValue) file."
                }

            case .pdf:
                if let viewUrl = res.viewUrl, !viewUrl.isEmpty {
                    let (data, _) = try await store.fetchFileViewData(viewUrl: viewUrl)
                    guard gen == loadGeneration else { return }
                    let parsed = await IOSParsedPDF.parse(data)
                    guard gen == loadGeneration else { return }
                    pdfDocument = parsed?.document
                } else {
                    errorMessage = "Preview URL missing for \(kind.rawValue) file."
                }
            }
            finishLoading(webLoad: nextWebLoad)
        } catch {
            guard gen == loadGeneration else { return }
            if case DeskAPIError.forbidden(let msg) = error {
                isSealed = true
                errorMessage = msg
            } else {
                errorMessage = error.localizedDescription
            }
            finishLoading(webLoad: nil)
        }
    }

    /// Ends a load: hands the session web view its next page (navigated in place) or parks it.
    private func finishLoading(webLoad next: IOSServerFileWebLoad?) {
        if let next, let sessionID = next.sessionID, sessionID == store.filePreviewSessionID {
            webLoad = next
            mountedWebSessionID = sessionID
        } else {
            webLoad = nil
        }
        isLoading = false
    }
}

/// Hands a `PDFDocument` parsed off the main actor to it exactly once (C1-17). `PDFDocument` is not
/// `Sendable`; after the hand-over only the main actor touches it.
private final class IOSParsedPDF: @unchecked Sendable {
    let document: PDFDocument

    private init(document: PDFDocument) {
        self.document = document
    }

    /// Parses up to the 32 MB preview cap on a background thread.
    nonisolated static func parse(_ data: Data) async -> IOSParsedPDF? {
        await Task.detached(priority: .userInitiated) {
            PDFDocument(data: data).map(IOSParsedPDF.init(document:))
        }.value
    }
}

/// Weak proxy breaking the `WKUserContentController` -> `WKScriptMessageHandler` retain cycle.
private final class WeakIOSScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var delegate: WKScriptMessageHandler?
    init(_ delegate: WKScriptMessageHandler) { self.delegate = delegate }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        delegate?.userContentController(userContentController, didReceive: message)
    }
}

/// One server-hosted page for `IOSServerFileWebView`: the token URL request, its sandbox scope, and the
/// preview session it belongs to (C1-19).
struct IOSServerFileWebLoad: Equatable {
    let request: URLRequest
    let allowedOrigin: URL
    let allowedPathPrefix: String
    let currentFilePath: String
    let reloadToken: UInt64
    /// `DeskStore.filePreviewSessionID` when the page was resolved. A page is only ever shown in the web
    /// view of its own session.
    let sessionID: UUID?
}

/// Fail-closed iOS `WKWebView` for Desk server-hosted HTML review sheets (`/api/files/view/:token/*`).
/// Routes user-activated `file://` clicks (including `target="_blank"` under `sandbox allow-scripts`)
/// through Desk v2 `POST /api/files/resolve`, opens external web links in Safari, and enforces mobile viewport ergonomics.
///
/// C1-19: one instance lives for a whole preview session (the caller keys it with `.id(sessionID)`), so
/// Back, Forward, Reload and in-sheet file links navigate the same web view in place: the per-token rule
/// list is swapped and the new token URL loaded. `load == nil` parks it on `about:blank` (page and its
/// scripts stopped) while the sheet shows a non-HTML file. A new session gets a new web view with a new
/// non-persistent data store, so nothing a page stores crosses sessions.
struct IOSServerFileWebView: UIViewRepresentable {
    let load: IOSServerFileWebLoad?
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

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.allowsInlineMediaPlayback = false
        config.suppressesIncrementalRendering = false
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.defaultWebpagePreferences.preferredContentMode = .mobile

        let bridgeScript = WKUserScript(
            source: FilePreviewNavigationPolicy.trustedLinkBridgeScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true,
            in: .defaultClient
        )
        config.userContentController.addUserScript(bridgeScript)
        config.userContentController.add(
            WeakIOSScriptMessageHandler(context.coordinator),
            contentWorld: .defaultClient,
            name: FilePreviewNavigationPolicy.trustedLinkMessageHandlerName
        )

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.bounces = true
        webView.scrollView.alwaysBounceHorizontal = false
        webView.scrollView.contentInsetAdjustmentBehavior = .automatic
        return webView
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.isDismantled = true
        coordinator.loadGeneration &+= 1
        webView.stopLoading()
        webView.configuration.userContentController.removeScriptMessageHandler(
            forName: FilePreviewNavigationPolicy.trustedLinkMessageHandlerName,
            contentWorld: .defaultClient
        )
        webView.configuration.userContentController.removeAllUserScripts()
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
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
        ) else {
            coordinator.onBlockedNavigation("HTML preview sandbox unavailable")
            return
        }

        let ruleId = "desk.ios.filepreview.active.v1"
        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: ruleId,
            encodedContentRuleList: ruleJSON
        ) { [weak webView] ruleList, error in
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

private struct IOSPDFKitView: UIViewRepresentable {
    let document: PDFDocument

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.document = document
        return view
    }

    func updateUIView(_ pdfView: PDFView, context: Context) {
        if pdfView.document !== document {
            pdfView.document = document
        }
    }
}

private struct IOSZoomableImageDataView: View {
    let data: Data?
    let onPointAt: (PointAtTool) -> Void
    @State private var pointAt = PointAtTool()
    @State private var decodedImage: UIImage?
    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0

    var body: some View {
        GeometryReader { geo in
            ScrollView([.horizontal, .vertical], showsIndicators: false) {
                if let image = decodedImage {
                    Image(uiImage: image)
                        .pointable(with: pointAt)
                        .frame(width: geo.size.width * scale)
                        .frame(minWidth: geo.size.width, minHeight: geo.size.height)
                        .gesture(
                            MagnificationGesture()
                                .onChanged { value in
                                    scale = min(5.0, max(1.0, lastScale * value))
                                }
                                .onEnded { _ in
                                    lastScale = scale
                                }
                        )
                        .onTapGesture(count: 2) {
                            withAnimation(.easeOut(duration: 0.2)) {
                                scale = scale > 1.2 ? 1.0 : 2.5
                                lastScale = scale
                            }
                        }
                } else {
                    ContentUnavailableView("Image Unavailable", systemImage: "photo")
                        .frame(width: geo.size.width, height: geo.size.height)
                }
            }
            .scrollDisabled(pointAt.isOn)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if decodedImage != nil {
                PointAtBar(tool: pointAt) { onPointAt(pointAt) }
            }
        }
        .task(id: data) {
            pointAt.stop()
            decodedImage = data.flatMap(UIImage.init(data:))
        }
    }
}
