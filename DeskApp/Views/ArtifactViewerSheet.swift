import DeskCore
import SwiftUI
import UIKit

struct ArtifactShareItem: Identifiable {
    let id = UUID()
    let fileURL: URL
}

struct ActivityShareSheet: UIViewControllerRepresentable {
    let activityItems: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

struct ArtifactViewerSheet: View {
    @Bindable var store: DeskStore
    let artifact: ArtifactPreview
    @Environment(\.dismiss) private var dismiss
    @Environment(\.deskPalette) private var palette

    @State private var response: ArtifactContentResponse?
    @State private var errorMessage: String?
    @State private var isSealedError: Bool = false
    @State private var isLoading: Bool = true
    @State private var blockedNavigationNote: String?
    @State private var shareItem: ArtifactShareItem?

    private var canShare: Bool {
        guard !isLoading, let response, response.ok else { return false }
        return true
    }

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView("Loading \(artifact.title)...")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorMessage {
                    VStack(spacing: 12) {
                        Image(systemName: isSealedError ? "lock.fill" : "exclamationmark.triangle")
                            .font(.system(size: 30))
                            .foregroundStyle(isSealedError ? palette.inkTertiary : palette.waiting)
                        if isSealedError {
                            Text("Sealed on local Mac")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(palette.inkPrimary)
                        }
                        Text(errorMessage)
                            .font(.system(size: 13.5))
                            .foregroundStyle(palette.inkSecondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let response {
                    switch response.kind {
                    case .markdown:
                        ScrollView {
                            RichMarkdownView(text: response.content ?? "", isLocal: store.isPrivate(artifact, content: response))
                                .padding(16)
                        }
                    case .image:
                        ZoomableDataURLImageView(dataUrl: response.dataUrl)
                    case .html:
                        VStack(spacing: 0) {
                            if let blockedNavigationNote {
                                HStack(spacing: 6) {
                                    Image(systemName: "shield.lefthalf.filled")
                                        .foregroundStyle(palette.accent)
                                    Text(blockedNavigationNote)
                                        .font(.system(size: 11))
                                        .foregroundStyle(palette.inkSecondary)
                                    Spacer()
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(palette.surfaceElevated)
                            }
                            SandboxedArtifactWebView(
                                rawHTML: response.content ?? "",
                                onBlockedNavigation: { urlString in
                                    blockedNavigationNote = "Blocked external navigation: \(urlString)"
                                }
                            )
                        }
                    }
                }
            }
            .background(palette.canvas)
            .navigationTitle(artifact.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        exportAndShare()
                    } label: {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                    .disabled(!canShare)
                    .accessibilityLabel("Share \(artifact.title)")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(item: $shareItem) { item in
                ActivityShareSheet(activityItems: [item.fileURL])
                    .presentationDetents([.medium, .large])
            }
            .task {
                await loadContent()
            }
        }
    }

    private func loadContent() async {
        isLoading = true
        errorMessage = nil
        isSealedError = false
        defer { isLoading = false }
        do {
            let res = try await store.api.readArtifact(id: artifact.id)
            if res.ok {
                response = res
            } else {
                let msg = res.error?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let lower = msg.lowercased()
                isSealedError = lower.contains("sealed") || lower.contains("locked") || lower.contains("local")
                errorMessage = msg.isEmpty ? "Could not load artifact." : msg
            }
        } catch {
            if case DeskAPIError.forbidden(let msg) = error {
                isSealedError = true
                errorMessage = msg.isEmpty ? "This artifact stays sealed on your local Mac." : msg
            } else {
                isSealedError = false
                errorMessage = error.localizedDescription
            }
        }
    }

    private func exportAndShare() {
        guard canShare, let response else { return }
        do {
            let url = try DeskArtifactExporter.exportToTemporaryFile(artifact: artifact, response: response)
            DeskHaptics.light()
            shareItem = ArtifactShareItem(fileURL: url)
        } catch {
            DeskHaptics.warning()
            store.showToast(error.localizedDescription, isError: true)
        }
    }
}

private struct ZoomableDataURLImageView: View {
    let dataUrl: String?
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
        .task(id: dataUrl) {
            decodedImage = decodeDataURLImage(dataUrl)
        }
    }

    private func decodeDataURLImage(_ dataUrl: String?) -> UIImage? {
        guard let dataUrl, let comma = dataUrl.firstIndex(of: ",") else { return nil }
        let base64 = String(dataUrl[dataUrl.index(after: comma)...])
        guard let data = Data(base64Encoded: base64, options: .ignoreUnknownCharacters) else { return nil }
        return UIImage(data: data)
    }
}
