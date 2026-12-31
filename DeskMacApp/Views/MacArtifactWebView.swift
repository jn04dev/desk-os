import AppKit
import DeskCore
import SwiftUI
import WebKit

/// Fail-closed macOS `WKWebView` for rendering untrusted local HTML artifacts (e.g. System Map, design renders).
/// - Uses ephemeral `WKWebsiteDataStore.nonPersistent()` (zero cookies/cache/localStorage persistence).
/// - Compiles and installs `ArtifactNavigationPolicy.blockExternalLoadsRuleListJSON` BEFORE loading HTML;
///   fails closed if compilation fails (and resets `loadedHTML` so an in-place retry works).
/// - Prepends strict CSP (`ArtifactNavigationPolicy.sandboxedHTML`) blocking all external network fetches.
/// - Blocks all external, `file://`, custom-scheme, and popup navigations via `WKNavigationDelegate` + `WKUIDelegate`.
struct MacSandboxedArtifactWebView: NSViewRepresentable {
    let rawHTML: String
    /// The device the page is shown as; the default is the size of the pane (JND-219).
    var viewport = PreviewViewport()
    let onBlockedNavigation: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onBlockedNavigation: onBlockedNavigation)
    }

    func makeNSView(context: Context) -> MacDeviceViewportView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.suppressesIncrementalRendering = false
        config.preferences.javaScriptCanOpenWindowsAutomatically = false

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.underPageBackgroundColor = .clear
        let view = MacDeviceViewportView(webView: webView)
        context.coordinator.deviceView = view
        return view
    }

    func updateNSView(_ view: MacDeviceViewportView, context: Context) {
        view.show(
            viewport,
            outlineColor: NSColor(context.environment.deskPalette.hairlineStrong),
            animated: !context.environment.accessibilityReduceMotion
        )
        let webView = view.webView
        let coordinator = context.coordinator
        coordinator.onBlockedNavigation = onBlockedNavigation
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

        guard let ruleStore = WKContentRuleListStore.default() else {
            coordinator.loadedHTML = nil
            coordinator.onBlockedNavigation("HTML sandbox failed closed: content blocker store unavailable")
            return
        }

        ruleStore.compileContentRuleList(
            forIdentifier: "desk.mac.artifact.blockExternal.v2",
            encodedContentRuleList: ArtifactNavigationPolicy.blockExternalLoadsRuleListJSON
        ) { [weak webView] ruleList, error in
            Task { @MainActor in
                guard let webView, coordinator.loadGeneration == expectedGeneration else { return }
                guard let ruleList else {
                    coordinator.loadedHTML = nil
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
        var onBlockedNavigation: (String) -> Void
        weak var deviceView: MacDeviceViewportView?

        init(onBlockedNavigation: @escaping (String) -> Void) {
            self.onBlockedNavigation = onBlockedNavigation
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            initialLoadCommitted = true
            deviceView?.updateScrollBars()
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
