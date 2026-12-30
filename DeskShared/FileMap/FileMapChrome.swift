import DeskCore
import SwiftUI

#if os(macOS)
private let barButtonHeight: CGFloat = 36
#else
private let barButtonHeight: CGFloat = 40
#endif

// MARK: - Top

/// Title, search, filters and tools over the map. What does not fit goes in this order: the title, the filters
/// (they become one menu, or a row of their own in a narrow window), the words on the buttons.
struct FileMapHeader: View {
    @Bindable var files: MasterFileIndexStore
    let actions: FileMapActions
    let ink: FileMapInk
    @Binding var panel: FileMapPanel?
    @FocusState.Binding var focus: FileMapFocus?

    private var map: FileMapStore { files.map }

    var body: some View {
        let width = map.viewport.width
        Group {
            if width >= 900 {
                HStack(spacing: 12) {
                    if width >= 1380 { title }
                    HStack(spacing: 6) {
                        search.frame(minWidth: 170, maxWidth: 256)
                        if width >= 1220 { chips } else { filterMenu }
                    }
                    .padding(4)
                    .fileMapGlass(ink, "search")
                    Spacer(minLength: 0)
                    tools(showsWords: true, showsKeys: width >= 1500)
                }
                .padding(.top, 26)
                .padding(.leading, 30)
                .padding(.trailing, 16)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        search.padding(4).fileMapGlass(ink, "search")
                        tools(showsWords: width >= 760, showsKeys: false)
                    }
                    ScrollView(.horizontal, showsIndicators: false) { chips.padding(4) }
                        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 620)
                        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                        .fileMapGlass(ink, "filters")
                }
                .padding(.top, 10)
                .padding(.horizontal, 10)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var title: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("File Map").font(.system(size: 17, weight: .semibold)).foregroundStyle(ink.ink)
            Text("\(FileMapFormat.files(files.totalCount)) in \(FileMapFormat.count(map.scene.projects.count, "project"))")
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(ink.ink2)
        }
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, 13)
        .padding(.vertical, 5)
        .fileMapGlass(ink, "title")
        .accessibilityElement(children: .combine)
    }

    private var search: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").font(.system(size: 13, weight: .medium)).foregroundStyle(ink.ink2)
            TextField("Search files", text: $files.searchText)
                .textFieldStyle(.plain)
                .font(.system(size: Self.searchTextSize))
                .foregroundStyle(ink.ink)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
                #endif
                .focused($focus, equals: .search)
                .onSubmit { if map.optics.isWide || !map.isIndexOpen { map.nextHit() } }
                .onKeyPress(.escape) {
                    if files.searchText.isEmpty { focus = .map } else { files.searchText = "" }
                    return .handled
                }
                .accessibilityLabel("Search files by title, project, folder or category")
                .accessibilityIdentifier("filemap.search")
            if !files.searchText.isEmpty {
                Button { files.searchText = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(ink.ink2)
                        .contentShape(Rectangle().inset(by: -10))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            } else if map.viewport.width >= 900 {
                FileMapKeyCap(key: "/", isOn: false, ink: ink)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: barButtonHeight)
        .background(ink.muted, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    #if os(macOS)
    private static let searchTextSize: CGFloat = 13
    #else
    private static let searchTextSize: CGFloat = 16
    #endif

    private var chips: some View {
        HStack(spacing: 2) {
            ForEach(FileMapFilter.allCases) { filter in
                let isOn = map.filter == filter
                Button(filter.rawValue) { choose(filter) }
                    .buttonStyle(FileMapButtonStyle(ink: ink, role: .quiet, isOn: isOn, height: barButtonHeight))
                    .fixedSize()
                    .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Filter files")
    }

    private var filterMenu: some View {
        Menu {
            Picker("Filter files", selection: Binding(get: { map.filter }, set: { choose($0) })) {
                ForEach(FileMapFilter.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 5) {
                Text(map.filter.rawValue)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(FileMapButtonStyle(ink: ink, role: .quiet, isOn: map.filter != .all, height: barButtonHeight))
        .fixedSize()
        .accessibilityLabel("Filter files")
        .accessibilityValue(map.filter.rawValue)
    }

    private func choose(_ filter: FileMapFilter) {
        actions.tick()
        files.selectMapFilter(filter)
    }

    // MARK: Tools

    private func tools(showsWords: Bool, showsKeys: Bool) -> some View {
        func button(
            _ title: String, _ symbol: String, key: String?, isOn: Bool, action: @escaping () -> Void
        ) -> some View {
            Button {
                actions.tick()
                action()
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: symbol).font(.system(size: 14))
                    if showsWords { Text(title) }
                    if showsKeys, let key { FileMapKeyCap(key: key, isOn: isOn, ink: ink) }
                }
            }
            .buttonStyle(FileMapButtonStyle(ink: ink, role: .quiet, isOn: isOn, height: barButtonHeight))
            .fixedSize()
            .help(key.map { "\(title) (\($0))" } ?? title)
            .accessibilityLabel(title)
            .accessibilityAddTraits(isOn ? .isSelected : [])
        }
        return HStack(spacing: showsWords ? 2 : 0) {
            if let error = files.refreshError {
                Button { map.showToast("The list may be out of date: \(error)", seconds: 6) } label: {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 13)).foregroundStyle(ink.pin)
                }
                .buttonStyle(FileMapButtonStyle(ink: ink, role: .quiet, height: barButtonHeight))
                .help("The list may be out of date: \(error)")
                .accessibilityLabel("The list may be out of date: \(error)")
            }
            button("Index", "list.bullet", key: "I", isOn: map.isIndexOpen) { map.setIndexOpen(!map.isIndexOpen) }
                .accessibilityIdentifier("filemap.index.toggle")
            button(FileMapCopy.editBtn.text, "pencil", key: "E", isOn: map.isEditing) { map.isEditing.toggle() }
            button(FileMapCopy.layoutBtn.text, "square.grid.2x2", key: "L", isOn: panel == .layout) { panel = .layout }
                .popover(isPresented: isShown(.layout), arrowEdge: .bottom) {
                    FileMapLayoutPanel(map: map, ink: ink).presentationCompactAdaptation(.popover)
                }
            button("Names", "info.circle", key: nil, isOn: panel == .names) { panel = .names }
                .popover(isPresented: isShown(.names), arrowEdge: .bottom) {
                    FileMapNamesPanel(map: map, ink: ink).presentationCompactAdaptation(.popover)
                }
            #if os(macOS)
            Button { files.load(rescan: true) } label: {
                if files.isLoading {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "arrow.clockwise").font(.system(size: 13, weight: .medium))
                }
            }
            .buttonStyle(FileMapButtonStyle(ink: ink, role: .quiet, height: barButtonHeight))
            .help("Scan for new files (⌘R)")
            .accessibilityLabel("Refresh File Map")
            #endif
        }
        .padding(4)
        .fileMapGlass(ink, "tools")
    }

    private func isShown(_ kind: FileMapPanel) -> Binding<Bool> {
        Binding(get: { panel == kind }, set: { if !$0, panel == kind { panel = nil } })
    }
}

// MARK: - Bottom

struct FileMapBottomBar: View {
    let files: MasterFileIndexStore
    let actions: FileMapActions
    let ink: FileMapInk

    var body: some View {
        let map = files.map, width = map.viewport.width
        let covered = map.optics.isWide && map.isIndexOpen ? 12 + FileMapOptics.indexWidth : 0
        if map.optics.stacksBars {
            VStack(alignment: .trailing, spacing: 8) {
                FileMapDock(files: files, actions: actions, ink: ink, fillsWidth: true)
                FileMapZoomBar(map: map, ink: ink, showsKeys: false)
            }
            .padding(.leading, covered + 10)
            .padding(.trailing, 10)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, alignment: .trailing)
        } else {
            // One row, so the bars can never lie over each other.
            HStack(spacing: 12) {
                if width >= 1280, !map.isIndexOpen { FileMapLegend(map: map, ink: ink) }
                Spacer(minLength: 0)
                FileMapDock(files: files, actions: actions, ink: ink, fillsWidth: false)
                Spacer(minLength: 0)
                FileMapZoomBar(map: map, ink: ink, showsKeys: width - covered >= 1120)
            }
            .padding(.leading, covered + (map.optics.isWide ? 30 : 10))
            .padding(.trailing, map.optics.isWide ? 16 : 10)
            .padding(.bottom, 14)
        }
    }
}

