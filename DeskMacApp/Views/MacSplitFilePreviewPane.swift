import AppKit
import DeskCore
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// Docked, resizable macOS HTML & file viewer pane.
/// Sits alongside the active Space workspace (50/50 Split by default, or 100% Full Width) so you can
/// read HTML reports, Markdown, PDFs, or images while talking or typing to an agent on one screen.
struct MacSplitFilePreviewPane: View {
    @Bindable var store: DeskStore
    let request: FilePreviewSheetRequest
    /// The preview session this pane shows. The store's own one is gone as soon as the preview closes; the
    /// pane keeps its page until it has slid away.
    let sessionID: UUID?
    @Binding var isFullWidth: Bool
    let onClose: () -> Void

    @Environment(\.deskPalette) private var palette

    @State private var isLoading = true
    @State private var response: FilePreviewResponse?
    /// The server page the session web view shows; nil parks it (C1-19). Left untouched while the next
    /// file loads, so the current page stays up under the spinner instead of being torn down.
    @State private var webLoad: MacServerFileWebLoad?
    /// The preview session whose web view is mounted. Set by its first HTML page; the web view then
    /// stays mounted (parked between HTML pages) until the session ends.
    @State private var mountedWebSessionID: UUID?
    @State private var fetchedData: Data?
    /// Parsed once per download, off the main actor (C1-17), and reused on every re-render so the
    /// `PDFView` keeps its document, scroll position and zoom.
    @State private var pdfDocument: PDFDocument?
    /// Loopback-only Finder / open-in-app facts, probed off the main actor once per path (C1-18).
    @State private var localFile = MacLocalPreviewFileState.none
    @State private var textContent: String?
    @State private var isLocked = false
    @State private var errorMessage: String?
    @State private var blockedNavigationNote: String?
    @State private var loadGeneration: UInt64 = 0
    @State private var reloadToken: UInt64 = 0
    /// The device an HTML page is shown as (JND-219). It stays for the whole preview session, through Back,
    /// Forward, Reload and links; every new preview starts in Full.
    @State private var viewport = PreviewViewport()
    @State private var pageAreaSize = CGSize.zero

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

    /// Shows the Reveal in Finder buttons. Display only: the probe result is ignored when it was taken
    /// for another path or the session is no longer loopback, and `revealLocalFileInFinder()` re-checks
    /// everything at click time before acting.
    private var localDiskFileExists: Bool {
        store.isLocalLoopbackSession && localFile.path == effectivePath && localFile.exists
    }

    /// Shows the Open in Browser / Default App buttons. Display only, like `localDiskFileExists`;
    /// `openLocalFileExternally()` re-validates at click time and opens the freshly validated URL.
    private var showsSafeLocalOpen: Bool {
        store.isLocalLoopbackSession && localFile.path == effectivePath && localFile.safeOpenURL != nil
    }

