import Foundation
import Testing
@testable import DeskCore

/// Desk 1.5.3 (JND-132): Feed links open inside Desk again on macOS and iOS, and Feed text reflows
/// cleanly when the Mac Agenda rail closes or opens.
@Suite("Feed selectable text (JND-132)")
struct FeedSelectableTextTests {
    // MARK: - Link parsing matches the pre-1.5.2 Text path

    private static func links(in attributed: AttributedString) -> [URL] {
        attributed.runs.compactMap(\.link)
    }

    @Test("A file:// markdown link with spaces in its path is still a link")
    func fileLinkWithSpacesIsALink() throws {
        let attributed = try #require(FeedSelectableLinkRules.inlineAttributedString(
            "Open [the report](file:///Users/demo/Demo Notes/report.html) now"
        ))
        let link = try #require(Self.links(in: attributed).first)
        #expect(link.scheme == "file")
        #expect(FileLinkRouter.classify(link) == .openFilePreview(
            path: "/Users/demo/Demo Notes/report.html",
            fragment: nil,
            originalURL: link
        ))
        #expect(String(attributed.characters).contains("the report"))
    }

    @Test("A percent-encoded file:// link with a #L line fragment keeps its path and fragment")
    func encodedFileLinkKeepsLineFragment() throws {
        let attributed = try #require(FeedSelectableLinkRules.inlineAttributedString(
            "See [code](file:///Users/demo/My%20Code/App.swift#L10-L20)."
        ))
        let link = try #require(Self.links(in: attributed).first)
        #expect(FileLinkRouter.classify(link) == .openFilePreview(
            path: "/Users/demo/My Code/App.swift",
            fragment: "L10-L20",
            originalURL: link
        ))
    }

    @Test("Bare /Users paths to .md, .html and upper-case .HTML files become links")
    func barePathsBecomeLinks() throws {
        let attributed = try #require(FeedSelectableLinkRules.inlineAttributedString(
            "Wrote /Users/demo/scratch/plan.md and /Users/demo/scratch/review.html and /Users/demo/scratch/OLD.HTML"
        ))
        let paths = Self.links(in: attributed).compactMap { url -> String? in
            if case .openFilePreview(let path, _, _) = FileLinkRouter.classify(url) { return path }
            return nil
        }
        #expect(paths == [
            "/Users/demo/scratch/plan.md",
            "/Users/demo/scratch/review.html",
            "/Users/demo/scratch/OLD.HTML",
        ])
        #expect(FileLinkParser.inferredKind(forPath: paths[0]) == .markdown)
        #expect(FileLinkParser.inferredKind(forPath: paths[1]) == .html)
        #expect(FileLinkParser.inferredKind(forPath: paths[2]) == .html)
    }

    @Test("A bare path with a :line suffix links with an L fragment")
    func barePathWithLineSuffix() throws {
        let attributed = try #require(FeedSelectableLinkRules.inlineAttributedString(
            "Failing at /Users/demo/Code/app/Feed.swift:42 today"
        ))
        let link = try #require(Self.links(in: attributed).first)
        #expect(FileLinkRouter.classify(link) == .openFilePreview(
            path: "/Users/demo/Code/app/Feed.swift",
            fragment: "L42",
            originalURL: link
        ))
    }

    @Test("Web links stay web links and code spans are never linkified")
    func webLinksAndCodeSpans() throws {
        let attributed = try #require(FeedSelectableLinkRules.inlineAttributedString(
            "Docs at [Apple](https://developer.apple.com/documentation) and `/Users/demo/scratch/code.swift`"
        ))
        let links = Self.links(in: attributed)
        #expect(links.count == 1)
        let web = try #require(links.first)
        #expect(FileLinkRouter.classify(web) == .openExternalInBrowser(web))
        #expect(String(attributed.characters).contains("/Users/demo/scratch/code.swift"))
    }

    @Test("Native link attribute values turn back into URLs")
    func linkAttributeValues() throws {
        let url = try #require(URL(string: "file:///Users/demo/a.md#L3"))
        #expect(FeedSelectableLinkRules.url(fromLinkAttribute: url) == url)
        #expect(FeedSelectableLinkRules.url(fromLinkAttribute: url as NSURL) == url)
        #expect(FeedSelectableLinkRules.url(fromLinkAttribute: "https://example.com/x")?.absoluteString == "https://example.com/x")

        let spaced = try #require(FeedSelectableLinkRules.url(fromLinkAttribute: "file:///Users/demo/Demo Notes/b.html"))
        #expect(FileLinkRouter.classify(spaced) == .openFilePreview(
            path: "/Users/demo/Demo Notes/b.html",
            fragment: nil,
            originalURL: spaced
        ))

        let bare = try #require(FeedSelectableLinkRules.url(fromLinkAttribute: "/Users/demo/Demo Notes/c.md:7"))
        #expect(FileLinkRouter.classify(bare) == .openFilePreview(
            path: "/Users/demo/Demo Notes/c.md",
            fragment: "L7",
            originalURL: bare
        ))

        #expect(FeedSelectableLinkRules.url(fromLinkAttribute: nil) == nil)
        #expect(FeedSelectableLinkRules.url(fromLinkAttribute: 42) == nil)
        #expect(FeedSelectableLinkRules.url(fromLinkAttribute: "   ") == nil)
        #expect(FeedSelectableLinkRules.url(fromLinkAttribute: "not a link") == nil)
    }

    @Test("Only previewable files and web, mail or phone links are routed; other schemes are dropped")
    func routableURLsGateSchemes() throws {
        #expect(FeedSelectableLinkRules.routableURL(fromLinkAttribute: "file:///Users/demo/a.md") != nil)
        #expect(FeedSelectableLinkRules.routableURL(fromLinkAttribute: "https://example.com") != nil)
        #expect(FeedSelectableLinkRules.routableURL(fromLinkAttribute: "mailto:someone@example.com") != nil)
        #expect(FeedSelectableLinkRules.routableURL(fromLinkAttribute: "javascript:alert(1)") == nil)
        #expect(FeedSelectableLinkRules.routableURL(fromLinkAttribute: "x-custom-app://run?cmd=1") == nil)
        #expect(FeedSelectableLinkRules.routableURL(fromLinkAttribute: "file://evil.example.com/etc/passwd") == nil)
        let remoteFile = try #require(URL(string: "file://evil.example.com/etc/passwd"))
        #expect(FeedSelectableLinkRules.routableURL(fromLinkAttribute: remoteFile) == nil)
    }

    // MARK: - Link click versus auto-copy on release

    private static func sel(_ location: Int, _ length: Int) -> FeedTextSelection {
        FeedTextSelection(location: location, length: length)
    }

    @Test("A drag that selects new text copies once on release")
    func dragSelectionCopiesOnce() {
        var gesture = FeedSelectionGesture()
        gesture.begin(selection: Self.sel(0, 0))
        #expect(gesture.isActive)
        let copied1 = gesture.end(selection: Self.sel(4, 12))
        #expect(copied1)
        #expect(!gesture.isActive)
        let copied2 = gesture.end(selection: Self.sel(4, 12))
        #expect(!copied2, "a second release report must not copy again")
    }

    @Test("Clicking a link never copies, even with text selected")
    func linkClickNeverCopies() {
        var gesture = FeedSelectionGesture()
        gesture.begin(selection: Self.sel(0, 0))
        gesture.noteLinkActivated()
        let copied3 = gesture.end(selection: Self.sel(8, 5))
        #expect(!copied3)

        var withEarlierSelection = FeedSelectionGesture()
        withEarlierSelection.begin(selection: Self.sel(2, 9))
        withEarlierSelection.noteLinkActivated()
        let copied4 = withEarlierSelection.end(selection: Self.sel(2, 9))
        #expect(!copied4)
    }

    @Test("A plain click or an unchanged selection does not copy")
    func clickWithoutNewSelectionDoesNotCopy() {
        var click = FeedSelectionGesture()
        click.begin(selection: Self.sel(3, 6))
        let copied5 = click.end(selection: Self.sel(10, 0))
        #expect(!copied5)

        var unchanged = FeedSelectionGesture()
        unchanged.begin(selection: Self.sel(3, 6))
        let copied6 = unchanged.end(selection: Self.sel(3, 6))
        #expect(!copied6)
    }

    @Test("A link activation outside a gesture does not leak into the next gesture")
    func staleLinkActivationIsIgnored() {
        var gesture = FeedSelectionGesture()
        gesture.noteLinkActivated()
        gesture.begin(selection: Self.sel(0, 0))
        let copied7 = gesture.end(selection: Self.sel(0, 5))
        #expect(copied7)
    }

    // MARK: - Width changes always reflow

    @Test("Proposals map to measurement widths a point inside the proposal; nil and infinity are unconstrained")
    func measurementWidthForProposals() {
        #expect(FeedSelectableTextSizing.measurementWidth(forProposedWidth: 612.5) == 611)
        #expect(FeedSelectableTextSizing.measurementWidth(forProposedWidth: 612) == 611)
        #expect(FeedSelectableTextSizing.measurementWidth(forProposedWidth: nil) == nil)
        #expect(FeedSelectableTextSizing.measurementWidth(forProposedWidth: .infinity) == nil)
        #expect(FeedSelectableTextSizing.measurementWidth(forProposedWidth: 0) == 1)
        #expect(FeedSelectableTextSizing.measurementWidth(forProposedWidth: -20) == 1)
    }

    @Test("The measured width never exceeds any pixel-snapped frame SwiftUI can set for the proposal")
    func measurementWidthFitsSnappedFrames() {
        for proposal in stride(from: 40.0, through: 1400.0, by: 0.25) {
            let measured = FeedSelectableTextSizing.measurementWidth(forProposedWidth: proposal) ?? 0
            // Snapping each edge to a 1x or 2x pixel grid moves the width by under one pixel each side.
            for scale in [1.0, 2.0] {
                let narrowestSnapped = proposal - 1.0 / scale
                #expect(measured <= narrowestSnapped, "proposal \(proposal) at \(scale)x")
            }
        }
    }

    @Test("Reported size keeps the proposed width and rounds the height up")
    func reportedSize() {
        let used = FeedTextSize(width: 301.2, height: 88.1)
        #expect(FeedSelectableTextSizing.reportedSize(proposedWidth: 640, used: used) == FeedTextSize(width: 640, height: 89))
        #expect(FeedSelectableTextSizing.reportedSize(proposedWidth: nil, used: used) == FeedTextSize(width: 302, height: 89))
        #expect(FeedSelectableTextSizing.reportedSize(proposedWidth: .infinity, used: used) == FeedTextSize(width: 302, height: 89))
        #expect(FeedSelectableTextSizing.reportedSize(proposedWidth: 0, used: used).width == 1)
    }

    @Test("Closing and opening the Agenda rail re-measures at each new width and reuses known widths")
    func widthChangesReMeasure() {
        var cache = FeedTextHeightCache(capacity: 4)
        var measuredWidths: [Double?] = []
        // Fewer lines as the column widens: 12 000 pt^2 of text.
        let measure: (Double?) -> FeedTextSize = { width in
            measuredWidths.append(width)
            let w = width ?? 4000
            return FeedTextSize(width: w, height: (12000 / w).rounded(.up) * 17)
        }

        let railOpen = cache.size(width: 400, measure: measure)
        let railClosed = cache.size(width: 705, measure: measure)
        #expect(railClosed.height < railOpen.height, "a wider column must report the shorter, reflowed height")
        let railOpenAgain = cache.size(width: 400, measure: measure)
        #expect(railOpenAgain == railOpen)
        _ = cache.size(width: 705, measure: measure)
        #expect(measuredWidths == [400, 705], "known widths are reused, never re-laid out")

        _ = cache.size(width: 704.5, measure: measure)
        #expect(measuredWidths.last == 704.5, "any new width re-measures, even half a point")
    }

    @Test("The cache keeps only its capacity")
    func widthCapacity() {
        var cache = FeedTextHeightCache(capacity: 2)
        var calls = 0
        let measure: (Double?) -> FeedTextSize = { width in
            calls += 1
            return FeedTextSize(width: width ?? 10, height: Double(calls))
        }
        _ = cache.size(width: 300, measure: measure)
        _ = cache.size(width: 400, measure: measure)
        _ = cache.size(width: nil, measure: measure)
        #expect(calls == 3)
        #expect(cache.count == 2)
        _ = cache.size(width: 300, measure: measure)
        #expect(calls == 4, "the oldest width was evicted and is measured again")
    }
}

