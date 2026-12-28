import AppKit
import DeskCore
import SwiftUI

/// The Files destination: every file worth opening across every project, newest first, with pins on top
/// (Master File Index, JND-148). Its state lives in `store.masterFiles`, so search, filters and loaded files
/// survive a visit to another destination.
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
        VStack(spacing: 0) {
            MacMasterFilesToolbar(files: files)
            MacMasterFilesProjectStrip(store: store)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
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
        } else if files.sections.isEmpty {
            if files.isLoading || files.status == .loading {
                ProgressView("Loading files...")
            } else if files.filter.isEmpty {
                ContentUnavailableView(
                    "No Files Yet",
                    systemImage: "folder",
                    description: Text("Reports, pages, renders and sheets from every project appear here.")
                )
            } else {
                VStack(spacing: 14) {
                    ContentUnavailableView(
                        "No Matching Files",
                        systemImage: "magnifyingglass",
                        description: Text(files.refreshError.map { "Only the loaded files were searched: \($0)" } ?? "Nothing in the index matches these filters.")
                    )
                    .fixedSize(horizontal: false, vertical: true)
                    Button("Clear Filters") { files.clearFilters() }
                }
            }
        } else {
            MacMasterFilesList(store: store)
        }
    }
}

// MARK: - Toolbar