    /// Click-time Reveal in Finder: re-runs the loopback and existence checks synchronously (one stat)
    /// and refuses if either fails, so a stale probe can never drive the action.
    private func revealLocalFileInFinder() {
        let path = effectivePath
        guard store.isLocalLoopbackSession, FileManager.default.fileExists(atPath: path) else {
            store.showToast("File is no longer available on this Mac.", isError: true)
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    /// Click-time Open in Browser / Default App: re-runs the loopback, existence and
    /// `MacFilePreviewSafety` checks synchronously and opens only the URL validated now.
    private func openLocalFileExternally() {
        let path = effectivePath
        guard store.isLocalLoopbackSession,
              FileManager.default.fileExists(atPath: path),
              let safeURL = MacFilePreviewSafety.safeLocalPreviewFileURL(forPath: path)
        else {
            store.showToast("File can no longer be opened safely.", isError: true)
            return
        }
        NSWorkspace.shared.open(safeURL)
    }

    /// The page for the current session only: a page resolved in an earlier session (the pane can
    /// survive a close and reopen in one turn) is never handed to the new session's web view.
    private var sessionWebLoad: MacServerFileWebLoad? {
        guard let webLoad, webLoad.sessionID == sessionID else { return nil }
        return webLoad
    }

    private var showsDeviceBar: Bool {
        effectiveKind == .html && !isLocked && errorMessage == nil
    }

    private var showsWebPage: Bool {
        sessionWebLoad != nil && !isLocked && errorMessage == nil
    }

    var body: some View {
        let _ = DeskBodyRunCounter.tick("MacSplitFilePreviewPane")
        VStack(spacing: 0) {
            viewerHeader

            Rectangle()
                .fill(palette.hairline)
                .frame(height: 1)

            if showsDeviceBar {
                MacPreviewDeviceBar(
                    viewport: $viewport,
                    zoomLabel: PreviewViewportFit(viewport, in: pageAreaSize).zoomLabel
                )
            }

            if let blockedNavigationNote {
                HStack(spacing: 6) {
                    Image(systemName: "shield.lefthalf.filled")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.accent)
                    Text(blockedNavigationNote)
                        .font(.system(size: 11))
                        .foregroundStyle(palette.inkSecondary)
                        .lineLimit(1)
                    Spacer()
                    Button("Dismiss") {
                        self.blockedNavigationNote = nil
                    }
                    .font(.system(size: 10.5, weight: .medium))
                    .buttonStyle(.plain)
                    .foregroundStyle(palette.inkTertiary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 5.5)
                .background(palette.surfaceElevated)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(palette.hairline).frame(height: 1)
                }
            }

            contentBody
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { pageAreaSize = $0 }
                .background(palette.canvas)
        }
        .background(palette.canvas)
        .onChange(of: sessionID) { viewport = PreviewViewport() }
        .task(id: "\(request.id.uuidString):\(reloadToken)") {
            await loadPreview()
        }
        .task(id: MacLocalPreviewProbeKey(
            path: effectivePath,
            isLoopback: store.isLocalLoopbackSession,
            reloadToken: reloadToken
        )) {
            await probeLocalFile()
        }
        .environment(\.openURL, OpenURLAction { url in
            let action = store.openFileLink(url)
            switch action {
            case .openFilePreview:
                return .handled
            case .openExternalInBrowser(let extURL):
                NSWorkspace.shared.open(extURL)
                return .handled
            case .unsupported:
                return .discarded
            }
        })
    }

    // MARK: - Compact Viewer Header

    private var viewerHeader: some View {
        HStack(spacing: 7) {
            // Back / Forward History
            HStack(spacing: 2) {
                iconButton(
                    icon: "chevron.left",
                    help: "Back",
                    isDisabled: !store.canGoBackInFilePreview
                ) {
                    store.goBackInFilePreview()
                }
                iconButton(
                    icon: "chevron.right",
                    help: "Forward",
                    isDisabled: !store.canGoForwardInFilePreview
                ) {
                    store.goForwardInFilePreview()
                }
            }

            Rectangle()
                .fill(palette.hairline)
                .frame(width: 1, height: 16)

            // Title + Kind Pill + Full-Path Tooltip
            HStack(spacing: 6) {
                Image(systemName: iconForKind(effectiveKind))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.accent)

                Text(effectiveTitle)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Text(effectiveKind.rawValue.uppercased())
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(palette.inkSecondary)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 1.5)
                    .background(palette.surfaceElevated, in: Capsule())
                    .overlay(Capsule().strokeBorder(palette.hairline, lineWidth: 1))

                if let frag = request.fragment, !frag.isEmpty {
                    Text("#\(frag)")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(palette.accent)
                        .lineLimit(1)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(palette.accent.opacity(0.14), in: Capsule())
                }
            }
            .help(effectivePath)

            Spacer(minLength: 6)

            // Action Controls
            HStack(spacing: 5) {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        isFullWidth.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: isFullWidth ? "rectangle.split.2x1" : "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text(isFullWidth ? "Split View" : "Full Width")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(isFullWidth ? palette.inkPrimary : palette.inkSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4.5)
                    .background(
                        isFullWidth ? palette.accent.opacity(0.16) : palette.surfaceElevated,
                        in: RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                            .strokeBorder(isFullWidth ? palette.accent.opacity(0.45) : palette.hairline, lineWidth: 1)
                    )
                }
                .buttonStyle(MacScalePressButtonStyle())
                .help(isFullWidth ? "Return to 50/50 split view" : "Expand viewer to full width")

                iconButton(icon: "arrow.clockwise", help: "Reload preview", isDisabled: isLoading) {
                    reloadToken &+= 1
                }

                if let copyable = textContent ?? response?.content, !copyable.isEmpty {
                    iconButton(icon: "doc.on.clipboard", help: "Copy text") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(copyable, forType: .string)
                        store.showToast("Copied text")
                    }
                }

