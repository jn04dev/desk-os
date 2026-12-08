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
    @State private var webRequest: URLRequest?
    @State private var allowedOrigin: URL?
    @State private var allowedPathPrefix: String?
    @State private var fetchedData: Data?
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

    var body: some View {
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

    @ViewBuilder
    private var contentBody: some View {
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
                if let webRequest, let allowedOrigin, let allowedPathPrefix {
                    IOSServerFileWebView(
                        request: webRequest,
                        allowedOrigin: allowedOrigin,
                        allowedPathPrefix: allowedPathPrefix,
                        currentFilePath: effectivePath,
                        reloadToken: reloadToken,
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
                } else if let rawHTML = textContent ?? response?.content {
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
                IOSZoomableImageDataView(data: fetchedData)

            case .pdf:
                if let fetchedData, let document = PDFDocument(data: fetchedData) {
                    IOSPDFKitView(document: document)
                } else if let webRequest, let allowedOrigin, let allowedPathPrefix {
                    IOSServerFileWebView(
                        request: webRequest,
                        allowedOrigin: allowedOrigin,
                        allowedPathPrefix: allowedPathPrefix,
                        currentFilePath: effectivePath,
                        reloadToken: reloadToken,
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
        webRequest = nil
        fetchedData = nil
        textContent = nil

        do {
            let res = try await store.resolveFilePreview(path: request.path)
            guard gen == loadGeneration else { return }
            response = res

            if res.locked == true {
                isSealed = true
                errorMessage = res.error ?? "This file stays sealed on your local Mac."
                isLoading = false
                return
            }

            guard res.ok else {
                errorMessage = res.error ?? "Could not resolve file preview."
                isLoading = false
                return
            }

            let maxInAppBytes = 32 * 1024 * 1024
            let kind = res.kind ?? FileLinkParser.inferredKind(forPath: res.path ?? request.path)
            if (kind == .image || kind == .pdf || ((kind == .markdown || kind == .text) && res.content == nil)),
               let sizeBytes = res.sizeBytes, sizeBytes > maxInAppBytes
            {
                errorMessage = "File is too large for in-app preview (exceeds 32 MB limit)."
                isLoading = false
                return
            }
            let baseURL = await store.currentServerBaseURL()
            guard gen == loadGeneration else { return }

            switch kind {
            case .html:
                if let viewUrl = res.viewUrl, !viewUrl.isEmpty {
                    let req = try await store.makeFileViewURLRequest(viewUrl: viewUrl, fragment: request.fragment)
                    guard gen == loadGeneration else { return }
                    if let fullURL = req.url, let prefix = FilePreviewNavigationPolicy.tokenPathPrefix(for: fullURL) {
                        webRequest = req
                        allowedOrigin = baseURL
                        allowedPathPrefix = prefix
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

            case .image, .pdf:
                if let viewUrl = res.viewUrl, !viewUrl.isEmpty {
                    let (data, _) = try await store.fetchFileViewData(viewUrl: viewUrl)
                    guard gen == loadGeneration else { return }
                    fetchedData = data
                } else {
                    errorMessage = "Preview URL missing for \(kind.rawValue) file."
                }
            }
            isLoading = false
        } catch {
            guard gen == loadGeneration else { return }
            if case DeskAPIError.forbidden(let msg) = error {
                isSealed = true
                errorMessage = msg
            } else {
                errorMessage = error.localizedDescription
            }
            isLoading = false
        }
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

/// Fail-closed iOS `WKWebView` for Desk server-hosted HTML review sheets (`/api/files/view/:token/*`).
/// Routes user-activated `file://` clicks (including `target="_blank"` under `sandbox allow-scripts`)
/// through Desk v2 `POST /api/files/resolve`, opens external web links in Safari, and enforces mobile viewport ergonomics.
struct IOSServerFileWebView: UIViewRepresentable {
    let request: URLRequest
    let allowedOrigin: URL
    let allowedPathPrefix: String
    let currentFilePath: String
    var reloadToken: UInt64 = 0
    let onOpenLocalFile: (URL) -> Void
    let onOpenExternal: (URL) -> Void
    let onBlockedNavigation: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            allowedOrigin: allowedOrigin,
            allowedPathPrefix: allowedPathPrefix,
            currentFilePath: currentFilePath,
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
        coordinator.allowedOrigin = allowedOrigin
        coordinator.allowedPathPrefix = allowedPathPrefix
        coordinator.currentFilePath = currentFilePath
        coordinator.baseRequestHeaders = request.allHTTPHeaderFields
        coordinator.onOpenLocalFile = onOpenLocalFile
        coordinator.onOpenExternal = onOpenExternal
        coordinator.onBlockedNavigation = onBlockedNavigation

        let requestKey = "\(request.url?.absoluteString ?? "")::\(reloadToken)"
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
    @State private var decodedImage: UIImage?
    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0

    var body: some View {
        GeometryReader { geo in
            ScrollView([.horizontal, .vertical], showsIndicators: false) {
                if let image = decodedImage {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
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
        }
        .task(id: data) {
            decodedImage = data.flatMap(UIImage.init(data:))
        }
    }
}
