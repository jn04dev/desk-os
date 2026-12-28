import AppKit
import DeskCore
import SwiftUI

/// One Space artifact, opened from the artifact strip of the Feed.
struct MacArtifactPreviewSheet: View {
    let store: DeskStore
    let artifact: ArtifactPreview

    @Environment(\.deskPalette) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var loadedContent: ArtifactContentResponse?
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var blockedNavigationNote: String?
    @State private var loadGeneration: UInt64 = 0

    var body: some View {
        preview
            .frame(minWidth: 680, idealWidth: 860, minHeight: 480, idealHeight: 640)
            .task(id: artifact.id) {
                await loadArtifact()
            }
            // A link in the artifact opens in the split preview behind this sheet.
            .onChange(of: store.activeFilePreviewRequest) { _, request in
                if request != nil { dismiss() }
            }
            // A privacy lock takes private content off the screen at once.
            .onChange(of: store.privateContentRevision) { _, _ in
                dismiss()
            }
    }

    private var preview: some View {
        let canShareCurrent = !isLoading && loadedContent?.ok == true

        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(artifact.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                    .lineLimit(1)
                Text(artifact.relativePath)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(palette.inkTertiary)
                    .lineLimit(1)
                Spacer()

                MacArtifactShareButton(isEnabled: canShareCurrent) { anchorView in
                    presentSharePicker(from: anchorView)
                }
                .frame(width: 68, height: 24)
                .help("Share \(artifact.title)")

                Button {
                    Task { await saveCopy() }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.down.doc")
                            .font(.system(size: 11, weight: .semibold))
                        Text("Save")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(canShareCurrent ? palette.inkPrimary : palette.inkTertiary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(palette.surfaceElevated, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(palette.hairline, lineWidth: 1)
                    )
                }
                .buttonStyle(MacScalePressButtonStyle())
                .disabled(!canShareCurrent)
                .help("Save a copy of \(artifact.title)")

                Button {
                    Task { await loadArtifact() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.inkSecondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help("Reload artifact")

                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(palette.surface)
            .overlay(alignment: .bottom) {
                Rectangle().fill(palette.hairline).frame(height: 1)
            }

            Group {
                if isLoading {
                    ProgressView("Loading artifact...")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorMessage {
                    VStack(spacing: 12) {
                        Image(systemName: artifact.local ? "lock.shield" : "exclamationmark.triangle")
                            .font(.system(size: 28))
                            .foregroundStyle(artifact.local ? palette.inkSecondary : palette.accent)
                        Text(errorMessage)
                            .font(.system(size: 13))
                            .foregroundStyle(palette.inkSecondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 400)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let content = loadedContent {
                    switch content.kind {
                    case .markdown:
                        ScrollView {
                            MacRichMarkdownView(text: content.content ?? "", isLocal: store.isPrivate(artifact, content: content))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(24)
                        }
                    case .image:
                        MacZoomableImageView(dataUrl: content.dataUrl)
                    case .html:
                        VStack(spacing: 0) {
                            if let blockedNavigationNote {
                                HStack(spacing: 7) {
                                    Image(systemName: "shield.lefthalf.filled")
                                        .foregroundStyle(palette.accent)
                                    Text(blockedNavigationNote)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(palette.inkSecondary)
                                        .lineLimit(1)
                                    Spacer()
                                    Button("Dismiss") {
                                        self.blockedNavigationNote = nil
                                    }
                                    .font(.system(size: 11))
                                    .buttonStyle(.plain)
                                    .foregroundStyle(palette.inkTertiary)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 6)
                                .background(palette.surfaceElevated)
                                .overlay(alignment: .bottom) {
                                    Rectangle().fill(palette.hairline).frame(height: 1)
                                }
                            }

                            MacSandboxedArtifactWebView(
                                rawHTML: content.content ?? "",
                                onBlockedNavigation: { note in
                                    blockedNavigationNote = note.hasPrefix("HTML sandbox")
                                        ? note
                                        : "Blocked external navigation: \(note)"
                                }
                            )
                        }
                    }
                } else {
                    Color.clear
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .background(palette.canvas)
    }

    private func loadArtifact() async {
        loadGeneration &+= 1
        let myGen = loadGeneration

        blockedNavigationNote = nil
        loadedContent = nil
        errorMessage = nil

        isLoading = true
        defer {
            if loadGeneration == myGen {
                isLoading = false
            }
        }
        do {
            let res = try await store.api.readArtifact(id: artifact.id)
            guard !Task.isCancelled, loadGeneration == myGen else { return }
            if res.ok {
                loadedContent = res
            } else {
                errorMessage = res.error ?? "Artifact content could not be loaded."
            }
        } catch DeskAPIError.forbidden {
            guard !Task.isCancelled, loadGeneration == myGen else { return }
            errorMessage = "Sealed on local Mac"
        } catch {
            guard !Task.isCancelled, loadGeneration == myGen else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func presentSharePicker(from anchorView: NSView) {
        guard let content = loadedContent, content.ok else { return }
        do {
            let fileURL = try DeskArtifactExporter.exportToTemporaryFile(artifact: artifact, response: content)
            let picker = NSSharingServicePicker(items: [fileURL])
            picker.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: .minY)
        } catch {
            store.showToast(error.localizedDescription, isError: true)
        }
    }

    private func saveCopy() async {
        do {
            let content: ArtifactContentResponse
            if let loaded = loadedContent, loaded.ok {
                content = loaded
            } else {
                content = try await store.api.readArtifact(id: artifact.id)
            }
            let tempURL = try DeskArtifactExporter.exportToTemporaryFile(artifact: artifact, response: content)
            let panel = NSSavePanel()
            panel.nameFieldStringValue = tempURL.lastPathComponent
            panel.canCreateDirectories = true
            let result = panel.runModal()
            guard result == .OK, let destURL = panel.url else { return }
            let data = try Data(contentsOf: tempURL)
            try data.write(to: destURL, options: .atomic)
            store.showToast("Saved \(destURL.lastPathComponent)")
        } catch {
            store.showToast(error.localizedDescription, isError: true)
        }
    }
}

private struct MacZoomableImageView: View {
    let dataUrl: String?
    @Environment(\.deskPalette) private var palette
    @State private var decodedImage: NSImage?
    @State private var scale: CGFloat = 1.0
    @State private var baseScale: CGFloat = 1.0

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Spacer()
                Button {
                    scale = max(0.5, scale - 0.25)
                    baseScale = scale
                } label: {
                    Image(systemName: "minus.magnifyingglass")
                        .font(.system(size: 12))
                }
                .buttonStyle(.plain)

                Button("\(Int(scale * 100))%") {
                    scale = 1.0
                    baseScale = 1.0
                }
                .font(.system(size: 11, design: .monospaced).monospacedDigit())
                .buttonStyle(.plain)

                Button {
                    scale = min(5.0, scale + 0.25)
                    baseScale = scale
                } label: {
                    Image(systemName: "plus.magnifyingglass")
                        .font(.system(size: 12))
                }
                .buttonStyle(.plain)
            }
            .foregroundStyle(palette.inkSecondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(palette.surfaceElevated)
            .overlay(alignment: .bottom) {
                Rectangle().fill(palette.hairline).frame(height: 1)
            }

            GeometryReader { geo in
                ScrollView([.horizontal, .vertical]) {
                    if let image = decodedImage {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(width: max(200, geo.size.width * 0.92 * scale))
                            .frame(minWidth: geo.size.width, minHeight: geo.size.height)
                            .gesture(
                                MagnificationGesture()
                                    .onChanged { value in
                                        scale = min(5.0, max(0.5, baseScale * value))
                                    }
                                    .onEnded { _ in
                                        baseScale = scale
                                    }
                            )
                            .onTapGesture(count: 2) {
                                withAnimation(.easeOut(duration: 0.18)) {
                                    scale = scale > 1.2 ? 1.0 : 2.2
                                    baseScale = scale
                                }
                            }
                    } else {
                        ContentUnavailableView("Image Unavailable", systemImage: "photo")
                            .frame(width: geo.size.width, height: geo.size.height)
                    }
                }
            }
        }
        .task(id: dataUrl) {
            scale = 1.0
            baseScale = 1.0
            decodedImage = decodeDataURLImage(dataUrl)
        }
    }

    private func decodeDataURLImage(_ dataUrl: String?) -> NSImage? {
        guard let dataUrl, let comma = dataUrl.firstIndex(of: ",") else { return nil }
        let base64 = String(dataUrl[dataUrl.index(after: comma)...])
        guard let data = Data(base64Encoded: base64, options: .ignoreUnknownCharacters) else { return nil }
        return NSImage(data: data)
    }
}

/// Native macOS toolbar Share button that anchors `NSSharingServicePicker` directly to its `NSButton`.
private struct MacArtifactShareButton: NSViewRepresentable {
    let isEnabled: Bool
    let onShare: (NSView) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onShare: onShare)
    }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(title: "Share", target: context.coordinator, action: #selector(Coordinator.clicked(_:)))
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: "Share")
        button.imagePosition = .imageLeading
        button.isEnabled = isEnabled
        return button
    }

    func updateNSView(_ nsView: NSButton, context: Context) {
        context.coordinator.onShare = onShare
        nsView.isEnabled = isEnabled
    }

    final class Coordinator: NSObject {
        var onShare: (NSView) -> Void

        init(onShare: @escaping (NSView) -> Void) {
            self.onShare = onShare
        }

        @MainActor
        @objc func clicked(_ sender: NSButton) {
            onShare(sender)
        }
    }
}
