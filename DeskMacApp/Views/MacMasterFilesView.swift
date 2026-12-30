import AppKit
import DeskCore
import SwiftUI

/// The File Map destination: every file worth opening across every project, on the File Map (JND-188) with its
/// Index (Master File Index, JND-148). Its state lives in `store.masterFiles`, so the map, search and loaded
/// files survive a visit to another destination.
struct MacMasterFilesView: View {
    let store: DeskStore

    @Environment(\.deskPalette) private var palette
    @Environment(\.deskSurfaceVisibility) private var surfaceVisibility

    private var files: MasterFileIndexStore { store.masterFiles }

    /// Loads again when the view comes back on screen and after everything was dropped or unlocked.
    private struct LoadKey: Equatable {
        let isOnScreen: Bool
        let isLocalUnlocked: Bool
        let resetRevision: UInt64
    }

    var body: some View {
        let _ = DeskBodyRunCounter.tick("MacMasterFilesView")
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.canvas)
            .task(id: LoadKey(
                isOnScreen: surfaceVisibility.isOnScreen,
                isLocalUnlocked: store.isLocalUnlocked,
                resetRevision: files.resetRevision
            )) {
                if surfaceVisibility.isOnScreen { files.load() }
            }
    }

    @ViewBuilder
    private var content: some View {
        if let notice = files.status.notice {
            VStack(spacing: 14) {
                ContentUnavailableView(
                    notice.title,
                    systemImage: files.status == .locked ? "lock" : "folder.badge.questionmark",
                    description: Text(notice.detail)
                )
                .fixedSize(horizontal: false, vertical: true)
                Button("Try Again") { files.load() }
                    .disabled(files.isLoading)
            }
        } else if files.map.scene.projects.isEmpty {
            if files.isLoading || files.status == .loading {
                ProgressView("Loading File Map...")
            } else {
                VStack(spacing: 14) {
                    ContentUnavailableView(
                        "No Files Yet",
                        systemImage: "folder",
                        description: Text("Reports, pages, renders and sheets from every project appear here.")
                    )
                    .fixedSize(horizontal: false, vertical: true)
                    Button("Refresh") { files.load(rescan: true) }
                }
            }
        } else {
            FileMapView(files: files, actions: actions)
        }
    }

    // MARK: - What the map asks for

    /// The index describes this Mac. For a remote server the same path here could be another file. What leaves the
    /// app asks again when it is used, because the map keeps these while the server changes.
    private var actions: FileMapActions {
        let isOnThisMac = store.isLocalLoopbackSession
        return FileMapActions(
            open: open,
            togglePin: { item in report { await files.toggleFilePin(item) } },
            toggleProjectPin: { project in report { await files.toggleProjectPin(project) } },
            isSavingPin: { files.savingPinTargets.contains($0) },
            // A remote server lists files only after an unlock, so their paths count as private.
            copyPath: {
                DeskMacClipboard.copy($0.path, isLocal: !store.isLocalLoopbackSession)
                MacCopiedPill.shared.show()
            },
            reveal: isOnThisMac ? { reveal($0) } : nil,
            // The file itself, for Safari, Finder or any other app.
            dragProvider: isOnThisMac ? { item in
                guard store.isLocalLoopbackSession, FileManager.default.fileExists(atPath: item.path) else { return NSItemProvider() }
                return NSItemProvider(object: URL(fileURLWithPath: item.path) as NSURL)
            } : nil
        )
    }

    private func open(_ item: MasterFileItem) {
        if item.previewable {
            _ = store.openFileLink(URL(fileURLWithPath: item.path))
        } else {
            reveal(item)
        }
    }

    private func reveal(_ item: MasterFileItem) {
        guard store.isLocalLoopbackSession, FileManager.default.fileExists(atPath: item.path) else {
            store.showToast("\(item.name) is not available on this Mac.", isError: true)
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)])
    }

    private func report(_ change: @escaping @MainActor () async -> String?) {
        Task { if let error = await change() { store.showToast(error, isError: true) } }
    }
}