                iconButton(icon: "doc.on.doc", help: "Copy file path") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(effectivePath, forType: .string)
                    store.showToast("Copied path")
                }

                // Only offer local Finder/app actions on direct Mac mini loopback (never broken local open on remote MacBook)
                if localDiskFileExists {
                    iconButton(icon: "folder", help: "Reveal in Finder") {
                        revealLocalFileInFinder()
                    }
                }

                if showsSafeLocalOpen {
                    iconButton(
                        icon: effectiveKind == .html ? "safari" : "arrow.up.forward.app",
                        help: effectiveKind == .html ? "Open in Browser" : "Open in Default App"
                    ) {
                        openLocalFileExternally()
                    }
                }

                iconButton(icon: "xmark", help: "Close viewer") {
                    onClose()
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(palette.surface)
    }

    private func iconButton(
        icon: String,
        help: String,
        isDisabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(isDisabled ? palette.inkTertiary.opacity(0.45) : palette.inkSecondary)
                .frame(width: 25, height: 24)
                .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(palette.hairline, lineWidth: 1)
                )
        }
        .buttonStyle(MacScalePressButtonStyle())
        .disabled(isDisabled)
        .help(help)
    }

    // MARK: - Content Body

    /// The session web view sits under the other content so Back, Forward, Reload and in-pane links
    /// navigate it in place (C1-19); it is hidden and parked while another kind of file shows.
    private var contentBody: some View {
        ZStack {
            if let sessionID, sessionID == mountedWebSessionID {
                MacServerFileWebView(
                    load: sessionWebLoad,
                    viewport: viewport,
                    onOpenLocalFile: { fileURL in
                        _ = store.openFileLink(fileURL)
                    },
                    onOpenExternal: { extURL in
                        NSWorkspace.shared.open(extURL)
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
                loadingIndicator
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(palette.surfaceElevated.opacity(0.94), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
    }

    private var loadingIndicator: some View {
        VStack(spacing: 10) {
            ProgressView()
            Text("Opening \(request.displayTitle)...")
                .font(.system(size: 12.5))
                .foregroundStyle(palette.inkSecondary)
        }
    }

    @ViewBuilder
    private var nonWebContent: some View {
        if isLoading {
            loadingIndicator
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if isLocked {
            VStack(spacing: 12) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(palette.inkSecondary)
                Text("Sealed on local Mac")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                Text(errorMessage ?? "This file is sealed on the local Mac and cannot be previewed remotely.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(palette.inkSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360)
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let errorMessage {
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 26))
                    .foregroundStyle(palette.waiting)
                Text(errorMessage)
                    .font(.system(size: 12.5))
                    .foregroundStyle(palette.inkSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 400)
                HStack(spacing: 8) {
                    Button("Retry") {
                        reloadToken &+= 1
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 6.5)
                    .background(palette.surfaceElevated, in: Capsule())
                    .buttonStyle(MacScalePressButtonStyle())

                    if localDiskFileExists {
                        Button("Reveal in Finder") {
                            revealLocalFileInFinder()
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 6.5)
                        .background(palette.surfaceElevated, in: Capsule())
                        .buttonStyle(MacScalePressButtonStyle())
                    }

                    if showsSafeLocalOpen {
                        Button(effectiveKind == .html ? "Open in Browser" : "Open in Default App") {
                            openLocalFileExternally()
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 6.5)
                        .background(palette.accent, in: Capsule())
                        .buttonStyle(MacScalePressButtonStyle())
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            switch effectiveKind {
            case .html:
                // A token page shows in the session web view above; this is the inline fallback.
                if let rawHTML = textContent ?? response?.content {
                    MacSandboxedArtifactWebView(
                        rawHTML: rawHTML,
                        viewport: viewport,
                        onBlockedNavigation: { blocked in
                            blockedNavigationNote = "Blocked external navigation: \(blocked)"
                        }
                    )
                } else {
                    ContentUnavailableView("HTML Preview Unavailable", systemImage: "globe")
                }

            case .markdown:
                ScrollView {
                    MacRichMarkdownView(text: textContent ?? response?.content ?? "")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(22)
                }

            case .image:
                MacZoomableImageDataView(data: fetchedData) { tool in
                    store.addToMessage(tool, path: effectivePath, imageData: fetchedData)
                }

            case .pdf:
                if let pdfDocument {
                    MacPDFKitView(document: pdfDocument)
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
                        .padding(18)
                }
            }
        }
    }

    // MARK: - Loading via Desk v2 `/api/files/resolve`

    private func loadPreview() async {
        loadGeneration &+= 1
        let gen = loadGeneration
        isLoading = true
        isLocked = false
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
                isLocked = true
                errorMessage = res.error ?? "This file is sealed on the local Mac."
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
                errorMessage = "File is too large for in-app preview (\(formatBytes(sizeBytes)) > 32 MB)."
                finishLoading(webLoad: nil)
                return
            }

            let baseURL = await store.currentServerBaseURL()
            guard gen == loadGeneration else { return }

            var nextWebLoad: MacServerFileWebLoad?
            switch kind {
            case .html:
                if let viewUrl = res.viewUrl, !viewUrl.isEmpty {
                    let req = try await store.makeFileViewURLRequest(viewUrl: viewUrl, fragment: request.fragment)
                    guard gen == loadGeneration else { return }
                    if let fullURL = req.url, let prefix = FilePreviewNavigationPolicy.tokenPathPrefix(for: fullURL) {
                        nextWebLoad = MacServerFileWebLoad(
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
                    let parsed = await MacParsedPDF.parse(data)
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
                isLocked = true
                errorMessage = msg
            } else {
                errorMessage = error.localizedDescription
            }
            finishLoading(webLoad: nil)
        }
    }

    /// Ends a load: hands the session web view its next page (navigated in place) or parks it.
    private func finishLoading(webLoad next: MacServerFileWebLoad?) {
        if let next, let sessionID = next.sessionID, sessionID == store.filePreviewSessionID {
            webLoad = next
            mountedWebSessionID = sessionID
        } else {
            webLoad = nil
        }
        isLoading = false
    }

    /// C1-18: the loopback Finder / open-in-app probes (existence, symlink resolve, resource values,
    /// executable check, type lookup) run once per path, off the main actor, never in `body`.
    private func probeLocalFile() async {
        let path = effectivePath
        guard store.isLocalLoopbackSession else {
            if localFile != .none { localFile = .none }
            return
        }
        let probed = await Task.detached(priority: .utility) {
            MacLocalPreviewFileState.probe(path: path)
        }.value
        guard !Task.isCancelled else { return }
        localFile = probed
    }

    private func iconForKind(_ kind: FilePreviewKind) -> String {
        switch kind {
        case .html: return "globe"
        case .markdown: return "doc.richtext"
        case .image: return "photo"
        case .pdf: return "doc.text.fill"
        case .text: return "doc.plaintext"
        }
    }

    private func formatBytes(_ bytes: Int) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        if bytes < 1024 * 1024 { return String(format: "%.1f KB", Double(bytes) / 1024.0) }
        return String(format: "%.1f MB", Double(bytes) / (1024.0 * 1024.0))
    }
}

/// Draggable 6pt split divider with subtle 1pt hairline, `resizeLeftRight` hover cursor, and double-click 50/50 reset.
struct MacSplitResizeDivider: View {
    let totalWidth: CGFloat
    let minLeftWidth: CGFloat
    let minRightWidth: CGFloat
    @Binding var splitFraction: CGFloat
    @Binding var isMoving: Bool

    @Environment(\.deskPalette) private var palette
    @State private var isHovering = false
    @State private var isDragging = false
    /// Also goes back to false when the drag is cancelled, which `onEnded` does not report.
    @GestureState private var isPressed = false
    @State private var hasPushedCursor = false

    static let hitWidth: CGFloat = 6

    private func syncResizeCursor() {
        let shouldShow = isHovering || isDragging
        if shouldShow && !hasPushedCursor {
            hasPushedCursor = true
            NSCursor.resizeLeftRight.push()
        } else if !shouldShow && hasPushedCursor {
            hasPushedCursor = false
            NSCursor.pop()
        }
    }

    private func endDrag() {
        isDragging = false
        isMoving = false
        syncResizeCursor()
    }

    var body: some View {
        ZStack {
            Color.clear
            Rectangle()
                .fill((isHovering || isDragging) ? palette.accent.opacity(0.65) : palette.hairline)
                .frame(width: (isHovering || isDragging) ? 2 : 1)
        }
        .frame(width: Self.hitWidth)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovering = hovering
            syncResizeCursor()
        }
        .onDisappear {
            isHovering = false
            endDrag()
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .named("macSplitContainer"))
                .updating($isPressed) { _, pressed, _ in pressed = true }
                .onChanged { value in
                    if !isDragging {
                        isDragging = true
                        isMoving = true
                        syncResizeCursor()
                    }
                    let usable = max(1, totalWidth - Self.hitWidth)
                    let clampedLeft = min(max(minLeftWidth, value.location.x), max(minLeftWidth, usable - minRightWidth))
                    splitFraction = clampedLeft / usable
                }
                .onEnded { _ in endDrag() }
        )
        .onChange(of: isPressed) { _, pressed in
            if !pressed { endDrag() }
        }
        .onTapGesture(count: 2) {
            isMoving = true
            withAnimation(.easeInOut(duration: 0.16)) {
                splitFraction = 0.5
            } completion: {
                isMoving = false
            }
        }
        .help("Drag to resize split pane (double-click to reset 50/50)")
    }
}

/// `.task(id:)` key for the loopback file probe: re-probe on a new path, session mode or Reload.
private struct MacLocalPreviewProbeKey: Hashable {
    let path: String
    let isLoopback: Bool
    let reloadToken: UInt64
}

/// What the loopback probe found for one path (C1-18).
struct MacLocalPreviewFileState: Equatable, Sendable {
    let path: String?
    let exists: Bool
    let safeOpenURL: URL?

    static let none = MacLocalPreviewFileState(path: nil, exists: false, safeOpenURL: nil)

    /// Blocking file-system work; call off the main actor.
    nonisolated static func probe(path: String) -> MacLocalPreviewFileState {
        let exists = FileManager.default.fileExists(atPath: path)
        return MacLocalPreviewFileState(
            path: path,
            exists: exists,
            safeOpenURL: exists ? MacFilePreviewSafety.safeLocalPreviewFileURL(forPath: path) : nil
        )
    }
}

/// Hands a `PDFDocument` parsed off the main actor to it exactly once (C1-17). `PDFDocument` is not
/// `Sendable`; after the hand-over only the main actor touches it.
final class MacParsedPDF: @unchecked Sendable {
    let document: PDFDocument

    private init(document: PDFDocument) {
        self.document = document
    }

    /// Parses up to the 32 MB preview cap on a background thread.
    nonisolated static func parse(_ data: Data) async -> MacParsedPDF? {
        await Task.detached(priority: .userInitiated) {
            PDFDocument(data: data).map(MacParsedPDF.init(document:))
        }.value
    }
}