/// One bar: the search result, else edit mode, else the selected file, else the project in view.
private struct FileMapDock: View {
    let files: MasterFileIndexStore
    let actions: FileMapActions
    let ink: FileMapInk
    let fillsWidth: Bool

    private var map: FileMapStore { files.map }

    var body: some View {
        if let hits = map.hits {
            let projects = Set(hits.compactMap { map.scene.file($0)?.spot.project }).count
            bar(hits.isEmpty ? "No matches" : "\(FileMapFormat.count(hits.count, "match")) in \(FileMapFormat.count(projects, "project"))") {
                if hits.count > 1 || (hits.count == 1 && map.hitStep == nil) {
                    button(map.hitStep != nil ? "Next" : (hits.count > 1 ? "Go to first" : "Go to file"), .primary) { map.nextHit() }
                }
                button("Clear") { files.clearFilters() }
            }
        } else if map.isEditing {
            bar(FileMapCopy.editBar.text) {
                button(FileMapCopy.newProjectBtn.text) { map.dialog = .newProject }
                button(FileMapCopy.resetBtn.text) { map.dialog = .reset }
                button(FileMapCopy.doneBtn.text, .primary) { map.isEditing = false }
            }
        } else if let file = map.selectedPath.flatMap(map.scene.file) {
            let isPinned = file.item.isFilePinned
            bar(file.name(auto: map.usesAutoNames)) {
                button(isPinned ? "Pinned" : "Pin", isPinned ? .destructive : .plain) { actions.togglePin(file.item) }
                    .disabled(files.savingPinTargets.contains(file.id))
                    .accessibilityLabel(isPinned ? "Unpin File" : "Pin File")
                button(FileMapCopy.moveBtn.text) { map.dialog = .move(file.id) }
                button("Preview", .primary) { actions.open(file.item) }
                Button { map.select(file: nil) } label: { Image(systemName: "xmark").font(.system(size: 12, weight: .semibold)) }
                    .buttonStyle(FileMapButtonStyle(ink: ink, role: .quiet, height: barButtonHeight))
                    .accessibilityLabel("Clear selection")
            }
        } else if let node = map.focusedNode, let project = map.scene.project(node.id) {
            bar(project.name) {
                if let name = project.indexName {
                    button(project.isPinned ? "Pinned" : "Pin", project.isPinned ? .destructive : .plain) {
                        actions.toggleProjectPin(MasterFileProject(name: name, pinned: project.isPinned))
                    }
                    .disabled(files.savingPinTargets.contains(name))
                    .accessibilityLabel(project.isPinned ? "Unpin Project" : "Pin Project")
                }
                button("All projects") { map.showHome() }
            }
        }
    }