/// Source guards for the native selectable views. They pin the wiring that makes
/// links open in Desk and text reflow; the views themselves run in the native-view harness packages
/// (`Packages/MacNativeViewHarness`, `Packages/IOSNativeViewHarness`, JND-135).
@Suite("Selectable Feed text source guards (JND-132)")
struct FeedSelectableTextSourceGuardTests {
    private static let macPath = "DeskMacApp/Views/MacSelectableRichTextView.swift"
    private static let iosPath = "DeskApp/Views/IOSSelectableRichTextView.swift"

    @Test("Both views build links with Desk's link preparation, not raw AttributedString(markdown:)")
    func viewsUseDeskLinkPreparation() throws {
        for path in [Self.macPath, Self.iosPath] {
            let source = try MacSourceGuard.strippedSource(path)
            #expect(source.contains("FeedSelectableLinkRules.inlineAttributedString("), "\(path)")
            #expect(!source.contains("AttributedString(markdown:"), "\(path) must not skip FileLinkParser.prepareInlineMarkdown")
        }
    }

    @Test("Both views take finished text and its measured sizes from the shared store")
    func viewsUseTheFinishedTextStore() throws {
        for path in [Self.macPath, Self.iosPath] {
            let source = try MacSourceGuard.strippedSource(path)
            #expect(source.contains("FeedFinishedTextStore.shared.text(for: key, isPrivate: isLocal, build: build)"), "\(path)")
            #expect(source.contains("finished.size(width:"), "\(path) must reuse heights measured before a Space switch")
        }
    }