private struct MacMasterFilesToolbar: View {
    @Bindable var files: MasterFileIndexStore
    @Environment(\.deskPalette) private var palette

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(palette.inkTertiary)
                TextField("Search files, projects, paths...", text: $files.searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundStyle(palette.inkPrimary)
                    .onKeyPress(.escape) {
                        guard !files.searchText.isEmpty else { return .ignored }
                        files.searchText = ""
                        return .handled
                    }
                if !files.searchText.isEmpty {
                    Button {
                        files.searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.inkTertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(minWidth: 160, maxWidth: 380)
            .background(palette.canvas, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(palette.hairlineStrong, lineWidth: 1)
            )

            // Beside an open file preview there may be no room for the pills.
            ViewThatFits(in: .horizontal) {
                kindPills
                Picker("Kind", selection: Binding(get: { files.kindFilter }, set: { files.selectKind($0) })) {
                    ForEach(MasterFileKindFilter.allCases) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
            }
            .layoutPriority(1)

            Spacer(minLength: 0)

            if let error = files.refreshError {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.waiting)
                    .help("The list may be out of date: \(error)")
                    .accessibilityLabel("The list may be out of date: \(error)")
            }

            if files.devDriveMounted {
                HStack(spacing: 5) {
                    Circle().fill(palette.working).frame(width: 5.5, height: 5.5)
                    Text("Dev Drive")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(palette.inkSecondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(palette.surfaceElevated, in: Capsule())
                .overlay(Capsule().strokeBorder(palette.hairline, lineWidth: 1))
                .fixedSize()
                .help("The Dev Drive is mounted and its files are in the list")
            }

            Button {
                files.load(rescan: true)
            } label: {
                Group {
                    if files.isLoading {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(palette.inkSecondary)
                    }
                }
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Scan for new files (⌘R)")
            .accessibilityLabel("Refresh files")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(palette.surface)
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.hairline).frame(height: 1)
        }
    }

    private var kindPills: some View {
        HStack(spacing: 2) {
            ForEach(MasterFileKindFilter.allCases) { kind in
                let isSelected = files.kindFilter == kind
                Button {
                    files.selectKind(kind)
                } label: {
                    Text(kind.rawValue)
                        .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? palette.inkPrimary : palette.inkSecondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            isSelected ? palette.surfaceElevated : Color.clear,
                            in: RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(palette.canvas.opacity(0.75), in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: 1)
        )
        .fixedSize()
    }
}

// MARK: - Projects

private struct MacMasterFilesProjectStrip: View {
    let store: DeskStore
    @Environment(\.deskPalette) private var palette

    var body: some View {
        let files = store.masterFiles
        if !files.projects.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 6) {
                    ForEach(files.projects) { project in
                        pill(project, files: files)
                    }
                }
                .padding(.horizontal, 16)
            }
            .frame(height: 42)
            .overlay(alignment: .bottom) {
                Rectangle().fill(palette.hairline).frame(height: 1)
            }
        }
    }

    private func pill(_ project: MasterFileProject, files: MasterFileIndexStore) -> some View {
        let isSelected = files.selectedProject == project.name
        let pinTitle = project.pinned ? "Unpin Project" : "Pin Project"
        return HStack(spacing: 6) {
            Button {
                togglePin(project)
            } label: {
                Image(systemName: project.pinned ? "pin.fill" : "pin")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(project.pinned ? palette.accent : palette.inkTertiary)
                    .frame(width: 14, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(files.savingPinTargets.contains(project.name))
            .help(pinTitle)
            .accessibilityLabel("\(pinTitle) \(project.name)")

            Button {
                files.toggleProject(project.name)
            } label: {
                HStack(spacing: 5) {
                    Text(project.name)
                        .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? palette.inkPrimary : palette.inkSecondary)
                        .lineLimit(1)
                    Text("\(project.count)")
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(palette.inkTertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
        .padding(.leading, 7)
        .padding(.trailing, 10)
        .padding(.vertical, 3.5)
        .background(isSelected ? palette.accent.opacity(0.16) : palette.surface, in: Capsule())
        .overlay(
            Capsule().strokeBorder(isSelected ? palette.accent.opacity(0.5) : palette.hairline, lineWidth: 1)
        )
        .contextMenu {
            Button(pinTitle) { togglePin(project) }
        }
    }

    private func togglePin(_ project: MasterFileProject) {
        Task {
            if let error = await store.masterFiles.toggleProjectPin(project) {
                store.showToast(error, isError: true)
            }
        }
    }
}

// MARK: - List

private struct MacMasterFilesList: View {
    let store: DeskStore
    @Environment(\.deskPalette) private var palette
    @State private var showsAllPinned = false

    /// A pinned project can hold hundreds of files, which would push this week's work far down.
    private static let pinnedPreviewCount = 12

    var body: some View {
        let files = store.masterFiles
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 1) {
                ForEach(files.sections) { section in
                    let isShortened = section.kind == .pinned && !showsAllPinned
                    Section {
                        ForEach(isShortened ? Array(section.items.prefix(Self.pinnedPreviewCount)) : section.items) { item in
                            MacMasterFileRow(
                                item: item,
                                isSavingPin: files.savingPinTargets.contains(item.path),
                                isOnThisMac: store.isLocalLoopbackSession,
                                onOpen: { open(item) },
                                onTogglePin: { togglePin(item) },
                                onReveal: { reveal(item) }
                            )
                        }
                        if section.kind == .pinned, section.items.count > Self.pinnedPreviewCount {
                            footerButton(showsAllPinned ? "Show fewer" : "Show all \(section.items.count) pinned") {
                                showsAllPinned.toggle()
                            }
                        }
                    } header: {
                        HStack(spacing: 6) {
                            Text(section.title)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(palette.inkSecondary)
                            Text("\(section.items.count)")
                                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                                .foregroundStyle(palette.inkTertiary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.top, 14)
                        .padding(.bottom, 4)
                        .accessibilityAddTraits(.isHeader)
                    }
                }

                if files.hasMore {
                    footerButton("Load more (\(files.visibleCount) of \(files.totalCount))") {
                        files.loadMore()
                    }
                    .disabled(files.isLoading)
                    .padding(.top, 8)
                } else if files.isIncomplete {
                    Text("Some files are missing: the last scan could not cover every folder.")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.inkTertiary)
                        .padding(10)
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 24)
        }
    }

    private func footerButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(palette.accent)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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

    private func togglePin(_ item: MasterFileItem) {
        Task {
            if let error = await store.masterFiles.toggleFilePin(item) {
                store.showToast(error, isError: true)
            }
        }
    }
}

private struct MacMasterFileRow: View {
    let item: MasterFileItem
    let isSavingPin: Bool
    /// The index describes this Mac. For a remote server the same path here could be another file.
    let isOnThisMac: Bool
    let onOpen: () -> Void
    let onTogglePin: () -> Void
    let onReveal: () -> Void

    @Environment(\.deskPalette) private var palette
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            // Not a Button: on macOS a Button takes the mouse and the row could not be dragged out.
            HStack(spacing: 10) {
                Image(systemName: item.kind.symbolName)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(kindColor)
                    .frame(width: 22)

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    HStack(spacing: 6) {
                        if !item.project.isEmpty {
                            Text(item.project)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(palette.inkSecondary)
                                .lineLimit(1)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(palette.surfaceMuted, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        }
                        Text(MasterFileIndexFormatter.detailLabel(for: item))
                            .font(.system(size: 10.5).monospacedDigit())
                            .foregroundStyle(palette.inkTertiary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpen)
            .onDrag { dragProvider }
            .help(helpText)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, onOpen)

            Button(action: onTogglePin) {
                Image(systemName: item.pinned ? "pin.fill" : "pin")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(item.isFilePinned ? palette.accent : palette.inkTertiary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(item.pinned || isHovered ? 1 : 0.35)
            .disabled(isSavingPin)
            .help(pinTitle)
            .accessibilityLabel("\(pinTitle) \(item.name)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            isHovered ? palette.surfaceElevated : Color.clear,
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
        .onHover { isHovered = $0 }
        .contextMenu {
            if item.previewable {
                Button("Open in Desk", action: onOpen)
            }
            if isOnThisMac {
                Button("Reveal in Finder", action: onReveal)
            }
            // A remote server lists files only after an unlock, so their paths count as private.
            Button("Copy Path") {
                DeskMacClipboard.copy(item.path, isLocal: !isOnThisMac)
                MacCopiedPill.shared.show()
            }
            Divider()
            Button(pinTitle, action: onTogglePin)
        }
    }

    private var helpText: String {
        if item.previewable { return item.path }
        return item.path + "\nDesk cannot preview this file." + (isOnThisMac ? " Click to show it in Finder." : "")
    }

    private var pinTitle: String {
        if item.isFilePinned { return "Unpin File" }
        return item.pinned ? "Pin File (its project is pinned)" : "Pin File"
    }

    /// The file itself, for Safari, Finder or any other app. Empty when the file is on another Mac.
    private var dragProvider: NSItemProvider {
        guard isOnThisMac, FileManager.default.fileExists(atPath: item.path) else { return NSItemProvider() }
        return NSItemProvider(object: URL(fileURLWithPath: item.path) as NSURL)
    }

    private var kindColor: Color {
        switch item.kind {
        case .html: return palette.voiceActive
        case .markdown, .deck: return palette.accent
        case .image, .spreadsheet: return palette.working
        case .pdf: return palette.blocked
        case .folder, .other: return palette.inkSecondary
        }
    }
}