    private func bar(_ title: String, @ViewBuilder buttons: () -> some View) -> some View {
        HStack(spacing: 5) {
            Text(title)
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .foregroundStyle(ink.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: fillsWidth ? .infinity : 240, alignment: .leading)
                .fixedSize(horizontal: !fillsWidth && title.count < 28, vertical: false)
                .padding(.trailing, 4)
            HStack(spacing: 5, content: buttons).fixedSize().layoutPriority(1)
        }
        .padding(4)
        .padding(.leading, 9)
        .fileMapGlass(ink, "dock")
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("filemap.dock")
    }

    private func button(_ title: String, _ role: FileMapButtonStyle.Role = .plain, action: @escaping () -> Void) -> some View {
        Button(title) {
            actions.tick()
            action()
        }
        .buttonStyle(FileMapButtonStyle(ink: ink, role: role, height: barButtonHeight))
    }
}

private struct FileMapZoomBar: View {
    let map: FileMapStore
    let ink: FileMapInk
    let showsKeys: Bool

    var body: some View {
        HStack(spacing: 0) {
            if showsKeys, !map.board.nodes.isEmpty {
                let focused = map.focusedNode?.id
                ForEach(map.board.nodes.prefix(9)) { node in
                    let name = map.scene.project(node.id)?.name ?? ""
                    Button(node.spot) { map.frame(project: node.id) }
                        .buttonStyle(FileMapButtonStyle(ink: ink, role: .quiet, isOn: focused == node.id))
                        .help(name)
                        .accessibilityLabel("Zoom to \(name)")
                }
                Rectangle().fill(ink.line).frame(width: 1, height: 20).padding(.horizontal, 5)
            }
            Button { map.zoomStep(in: false) } label: { Image(systemName: "minus") }
                .accessibilityLabel("Zoom out")
            Text("\(Int((map.camera.zoom * 100).rounded()))%")
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(ink.ink2)
                .frame(minWidth: 42)
                .accessibilityLabel("Zoom level")
                .accessibilityValue("\(Int((map.camera.zoom * 100).rounded()))%")
            Button { map.zoomStep(in: true) } label: { Image(systemName: "plus") }
                .accessibilityLabel("Zoom in")
            Button("Fit all") { map.fitAll() }
        }
        .buttonStyle(FileMapButtonStyle(ink: ink, role: .quiet, height: barButtonHeight))
        .fixedSize()
        .padding(4)
        .fileMapGlass(ink, "zoom")
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Zoom")
    }
}