    /// Copies of private text are concealed from other devices and clipboard managers. The server marks a
    /// Space private without marking each of its messages, and it can do so while a message is on screen.
    @Test("Both message bubbles pass on that their Space is private, and a change of that alone redraws them", arguments: [
        ("DeskMacApp/Views/MacFeedView.swift", "MacFeedBubbleView", "MacFeedOptimisticBubbleView", ["MacFeedBubbleRow", "MacFeedEntriesListView"]),
        ("DeskApp/Views/FeedTabView.swift", "FeedBubbleView", "FeedOptimisticBubbleView", ["FeedBubbleView"]),
    ])
    func bubblesPassOnSpacePrivacy(path: String, bubble: String, pendingBubble: String, equatables: [String]) throws {
        #expect(try MacSourceGuard.structSource(named: bubble, in: path).contains("isLocal: item.local || spaceIsPrivateLocal"))
        #expect(try MacSourceGuard.structSource(named: pendingBubble, in: path).contains("isLocal: send.isLocal || spaceIsPrivateLocal"))
        for name in equatables {
            let source = try MacSourceGuard.structSource(named: name, in: path)
            #expect(source.contains("lhs.spaceIsPrivateLocal == rhs.spaceIsPrivateLocal"), "\(name)")
        }
    }

    @Test("The markdown views hand their privacy to the native view, and the one that is Equatable compares it")
    func markdownViewsPassOnPrivacy() throws {
        let mac = try MacSourceGuard.structSource(named: "MacRichMarkdownView", in: "DeskMacApp/Views/MacFeedView.swift")
        let ios = try MacSourceGuard.structSource(named: "RichMarkdownView", in: "DeskApp/Views/FeedTabView.swift")
        #expect(mac.contains("isLocal: isLocal,"))
        #expect(!mac.contains("static func =="), "if it becomes Equatable it has to compare isLocal")
        #expect(ios.contains("isLocal: isLocal,"))
        #expect(ios.contains("lhs.isLocal == rhs.isLocal"))
        for path in [Self.macPath, Self.iosPath] {
            #expect(try MacSourceGuard.strippedSource(path).contains("coordinator.isLocal = isLocal"), "\(path)")
        }
    }

