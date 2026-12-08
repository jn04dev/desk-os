import DeskCore
import SwiftUI
import WebKit

/// Strictly sandboxed `WKWebView` for rendering local HTML artifacts (e.g. architecture diagrams, HTML reports).
/// - Uses ephemeral `WKWebsiteDataStore.nonPersistent()` (zero cookies/cache/localStorage persistence).
/// - Compiles and attaches a WebKit-valid `WKContentRuleList` blocking every non-`about:` / non-`data:` load; fails closed if compilation fails.
/// - Prepends strict CSP blocking external network fetches (`connect-src 'none'`, `frame-src 'none'`).
/// - Blocks all external/file/scheme/popup navigations fail-closed via `WKNavigationDelegate` + `WKUIDelegate`.
struct SandboxedArtifactWebView: UIViewRepresentable {
    let rawHTML: String
    let onBlockedNavigation: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onBlockedNavigation: onBlockedNavigation)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.allowsInlineMediaPlayback = false
        config.suppressesIncrementalRendering = false
        config.preferences.javaScriptCanOpenWindowsAutomatically = false

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .clear
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        let coordinator = context.coordinator
        guard coordinator.loadedHTML != rawHTML else { return }
        coordinator.loadedHTML = rawHTML
        coordinator.initialLoadCommitted = false
        coordinator.loadGeneration &+= 1
        let expectedGeneration = coordinator.loadGeneration

        let safeHTML = ArtifactNavigationPolicy.sandboxedHTML(rawHTML)
        if coordinator.ruleListInstalled {
            webView.loadHTMLString(safeHTML, baseURL: nil)
            return
        }

        // Compile WebKit's native content blocker before loading HTML; fail closed if rule compilation fails.
        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "desk.artifact.blockExternal.v2",
            encodedContentRuleList: ArtifactNavigationPolicy.blockExternalLoadsRuleListJSON
        ) { [weak webView] ruleList, error in
            Task { @MainActor in
                guard let webView, coordinator.loadGeneration == expectedGeneration else { return }
                guard let ruleList else {
                    coordinator.onBlockedNavigation(
                        "HTML sandbox failed closed: \(error?.localizedDescription ?? "content blocker unavailable")"
                    )
                    return
                }
                if !coordinator.ruleListInstalled {
                    webView.configuration.userContentController.add(ruleList)
                    coordinator.ruleListInstalled = true
                }
                guard let latestRaw = coordinator.loadedHTML else { return }
                webView.loadHTMLString(ArtifactNavigationPolicy.sandboxedHTML(latestRaw), baseURL: nil)
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var loadedHTML: String?
        var initialLoadCommitted = false
        var ruleListInstalled = false
        var loadGeneration: UInt64 = 0
        let onBlockedNavigation: (String) -> Void

        init(onBlockedNavigation: @escaping (String) -> Void) {
            self.onBlockedNavigation = onBlockedNavigation
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            initialLoadCommitted = true
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if let str = navigationAction.request.url?.absoluteString {
                onBlockedNavigation(str)
            }
            return nil
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
        ) {
            let url = navigationAction.request.url
            let isMain = navigationAction.targetFrame?.isMainFrame ?? true
            let isInitial = !initialLoadCommitted

            if isMain && initialLoadCommitted {
                let lower = url?.absoluteString.lowercased() ?? ""
                if lower.hasPrefix("about:blank#") {
                    decisionHandler(.allow)
                    return
                }
                if let str = url?.absoluteString {
                    onBlockedNavigation(str)
                }
                decisionHandler(.cancel)
                return
            }

            let decision = ArtifactNavigationPolicy.decide(targetURL: url, isMainFrame: isMain, isInitialLoad: isInitial)
            if decision == .allow {
                decisionHandler(.allow)
            } else {
                if let str = url?.absoluteString {
                    onBlockedNavigation(str)
                }
                decisionHandler(.cancel)
            }
        }
    }
}