private struct FileMapLegend: View {
    let map: FileMapStore
    let ink: FileMapInk

    var body: some View {
        if map.hits == nil, !map.isEditing, map.selectedPath == nil, map.focusedNode == nil {
            HStack(spacing: 16) {
                HStack(spacing: 6) {
                    FileMapNewDot(ink: ink)
                    Text("Changed in the last 48h")
                }
                HStack(spacing: 6) {
                    FileMapPinBadge(ink: ink)
                    Text("Pinned")
                }
                HStack(spacing: 6) {
                    FileMapTag(text: "index.html", ink: ink)
                    Text("Auto-named")
                }
                Text(FileMapCopy.legendDrag.text)
            }
            .font(.system(size: 12))
            .foregroundStyle(ink.ink2)
            .fixedSize()
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(ink.paper.opacity(0.85), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .fileMapProbed("legend")
            .allowsHitTesting(false)
        }
    }
}

struct FileMapToastView: View {
    let map: FileMapStore
    let ink: FileMapInk
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let toast = map.toast, map.drag == nil {
                HStack(spacing: 12) {
                    Text(toast.text)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(ink.hubInk)
                        .lineLimit(3)
                    if let action = toast.action {
                        Button((action == .undo ? FileMapCopy.undoBtn : .redoBtn).text) {
                            if action == .undo { map.undo() } else { map.redo() }
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(ink.hub)
                        .padding(.horizontal, 12)
                        .frame(height: 32)
                        .background(ink.hubInk, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .fixedSize()
                    }
                }
                .padding(.leading, 15)
                .padding(.trailing, toast.action == nil ? 15 : 7)
                .padding(.vertical, toast.action == nil ? 9 : 6)
                .background(ink.hub, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .shadow(color: ink.shadow, radius: 9, y: 5)
                .fileMapProbed("toast")
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)))
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("filemap.toast")
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, map.optics.stacksBars ? 122 : 72)
        .animation(.easeOut(duration: 0.18), value: map.toast)
        .task(id: map.toast?.id) {
            guard let toast = map.toast else { return }
            AccessibilityNotification.Announcement(toast.text).post()
            try? await Task.sleep(for: .seconds(toast.seconds))
            if !Task.isCancelled { map.hideToast(toast.id) }
        }
    }
}

// MARK: - Layout and Names

struct FileMapLayoutPanel: View {
    let map: FileMapStore
    let ink: FileMapInk