    @Test("The Feed views keep no text cache of their own, which locking would not empty", arguments: [
        "DeskMacApp/Views/MacFeedView.swift",
        "DeskApp/Views/FeedTabView.swift",
    ])
    func feedViewsHaveNoTextCacheOfTheirOwn(path: String) throws {
        #expect(!(try MacSourceGuard.strippedSource(path)).contains("BoundedLRUCache"))
    }

    @Test("The renderer alone decides when a live reply leaves the native view", arguments: [
        ("MacRichMarkdownView", "DeskMacApp/Views/MacFeedView.swift"),
        ("RichMarkdownView", "DeskApp/Views/FeedTabView.swift"),
    ])
    func liveRepliesKeepTheNativeViewUntilTheyGrow(name: String, path: String) throws {
        let body = try MacSourceGuard.structSource(named: name, in: path)
        #expect(body.contains("if let frame = renderer.growingFrame(for: text, isLive: isStreaming)"))
        #expect(!body.contains("if !isStreaming") && !body.contains("if isStreaming"), "\(name) must not swap views when a reply settles")
    }

    @Test("Revealed text is styled once per update and redrawn at a capped rate", arguments: [
        ("Mac", "DeskMacApp/Views/MacFeedView.swift"),
        ("", "DeskApp/Views/FeedTabView.swift"),
    ])
    func revealStylesOnceAndCapsItsRate(prefix: String, path: String) throws {
        // The timeline's view runs again when the reveal ends; styling there would do it twice.
        let timeline = try MacSourceGuard.structSource(named: "\(prefix)MarkdownRevealTimeline", in: path)
        #expect(timeline.contains("settleTick"))
        #expect(!timeline.contains("makeStyledPieces("))
        #expect(timeline.contains("minimumInterval: StreamingTextReveal.frameInterval, paused:"))
        let block = try MacSourceGuard.structSource(named: "\(prefix)MarkdownRevealingBlock", in: path)
        #expect(block.contains("makeStyledPieces("))
        #expect(!block.contains("settleTick"))
    }

