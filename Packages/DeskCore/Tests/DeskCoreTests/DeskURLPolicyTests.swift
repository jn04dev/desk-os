import Foundation
import Testing
#if canImport(WebKit)
@preconcurrency import WebKit
#endif
@testable import DeskCore

@Suite("DeskURLPolicy")
struct DeskURLPolicyTests {
    @Test("Validates HTTPS for Tailscale hosts and rejects plain HTTP")
    func validatesHTTPSForTailscaleHostsAndRejectsPlainHTTP() throws {
        let valid = try DeskURLPolicy.validateBaseURL("https://desk.example.ts.net/anything#frag")
        #expect(valid.absoluteString == "https://desk.example.ts.net/")

        #expect(throws: URLPolicyError.insecureSchemeRequiredHTTPS) {
            try DeskURLPolicy.validateBaseURL("http://desk.example.ts.net/")
        }

        let wsURL = DeskURLPolicy.webSocketURL(baseURL: valid, path: "/api/voicews")
        #expect(wsURL.absoluteString == "wss://desk.example.ts.net/api/voicews")
    }

    @Test("Artifact navigation policy blocks external and dangerous schemes")
    func artifactNavigationPolicyBlocksExternalAndDangerousSchemes() {
        #expect(ArtifactNavigationPolicy.decide(targetURL: URL(string: "about:blank"), isMainFrame: true, isInitialLoad: true) == .allow)
        #expect(ArtifactNavigationPolicy.decide(targetURL: URL(string: "about:srcdoc"), isMainFrame: true, isInitialLoad: true) == .allow)
        #expect(ArtifactNavigationPolicy.decide(targetURL: URL(string: "https://example.com/exfil"), isMainFrame: true, isInitialLoad: false) == .cancel)
        #expect(ArtifactNavigationPolicy.decide(targetURL: URL(string: "http://127.0.0.1:8765/api/snapshot"), isMainFrame: false, isInitialLoad: false) == .cancel)
        #expect(ArtifactNavigationPolicy.decide(targetURL: URL(string: "file:///etc/passwd"), isMainFrame: true, isInitialLoad: false) == .cancel)
        #expect(ArtifactNavigationPolicy.decide(targetURL: URL(string: "javascript:alert(1)"), isMainFrame: true, isInitialLoad: false) == .cancel)
        #expect(ArtifactNavigationPolicy.decide(targetURL: URL(string: "data:image/png;base64,iVBOR=="), isMainFrame: false, isInitialLoad: false) == .allow)
        #expect(ArtifactNavigationPolicy.decide(targetURL: URL(string: "data:text/html,<script>x</script>"), isMainFrame: true, isInitialLoad: false) == .cancel)
    }

    @Test("Path segment encoding encodes special characters exactly once without double-encoding")
    func pathSegmentEncodingDoesNotDoubleEncode() throws {
        let base = try DeskURLPolicy.validateBaseURL("https://desk.example.ts.net/")

        let encodedPct = DeskURLPolicy.encodePathSegment("%3")
        #expect(encodedPct == "%253")
        let restPct = DeskURLPolicy.endpointURL(baseURL: base, path: "/api/terminal/\(encodedPct)")
        #expect(restPct.absoluteString == "https://desk.example.ts.net/api/terminal/%253")

        let encodedSlash = DeskURLPolicy.encodePathSegment("a/b")
        #expect(encodedSlash == "a%2Fb")
        let restSlash = DeskURLPolicy.endpointURL(baseURL: base, path: "/api/artifacts/\(encodedSlash)")
        #expect(restSlash.absoluteString == "https://desk.example.ts.net/api/artifacts/a%2Fb")

        let encodedSpace = DeskURLPolicy.encodePathSegment("x y")
        let wsSpace = DeskURLPolicy.webSocketURL(baseURL: base, path: "/api/terminal/\(encodedSpace)/ws")
        #expect(wsSpace.absoluteString == "wss://desk.example.ts.net/api/terminal/x%20y/ws")

        // Defensive check: unencoded raw path must never trap
        let rawSpace = DeskURLPolicy.endpointURL(baseURL: base, path: "/api/spaces/my space/rename")
        #expect(rawSpace.absoluteString == "https://desk.example.ts.net/api/spaces/my%20space/rename")
    }

    #if canImport(WebKit)
    @Test("WebKit WKContentRuleListStore compiles blockExternalLoadsRuleListJSON cleanly")
    @MainActor
    func webkitCompilesContentRuleListJSON() async throws {
        let store = WKContentRuleListStore.default()!
        let ruleList = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<WKContentRuleList?, Error>) in
            store.compileContentRuleList(
                forIdentifier: "desk.test.blockExternal.\(UUID().uuidString)",
                encodedContentRuleList: ArtifactNavigationPolicy.blockExternalLoadsRuleListJSON
            ) { list, error in
                if let error {
                    cont.resume(throwing: error)
                } else {
                    cont.resume(returning: list)
                }
            }
        }
        #expect(ruleList != nil)
    }
    #endif

    @Test("Sandboxed HTML prepends strict CSP even when comments contain fake head tag")
    func sandboxedHTMLInjectsStrictCSP() {
        let html = "<!doctype html><!-- <head> --><html lang=\"en\"><head lang=\"en\"><title>Map</title></head><body><h1>Hello</h1></body></html>"
        let wrapped = ArtifactNavigationPolicy.sandboxedHTML(html)
        #expect(wrapped.hasPrefix("<!doctype html><head>"))
        #expect(wrapped.contains("Content-Security-Policy"))
        #expect(wrapped.contains("connect-src 'none'"))
        #expect(wrapped.contains("<h1>Hello</h1>"))
    }

    @Test("FileLinkParser normalizes file:// URLs, strips fragments and :line suffixes, and classifies local vs external links")
    func fileLinkParserClassifiesAndNormalizesURLs() throws {
        let vaultURL = try #require(URL(string: "file:///Users/demo/Documents/Demo%20Notes/report.md#L12-L34"))
        let vaultAction = FileLinkRouter.classify(vaultURL)
        #expect(vaultAction == .openFilePreview(
            path: "/Users/demo/Documents/Demo Notes/report.md",
            fragment: "L12-L34",
            originalURL: vaultURL
        ))

        let lineSuffixPath = FileLinkParser.normalizeLocalPathString("/Users/demo/Code/desk-ios/DeskApp.swift:42:10")
        #expect(lineSuffixPath?.path == "/Users/demo/Code/desk-ios/DeskApp.swift")
        #expect(lineSuffixPath?.fragment == "L42")

        let remoteHostFile = try #require(URL(string: "file://evil.example.com/etc/passwd"))
        #expect(FileLinkParser.normalizeLocalFileURL(remoteHostFile) == nil)

        let httpsURL = try #require(URL(string: "https://example.com/docs"))
        #expect(FileLinkRouter.classify(httpsURL) == .openExternalInBrowser(httpsURL))

        let localHTTP = try #require(URL(string: "http://127.0.0.1:3000/preview"))
        #expect(FileLinkRouter.classify(localHTTP) == .openExternalInBrowser(localHTTP))

        let mailtoURL = try #require(URL(string: "mailto:user@example.com"))
        #expect(FileLinkRouter.classify(mailtoURL) == .openExternalInBrowser(mailtoURL))

        let jsURL = try #require(URL(string: "javascript:alert(1)"))
        #expect(FileLinkRouter.classify(jsURL) == .unsupported(jsURL))
    }

    @Test("FileLinkParser.prepareInlineMarkdown encodes file:// spaces and linkifies bare /Users paths without touching code spans")
    func fileLinkParserPreparesInlineMarkdown() {
        let input = "See [Vault Note](file:///Users/demo/Demo Notes/note.md) and /Users/demo/scratch/review.html and `/Users/demo/scratch/code.swift`."
        let prepared = FileLinkParser.prepareInlineMarkdown(input)
        #expect(prepared.contains("[Vault Note](file:///Users/demo/Demo%20Notes/note.md)"))
        #expect(prepared.contains("[review.html](file:///Users/demo/scratch/review.html)"))
        #expect(prepared.contains("`/Users/demo/scratch/code.swift`"))
        #expect(!prepared.contains("`[code.swift]"))
    }

    @Test("FilePreviewNavigationPolicy scopes WKWebView strictly to /api/files/view/<token> and compiles in WebKit")
    @MainActor
    func filePreviewNavigationPolicyAndWebKitRuleList() async throws {
        let base = try #require(URL(string: "https://desk.example.ts.net/"))
        let viewURL = try #require(FilePreviewNavigationPolicy.resolvedViewURL(baseURL: base, viewUrl: "/api/files/view/tok123/index.html"))
        #expect(viewURL.absoluteString == "https://desk.example.ts.net/api/files/view/tok123/index.html")
        #expect(FilePreviewNavigationPolicy.resolvedViewURL(baseURL: base, viewUrl: "/api/snapshot") == nil)
        #expect(FilePreviewNavigationPolicy.resolvedViewURL(baseURL: base, viewUrl: "/api/files/view/tok123/../secret") == nil)
        #expect(FilePreviewNavigationPolicy.resolvedViewURL(baseURL: base, viewUrl: "https://evil.com/a.html") == nil)
        // Must never trap on unencoded spaces or malformed percent-encoding from server
        let spacedURL = try #require(FilePreviewNavigationPolicy.resolvedViewURL(baseURL: base, viewUrl: "/api/files/view/tok123/Demo Notes/doc.html"))
        #expect(spacedURL.absoluteString == "https://desk.example.ts.net/api/files/view/tok123/Demo%20Notes/doc.html")
        let badPctURL = try #require(FilePreviewNavigationPolicy.resolvedViewURL(baseURL: base, viewUrl: "/api/files/view/tok123/bad%ZZ.html"))
        #expect(badPctURL.absoluteString == "https://desk.example.ts.net/api/files/view/tok123/bad%25ZZ.html")

        let prefix = try #require(FilePreviewNavigationPolicy.tokenPathPrefix(for: viewURL))
        #expect(prefix == "/api/files/view/tok123/")

        let sameAsset = try #require(URL(string: "https://desk.example.ts.net/api/files/view/tok123/img/shot.png"))
        #expect(FilePreviewNavigationPolicy.decide(targetURL: sameAsset, allowedOrigin: base, allowedPathPrefix: prefix, isMainFrame: false, isLinkActivated: false) == .allow)

        let otherApi = try #require(URL(string: "https://desk.example.ts.net/api/snapshot"))
        #expect(FilePreviewNavigationPolicy.decide(targetURL: otherApi, allowedOrigin: base, allowedPathPrefix: prefix, isMainFrame: false, isLinkActivated: false) == .cancel)

        let extLink = try #require(URL(string: "https://developer.apple.com/"))
        #expect(FilePreviewNavigationPolicy.decide(targetURL: extLink, allowedOrigin: base, allowedPathPrefix: prefix, isMainFrame: true, isLinkActivated: true) == .openExternal(extLink))
        #expect(FilePreviewNavigationPolicy.decide(targetURL: extLink, allowedOrigin: base, allowedPathPrefix: prefix, isMainFrame: true, isLinkActivated: false) == .cancel)

        let fileScheme = try #require(URL(string: "file:///Users/demo/scratch/board.html#section"))
        #expect(
            FilePreviewNavigationPolicy.decide(targetURL: fileScheme, allowedOrigin: base, allowedPathPrefix: prefix, isMainFrame: true, isLinkActivated: true)
            == .openLocalFile(path: "/Users/demo/scratch/board.html", fragment: "section", originalURL: fileScheme)
        )
        #expect(FilePreviewNavigationPolicy.decide(targetURL: fileScheme, allowedOrigin: base, allowedPathPrefix: prefix, isMainFrame: true, isLinkActivated: false) == .cancel)
        #expect(FilePreviewNavigationPolicy.decide(targetURL: fileScheme, allowedOrigin: base, allowedPathPrefix: prefix, isMainFrame: false, isLinkActivated: true) == .cancel)

        let evilFileHost = try #require(URL(string: "file://evil.example/etc/passwd"))
        #expect(FilePreviewNavigationPolicy.decide(targetURL: evilFileHost, allowedOrigin: base, allowedPathPrefix: prefix, isMainFrame: true, isLinkActivated: true) == .cancel)

        let jsURL = try #require(URL(string: "javascript:alert(1)"))
        #expect(FilePreviewNavigationPolicy.decide(targetURL: jsURL, allowedOrigin: base, allowedPathPrefix: prefix, isMainFrame: true, isLinkActivated: true) == .cancel)
        let telURL = try #require(URL(string: "tel:+15551234567"))
        #expect(FilePreviewNavigationPolicy.decide(targetURL: telURL, allowedOrigin: base, allowedPathPrefix: prefix, isMainFrame: true, isLinkActivated: true) == .cancel)
        let dataMain = try #require(URL(string: "data:text/html,<h1>x</h1>"))
        #expect(FilePreviewNavigationPolicy.decide(targetURL: dataMain, allowedOrigin: base, allowedPathPrefix: prefix, isMainFrame: true, isLinkActivated: true) == .cancel)

        // Same-origin /api/* outside token prefix is always cancelled (even on linkActivated)
        #expect(FilePreviewNavigationPolicy.decide(targetURL: otherApi, allowedOrigin: base, allowedPathPrefix: prefix, isMainFrame: true, isLinkActivated: true) == .cancel)

        // Trusted bridge validation (WKContentWorld.defaultClient)
        let spacedBridge = FilePreviewNavigationPolicy.decideTrustedBridgeMessage(
            rawHref: "file:///Users/demo/My Reports/index.html#p2",
            allowedOrigin: base,
            allowedPathPrefix: prefix
        )
        if case .openLocalFile(let bridgedPath, let bridgedFrag, _) = spacedBridge {
            #expect(bridgedPath == "/Users/demo/My Reports/index.html")
            #expect(bridgedFrag == "p2")
        } else {
            Issue.record("Expected .openLocalFile from trusted bridge, got \(spacedBridge)")
        }
        #expect(FilePreviewNavigationPolicy.decideTrustedBridgeMessage(rawHref: "https://developer.apple.com/", allowedOrigin: base, allowedPathPrefix: prefix) == .openExternal(extLink))
        #expect(FilePreviewNavigationPolicy.decideTrustedBridgeMessage(rawHref: sameAsset.absoluteString, allowedOrigin: base, allowedPathPrefix: prefix) == .allow)

        // Same-token sibling URL maps back to local file:// URL for history + Reload fidelity; same-file hash returns nil
        let siblingTokenURL = try #require(URL(string: "https://desk.example.ts.net/api/files/view/tok123/board-1/index.html#sec2"))
        let mappedSibling = FilePreviewNavigationPolicy.localFileURL(
            forSameTokenURL: siblingTokenURL,
            allowedOrigin: base,
            allowedPathPrefix: prefix,
            currentFilePath: "/Users/demo/scratch/master/index.html"
        )
        #expect(mappedSibling?.path == "/Users/demo/scratch/master/board-1/index.html")
        #expect(mappedSibling?.fragment == "sec2")
        let sameFileHashURL = try #require(URL(string: "https://desk.example.ts.net/api/files/view/tok123/index.html#top"))
        #expect(
            FilePreviewNavigationPolicy.localFileURL(
                forSameTokenURL: sameFileHashURL,
                allowedOrigin: base,
                allowedPathPrefix: prefix,
                currentFilePath: "/Users/demo/scratch/master/index.html"
            ) == nil
        )
        let traversalTokenURL = try #require(URL(string: "https://desk.example.ts.net/api/files/view/tok123/%2e%2e/secret.html"))
        #expect(
            FilePreviewNavigationPolicy.localFileURL(
                forSameTokenURL: traversalTokenURL,
                allowedOrigin: base,
                allowedPathPrefix: prefix,
                currentFilePath: "/Users/demo/scratch/master/index.html"
            ) == nil
        )
        #expect(FilePreviewNavigationPolicy.decideTrustedBridgeMessage(rawHref: "file://evil/etc/passwd", allowedOrigin: base, allowedPathPrefix: prefix) == .cancel)
        #expect(FilePreviewNavigationPolicy.decideTrustedBridgeMessage(rawHref: "javascript:alert(1)", allowedOrigin: base, allowedPathPrefix: prefix) == .cancel)
        #expect(FilePreviewNavigationPolicy.decideTrustedBridgeMessage(rawHref: "https://desk.example.ts.net/api/snapshot", allowedOrigin: base, allowedPathPrefix: prefix) == .cancel)
        #expect(FilePreviewNavigationPolicy.decideTrustedBridgeMessage(rawHref: "file:///Users/demo/bad\0path", allowedOrigin: base, allowedPathPrefix: prefix) == .cancel)

        let ruleJSON = try #require(FilePreviewNavigationPolicy.contentRuleListJSON(allowedOrigin: base, allowedPathPrefix: prefix))
        #if canImport(WebKit)
        let store = WKContentRuleListStore.default()!
        let compiledOK = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Bool, Error>) in
            store.compileContentRuleList(
                forIdentifier: "desk.test.filepreview.v1",
                encodedContentRuleList: ruleJSON
            ) { list, error in
                if let error {
                    cont.resume(throwing: error)
                } else {
                    cont.resume(returning: list != nil)
                }
            }
        }
        #expect(compiledOK)
        #endif
    }

    @Test("FilePreviewHistoryStack handles push, back, forward, branch truncation, adjacent duplicate suppression, cap, and clear")
    func filePreviewHistoryStackBehavior() {
        var stack = FilePreviewHistoryStack(maxEntries: 3)
        let r1 = FilePreviewSheetRequest(path: "/Users/demo/index.html", fragment: nil, originalURL: URL(fileURLWithPath: "/Users/demo/index.html"))
        let r1Dup = FilePreviewSheetRequest(path: "/Users/demo/index.html", fragment: nil, originalURL: URL(fileURLWithPath: "/Users/demo/index.html"))
        let r1Frag = FilePreviewSheetRequest(path: "/Users/demo/index.html", fragment: "sec2", originalURL: URL(string: "file:///Users/demo/index.html#sec2")!)
        let r2 = FilePreviewSheetRequest(path: "/Users/demo/board-a.html", fragment: nil, originalURL: URL(fileURLWithPath: "/Users/demo/board-a.html"))
        let r3 = FilePreviewSheetRequest(path: "/Users/demo/board-b.html", fragment: nil, originalURL: URL(fileURLWithPath: "/Users/demo/board-b.html"))
        let r4 = FilePreviewSheetRequest(path: "/Users/demo/board-c.html", fragment: nil, originalURL: URL(fileURLWithPath: "/Users/demo/board-c.html"))

        #expect(stack.current == nil)
        #expect(!stack.canGoBack)
        #expect(!stack.canGoForward)

        stack.push(r1)
        stack.push(r1Dup) // adjacent duplicate suppressed
        #expect(stack.entries.count == 1)
        #expect(stack.current?.path == r1.path)

        stack.push(r1Frag) // different fragment IS pushed
        #expect(stack.entries.count == 2)
        #expect(stack.canGoBack)
        #expect(!stack.canGoForward)

        #expect(stack.goBack()?.path == r1.path)
        #expect(!stack.canGoBack)
        #expect(stack.canGoForward)

        // Pushing after going back truncates forward entries
        stack.push(r2)
        #expect(stack.entries.map(\.path) == [r1.path, r2.path])
        #expect(!stack.canGoForward)

        stack.push(r3)
        stack.push(r4) // maxEntries = 3 drops r1
        #expect(stack.entries.map(\.path) == [r2.path, r3.path, r4.path])
        #expect(stack.current?.path == r4.path)

        #expect(stack.goBack()?.path == r3.path)
        #expect(stack.goForward()?.path == r4.path)

        stack.clear()
        #expect(stack.entries.isEmpty)
        #expect(stack.current == nil)
        #expect(!stack.canGoBack)
        #expect(!stack.canGoForward)
    }

    @Test("DeskStore file preview history navigates back/forward without duplicates and clears on close or remote lock")
    @MainActor
    func deskStoreFilePreviewHistoryAndLockScrubbing() async throws {
        let auth = DeskAuthManager(secretStore: InMemorySecretStore(), hardwareKeyStore: InMemoryHardwareKeyStore())
        try await auth.savePairing(
            serverURL: URL(string: "https://desk.example.ts.net/")!,
            bearerToken: "tok-hist",
            localUnlockSecret: nil,
            device: nil
        )
        let store = DeskStore(
            auth: auth,
            transport: MockHTTPTransport(),
            wsFactory: MockWebSocketFactory(),
            audioEngine: MockAudioDuplexEngine(),
            defaults: UserDefaults(suiteName: "desk.test.preview.hist.\(UUID().uuidString)")!
        )

        let u1 = URL(string: "file:///Users/demo/scratch/master/index.html")!
        let u2 = URL(string: "file:///Users/demo/scratch/board-1/index.html")!
        let u3 = URL(string: "file:///Users/demo/scratch/board-2/index.html")!

        store.openFileLink(u1)
        #expect(store.activeFilePreviewRequest?.path == "/Users/demo/scratch/master/index.html")
        #expect(!store.canGoBackInFilePreview)
        #expect(!store.canGoForwardInFilePreview)

        store.openFileLink(u2)
        #expect(store.activeFilePreviewRequest?.path == "/Users/demo/scratch/board-1/index.html")
        #expect(store.canGoBackInFilePreview)
        #expect(!store.canGoForwardInFilePreview)

        store.goBackInFilePreview()
        #expect(store.activeFilePreviewRequest?.path == "/Users/demo/scratch/master/index.html")
        #expect(!store.canGoBackInFilePreview)
        #expect(store.canGoForwardInFilePreview)
        #expect(store.filePreviewHistory.entries.count == 2)

        store.goForwardInFilePreview()
        #expect(store.activeFilePreviewRequest?.path == "/Users/demo/scratch/board-1/index.html")
        #expect(store.canGoBackInFilePreview)
        #expect(!store.canGoForwardInFilePreview)

        store.openFileLink(u3)
        #expect(store.filePreviewHistory.entries.count == 3)

        // Unpair clears both active preview and history cleanly
        await store.unpair()
        #expect(store.activeFilePreviewRequest == nil)
        #expect(store.filePreviewHistory.entries.isEmpty)

        // Explicit close also clears cleanly
        store.openFileLink(u1)
        store.openFileLink(u2)
        store.closeFilePreview()
        #expect(store.activeFilePreviewRequest == nil)
        #expect(store.filePreviewHistory.entries.isEmpty)

        // Review Queue POSIX path links also participate in Back/Forward history
        #expect(store.openReviewQueueLink("/Users/demo/scratch/master/index.html"))
        #expect(store.openReviewQueueLink("/Users/demo/scratch/board-1/index.html"))
        #expect(store.canGoBackInFilePreview)
        store.goBackInFilePreview()
        #expect(store.activeFilePreviewRequest?.path == "/Users/demo/scratch/master/index.html")
    }
}