    var body: some View {
        let placement = map.edits.placement
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text(FileMapCopy.layoutTitle.text).font(.system(size: 15, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    Button(FileMapCopy.undoBtn.text) { map.undo() }.disabled(!map.canUndo)
                    Button(FileMapCopy.redoBtn.text) { map.redo() }.disabled(!map.canRedo)
                }
                heading(FileMapCopy.formatLabel.text)
                HStack(spacing: 7) {
                    format(.grid, .fmtGrid, "square.grid.3x2")
                    format(.row, .fmtRow, "rectangle.split.3x1")
                    format(.col, .fmtCol, "rectangle.split.1x2")
                }
                if placement.format == .own {
                    note(FileMapCopy.ownNote.text)
                } else if !map.isInOriginalOrder {
                    Button(FileMapCopy.orderBtn.text) { map.restoreOrder() }
                }
                heading(FileMapCopy.placeLabel.text)
                // Closures in `set:`, here and above: the compiler of CI's test job (Swift 6.2.4) crashes on `set: map.setSnap`.
                Picker(FileMapCopy.placeLabel.text, selection: Binding(get: { placement.snap }, set: { map.setSnap($0) })) {
                    Text(FileMapCopy.snapOn.text).tag(true)
                    Text(FileMapCopy.snapOff.text).tag(false)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                note((placement.snap ? FileMapCopy.snapOnNote : .snapOffNote).text)
                Rectangle().fill(ink.line).frame(height: 1).padding(.vertical, 4)
                #if os(macOS)
                note(FileMapCopy.dragHint.text)
                note(FileMapCopy.keysHint.text)
                #else
                note(FileMapCopy.holdHint.text)
                #endif
                note(FileMapCopy.deviceNote.text)
            }
            .padding(18)
        }
        .scrollBounceBehavior(.basedOnSize)
        .buttonStyle(FileMapButtonStyle(ink: ink))
        .foregroundStyle(ink.ink)
        .frame(width: 330)
        .frame(maxHeight: 480)
        .fixedSize(horizontal: false, vertical: true)
        .background(ink.card)
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(.system(size: 12, weight: .semibold)).foregroundStyle(ink.ink2).padding(.top, 6)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 12.5)).foregroundStyle(ink.ink2).fixedSize(horizontal: false, vertical: true)
    }

    private func format(_ kind: FileMapFormatKind, _ name: FileMapCopy, _ symbol: String) -> some View {
        let isOn = map.edits.placement.format == kind
        return Button { map.setFormat(kind) } label: {
            VStack(spacing: 7) {
                Image(systemName: symbol).font(.system(size: 20))
                Text(name.text).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 11)
            .foregroundStyle(isOn ? ink.onAccent : ink.ink)
            .background(isOn ? ink.accent : ink.muted, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

struct FileMapNamesPanel: View {
    @Bindable var map: FileMapStore
    let ink: FileMapInk

    var body: some View {
        let categories = map.scene.projects.first?.categories ?? []
        ScrollView {
            VStack(alignment: .leading, spacing: 7) {
                Text("How files get names").font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
                if let example = map.scene.files.first(where: \.location.isIndex) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(example.location.path).font(.system(size: 11.5)).foregroundStyle(ink.ink2)
                        Text(example.autoName).font(.system(size: 13, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(ink.muted, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                part(FileMapCopy.namesIndexTitle.text, FileMapCopy.namesIndexBody.text)
                part(FileMapCopy.namesNewTitle.text, FileMapCopy.namesNewBody.text)
                if let pages = categories.first(where: { $0.id == FileMapCategoryKind.html.rawValue })?.name,
                   let reports = categories.first(where: { $0.id == FileMapCategoryKind.rep.rawValue })?.name
                {
                    part(
                        "Categories",
                        "The category comes from what the document is, not its file type, so an HTML report goes under \(reports). \(pages) holds only prototypes and finished pages."
                    )
                }
                Rectangle().fill(ink.line).frame(height: 1).padding(.top, 6)
                Toggle("Use auto names", isOn: $map.usesAutoNames)
                    .toggleStyle(.switch)
                    .font(.system(size: 13, weight: .medium))
                    .tint(ink.accent)
            }
            .padding(18)
        }
        .scrollBounceBehavior(.basedOnSize)
        .foregroundStyle(ink.ink)
        .frame(width: 330)
        .frame(maxHeight: 480)
        .fixedSize(horizontal: false, vertical: true)
        .background(ink.card)
    }

    private func part(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 13, weight: .semibold))
            Text(text).font(.system(size: 12.5)).foregroundStyle(ink.ink2)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 5)
    }
}