    @Test("macOS link clicks go to the SwiftUI openURL action (Desk's handler), never NSWorkspace")
    func macLinkClicksRouteToDesk() throws {
        let source = try MacSourceGuard.strippedSource(Self.macPath)
        #expect(source.contains("NSTextViewDelegate"))
        #expect(source.contains("clickedOnLink"))
        #expect(source.contains("environment.openURL"))
        #expect(source.contains("FeedSelectableLinkRules.routableURL("))
        #expect(source.contains(".delegate = "))
        #expect(!source.contains("NSWorkspace"))
        #expect(source.contains("noteLinkActivated"))
    }

    @Test("iOS link taps go to the SwiftUI openURL action (Desk's handler), never UIApplication.open")
    func iosLinkTapsRouteToDesk() throws {
        let source = try MacSourceGuard.strippedSource(Self.iosPath)
        #expect(source.contains("primaryActionFor"))
        #expect(source.contains("environment.openURL"))
        #expect(source.contains("FeedSelectableLinkRules.routableURL("))
        #expect(!source.contains("UIApplication.shared.open"))
        // The delegate methods hand links to the methods the iOS harness runs (JND-135).
        #expect(source.contains("return linkPrimaryAction(for: url)"))
        #expect(source.contains("menu: linkMenu(for: url)"))
    }

    @Test("The native-view harnesses compile the real app views (symlinks, never stale copies)")
    func harnessesCompileTheRealViews() throws {
        var links = [
            "Packages/MacNativeViewHarness/Sources/MacNativeViews/MacSelectableRichTextView.swift": Self.macPath,
            "Packages/MacNativeViewHarness/Sources/MacNativeViews/MacFeedWidthHold.swift": "DeskMacApp/Views/MacFeedWidthHold.swift",
            "Packages/MacNativeViewHarness/Sources/MacNativeViews/MacEdgeSlide.swift": "DeskMacApp/Views/MacEdgeSlide.swift",
            "Packages/MacNativeViewHarness/Sources/MacNativeViews/MacFinishedMarkdownView.swift": "DeskMacApp/Views/MacFinishedMarkdownView.swift",
            "Packages/MacNativeViewHarness/Sources/MacNativeViews/MacMarkdownTableView.swift": "DeskMacApp/Views/MacMarkdownTableView.swift",
            "Packages/MacNativeViewHarness/Sources/MacNativeViews/MacDeskTheme.swift": "DeskMacApp/Theme/MacDeskTheme.swift",
            "Packages/IOSNativeViewHarness/Sources/IOSNativeViews/IOSSelectableRichTextView.swift": Self.iosPath,
            "Packages/IOSNativeViewHarness/Sources/IOSNativeViews/IOSFinishedMarkdownView.swift": "DeskApp/Views/IOSFinishedMarkdownView.swift",
            "Packages/IOSNativeViewHarness/Sources/IOSNativeViews/IOSMarkdownTableView.swift": "DeskApp/Views/IOSMarkdownTableView.swift",
            "Packages/IOSNativeViewHarness/Sources/IOSNativeViews/DeskTheme.swift": "DeskApp/Theme/DeskTheme.swift",
            "Packages/MacNativeViewHarness/Sources/MacNativeViews/MacMasterFilesView.swift": "DeskMacApp/Views/MacMasterFilesView.swift",
            "Packages/IOSNativeViewHarness/Sources/IOSNativeViews/MasterFilesView.swift": "DeskApp/Views/MasterFilesView.swift",
            "Packages/MacNativeViewHarness/Sources/MacNativeViews/MacSurfaceVisibility.swift": "DeskMacApp/Views/MacSurfaceVisibility.swift",
            "Packages/IOSNativeViewHarness/Sources/IOSNativeViews/SurfaceVisibility.swift": "DeskApp/Views/SurfaceVisibility.swift",
            "Packages/MacNativeViewHarness/Sources/MacNativeViews/PermissionRequestText.swift": "DeskShared/PermissionRequestText.swift",
            "Packages/IOSNativeViewHarness/Sources/IOSNativeViews/PermissionRequestText.swift": "DeskShared/PermissionRequestText.swift",
            "Packages/MacNativeViewHarness/Sources/MacNativeViews/MacPermissionPreview.swift": "DeskMacApp/Views/MacPermissionPreview.swift",
        ]
        // The File Map is one set of files for both apps (JND-188).
        let map = "DeskShared/FileMap/"
        let mapFiles = try FileManager.default.contentsOfDirectory(atPath: MacSourceGuard.repoRoot.appendingPathComponent(map).path)
            .filter { $0.hasSuffix(".swift") }
        #expect(!mapFiles.isEmpty)
        for file in mapFiles {
            links["Packages/MacNativeViewHarness/Sources/MacNativeViews/\(file)"] = map + file
            links["Packages/IOSNativeViewHarness/Sources/IOSNativeViews/\(file)"] = map + file
        }
        for (link, target) in links {
            let destination = try FileManager.default.destinationOfSymbolicLink(
                atPath: MacSourceGuard.repoRoot.appendingPathComponent(link).path
            )
            #expect(destination == "../../../../" + target, "\(link) must stay a symlink to \(target)")
        }
    }

    @Test("The macOS view measures off-screen and keeps the visible text inside its frame")
    func macSizingNeverTouchesVisibleLayout() throws {
        let source = try MacSourceGuard.strippedSource(Self.macPath)
        let sizeThatFits = try #require(source.range(of: "func sizeThatFits"))
        let rest = source[sizeThatFits.upperBound...]
        let end = rest.range(of: #"\n\s*(?:private\s+|fileprivate\s+)?(?:static\s+)?func\s"#, options: .regularExpression)?.lowerBound ?? rest.endIndex
        let sizeThatFitsBody = String(rest[..<end])
        #expect(!sizeThatFitsBody.contains("nsView.textContainer"), "sizeThatFits must not resize the visible text container")
        #expect(!sizeThatFitsBody.contains("nsView.layoutManager"), "sizeThatFits must not lay out the visible text")
        #expect(source.contains("MeasuringTextLayout("))
        #expect(source.contains("clipsToBounds = true"))
        #expect(source.contains("isVerticallyResizable = false"))
        #expect(source.contains("override func setFrameSize"))
    }
}
